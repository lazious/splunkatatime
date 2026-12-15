# MacBook CLI Setup & Release Guide

Terminal-only setup and release runbook for your MacBook. This guide deliberately separates **essential release-building steps** from **optional local testing tools** so missing `pip` packages, Homebrew, or GitLab/GitHub credentials never block you from assembling an AWS release bundle.

---

## Essential vs. Optional: Know the Boundary

| Layer | Purpose | Requires | Blocks AWS Release? |
|---|---|---|---|
| **Track A — Essential Bundle Path** | Stage Splunk `.tgz`/`.msi` binaries, Splunkbase TAs/SH apps, `ansible-role-for-splunk` v2.2.0, and Ansible collections; verify SHA-256s; run core `.conf`/XML/secret checks; build `dist/<release>.tar.gz` | Only macOS built-ins: `git`, `python3`, `curl`, `tar`, `shasum` (`xcode-select --install`). **No Homebrew, no `pip`/`.venv`, no GitHub/GitLab credentials.** | **Yes** (must complete to ship to S3) |
| **Track B — Optional MacBook Testing Tools** | Catch Ansible syntax, YAML, shell, and Splunk AppInspect issues locally before shipping or opening MRs | Homebrew (`python@3.11`, `shellcheck`, `jq`, `libmagic`), `.venv` (`ansible-core`, `yamllint`), `.venv-appinspect` (`splunk-appinspect`), `glab`/`gh` auth | **No** (auto-skipped if absent; never bundled into AWS) |

> **OneDrive / iCloud rule:** Keep your working copy (`~/my_apps/splunk/splunk-lab`) in a **local, non-synced directory**. Cloud-syncing `.git/`, `.venv/`, and 1 GB Splunk tarballs breaks symlinks, locks `.git`, and strips executable permissions.

---

## Track A — Essential Core Path (Zero `pip`, Zero Git Creds Required)

### Step 1 — Ensure macOS Command Line Tools Are Present

```bash
git --version && python3 --version && curl --version
```

If macOS prompts that `git` or `python3` is missing, install Apple's Command Line Tools:

```bash
xcode-select --install
```

### Step 2 — Get the Repository Locally

**Option A — Clone via Git (if you have repo access):**

```bash
mkdir -p ~/my_apps/splunk/shared-vendor/{splunk,apps,ansible,collections}
git clone https://github.com/lazious/splunkatatime.git ~/my_apps/splunk/splunk-lab
cd ~/my_apps/splunk/splunk-lab
```

**Option B — Download ZIP (zero GitHub/GitLab credentials needed):**

1. Download the repository ZIP in your browser and unzip it to `~/my_apps/splunk/splunk-lab`.
2. Initialize a local Git repo (required only so `./lab bundle` can stamp a clean `git archive HEAD` commit SHA):

```bash
mkdir -p ~/my_apps/splunk/shared-vendor/{splunk,apps,ansible,collections}
cd ~/my_apps/splunk/splunk-lab
chmod +x lab scripts/*.sh
git init -b main
git add -A
git commit -m "Initial local import"
```

### Step 3 — Point `.lab.env` at Your Vendor Staging Folder & Check Preflight

```bash
cp lab.env.example .lab.env
# Default points to "$HOME/my_apps/splunk/shared-vendor".
# Edit .lab.env only if your team shared vendor folder lives at a different path.

./lab preflight
```

`./lab preflight` lists **Essential** items first and **Optional MacBook Testing Tools** second. You are ready to proceed as soon as it ends with:

```text
Core bundle workstation ready.
```

*(Any `optional` lines for Homebrew, `.venv`, `shellcheck`, `glab`, `gh`, or `splunk-appinspect` will not block you.)*

### Step 4 — Download Splunk Binaries & Splunkbase Apps (Browser)

Place the downloaded archives into your vendor folder (`SPLUNK_LAB_VENDOR_DIR`, default `~/my_apps/splunk/shared-vendor/`):

