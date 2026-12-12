# Splunk Lab — Engineering Standards & Operating Guide

This guide defines the standard architecture, variable placement rules, index conventions, and step-by-step workflow for engineers contributing Splunk apps, TAs, and cluster changes to `splunk-lab`. For quick, task-specific recipes (adding indexes, scoping Windows TA channels, updating SHC apps), see [docs/how-tos/README.md](how-tos/README.md).

---

## 1. Component Architecture & Ownership

`splunk-lab` separates **code/configuration templates** (in Git) from **system-level environment data** (only on the AWS Ansible server):

| Layer | Managed By | Where It Lives | What Belongs Here |
|---|---|---|---|
| **1. OS & Splunk Lifecycle** | `playbooks/site.yml` + `ansible-role-for-splunk` (v2.2.0) | Git (`playbooks/`, `versions.yml`) | OS tuning (THP, ulimits, `acl`), `splunk` OS user, systemd boot-start, Splunk install/upgrade, cluster peering (LM, CM, IDXC, SHC, DS) |
| **2. Splunk Apps & TAs** | `playbooks/deliver-apps.yml` | Git (`apps/`, `deployment-server/`) | `indexes.conf`, `inputs.conf`, `outputs.conf`, `props.conf`, `transforms.conf`, dashboards, `serverclass.conf`, vendor TAs |
| **3. Environment & Secrets** | Managed manually by AWS/Ansible operators | **Only on the Ansible server** (`/etc/splunk-lab/`) | Real AWS inventory (`hosts.yml`), deployment-specific `group_vars/` & `host_vars/`, vaulted secrets (`vault.yml`), license files |

**Strict Governance Rule:** System-level data (real hostnames, IPs, environment-specific `group_vars`, secrets) never leaves the AWS environment and is never committed to Git or bundled on a MacBook. Git holds only reference/group-based mappings (e.g., `groups['cluster_manager'][0]`, `groups['search_heads']`) and placeholder inventory for validation.

---

## 2. Variables: What Exists, What to Consider, and Where Each Lives

### A. Where Variables Live (3-Tier Rule)

1. **Shared Defaults & Role Mappings (Git repo: `inventory/group_vars/all/main.yml` or `playbooks/group_vars/all/main.yml`):**
   - Environment-independent ports, OS user (`splunk`), cluster labels, and mappings into `ansible-role-for-splunk` variables.
   - *(Note: If the Ansible server runs with an external `-i /etc/splunk-lab/hosts.yml`, move shared defaults into `playbooks/group_vars/all/main.yml` so Ansible always loads them regardless of `-i`.)*
2. **Environment-Specific & Sensitive Variables (Ansible server only: `/etc/splunk-lab/inventory/`):**
   - `hosts.yml`: Real AWS private DNS/IPs mapped to the standard groups (`license_manager`, `cluster_manager`, `indexers`, `shc_deployer`, `search_heads`, `deployment_server`, `universal_forwarders`).
   - `group_vars/all/env.yml`: Environment overrides (e.g., `splunk_db_path`, `splunk_license_group`, `use_tuned_thp`).
   - `group_vars/all/vault.yml`: Encrypted secrets (`vault_splunk_admin_password`, `vault_idxc_pass4symmkey`, `vault_shc_pass4symmkey`, `vault_ds_pass4symmkey`, plus `splunk_secret_content` if used).
   - `group_vars/<role_group>.yml` / `host_vars/<host>.yml`: Per-tier overrides (e.g., `group_vars/indexers.yml`, `group_vars/license_manager.yml`, or `clientName` on UF groups).
3. **Splunk `.conf` Settings (Git repo: `apps/` & `deployment-server/`):**
   - **Do not** put Splunk `.conf` settings (indexes, inputs, sourcetypes, saved searches) in Ansible variables. Put them in Splunk app directories under `apps/`.

### B. Additional Variables to Consider (`ansible-role-for-splunk` v2.2.0)

Beyond the core ports and cluster URIs already mapped in `main.yml`, evaluate these role variables for your AWS environment:

| Category | Variable | Default / Notes | Where to Set |
|---|---|---|---|
| **Storage** | `splunk_db_path` | `{{ splunk_home }}/var/lib/splunk` — set if index EBS volumes mount elsewhere | Ansible server (`group_vars/indexers.yml`) |
| **Licensing** | `splunk_license_group` | `Trial` in `site.yml` — change to `Enterprise` with `splunk_license_file` list on LM | Ansible server (`group_vars/license_manager.yml`) |
| **Shared Secret** | `splunk_configure_secret` + `splunk_secret_content` | `false` — set `true` and vault `splunk.secret` so encrypted keys match across nodes | Ansible server (`group_vars/all/vault.yml`) |
| **Mgmt Reachability** | `splunk_mgmt_uri` | Mapped to `{{ inventory_hostname }}` — override per host if SSH IP differs from Splunk DNS | Ansible server (`host_vars/` or `hosts.yml`) |
| **SHC Replication** | `splunk_shc_rep_port` | `8100` in role defaults (ensure AWS Security Groups allow `8100` alongside `8191` KVStore) | Git `main.yml` / AWS SGs |
| **OS Tuning** | `use_tuned_thp`, `configure_dmesg`, `splunk_create_polkit` | `false` / `0` — enable `use_tuned_thp: true` on RHEL 9 for Transparent Huge Pages | Git `main.yml` or Ansible server `env.yml` |
| **Maintenance** | `skip_splunk_restart`, `add_crashlog_script`, `add_diag_script` | `false` — useful for deferred restarts or housekeeping cron jobs | Ansible server `env.yml` or `-e` |
| **Host Firewall** | `configure_firewall`, `splunk_firewall_ports` | `false` — enable if RHEL `firewalld` is active on EC2 instances | Ansible server `group_vars/` |
| **Forwarders** | `clientName`, `phoneHomeIntervalInSecs` | `undefined` — set per UF host group (e.g., `web`, `linux_hosts`) for `serverclass.conf` matching | Ansible server UF `group_vars/` |

