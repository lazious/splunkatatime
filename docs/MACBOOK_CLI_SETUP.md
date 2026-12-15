# MacBook CLI Setup & Release Runbook

Keep the repo in a **local, non-synced directory** (`~/my_apps/splunk/splunk-lab`), never inside OneDrive/iCloud.

| Track | Scope | Required Tools | Blocks AWS Bundle? |
|---|---|---|---|
| **Track A (Essential)** | Fetch role/collections, pin Splunk `.tgz`/`.msi` & Splunkbase TAs/apps, core `.conf`/XML/secret checks, build `dist/<release>.tar.gz` | macOS built-ins only (`git`, `python3`, `curl`, `tar`, `shasum`). **No Homebrew, `pip`, `.venv`, or Git creds.** | **Yes** |
| **Track B (Optional Testing)** | Local `shellcheck`, `yamllint`, `ansible-playbook --syntax-check`, `splunk-appinspect`, Git push/MRs | Homebrew, Python 3.11 `.venv`, `.venv-appinspect`, `glab`/`gh` | **No** (auto-skipped if absent) |

---

## Track A — Essential Bundle Path (MacBook CLI)

### 1. Check macOS CLI Tools

```bash
git --version && python3 --version && curl --version
# If missing:
xcode-select --install
```

### 2. Get the Repo Locally

**With Git access:**

```bash
mkdir -p ~/my_apps/splunk/shared-vendor/{splunk,apps,ansible,collections}
git clone https://github.com/lazious/splunkatatime.git ~/my_apps/splunk/splunk-lab
cd ~/my_apps/splunk/splunk-lab
```

**Without Git credentials (ZIP download from browser → unzip to `~/my_apps/splunk/splunk-lab`):**

```bash
mkdir -p ~/my_apps/splunk/shared-vendor/{splunk,apps,ansible,collections}
cd ~/my_apps/splunk/splunk-lab
chmod +x lab scripts/*.sh
git init -b main && git add -A && git commit -m "Initial local import"
```

### 3. Configure `.lab.env` & Verify Core Readiness

```bash
cp lab.env.example .lab.env     # edit only if SPLUNK_LAB_VENDOR_DIR is elsewhere
./lab preflight                 # ready when it prints: "Core bundle workstation ready."
```

### 4. Download Vendor Archives (Browser)

**Into `~/my_apps/splunk/shared-vendor/splunk/` (from splunk.com):**
- Splunk Enterprise Linux x86_64 **`.tgz`** *(not `.rpm` — `ansible-role-for-splunk` requires `.tgz`)*
- Universal Forwarder: Linux x86_64 **`.tgz`**, Windows x64 **`.msi`**, macOS **`.tgz`**

**Into `~/my_apps/splunk/shared-vendor/apps/` (from splunkbase.splunk.com — free, offline-safe, Splunk 9.x/10.x):**

| App / TA | Extracted Dir (`name:`) | Targets (`apps-manifest.yml`) | Post-Deploy Step |
|---|---|---|---|
| Splunk Add-on for AWS | `Splunk_TA_aws` | `deployment-apps`, `shcluster-apps` | Set SQS URLs in `org_aws_inputs`, flip `disabled = 0` |
| Tenable Add-on for Splunk | `TA-tenable` | `deployment-apps`, `shcluster-apps` | Configure Tenable account on `hf01`, flip `disabled = 0` in `org_tenable_inputs` |
| Splunk Add-on for Windows | `Splunk_TA_windows` | `deployment-apps`, `manager-apps`, `shcluster-apps` | None (index-time parsed on indexers) |
| Splunk Add-on for Unix & Linux | `Splunk_TA_nix` | `deployment-apps`, `manager-apps`, `shcluster-apps` | None (pairs with `org_linux_os_inputs`) |
| Splunk Common Information Model | `Splunk_SA_CIM` | `shcluster-apps` | UI: CIM Setup → scope `cim_*_indexes` macros; keep DMA selective on 2 indexers |
| Lookup File Editor | `lookup_editor` | `shcluster-apps` | None (manages CSV + `unified_assets_kv`) |
| Splunk Security Essentials | `Splunk_Security_Essentials` | `shcluster-apps` | None (works offline via `org_offline_baseline`) |
| *Optional pack:* InfoSec App + 2 viz deps | `Splunk_InfoSec_App`, `force_directed_viz`, `punchcard_app` | `shcluster-apps` | Requires CIM + `lookup_editor`; set `infosec-indexes` macro |

*Built-in / Git-managed (no download):* **Search & Reporting**, **Monitoring Console** (`mgmt01`), `org_all_indexer_base` (`splunktcp://9997`), `org_all_indexes` (7 indexes), `org_asset_management` (`unified_assets_kv`), `org_search_base` (`lab_overview`, `infra_health`, `ta_app_tracking`).

Verify every downloaded archive's exact top-level folder name:

```bash
for f in ~/my_apps/splunk/shared-vendor/apps/*.tgz ~/my_apps/splunk/shared-vendor/apps/*.spl; do
  [ -f "$f" ] || continue
  printf '=== %s ===\n' "$(basename "$f")"
  tar -tzf "$f" | head -n 3
done
```

### 5. Pin Filenames, Fetch Role/Collections & Record SHA-256s

1. Edit `versions.yml` (`splunk_enterprise_version`, `splunk_package`, `uf_version`, `uf_*_package`; leave `*_sha256: ""`).
2. Uncomment chosen entries in `apps-manifest.yml` (`name:` + `archive:`; leave `sha256: ""`) and TA lines in `deployment-server/serverclass.conf`.
3. Run:

```bash
./lab vendor        # clones role v2.2.0 (HTTPS), fetches 3 collections (curl), prints UNPINNED sha256s
```

4. Paste printed SHA-256s into `versions.yml` and `apps-manifest.yml`, then re-run:

```bash
./lab vendor        # must end with: "Vendor files complete and verified."
```

*(Only if you change collection versions in `collections/requirements.yml`, run `./lab collections` first.)*

### 6. Validate, Commit & Build AWS Bundle

```bash
./lab validate      # must end with: "Validation passed"
git add -A
git commit -m "Pin Splunk Enterprise, UF packages, and Splunkbase apps"
./lab bundle        # outputs dist/splunk-lab-<date>-<sha>.tar.gz, .sha256, install-release.sh
```

Transfer `dist/<release>.tar.gz`, `dist/<release>.tar.gz.sha256`, and (first time only) `dist/install-release.sh` to `s3://<bucket>/releases/`.

---

## Track B — Optional MacBook Testing Tools (Never Block Bundling)

### Local Ansible, YAML & Shell Checks

```bash
./lab setup         # installs Brewfile (python@3.11, shellcheck, jq, glab) + .venv (ansible-core 2.14.18, yamllint)
# Or Python venv only:
./lab venv
./lab validate      # now also runs shellcheck, yamllint, ansible-inventory, playbook --syntax-check
```

### Splunk AppInspect CLI (Isolated Venv)

```bash
brew install libmagic
python3 -m venv .venv-appinspect
.venv-appinspect/bin/pip install --upgrade splunk-appinspect
./lab appinspect    # audits apps/*/* locally
```

### Git Remote Auth (Only for Pushing / MRs)

```bash
# Team GitLab:
brew install glab && glab auth login
git remote set-url origin <team-gitlab-repo-url>
git push -u origin main

# Personal GitHub:
brew install gh && gh auth login
git push -u origin main
```

---

## `dev.splunk.com` Tools Reference

| Tool | Status | Reason |
|---|---|---|
| **Splunk AppInspect CLI** | **Included (Track B)** | `./lab appinspect` audits custom `org_*` apps locally; never blocks bundling |
| **Splunk Packaging Toolkit (`slim`)** | **Defer** | `deliver-apps.yml` syncs raw app dirs directly to CM/SH/DS on Splunk Enterprise |
| **Admin Config Service (ACS) CLI** | **Exclude** | Splunk Cloud Platform SaaS only; not supported on self-managed Splunk Enterprise |
| **Universal Configuration Console (UCC)** | **Defer** | Needed only if authoring a custom Python modular-input TA from scratch |
| **Enterprise SDK for Python (`splunk-sdk`)** | **Defer (Stage 8)** | Optional later for scripted REST/KVStore checks; wheel-bundle offline if adopted |

---

## RHEL 9 Management Server Deploy (Offline AWS)

```bash
# 1. One-time OS prerequisites
sudo dnf install -y ansible-core rsync
ansible --version   # if != 2.14.18, align versions.yml + requirements-dev.txt on MacBook

# 2. Pull release from S3
aws s3 cp s3://<bucket>/releases/splunk-lab-<release>.tar.gz .
aws s3 cp s3://<bucket>/releases/splunk-lab-<release>.tar.gz.sha256 .
aws s3 cp s3://<bucket>/releases/install-release.sh .

# 3. One-time server-only files (templates in docs/*.example.yml):
#    /etc/splunk-lab/vault.yml                          (chmod 0640, ansible-vault encrypt)
#    /etc/splunk-lab/inventory/hosts.yml                (real AWS hosts; keep 'full' and 'uf' groups)
#    /etc/splunk-lab/inventory/group_vars/all/env.yml   (use_tuned_thp, splunk_db_path, license overrides)

# 4. Install release offline (verifies SHA-256s, unpacks role/collections/Splunkbase apps)
sudo bash install-release.sh splunk-lab-<release>.tar.gz

# 5. Deploy & verify (6 Enterprise nodes + apps)
cd /opt/splunk-lab/current
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml --ask-vault-pass

# 6. Deploy Universal Forwarders (once uf_linux/uf_windows/uf_macos hosts are in inventory)
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --ask-vault-pass

# 7. Fast app-only updates
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/deliver-apps.yml --ask-vault-pass
```