1. **`splunk/`** (from [splunk.com](https://www.splunk.com/en_us/download.html)):
   - Splunk Enterprise Linux x86_64 **`.tgz`** *(must be `.tgz`, not `.rpm` — required by `ansible-role-for-splunk` v2.2.0)*
   - Universal Forwarder Linux x86_64 **`.tgz`**
   - Universal Forwarder Windows x64 **`.msi`**
   - Universal Forwarder macOS **`.tgz`**
2. **`apps/`** (from [splunkbase.splunk.com](https://splunkbase.splunk.com)):
   - **Core data-source TAs** (`deployment-apps` + `shcluster-apps`):
     - Splunk Add-on for Amazon Web Services (`Splunk_TA_aws`)
     - Tenable Add-on for Splunk (`TA-tenable`)
     - Splunk Add-on for Microsoft Windows (`Splunk_TA_windows`)
     - Splunk Add-on for Unix and Linux (`Splunk_TA_nix`, recommended)
   - **Official Splunk Search Head apps** (`shcluster-apps`, recommended for day-1 user readiness):
     - Splunk Common Information Model (`Splunk_SA_CIM`)
     - Splunk App for Lookup File Editing (`lookup_editor`)
     - Splunk Security Essentials (`Splunk_Security_Essentials`)
     - Splunk InfoSec App (`Splunk_InfoSec_App`, optional)

Verify the exact top-level folder name inside each Splunkbase archive before pinning it (the `name:` field in `apps-manifest.yml` must match the extracted directory name):

```bash
for f in ~/my_apps/splunk/shared-vendor/apps/*.tgz ~/my_apps/splunk/shared-vendor/apps/*.spl; do
  [ -f "$f" ] || continue
  echo "=== $(basename "$f") ==="
  tar -tzf "$f" | head -n 3
done
```

### Step 5 — Declare Filenames in `versions.yml`, `apps-manifest.yml`, and `serverclass.conf`

1. In `versions.yml`, set `splunk_enterprise_version`, `splunk_package`, `uf_version`, `uf_linux_package`, `uf_windows_package`, and `uf_macos_package` (leave `*_sha256` as `""` on the first pass).
2. In `apps-manifest.yml`, uncomment each downloaded app/TA, set its exact `name:` and `archive:` filename, and leave `sha256: ""` on the first pass.
3. In `deployment-server/serverclass.conf`, uncomment the matching TA lines (`Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows`, `Splunk_TA_nix`).

### Step 6 — Fetch Ansible Role & Collections + Pin SHA-256 Checksums

```bash
./lab vendor
```

What `./lab vendor` does automatically (with **zero `pip` and zero GitHub creds**):
- Copies Splunk binaries and Splunkbase apps from `SPLUNK_LAB_VENDOR_DIR` into `vendor/` and prints `UNPINNED ... sha256: <hash>` for each new file.
- Clones `splunk/ansible-role-for-splunk` at the pinned v2.2.0 commit over public HTTPS, archives it to `vendor/ansible/` (and saves a copy in `SPLUNK_LAB_VENDOR_DIR/ansible/`), and unpacks `roles/splunk`.
- Downloads the 3 pinned Ansible collections (`community.general 9.5.13`, `ansible.posix 1.5.4`, `ansible.windows 2.4.0`) directly from Ansible Galaxy v3 via `curl` if not already in `SPLUNK_LAB_VENDOR_DIR/collections/`, and verifies them against `collections/SHA256SUMS`.

*(Only if you ever change collection versions in `collections/requirements.yml`, run `./lab collections` first—it uses `ansible-galaxy` when `.venv` is installed, or automatically falls back to `curl` when `.venv` is absent.)*

Copy every printed `sha256:` hash into `versions.yml` and `apps-manifest.yml`, then re-run until clean:

```bash
./lab vendor
```

Done when it prints **`Vendor files complete and verified.`**

### Step 7 — Validate, Commit Locally & Build the AWS Release Bundle

```bash
./lab validate
```

Core checks (always enforced, stdlib-only): `.conf` parsing, index/serverclass cross-checks, SimpleXML dashboard/nav parsing, secret-leak scan, shell syntax (`bash -n`), and `versions.yml` pin checks. *(Any optional Track B test tools installed on your Mac run automatically here too.)*

Commit your pinned versions locally and build the offline release tarball:

```bash
git add -A
git commit -m "Pin Splunk Enterprise, UF packages, and Splunkbase apps"
./lab bundle
```

`./lab bundle` writes three artifacts into `dist/`:
- `dist/splunk-lab-<YYYYMMDD>-<sha>.tar.gz`
- `dist/splunk-lab-<YYYYMMDD>-<sha>.tar.gz.sha256`
- `dist/install-release.sh` *(needed for the first AWS import only)*

Hand these off through your approved S3 import process into `s3://<bucket>/releases/`.

---

## Track B — Optional MacBook Testing & Dev Tools (Non-Blocking)

Install any or all of these when convenient to catch issues locally on the MacBook before transferring a release to AWS. None of these tools are shipped inside `dist/` or required by the RHEL 9 management server.

### 1. Local Shell, YAML & Ansible Playbook Syntax Testing (`./lab setup` / `./lab venv`)

Enables `shellcheck`, `yamllint`, `ansible-inventory --graph`, and full `ansible-playbook --syntax-check` across all 4 playbooks during `./lab validate`:

```bash
# Install Homebrew if not already present: https://brew.sh
./lab setup
```

Or install only the Python testing venv (if you already installed `python@3.11`):

```bash
./lab venv
```

*(Note: `ansible-core 2.14.18` matches RHEL 9's baseline and requires Python 3.11. Once your RHEL 9 server is up, check `ansible --version`; if it differs, update `ansible_core_version` in `versions.yml` and `requirements-dev.txt`, delete `requirements-dev.lock`, and re-run `./lab venv && .venv/bin/pip freeze > requirements-dev.lock`.)*

### 2. Splunk AppInspect CLI (Static Splunk App & Dashboard Auditor)

Installs Splunk's official **AppInspect CLI** in a separate `.venv-appinspect/` (so it never conflicts with `.venv`'s pinned `ansible-core 2.14.18` dependencies):

```bash
brew install libmagic
python3 -m venv .venv-appinspect
.venv-appinspect/bin/pip install --upgrade splunk-appinspect
```

Run it anytime against your custom `apps/*/*` apps (`org_search_base`, `org_asset_management`, `org_all_indexes`, etc.):

```bash
./lab appinspect
```

### 3. GitLab / GitHub Credentials (Only Needed for Remote Push / Merge Requests)

Only required once you are ready to push branches to your team GitLab (or GitHub) project:

```bash
# GitLab (team repo):
brew install glab && glab auth login
git remote set-url origin <team-gitlab-repo-url>
git push -u origin main

# Or GitHub (personal repo):
brew install gh && gh auth login
git push -u origin main
```

---

## Splunk Developer Tools (`dev.splunk.com`) — Where Each Fits

Summary of how the tools listed on `dev.splunk.com` fit this self-managed, isolated AWS Splunk Enterprise stack:

| Tool on `dev.splunk.com` | Status in `splunk-lab` | Why |
|---|---|---|
| **Splunk AppInspect CLI** (`splunk-appinspect`) | **Included now (Track B — optional MacBook testing tool)** | Statically audits our custom `org_*` apps (`.conf`, XML dashboards, Splunk 9.x/10.x deprecations) locally on the Mac via `./lab appinspect`. Never shipped to AWS and never blocks bundling. |
| **Splunk Packaging Toolkit** (`slim`) | **Defer to later stage** | Generates `app.manifest` and packaged `.tar.gz` app artifacts with inter-app dependency graphs. On self-managed Splunk Enterprise, `playbooks/deliver-apps.yml` syncs raw app directories directly to CM/SH/DS natively. Revisit only if distributing internal `org_*` apps across multiple separate Splunk environments or migrating to Splunk Cloud. |
| **Splunk Admin Config Service (ACS) CLI** | **Exclude (not applicable)** | Works **only** with **Splunk Cloud Platform (SaaS)**—not self-managed Splunk Enterprise on AWS EC2. Our Ansible playbooks (`site.yml` + `deliver-apps.yml`) are the self-managed equivalent. |
| **Universal Configuration Console (UCC)** | **Defer to later stage** | Framework for authoring brand-new Python modular-input TAs (with web setup UIs and credential stores). Right now we consume existing Splunkbase TAs (`Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows`, `Splunk_TA_nix`) plus pure `.conf` companion apps. Adopt UCC only if you build a custom API collector TA from scratch. |
| **Splunk Enterprise SDK for Python** (`splunk-sdk`) | **Defer to Stage 8 (Operations)** | Not needed to install or configure Splunk. Useful later for scripted post-deploy verification, REST automation, or bulk KVStore (`unified_assets_kv`) management—if needed offline on RHEL 9 later, bundle its Python wheels at that stage. |

---

## Handoff Summary: RHEL 9 Management Server (Offline AWS)

Once `dist/<release>.tar.gz`, `.sha256`, and `install-release.sh` arrive in S3:

```bash
# One-time RHEL 9 prerequisites (from Red Hat repos)
sudo dnf install -y ansible-core rsync

# Pull release from S3
aws s3 cp s3://<bucket>/releases/splunk-lab-<release>.tar.gz .
aws s3 cp s3://<bucket>/releases/splunk-lab-<release>.tar.gz.sha256 .
aws s3 cp s3://<bucket>/releases/install-release.sh .

# One-time server-only config (create from docs/*.example.yml inside the unpacked release):
#   /etc/splunk-lab/vault.yml                          (mode 0640, ansible-vault encrypt recommended)
#   /etc/splunk-lab/inventory/hosts.yml                (real AWS hostnames; keep 'full' and 'uf' groups)
#   /etc/splunk-lab/inventory/group_vars/all/env.yml   (AWS overrides: use_tuned_thp, splunk_db_path, etc.)

# Install release offline (verifies SHA-256s, unpacks role/collections/Splunkbase apps)
sudo bash install-release.sh splunk-lab-<release>.tar.gz

# Deploy & verify (always pass -i /etc/splunk-lab/inventory/hosts.yml)
cd /opt/splunk-lab/current
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml --ask-vault-pass

# Once Universal Forwarder hosts are added to /etc/splunk-lab/inventory/hosts.yml:
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --ask-vault-pass
```