---

## 3. Indexes: Default vs. Custom

### Built-In Splunk Indexes (Not Defined in Git)
Splunk Enterprise automatically creates internal/default indexes (`main`, `_internal`, `_audit`, `_introspection`, `_telemetry`, `_metrics`, `_metrics_rollup`, `summary`). Do **not** recreate these in `apps/manager-apps/`.

### Lab Starter Indexes (Defined in Git)
[apps/manager-apps/org_all_indexes/default/indexes.conf](../apps/manager-apps/org_all_indexes/default/indexes.conf) currently defines 7 indexes (all with `repFactor = auto`):
- `os_linux` (10 GB, 30d), `os_windows` (20 GB, 30d)
- `aws_cloudtrail` (20 GB, 90d), `aws_s3` (20 GB, 30d)
- `tenable` (10 GB, 90d), `assets` (5 GB, 90d), `lab_events` (512 MB, 7d)

### Adding Custom Indexes
1. Add new stanzas to `apps/manager-apps/org_all_indexes/default/indexes.conf` (or a dedicated app under `apps/manager-apps/`).
2. Always include `repFactor = auto` so the indexer cluster replicates buckets, and use `$SPLUNK_DB/<index_name>/{db,colddb,thaweddb}`:
   ```ini
   [firewall]
   homePath = $SPLUNK_DB/firewall/db
   coldPath = $SPLUNK_DB/firewall/colddb
   thawedPath = $SPLUNK_DB/firewall/thaweddb
   repFactor = auto
   maxTotalDataSizeMB = 20480
   frozenTimePeriodInSecs = 2592000
   ```
3. **Validation rule:** [scripts/check-apps.py](../scripts/check-apps.py) enforces that **every `index = <name>` used in any `inputs.conf` must exist in `apps/manager-apps/`**. `./lab validate` and GitLab CI will fail if an input references an undefined index.

---

## 4. Standard Workflow: Deploying a Custom App or TA

### Step 1 — Decide Where the App/TA Belongs
In distributed Splunk, place configurations by **delivery server**:

| Target Tier | Repo Directory | Delivered By | Typical Content |
|---|---|---|---|
| **Universal Forwarders** | `apps/deployment-apps/<app_name>/` + `deployment-server/serverclass.conf` | Deployment Server (`reload deploy-server`) | `inputs.conf`, `outputs.conf`, forwarder-side TAs |
| **Indexers** | `apps/manager-apps/<app_name>/` | Cluster Manager (`apply cluster-bundle`) | `indexes.conf`, index-time `props.conf`/`transforms.conf`, indexer-side TAs |
| **Search Heads** | `apps/shcluster-apps/<app_name>/` | SHC Deployer (`apply shcluster-bundle`) | Search-time `props.conf`/`transforms.conf`, dashboards, lookups, saved searches, search-time TAs |
| **All Splunk Enterprise Servers** | `apps/all-servers/<app_name>/` | Ansible directly to `$SPLUNK_HOME/etc/apps/` | Baseline server/web settings (`org_offline_baseline`) |

> **Multi-tier TAs:** Many Splunkbase TAs (e.g., `Splunk_TA_nix` or network/firewall TAs) split responsibilities across tiers. Put data-collection `inputs.conf` in `apps/deployment-apps/`, index definitions + index-time parsing in `apps/manager-apps/`, and search-time knowledge objects/CIM in `apps/shcluster-apps/`.

### Step 2 — Structure & Naming Conventions
- Prefix org-authored apps with `org_` (e.g., `org_firewall_inputs`, `org_firewall_props`). Keep third-party Splunkbase TA directory names unchanged (e.g., `Splunk_TA_nix`).
- Every app **must** have `default/app.conf` (enforced by `scripts/check-apps.py`).
- Place all Git-managed settings in `default/` (not `local/`), so runtime overrides on servers never silently fight Git.
- If adding a forwarder app under `apps/deployment-apps/<app_name>/`, map it to a server class in [deployment-server/serverclass.conf](../deployment-server/serverclass.conf):
  ```ini
  [serverClass:firewall_forwarders]
  whitelist.0 = fw-*.example.internal

  [serverClass:firewall_forwarders:app:org_firewall_inputs]
  ```
- **Sync behavior:** `playbooks/deliver-apps.yml` uses `ansible.posix.synchronize` with `delete: true` on `manager-apps/`, `shcluster-apps/`, and `deployment-apps/`. Deleting or renaming an app in Git removes it from the delivery server on the next deploy (for `deployment-apps`, remove it from `serverclass.conf` in the same commit).

### Step 3 — Validate, Commit, and Merge on Your MacBook
```bash
# 1. Create a topic branch from an up-to-date main
git switch main && git pull
git switch -c <your-name>/add-firewall-ta

# 2. Add/edit the app, indexes.conf, and/or serverclass.conf
# 3. Run all static checks locally
./lab validate

# 4. Commit and open a Merge Request
git add -A
git commit -m "Add firewall TA inputs, index, and serverclass"
git push -u origin <your-name>/add-firewall-ta
glab mr create --fill
```
GitLab CI runs `bash lab validate` on the Merge Request. Once peer-reviewed and merged to `main`:
1. The release owner runs `./lab vendor && ./lab bundle` from clean `main` and transfers `dist/<release>.tar.gz` + `.sha256` to S3 `releases/`.
2. On the AWS Ansible server, the operator pulls from S3, runs `sudo bash install-release.sh <release>.tar.gz`, previews with `ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass`, and applies it.
