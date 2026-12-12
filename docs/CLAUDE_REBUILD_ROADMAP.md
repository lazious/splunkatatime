# Splunk Lab — Official MacBook Rebuild Roadmap & Claude Prompt Pack

This guide lets you recreate the complete, bug-fixed `splunk-lab` repository on your official MacBook using **Claude Desktop (Cowork)** writing files into your OneDrive `Splunk` folder, paired with exact **Terminal commands** you run locally to validate, pin vendor binaries/apps, and cut your first offline AWS release bundle.

---

## 1. Operating Model (OneDrive + Local Working Copy)

```mermaid
flowchart LR
    A["Claude Desktop (Cowork)"] -->|"Writes clean text files"| B["OneDrive/Splunk/splunk-lab-src/"]
    B -->|"rsync (excludes .git/.venv/vendor/dist)"| C["~/my_apps/splunk/splunk-lab/ (Local, NOT synced)"]
    C -->|"./lab setup, vendor, validate, bundle"| D["dist/splunk-lab-YYYYMMDD-sha.tar.gz + .sha256"]
    D -->|"Approved transfer"| E["AWS S3 releases/ -> RHEL 9 Mgmt Server"]
```

> [!IMPORTANT]
> **Never run `git`, `./lab setup` (`.venv/`), `./lab vendor` (`vendor/`), or `./lab bundle` (`dist/`) inside a OneDrive-synced folder.** OneDrive syncing breaks Python `.venv` symlinks, conflicts with `.git` locks, strips `+x` bits, and stalls on 1 GB Splunk archives. Let Claude create and edit clean source files inside OneDrive (`splunk-lab-src/`), and mirror them to `~/my_apps/splunk/splunk-lab` for all Git and `./lab` commands.

---

## 2. Locked Architectural Contract (Baked Into Every Prompt)

Every prompt below enforces these verified decisions and fixes (already validated locally in [splunk-lab/](../)):

| Area | Locked Contract |
|---|---|
| **Topology** | 6 RHEL 9 Splunk Enterprise EC2s (`mgmt01` LM+MC+DS, `cm01`, `idx01–02` RF=2/SF=2, standalone `sh01`, `hf01`) + 1 RHEL 9 Ansible management server + ~100 UFs (`uf_linux`, `uf_windows`, `uf_macos`). Automatic scale-up hooks for SHC (`shc_deployer` + 3 SHs) and dedicated DS. |
| **Package formats** | Linux Splunk Enterprise & Linux UF **must be `.tgz`** (required by `splunk/ansible-role-for-splunk` v2.2.0 `unarchive`), NOT `.rpm`. Windows UF = `.msi`. macOS UF = `.tgz`. |
| **Role compatibility** | `versions.yml` uses `splunk_enterprise_version` (avoids colliding with the role's internal `splunk_version`). Inventory nests `splunk_enterprise` under **`full`** and `uf_linux` under **`uf`** so THP tuning, firewalld, and `.ui_login` run properly. |
| **Auth & systemd** | `site.yml` configures matching `[general] pass4SymmKey` on `license_manager` and `[deployment] pass4SymmKey` on `deployment_server` idempotently. All custom restart handlers use `ansible.builtin.systemd` (`Splunkd`) as `root`. `splunk_lm_license_group` defaults to `Trial` and is overridable in `env.yml`. |
| **Receiving & logs** | `apps/manager-apps/org_all_indexer_base` opens `[splunktcp://9997]`. `deliver-apps.yml` installs `org_enterprise_forward_outputs` on non-indexer Enterprise servers (`mgmt01`, `cm01`, `sh01`) so `_internal`/`_audit` logs reach indexers. `site.yml` installs `rsync` and registers MC peers. |
| **Universal Forwarders** | `playbooks/forwarders.yml` deploys Linux UFs (via role), Windows UFs (`win_package` + `deploymentclient.conf.j2` + `pass4SymmKey`), and macOS UFs (`.tgz` + `deploymentclient.conf.j2`). |
| **Search Head UX** | `apps/shcluster-apps/org_search_base` ships visible navigation, a **Splunk Lab Overview** dashboard, and the 6-panel **TA & App Lifecycle Tracking** dashboard (`$target_host$`, `index=_internal`, 6-month scope). `apps-manifest.yml` includes ready-to-uncomment drop-ins for official Splunkbase TAs + SH apps (`Splunk_SA_CIM`, `Splunk_TA_nix`, `lookup_editor`, `Splunk_Security_Essentials`, `Splunk_InfoSec_App`). |
| **GitLab CI** | `validate.sh` runs all static checks in CI and cleanly skips `--syntax-check` when git-ignored vendor role/collections aren't staged; `build-bundle.sh` enforces `validate.sh --strict`. |

---

## 3. Recommended Official Splunkbase Apps to Download (Before Bundling)

Place these `.tgz`/`.spl` archives into your shared vendor folder (`<SPLUNK_LAB_VENDOR_DIR>/apps/`), then uncomment their entries in `apps-manifest.yml` and pin their SHA-256s via `./lab vendor`:

| Priority | App / TA | Splunkbase Directory Name | Target Tier(s) | Why It Matters on Day 1 |
|---|---|---|---|---|
| **Required (TAs)** | Splunk Add-on for AWS | `Splunk_TA_aws` | `deployment-apps`, `shcluster-apps` | SQS-based S3 / CloudTrail collection on `hf01` + search-time fields |
| **Required (TAs)** | Tenable Add-on for Splunk | `TA-tenable` | `deployment-apps`, `shcluster-apps` | Vulnerability polling on `hf01` + search-time fields |
| **Required (TAs)** | Splunk Add-on for Microsoft Windows | `Splunk_TA_windows` | `deployment-apps`, `shcluster-apps` | Windows Event Log field extractions & CIM mapping |
| **Recommended (TA)** | Splunk Add-on for Unix and Linux | `Splunk_TA_nix` | `deployment-apps`, `shcluster-apps` | Linux OS field extractions & CIM mapping (pairs with `org_linux_os_inputs`) |
| **Recommended (SH)** | Splunk Common Information Model | `Splunk_SA_CIM` | `shcluster-apps` | Normalizes fields across Windows, Linux, AWS, and Tenable |
| **Recommended (SH)** | Splunk App for Lookup File Editing | `lookup_editor` | `shcluster-apps` | Clean web UI to inspect/edit CSV & KVStore lookups (`unified_assets_kv`) |
| **Recommended (SH)** | Splunk Security Essentials | `Splunk_Security_Essentials` | `shcluster-apps` | Free official detection library & MITRE ATT&CK dashboards (works offline) |
| **Optional (SH)** | Splunk InfoSec App | `Splunk_InfoSec_App` | `shcluster-apps` | Pre-built CIM executive & SOC dashboards for OS, AWS, and vulnerabilities |

*(Note: **Search & Reporting** and **Monitoring Console** ship natively with Splunk Enterprise — no download needed.)*

---

## 4. Phased Prompts for Claude Desktop (Cowork)

Paste these **one phase at a time** into Claude Desktop Cowork pointed at your OneDrive `Splunk` folder. Wait for Claude to finish creating all files in a phase before moving to the next.

### Prompt 1 — Repository Core, Configs & CLI Entrypoint

```text
You are helping me rebuild my offline Splunk Infrastructure-as-Code repository (`splunk-lab`) inside my OneDrive `Splunk` folder.
Create a root folder named `splunk-lab-src/` inside the OneDrive `Splunk` folder and create EVERY file below with COMPLETE contents (no placeholders, no "# ... rest of file", no omissions).

Important rules:
- This repo runs on a prep MacBook (with internet) to validate and build offline release tarballs for an air-gapped RHEL 9 Ansible management server in AWS.
- Secrets and real AWS hostnames NEVER live in Git — only on the RHEL management server under `/etc/splunk-lab/`.
- Linux Splunk Enterprise and Linux UF packages MUST be `.tgz` (required by splunk/ansible-role-for-splunk v2.2.0), NOT `.rpm`.
- Use `splunk_enterprise_version` (NOT `splunk_version`) in `versions.yml` to avoid colliding with the Splunk role's internal `splunk_version` var.

Create these exact files inside `splunk-lab-src/`:

1. `.gitignore`
   Ignore: `vendor/splunk/`, `vendor/apps/`, `vendor/ansible/`, `vendor/wheels/`, `vendor/collections/`, `collections/ansible_collections/`, `dist/`, `.venv/`, `*.vault-pass`, `.vault_pass*`, `.DS_Store`, `*.retry`, `__pycache__/`, `*.pyc`, `.lab.env`, `vault.yml`, `*.vault.yml`.

2. `Brewfile`
   Brew formulae: `git`, `python@3.11`, `jq`, `shellcheck`, `glab` (commented optional `cask "docker"`).

3. `ansible.cfg`
   `[defaults]`: `inventory = inventory/hosts.yml`, `roles_path = vendor/ansible/roles`, `collections_path = ./collections`, `local_tmp = /tmp/.ansible-tmp`, `host_key_checking = True`, `retry_files_enabled = False`, `stdout_callback = default`, `result_format = yaml`.
   `[ssh_connection]`: `pipelining = True`.

4. `requirements-dev.txt`
   Pin `ansible-core==2.14.18` (RHEL 9 baseline; requires Python 3.11) and `yamllint`.

5. `collections/requirements.yml`
   Pin collections compatible with `ansible-core 2.14`:
   - `community.general: "9.5.13"`
   - `ansible.posix: "1.5.4"`
   - `ansible.windows: "2.4.0"`

6. `collections/SHA256SUMS`
   Create an empty placeholder file (will be generated by `./lab collections` on the MacBook).

7. `versions.yml`
   Flat `key: value` YAML (parseable with grep/sed):
   - `release_name: splunk-lab`
   - `rhel_major_version: "9"`
   - `splunk_enterprise_version: ""`, `splunk_package: ""` (Linux `.tgz`), `splunk_package_sha256: ""`, `splunk_package_url: ""`
   - `uf_version: ""`, `uf_linux_package: ""` (Linux `.tgz`), `uf_linux_package_sha256: ""`, `uf_linux_package_url: ""`
   - `uf_windows_package: ""` (Windows `.msi`), `uf_windows_package_sha256: ""`, `uf_windows_package_url: ""`
   - `uf_macos_package: ""` (macOS `.tgz`), `uf_macos_package_sha256: ""`, `uf_macos_package_url: ""`
   - `splunk_role_ref: "750c0714d87999046de75d7c70e45714d1ea6f64"` (v2.2.0)
   - `splunk_role_archive: "ansible-role-for-splunk-v2.2.0.tar"`
   - `ansible_core_version: "2.14.18"`

8. `apps-manifest.yml`
   Set `splunkbase_apps: []` with commented ready-to-uncomment drop-in examples for:
   - Core TAs (`deployment-apps` + `shcluster-apps`): `Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows`, `Splunk_TA_nix`
   - Official Search Head apps (`shcluster-apps`): `Splunk_SA_CIM`, `lookup_editor`, `Splunk_Security_Essentials`, `Splunk_InfoSec_App`

9. `lab.env.example`
   Sets `SPLUNK_LAB_VENDOR_DIR="$HOME/my_apps/splunk/shared-vendor"` with comments describing `splunk/`, `apps/`, `ansible/`, `collections/` subdirs.

10. `.gitlab-ci.yml`
    Job `validate` on `python:3.11-slim` running on `merge_request_event` and `$CI_DEFAULT_BRANCH`; installs `shellcheck git`, creates `.venv` from `requirements-dev.lock` (or `requirements-dev.txt`), and runs `bash lab validate`.

11. `lab` (Bash entrypoint)
    Sources `.lab.env` if present, uses `PY=python3.11`, supports subcommands:
    - `setup` (`brew bundle`, `venv`, `scripts/mac-preflight.sh`)
    - `preflight` (`scripts/mac-preflight.sh`)
    - `venv` (creates Python 3.11 `.venv`, installs from `requirements-dev.lock` if present else `requirements-dev.txt`)
    - `collections` (runs `.venv/bin/ansible-galaxy collection download -r collections/requirements.yml -p "$SPLUNK_LAB_VENDOR_DIR/collections"` and writes `collections/SHA256SUMS`)
    - `vendor` (`scripts/fetch-vendor.sh`)
    - `validate` (`scripts/validate.sh`)
    - `bundle` (`scripts/build-bundle.sh`)

Confirm the list of files created when done.
```

---

### Prompt 2 — Automation & Validation Scripts (`scripts/`)

```text
Continuing inside `splunk-lab-src/`, create all 7 scripts under `scripts/`. Every shell script must pass `bash -n` and `shellcheck`, and every Python script must use only Python 3.11 stdlib (PyYAML optional with fallback). Write COMPLETE files with zero omissions:

1. `scripts/mac-preflight.sh`
   Read-only check reporting OK / MISSING / optional for: `brew`, `git`, `python3`, `docker` (optional), `jq`, `shellcheck`, `glab` (optional), `python3.11`, `.venv/bin/ansible-playbook` version matching `ansible_core_version` in `versions.yml`, `.git` directory, and `SPLUNK_LAB_VENDOR_DIR` directory. Prints free disk and exits 0 ("Workstation ready.") or 1.

2. `scripts/stage-vendor-apps.py`
   Manages Splunkbase archives declared in `apps-manifest.yml`. Valid targets: `all-servers`, `manager-apps`, `shcluster-apps`, `deployment-apps`.
   - `check [--require-pinned]`: copies archives from `$SPLUNK_LAB_VENDOR_DIR/apps/` into `vendor/apps/`, computes SHA-256, prints `OK`, `MISSING`, `UNPINNED ... sha256: <hash>`, or `MISMATCH`.
   - `unpack <release_root>`: safely extracts each tar archive (blocking path traversal and absolute symlinks) into `<release_root>/apps/<target>/`, verifies `<app_name>` directory exists, and strips any bundled `local/` directory.

3. `scripts/fetch-vendor.sh`
   Fetches/verifies all vendor artifacts into `vendor/`:
   - Packages from `versions.yml`: `splunk_package`, `uf_linux_package`, `uf_windows_package`, `uf_macos_package` (copies from `$SPLUNK_LAB_VENDOR_DIR/splunk/` or downloads if `*_url` set, checks SHA-256, prints `UNPINNED` with hash when empty).
   - Runs `scripts/stage-vendor-apps.py check`.
   - Clones `https://github.com/splunk/ansible-role-for-splunk.git` at `splunk_role_ref` if archive missing from `vendor/ansible/` and shared folder, creates tar archive with prefix `ansible-role-for-splunk/`, saves copy to shared folder, and unpacks `ansible-role-for-splunk/roles/splunk` (`--strip-components=3`) into `vendor/ansible/roles/splunk`.
   - Verifies collections against `collections/SHA256SUMS` and installs into `./collections` via `.venv/bin/ansible-galaxy collection install --force -p ./collections vendor/collections/*.tar.gz`.

4. `scripts/check-apps.py`
   Static validator for all `.conf` files (excluding `vendor`, `dist`, `.venv`, `.git`, `collections`):
   - Parses every `.conf` with `RawConfigParser(strict=True, interpolation=None)` (catches duplicate stanzas/keys).
   - Verifies every app under `apps/{all-servers,manager-apps,shcluster-apps,deployment-apps}` and `bootstrap/` has `default/app.conf`.
   - Collects all index stanzas from `apps/manager-apps/**/indexes.conf` and verifies every `index = <name>` in any `inputs.conf` is defined there.
   - Loads `apps-manifest.yml` via `stage-vendor-apps.py`, validates targets and no collisions with Git apps.
   - Parses `deployment-server/serverclass.conf` and verifies every `:app:<name>` exists in `apps/deployment-apps/` or `apps-manifest.yml` (`deployment-apps` target).

5. `scripts/validate.sh`
   Accepts optional `--strict` flag. Prepends `.venv/bin` to PATH if present. Runs:
   - `python3 scripts/check-apps.py`
   - Secret leak scan (fails if any `vault.yml`, `*.vault.yml`, or `$ANSIBLE_VAULT` file exists outside ignored dirs)
   - `bash -n` and `shellcheck` on `scripts/*.sh`
   - `yamllint -d '{extends: relaxed, rules: {line-length: {max: 120}}}' versions.yml apps-manifest.yml inventory playbooks`
   - `ansible-inventory -i inventory/hosts.yml --graph`
   - **CI-safe syntax check:** if BOTH `vendor/ansible/roles/splunk` and `collections/ansible_collections` exist, runs `ansible-playbook -i inventory/hosts.yml --syntax-check` on every `playbooks/*.yml`; if missing and `--strict` is set, FAILS; if missing and not strict (e.g. GitLab CI), prints a skip note and passes.
   - Warns on unpinned empty keys in `versions.yml` (excluding `*_url`).

6. `scripts/build-bundle.sh`
   Refuses unless: (a) all non-`_url` keys in `versions.yml` are non-empty, (b) inside `.git` with a clean working tree (`git status --porcelain` empty).
   Runs `bash scripts/fetch-vendor.sh` then `bash scripts/validate.sh --strict`.
   Stages `dist/<release_name>-<YYYYMMDD>-<shortsha>` from `git archive HEAD`, copies `vendor/{splunk,apps,ansible,collections}`, copies `scripts/install-release.sh` to `dist/install-release.sh`, writes sorted `SHA256SUMS` and `RELEASE` metadata, creates `dist/<release>.tar.gz` and `dist/<release>.tar.gz.sha256`.

7. `scripts/install-release.sh`
   Runs on the offline RHEL 9 management server (`sudo bash install-release.sh <bundle.tar.gz>`):
   - Checks `ansible-galaxy` AND `rsync` are installed (prints `sudo dnf install -y ansible-core rsync` hints if missing).
   - Verifies `<bundle>.sha256`, unpacks to `/opt/splunk-lab/releases/<release>`, verifies internal `SHA256SUMS`.
   - Unpacks `vendor/ansible/*.tar` into `vendor/ansible/roles/splunk` and installs `vendor/collections/*.tar.gz` into `collections` offline.
   - Runs `python3 "$target/scripts/stage-vendor-apps.py" unpack "$target"`.
   - Verifies `/etc/splunk-lab/vault.yml` exists with restrictive mode (`400|440|600|640`).
   - Atomically symlinks `/opt/splunk-lab/current` -> `$target` and prints next-step commands explicitly using `-i /etc/splunk-lab/inventory/hosts.yml` for `site.yml`, `verify.yml`, and `forwarders.yml`.

Confirm all 7 files created when done.
```

---

### Prompt 3 — Inventory, Group Vars, Templates & Playbooks (`inventory/`, `playbooks/`)

```text
Continuing inside `splunk-lab-src/`, create the inventory, shared variables, Jinja2 templates, and all 4 Ansible playbooks. Every YAML file must pass `yamllint` with max line length 120 and `ansible-playbook --syntax-check`. Write COMPLETE files:

1. `inventory/hosts.yml` (placeholder topology for local validation)
   - `ansible_user: ec2-user`
   - Groups:
     - `management_server`: `localhost` (`ansible_connection: local`)
     - `license_manager`: `mgmt01.lab.internal`
     - `deployment_server`: `mgmt01.lab.internal`
     - `cluster_manager`: `cm01.lab.internal`
     - `indexers`: `idx01.lab.internal`, `idx02.lab.internal`
     - `shc_deployer`: `{}` (scale-up hook)
     - `search_heads`: `sh01.lab.internal`
     - `heavy_forwarders`: `hf01.lab.internal`
     - `uf_linux: {}`, `uf_windows: {}`, `uf_macos: {}`
     - `uf`: child `uf_linux` (used by `ansible-role-for-splunk`)
     - `universal_forwarders`: children `uf_linux`, `uf_windows`, `uf_macos`
     - `splunk_enterprise`: children `license_manager`, `cluster_manager`, `indexers`, `shc_deployer`, `search_heads`, `deployment_server`, `heavy_forwarders`
     - `full`: child `splunk_enterprise` (**CRITICAL:** required by `ansible-role-for-splunk` so THP tuning, firewalld, and `.ui_login` run!)

2. `playbooks/group_vars/all/main.yml`
   Loads automatically even with external `-i /etc/splunk-lab/inventory/hosts.yml`.
   - `splunk_lab_secrets_file: /etc/splunk-lab/vault.yml`
   - `splunk_home: /opt/splunk`, `splunk_uf_home: /opt/splunkforwarder`, `splunk_os_user: splunk`, `splunk_admin_user: admin`
   - `splunk_lm_license_group: Trial`, `splunk_systemd_service: Splunkd`, `splunk_uf_systemd_service: SplunkForwarder`
   - Inventory-derived URIs: `license_manager_uri`, `cluster_manager_uri`, `deployment_server_host`, conditional `shc_deployer_uri`
   - Cluster vars: `indexer_cluster_label: lab_idxc`, `replication_factor: 2`, `search_factor: 2`, `shc_label: lab_shc`, `shc_replication_factor: 2`
   - Ports: `splunk_mgmt_port: 8089`, `splunk_web_port: 8000`, `splunk_receiving_port: 9997`, `splunk_replication_port: 9887`, `splunk_kvstore_port: 8191`
   - Role variable mappings for `ansible-role-for-splunk` v2.2.0 (`splunk_install_path: /opt`, `splunk_nix_user/group`, `splunkd_port`, `splunk_mgmt_uri: "{{ inventory_hostname }}"`, `splunk_admin_username/password`, `splunk_uri_lm/cm/ds`, `splunk_general_key`, `splunk_idxc_*`, `splunk_shc_*`, `splunk_ds_key`, `splunk_download_local: true`, `splunk_package_path: /tmp`, `splunk_package_url_full: "file://{{ playbook_dir }}/../vendor/splunk/{{ splunk_package }}"`, `splunk_package_url_uf: "file://{{ playbook_dir }}/../vendor/splunk/{{ uf_linux_package }}"`).

3. `playbooks/templates/outputs.conf.j2`
   Renders `[tcpout]` (`defaultGroup = primary_indexers`) and `[tcpout:primary_indexers]` with `server = {{ groups['indexers'] | map('regex_replace', '$', ':' ~ (splunk_receiving_port | string)) | join(', ') }}` and `useACK = true`.

4. `playbooks/templates/enterprise-outputs.conf.j2`
   Same `[tcpout]` / `[tcpout:primary_indexers]` plus `[indexAndForward] index = false` and `forwardedindex.filter.disable = true` / `indexAndForward = false` under `[tcpout]` (single idempotent template for non-indexer Enterprise nodes).

5. `playbooks/templates/deploymentclient.conf.j2`
   Renders `[deployment-client]` (`clientName = {{ clientName | default(inventory_hostname) }}`) and `[target-broker:deploymentServer]` (`targetUri = {{ groups['deployment_server'][0] }}:{{ splunk_mgmt_port }}`).

6. `playbooks/site.yml`
   Full build in dependency order using `splunk_package_version: "{{ splunk_enterprise_version }}"` in every role play (NEVER `splunk_version`):
   - **Preflight (`management_server`):** asserts core vault secrets aren't `CHANGE_ME`, SHC secret if `shc_deployer` present, and `splunk_enterprise_version` + `.tgz` `splunk_package` pinned.
   - **Play 0 (`splunk_enterprise`):** ensures `rsync` package is installed.
   - **Play 1 (`license_manager`):** installs Splunk via role (`splunk_license_group: "{{ splunk_lm_license_group | default('Trial') }}"`), then idempotently checks `check_decrypted_secret.yml` (`server` / `general` / `pass4SymmKey`) and sets `[general] pass4SymmKey = {{ splunk_general_key }}` if missing/different, notifying `ansible.builtin.systemd` restart of `Splunkd`.
   - **Plays 2 & 2b (`cluster_manager`):** install (`Peer`) + `configure_idxc_manager.yml`.
   - **Plays 3 & 3b (`indexers`, `serial: 1`):** install (`Peer`) + `configure_idxc_member.yml`.
   - **Plays 4 & 4b (`shc_deployer`, conditional on group length > 0):** install + `configure_shc_deployer.yml`.
   - **Plays 5, 5b, 5c, 6 (`search_heads`):** install; conditional SHC init + captain bootstrap when `shc_deployer` > 0 and `search_heads` >= 3; link to IDXC (`configure_idxc_sh.yml`).
   - **Play 7 (`deployment_server`):** installs Splunk if not co-located on `license_manager`, then idempotently checks `check_decrypted_secret.yml` (`server` / `deployment` / `pass4SymmKey`) and sets `[deployment] pass4SymmKey = {{ splunk_ds_key }}`, notifying systemd restart.
   - **Play 7b (`heavy_forwarders`):** installs Splunk (`clientName: heavy_forwarder`), runs `configure_deploymentclient.yml`, sets `[indexAndForward] index = false` in `etc/system/local/outputs.conf`, notifies systemd restart (`Splunkd`).
   - **Play 7c (`license_manager` / Monitoring Console):** runs `configure_idxc_sh.yml`, lists existing search servers (`splunk list search-server`), adds all non-indexer/non-self Enterprise nodes via `splunk add search-server`, and enables `mc_auto_config = enabled` in `splunk_monitoring_console_assets.conf` (notifying systemd restart).
   - **Play 8:** `import_playbook: deliver-apps.yml`.

7. `playbooks/deliver-apps.yml`
   - Copies `apps/all-servers/` to `splunk_enterprise` (handler: `ansible.builtin.systemd` `Splunkd`).
   - Deploys `org_enterprise_forward_outputs` (`app.conf` + `enterprise-outputs.conf.j2`) to `splunk_enterprise:!indexers:!heavy_forwarders` (handler: systemd `Splunkd`).
   - Synchronizes (`delete: true`) `apps/manager-apps/` to `cluster_manager` and runs `apply cluster-bundle --answer-yes`.
   - Synchronizes (`delete: true`) `apps/shcluster-apps/` to `shc_deployer` + `apply shcluster-bundle` when `shc_deployer` > 0; otherwise copies `apps/shcluster-apps/` to standalone `search_heads` (handler: systemd `Splunkd`).
   - Synchronizes (`delete: true`, excluding `org_all_forwarder_outputs/default/outputs.conf`) `apps/deployment-apps/` to `deployment_server`, renders `outputs.conf.j2`, copies `deployment-server/serverclass.conf`, and runs `reload deploy-server`.

8. `playbooks/forwarders.yml`
   - **Preflight (`management_server`):** asserts secrets and OS-specific UF package pins (`.tgz` for `uf_linux`, `.msi` for `uf_windows`, pinned for `uf_macos`) whenever each group has hosts.
   - **Play 1 (`uf_linux`):** installs Linux UF `.tgz` via `splunk` role (`splunk_install_type: uf`, `splunk_package_version: "{{ uf_version }}"`) + `configure_deploymentclient.yml`.
   - **Play 2 (`uf_windows`):** stages `.msi` via `ansible.windows.win_copy`, installs silently via `ansible.windows.win_package` (`AGREETOLICENSE=Yes DEPLOYMENT_SERVER=...`), installs `org_all_deploymentclient` with rendered `deploymentclient.conf.j2`, sets `[deployment] pass4SymmKey` via `win_powershell` if missing, restarts `SplunkForwarder` via `win_service`.
   - **Play 3 (`uf_macos`):** unpacks `.tgz` into `/Applications/SplunkForwarder`, seeds admin password (`user-seed.conf`), installs `org_all_deploymentclient` (`deploymentclient.conf.j2`), configures `[deployment] pass4SymmKey`, starts with `--accept-license`, enables boot-start.

9. `playbooks/verify.yml`
   Read-only smoke test: checks `splunk status` and port `8089` on `splunk_enterprise`, `show cluster-status` + `show cluster-bundle-status` on `cluster_manager`, port `9997` on `indexers`, conditional `show shcluster-status` on `search_heads[0]`, `list deploy-clients` on `deployment_server`, and TCP reachability from `heavy_forwarders` to every indexer on port `9997`.

Confirm all 9 files created when done.
```

---

### Prompt 4 — Splunk Apps, Dashboards & Deployment Server (`apps/`, `deployment-server/`, `bootstrap/`)

```text
Continuing inside `splunk-lab-src/`, create all Splunk app directories, `.conf` files, SimpleXML dashboards, `serverclass.conf`, and `bootstrap/`. Every `.conf` must be valid INI (no duplicate keys/stanzas), every app must have `default/app.conf`, every `index = <name>` in `inputs.conf` must match `org_all_indexes/default/indexes.conf`, and every SimpleXML view must be well-formed XML using `<![CDATA[...]]>` for SPL queries.

Create these exact files:

1. `apps/all-servers/org_offline_baseline/default/`:
   - `app.conf` (`is_visible = 0`)
   - `server.conf`: `[applicationsManagement] allowInternetAccess = false`
   - `web.conf`: `[settings] updateCheckerBaseURL = 0`

2. `apps/manager-apps/org_all_indexer_base/default/`:
   - `app.conf` (`is_visible = 0`, label = `Org indexer base`)
   - `inputs.conf`: `[splunktcp://9997]` with `disabled = 0` and `connection_host = ip`

3. `apps/manager-apps/org_all_indexes/default/`:
   - `app.conf` (`is_visible = 0`)
   - `indexes.conf`: 7 indexes, all with `homePath`/`coldPath`/`thawedPath` under `$SPLUNK_DB/<name>/...` and `repFactor = auto`:
     - `os_linux` (10240 MB, 30d = 2592000s)
     - `os_windows` (20480 MB, 30d = 2592000s)
     - `aws_cloudtrail` (20480 MB, 90d = 7776000s)
     - `aws_s3` (20480 MB, 30d = 2592000s)
     - `tenable` (10240 MB, 90d = 7776000s)
     - `assets` (5120 MB, 90d = 7776000s)
     - `lab_events` (512 MB, 7d = 604800s)

4. `apps/deployment-apps/`:
   - `org_all_forwarder_outputs/default/{app.conf, outputs.conf}` (placeholder `idx01.lab.internal:9997, idx02.lab.internal:9997`, `useACK = true`)
   - `org_linux_os_inputs/default/{app.conf, inputs.conf}` (`/var/log/messages` -> `os_linux`/`syslog`, `/var/log/secure` -> `os_linux`/`linux_secure`)
   - `org_windows_base_inputs/default/{app.conf, inputs.conf}` (`WinEventLog://Application`, `Security`, `System` -> `os_windows`, `renderXml = true`, `start_from = oldest`, `current_only = 0`, `checkpointInterval = 5`)
   - `org_aws_inputs/default/{app.conf, inputs.conf}` (`disabled = 1` stubs for `aws_sqs_based_s3://cloudtrail_lab` -> `aws_cloudtrail` and `aws_sqs_based_s3://s3_app_logs` -> `aws_s3`, using `aws_account = EC2_Instance_Profile`)
   - `org_tenable_inputs/default/{app.conf, inputs.conf}` (`disabled = 1` stub for `tenable_io://tenable_vuln_sync` -> `tenable`)

5. `apps/shcluster-apps/org_asset_management/default/`:
   - `app.conf` (`is_visible = 1`, label = `Org Asset Management`)
   - `collections.conf`: `[unified_assets_kv]` (`enforceTypes = true`, string fields: `asset_key`, `hostname`, `ip`, `mac`, `instance_id`, `os`, `sources`; number field: `last_seen`)
   - `transforms.conf`: `[unified_assets_lookup]` (`external_type = kvstore`, `collection = unified_assets_kv`, `fields_list = _key, asset_key, hostname, ip, mac, instance_id, os, sources, last_seen`)
   - `savedsearches.conf`: `[Org - Build Unified Asset Inventory]` (`disabled = 1`, hourly at `:15`, merges `os_linux`, `os_windows`, `tenable`, `aws_cloudtrail` into `outputlookup unified_assets_lookup`)

6. `apps/shcluster-apps/org_search_base/default/`:
   - `app.conf` (`is_visible = 1`, label = `Splunk Lab Operations`, version `0.2.0`)
   - `data/ui/nav/default.xml`: default view `lab_overview`, plus `ta_app_tracking`, `search`, `dashboards`, `reports`, `alerts`.
   - `data/ui/views/lab_overview.xml`: SimpleXML v1.1 form with time picker and 4 panels: Events by Index (`tstats`), Active Hosts Reporting by Index (`tstats`), Top Sourcetypes (`tstats`), Unified Asset Inventory KVStore Preview (`inputlookup unified_assets_lookup`).
   - `data/ui/views/ta_app_tracking.xml`: SimpleXML v1.1 form with a live `$target_host$` dropdown (`index=_internal earliest=-24h@h latest=now | stats count by host | sort host`, default `*`) and 6 panels all using `index=_internal host="$target_host$" earliest=-6mon latest=now` with core Splunk 9.3.5-compatible commands (`search`, `rex`, `eval`, `table`, `sort`), extracting `app` and normalized `action` and preserving `_raw`:
     - Panel 06 (top wide row): Unified App Tracking Timeline (addition, modification, sync, reload, removal)
     - Panel 01: App Addition Evidence (`added`)
     - Panel 02: App Modification Evidence (`modified` / `enabled` / `disabled`)
     - Panel 03: App Sync & Bundle Replication Evidence (`synchronized`)
     - Panel 04: App Reload Evidence (`reloaded`)
     - Panel 05: App Removal Evidence (`removed`)

7. `deployment-server/serverclass.conf`:
   - `[global] restartSplunkd = true`
   - `all_forwarders` (`whitelist.0 = *`) -> `org_all_forwarder_outputs`
   - `heavy_forwarders` (`whitelist.0 = heavy_forwarder`, `whitelist.1 = hf*.lab.internal`, `machineTypesFilter = linux-x86_64`) -> `org_aws_inputs`, `org_tenable_inputs` (+ commented `Splunk_TA_aws`, `TA-tenable`)
   - `linux_hosts` (`whitelist.0 = *`, `blacklist.0 = heavy_forwarder`, `blacklist.1 = hf*.lab.internal`, `machineTypesFilter = linux-x86_64`) -> `org_linux_os_inputs` (+ commented `Splunk_TA_nix`)
   - `windows_hosts` (`whitelist.0 = *`, `machineTypesFilter = windows-x64`) -> `org_windows_base_inputs` (+ commented `Splunk_TA_windows`)

8. `bootstrap/org_all_deploymentclient/default/`:
   - `app.conf` (`is_visible = 0`)
   - `deploymentclient.conf` (placeholder `targetUri = mgmt01.lab.internal:8089`; rendered dynamically by `playbooks/forwarders.yml` at deploy time)

Confirm all files created when done.
```

---

### Prompt 5 — Documentation, Server-Only Templates & How-To Guides

```text
Continuing inside `splunk-lab-src/`, create the documentation and server-only example templates so engineers and operators have complete, consistent runbooks matching the exact architecture above:

1. Root docs:
   - `README.md`: change flow diagram, file-ownership table, `./lab` commands, minimal distributed topology table.
   - `ROADMAP.md`: stages 0–8 matching the 6-server minimal distributed topology, `.tgz` packages, `playbooks/group_vars/all/main.yml`, `playbooks/forwarders.yml`, `rsync` requirement, and `-i /etc/splunk-lab/inventory/hosts.yml`.
   - `CONTRIBUTING.md`: branching, `./lab validate`, MR/CI flow, release owner pinning & bundling rules, "Never" guardrails.

2. Server-only templates under `docs/`:
   - `docs/inventory.example.yml`: AWS template matching `inventory/hosts.yml` (including `uf_linux`, `uf_windows` with WinRM comments, `uf_macos`, `uf`, `universal_forwarders`, `splunk_enterprise`, and **`full`**).
   - `docs/secrets.example.yml`: `vault_splunk_admin_password`, `vault_idxc_pass4symmkey`, `vault_ds_pass4symmkey`, `vault_shc_pass4symmkey`, plus commented optional Tenable keys (never static AWS keys).
   - `docs/env.example.yml`: `/etc/splunk-lab/inventory/group_vars/all/env.yml` template with `use_tuned_thp: true` and commented `splunk_db_path`, `splunk_lm_license_group: Enterprise`, `splunk_license_file`, `splunk_configure_secret`.

3. Core guides under `docs/`:
   - `docs/STACK_SPEC.md`: 7-EC2 topology & sizing, scale-up matrix, AWS Security Group port matrix, `hf01` VPC endpoints & IAM Instance Profile permissions, complete App & TA Placement Matrix (including `org_all_indexer_base`, `Splunk_TA_nix`, and official SH apps).
   - `docs/ENGINEERING_GUIDE.md`: 3-tier variable placement rule, `ansible-role-for-splunk` v2.2.0 variable reference, 7 starter indexes, standard app/TA delivery workflow.
   - `docs/ONBOARDING.md`: Part A (engineer MacBook), Part B (release owner downloading `.tgz` + `.msi` + Splunkbase TAs/SH apps, running `./lab collections` & `./lab vendor`), Part C (RHEL 9 management server: `sudo dnf install -y ansible-core rsync`, S3 pull, `/etc/splunk-lab/vault.yml` & `/etc/splunk-lab/inventory/hosts.yml`, `install-release.sh`, `-i /etc/splunk-lab/inventory/hosts.yml`).

4. Task-focused guides under `docs/how-tos/`:
   - `README.md` (with `-i /etc/splunk-lab/inventory/hosts.yml` in the deploy loop)
   - `add-indexer-cluster-index.md`
   - `add-index-time-parsing-and-routing.md`
   - `add-forwarder-input-and-serverclass.md`
   - `update-windows-ta-scoped-events.md`
   - `ingest-aws-cloudtrail-and-s3.md`
   - `update-search-head-cluster-app.md`
   - `upgrade-splunk-or-ta-version.md` (referencing `.tgz` and `splunk_enterprise_version`)

Confirm all files created when done.
```

---

## 5. Official MacBook Terminal Runbook (From OneDrive to AWS Release Bundle)

Once Claude finishes Phases 1–5 inside OneDrive, run these steps in your MacBook Terminal:

### Step 1 — Mirror Out of OneDrive Into a Local Non-Synced Directory

```bash
# Adjust the OneDrive path to match your Mac's actual mount under ~/Library/CloudStorage/
ONEDRIVE_SRC="$HOME/Library/CloudStorage/OneDrive-<Org>/Splunk/splunk-lab-src"
LOCAL_REPO="$HOME/my_apps/splunk/splunk-lab"

mkdir -p "$LOCAL_REPO" "$HOME/my_apps/splunk/shared-vendor"/{splunk,apps,ansible,collections}

rsync -av --delete \
  --exclude='.git' --exclude='.venv' --exclude='vendor' --exclude='dist' \
  --exclude='.lab.env' --exclude='requirements-dev.lock' \
  --exclude='collections/ansible_collections' --exclude='.DS_Store' \
  "$ONEDRIVE_SRC/" "$LOCAL_REPO/"

cd "$LOCAL_REPO"
chmod +x lab scripts/*.sh
```

*(Re-run that exact `rsync` command any time you have Claude generate edits in OneDrive.)*

### Step 2 — Initialize Git, Configure `.lab.env`, and Install MacBook Tools

```bash
cd ~/my_apps/splunk/splunk-lab
git init -b main
cp lab.env.example .lab.env
# Edit .lab.env if your team shared vendor folder is elsewhere (e.g. a mounted OneDrive/SharePoint vendor share)

./lab setup
.venv/bin/pip freeze > requirements-dev.lock
```

Confirm `./lab preflight` ends with **`Workstation ready.`**

### Step 3 — Verify RHEL 9 `ansible-core` Version (Before Pinning)

On the RHEL 9 management server (or with your AWS team), verify `ansible --version` after `sudo dnf install -y ansible-core rsync`. If it differs from `2.14.18`, update `ansible_core_version` in `versions.yml` and `requirements-dev.txt`, delete `requirements-dev.lock`, and re-run `./lab venv && .venv/bin/pip freeze > requirements-dev.lock`.

### Step 4 — Download Vendor Packages & Splunkbase Apps

Place into your shared vendor folder (`$SPLUNK_LAB_VENDOR_DIR`):

1. **`splunk/`** (from splunk.com):
   - Splunk Enterprise Linux x86_64 **`.tgz`**
   - Universal Forwarder Linux x86_64 **`.tgz`**
   - Universal Forwarder Windows x64 **`.msi`**
   - Universal Forwarder macOS **`.tgz`**
2. **`apps/`** (from Splunkbase):
   - `Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows`, `Splunk_TA_nix`
   - Search Head apps: `Splunk_SA_CIM`, `lookup_editor`, `Splunk_Security_Essentials` (and `Splunk_InfoSec_App` if desired)

Update filenames in `versions.yml` (`splunk_enterprise_version`, `splunk_package`, `uf_version`, `uf_*_package`) and uncomment the matching entries in `apps-manifest.yml` and `deployment-server/serverclass.conf` (leaving all `sha256` fields `""` on the first pass).

### Step 5 — Fetch Collections, Role & Pin Every SHA-256

```bash
./lab collections      # downloads pinned collections into shared folder & writes collections/SHA256SUMS
./lab vendor           # clones ansible-role-for-splunk v2.2.0 and prints UNPINNED SHA-256 for every .tgz/.msi/app
```

Copy every printed SHA-256 into `versions.yml` and `apps-manifest.yml`, then re-run:

```bash
./lab vendor           # must end with: "Vendor files complete and verified."
./lab validate         # must end with: "Validation passed"
```

### Step 6 — Commit, Push to GitLab & Build the AWS Release Bundle

```bash
git add -A
git commit -m "Initial splunk-lab release: minimal distributed stack, UFs, dashboards, and pinned vendor"
# Push to your team GitLab project:
# git remote add origin <gitlab-repo-url> && git push -u origin main

./lab bundle
```

`./lab bundle` runs strict validation (`validate.sh --strict`) and writes:
- `dist/splunk-lab-<YYYYMMDD>-<sha>.tar.gz`
- `dist/splunk-lab-<YYYYMMDD>-<sha>.tar.gz.sha256`
- `dist/install-release.sh` *(needed for the first import only)*

Hand those off through your approved S3 import process into `s3://<bucket>/releases/`.

### Step 7 — First Deployment on the RHEL 9 Management Server (AWS)

```bash
sudo dnf install -y ansible-core rsync
aws s3 cp s3://<bucket>/releases/splunk-lab-<release>.tar.gz .
aws s3 cp s3://<bucket>/releases/splunk-lab-<release>.tar.gz.sha256 .
aws s3 cp s3://<bucket>/releases/install-release.sh .

# One-time setup: create /etc/splunk-lab/vault.yml, /etc/splunk-lab/inventory/hosts.yml,
# and /etc/splunk-lab/inventory/group_vars/all/env.yml from docs/*.example.yml

sudo bash install-release.sh splunk-lab-<release>.tar.gz
cd /opt/splunk-lab/current

# Preview, apply, and verify the 6 Splunk Enterprise nodes
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml --ask-vault-pass

# Once UF endpoints are added to /etc/splunk-lab/inventory/hosts.yml:
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --ask-vault-pass
```
