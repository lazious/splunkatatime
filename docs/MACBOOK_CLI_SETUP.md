# Splunk Lab — End-to-End CLI Setup & Deployment Runbook

Self-contained CLI guide from an **empty MacBook folder** to a running distributed Splunk stack in an offline AWS VPC.
The **only** Git repository cloned in this entire guide is Splunk's public `splunk/ansible-role-for-splunk` (v2.2.0). No `splunk-lab` Git repo, GitHub/GitLab credentials, Homebrew, or `pip` packages are required to build and deploy.

---

## Stage Ownership (What Happens Where)

| Stage | Where | Staged / Configured Here | Cannot Happen Earlier Because |
|---|---|---|---|
| **1. Stage & Bundle** | MacBook (internet, local non-synced folder) | `ansible-role-for-splunk` v2.2.0, 3 Galaxy collections, Splunk `.tgz`/`.msi`, optional OTel Collector `.rpm`, Splunkbase TAs/SH apps (incl. multi-app ITE Work & Content Packs), all `org_*` apps/dashboards, Ansible playbooks, offline tarball in `dist/` | Needs internet + splunk.com / Splunkbase / GitHub Releases access |
| **2. Transfer** | Approved import process | `dist/splunk-lab-<date>.tar.gz`, `.sha256`, `install-release.sh` → `s3://<bucket>/releases/` | Air-gap boundary |
| **3. Controller Setup** | RHEL 9 Ansible server (offline AWS) | `dnf install ansible-core rsync`, `/etc/splunk-lab/vault.yml` (incl. `vault_hec_otel_token`), `/etc/splunk-lab/inventory/hosts.yml`, `env.yml` (OTel probe URLs), `install-release.sh` | Real AWS hostnames, IPs, and secrets never leave AWS |
| **4. Splunk Build** | RHEL 9 Ansible server → 6 Splunk EC2s | Tier-by-tier install & clustering: LM → CM → IDXC → SH (+ OpenJDK) → DS → HF → MC → Apps/Bundles (`:9997`, `:8088` HEC, `itsi_*` indexes) → optional OTel `http_check`/`tls_check` probe on `hf01` | Requires live AWS EC2s & Security Groups |
| **5. Forwarders** | RHEL 9 Ansible server → ~100 endpoints | Linux (`.tgz`), Windows (`.msi` via WinRM), macOS (`.tgz`) UFs registered to DS (single agent for OS logs + TA host metrics) | Requires live DS (`mgmt01`) & indexers (`9997`) |
| **6. Post-Deploy** | AWS / `hf01` / `sh01` / `mgmt01` | IAM Instance Profile + VPC endpoints + real SQS URLs, `hf01` Tenable creds, UF TA metric stanzas (`disabled = 0`), OTel VPC/Splunk probe targets, ITE Work Content Packs & CIM macro scoping, Enterprise `.lic` | Live AWS account IDs, API creds, and runtime UI config |
| **7. Future VPC K8s** | Future in-VPC Kubernetes clusters | Offline `signalfx/splunk-otel-collector-chart` Helm `.tgz` + ECR-mirrored image shipping container logs (`k8s_logs`) & K8s metrics (`itsi_im_metrics`) to `hf01:8088` | Deployed when Kubernetes workload clusters enter the VPC |

| MacBook Tool Track | Scope | Required | Blocks Bundle? |
|---|---|---|---|
| **Track A (Essential)** | Stage vendor files, configs, playbooks; core `.conf`/XML checks; build `dist/` bundle | macOS built-ins only (`git`, `python3`, `curl`, `tar`, `shasum`) | **Yes** |
| **Track B (Optional Testing)** | Local `shellcheck`, `yamllint`, `ansible-playbook --syntax-check`, `splunk-appinspect` | Homebrew, Python 3.11 `.venv`, `.venv-appinspect` | **No** |

### Splunk & SignalFx GitHub Repository Scope

| Repository | Decision | Role in This Architecture |
|---|---|---|
| `splunk/ansible-role-for-splunk` (`v2.2.0`) | **Use (Core)** | Installs & clusters Splunk Enterprise + Linux Universal Forwarders on RHEL 9 EC2s |
| `signalfx/splunk-otel-collector` | **Use (Opt-In RPM)** | Central `http_check` + `tls_check` uptime & X.509 cert expiry probe on `hf01` → `hf01:8088` HEC |
| `signalfx/splunk-otel-collector-chart` | **Use (Stage 7 K8s)** | Official K8s Helm chart (`splunkPlatform` HEC mode → `hf01:8088`), replacing EoL SCK |
| `splunk/synthetics-helm-charts` | **Skip (SaaS-Only)** | Private Location Runner for *Splunk Observability Cloud SaaS*; cannot run offline or feed `sh01` |
| `splunk/splunk-connect-for-kubernetes` | **Skip (EoL Jan 2024)** | Deprecated Fluentd K8s collector; superseded by `signalfx/splunk-otel-collector-chart` |
| `splunk/splunk-ansible` & `splunk/splunk-operator` | **Skip (Containers)** | Built for `docker-splunk` / running stateful Splunk *on* K8s (Splunk core stays on RHEL 9 EC2s) |

---

## Stage 1 — MacBook Staging & Release Bundle (Track A — Essential)

> Keep `$STAGE` outside OneDrive/iCloud (cloud sync breaks permissions and stalls on 1 GB tarballs).

### 1.1 Prerequisites & Directory Scaffold

```bash
git --version && python3 --version && curl --version
# If git or python3 is missing: xcode-select --install

export STAGE="$HOME/splunk-lab-stage"
mkdir -p "$STAGE"/{collections,deployment-server,dist,inventory,scripts} \
  "$STAGE"/vendor/{splunk,apps,otel,ansible/roles,collections} \
  "$STAGE"/playbooks/{group_vars/all,templates} \
  "$STAGE"/bootstrap/org_all_deploymentclient/default \
  "$STAGE"/apps/all-servers/org_offline_baseline/default \
  "$STAGE"/apps/manager-apps/{org_all_indexer_base,org_all_indexes}/default \
  "$STAGE"/apps/deployment-apps/{org_all_forwarder_outputs,org_linux_os_inputs,org_windows_base_inputs,org_aws_inputs,org_tenable_inputs,org_hf_hec_inputs}/default \
  "$STAGE"/apps/shcluster-apps/org_asset_management/default \
  "$STAGE"/apps/shcluster-apps/org_search_base/default/data/ui/{nav,views}
cd "$STAGE"
```

### 1.2 Write Core Configs & Pin Manifests

```bash
cat <<'SPLUNK_EOF' > ansible.cfg
[defaults]
inventory = inventory/hosts.yml
roles_path = vendor/ansible/roles
collections_path = ./collections
local_tmp = /tmp/.ansible-tmp
host_key_checking = True
retry_files_enabled = False
stdout_callback = default
result_format = yaml

[ssh_connection]
pipelining = True
SPLUNK_EOF

cat <<'SPLUNK_EOF' > versions.yml
# Pinned versions and vendor files. The ONLY place versions are chosen.
# Every engineer runs `./lab vendor` to get byte-identical files (checked by SHA-256).
# build-bundle.sh refuses to build while any value below is empty (except *_url).
# Keep this file flat (key: value) so scripts can read it without extra tools.

release_name: splunk-lab

# Target platform. The management server and all Splunk servers run this.
rhel_major_version: "9"

# Splunk Enterprise (all Splunk servers) - Linux x86_64 .tgz tarball from splunk.com
# (ansible-role-for-splunk installs via unarchive and requires .tgz, not .rpm)
splunk_enterprise_version: ""
splunk_package: ""            # .tgz file name inside vendor/splunk/
splunk_package_sha256: ""
splunk_package_url: ""        # optional: direct download link from splunk.com

# Universal Forwarder - one package per OS among the lab hosts
uf_version: ""
uf_linux_package: ""          # .tgz, linux-amd64 / Linux-x86_64 (required by ansible-role-for-splunk)
uf_linux_package_sha256: ""
uf_linux_package_url: ""
uf_windows_package: ""        # .msi, x64
uf_windows_package_sha256: ""
uf_windows_package_url: ""
uf_macos_package: ""          # .tgz or .dmg, macOS universal/arm64/x86_64
uf_macos_package_sha256: ""
uf_macos_package_url: ""

# Ansible role used to install and cluster Splunk (splunk/ansible-role-for-splunk)
splunk_role_ref: "750c0714d87999046de75d7c70e45714d1ea6f64"  # tag v2.2.0 (2026-06-16)
splunk_role_archive: "ansible-role-for-splunk-v2.2.0.tar"

# Optional: Splunk OpenTelemetry Collector Linux x86_64 RPM for central http_check/tls_check on hf01
# (from github.com/signalfx/splunk-otel-collector/releases). Leave blank to skip on initial build;
# populate version, rpm filename, and sha256 to bundle into vendor/otel/ and deploy on hf01.
otel_collector_version: ""
otel_collector_rpm: ""        # splunk-otel-collector-<ver>.x86_64.rpm inside vendor/otel/
otel_collector_rpm_sha256: ""
otel_collector_rpm_url: ""    # optional: direct GitHub Releases .rpm URL

# Ansible collections the role and playbooks need are pinned in
# collections/requirements.yml, with their checksums in collections/SHA256SUMS.

# Ansible itself is NOT bundled: the management server installs ansible-core
# from the Red Hat repositories (dnf install ansible-core). The Mac's .venv is
# pinned to the same version (requirements-dev.txt) so validation matches the lab.
# 2.14.18 is the RHEL 9 version assumed until confirmed with `ansible --version`
# on the management server.
ansible_core_version: "2.14.18"
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps-manifest.yml
---
# Drop-in manifest for official/vendor Splunkbase archives (.tgz / .tar.gz / .spl).
# Drop downloaded files into $SPLUNK_LAB_VENDOR_DIR/apps/, uncomment below, verify exact
# extracted folder name (`tar -tzf <file> | head -n 3`), run `./lab vendor`, paste sha256.
#
# Valid targets:
#   - deployment-apps   Deployment Server -> HF / UFs (also enable in deployment-server/serverclass.conf)
#   - manager-apps      Cluster Manager   -> Indexers (index-time parsing for UF-sourced data)
#   - shcluster-apps    Search Head / SHC -> search-time extractions, CIM, dashboards
#   - all-servers       Every Splunk Enterprise node
#
# Multi-app bundle archives (such as IT Essentials Work & Content Packs that unpack multiple
# SA-*/DA-*/itsi folders): set `bundle: true`, set `name:` to the primary expected folder,
# and optionally set `exclude_dirs: [SA-IndexCreation]` when clustered indexes are managed
# in apps/manager-apps/org_all_indexes.

splunkbase_apps: []
  # === Core Data-Source TAs (4) ===
  #
  # AWS CloudTrail & S3 (HF handles collection + index-time parsing; SH handles search-time):
  # - name: Splunk_TA_aws
  #   archive: splunk-add-on-for-amazon-web-services_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - deployment-apps
  #     - shcluster-apps
  #
  # Tenable Vulnerability Management (single HF polls API + parses; SH handles search-time):
  # - name: TA-tenable
  #   archive: tenable-add-on-for-splunk_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - deployment-apps
  #     - shcluster-apps
  #
  # Windows Event Logs (UF collects; Indexers parse XML/timestamps; SH handles search-time/CIM):
  # - name: Splunk_TA_windows
  #   archive: splunk-add-on-for-microsoft-windows_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - deployment-apps
  #     - manager-apps
  #     - shcluster-apps
  #
  # Linux / Unix OS (UF collects; Indexers parse; SH handles search-time/CIM):
  # - name: Splunk_TA_nix
  #   archive: splunk-add-on-for-unix-and-linux_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - deployment-apps
  #     - manager-apps
  #     - shcluster-apps
  #
  # === Core Official Search Head Apps (3, free & offline-safe) ===
  #
  # Common Information Model (field normalization across Windows, Linux, AWS, Tenable):
  # - name: Splunk_SA_CIM
  #   archive: splunk-common-information-model-cim_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - shcluster-apps
  #
  # Lookup File Editor (UI for CSV & KVStore lookups, including unified_assets_kv):
  # - name: lookup_editor
  #   archive: splunk-app-for-lookup-file-editing_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - shcluster-apps
  #
  # Splunk Security Essentials (offline detection library & MITRE ATT&CK dashboards):
  # - name: Splunk_Security_Essentials
  #   archive: splunk-security-essentials_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - shcluster-apps
  #
  # === Optional InfoSec Dashboard Pack (enable all 3 together + Splunk_SA_CIM & lookup_editor) ===
  #
  # - name: Splunk_InfoSec_App
  #   archive: infosec-app-for-splunk_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - shcluster-apps
  #
  # - name: force_directed_viz
  #   archive: force-directed-app-for-splunk_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - shcluster-apps
  #
  # - name: punchcard_app
  #   archive: punchcard-custom-visualization_<ver>.tgz
  #   sha256: ""
  #   targets:
  #     - shcluster-apps
  #
  # === Observability & Entity Monitoring on Search Head (free & offline-safe) ===
  #
  # Splunk IT Essentials Work (multi-app archive; requires OpenJDK on sh01, which site.yml
  # installs via dnf. SA-IndexCreation is excluded here because org_all_indexes already
  # defines itsi_* metric/event indexes on idx01-idx02 with repFactor = auto):
  # - name: itsi
  #   archive: splunk-it-essentials-work_<ver>.spl
  #   sha256: ""
  #   bundle: true
  #   exclude_dirs:
  #     - SA-IndexCreation
  #   targets:
  #     - shcluster-apps
  #
  # Splunk App for Content Packs (multi-app archive unpacking DA-ITSI-ContentLibrary & DA-ITSI-CP-*):
  # - name: DA-ITSI-ContentLibrary
  #   archive: splunk-app-for-content-packs_<ver>.spl
  #   sha256: ""
  #   bundle: true
  #   targets:
  #     - shcluster-apps
SPLUNK_EOF

cat <<'SPLUNK_EOF' > collections/requirements.yml
# Ansible collections the Splunk role and our playbooks need. ansible-core from the
# Red Hat repositories does not include them, so they travel in the release bundle.
# Every version must support the management server's ansible-core (2.14):
#   community.general 9.x supports >=2.13; 10.x and later need >=2.15
#   ansible.posix 1.5.x supports >=2.9;   1.6 and later need >=2.15
#   ansible.windows 2.4.x supports >=2.14; 2.5 and later need >=2.15
# The release owner downloads them with `./lab collections`.
collections:
  - name: community.general     # ini_file: writes Splunk .conf settings (required)
    version: "9.5.13"
  - name: ansible.posix         # firewalld, sysctl, acl, synchronize
    version: "1.5.4"
  - name: ansible.windows       # managing Windows lab hosts
    version: "2.4.0"
SPLUNK_EOF

cat <<'SPLUNK_EOF' > collections/SHA256SUMS
6dc970c9350e7c54e628dc0704631a41ebfd5056b6ab05a566155d8c999217e9  ansible-posix-1.5.4.tar.gz
42bfc6af6fba9d6a2edcf82460fc47b9f23cd271758ef4e37a16e0329cbb9e34  ansible-windows-2.4.0.tar.gz
9b7a0fb976f853efe8b48030843a1e1984f1c4c0c04059e6963a5019bb36e646  community-general-9.5.13.tar.gz
SPLUNK_EOF
```

### 1.3 Fetch `ansible-role-for-splunk` v2.2.0 (Only Git Clone) & 3 Galaxy Collections

```bash
cd "$STAGE"

# 1. Clone ONLY splunk/ansible-role-for-splunk at pinned v2.2.0 commit (public HTTPS, no creds)
ROLE_REF="750c0714d87999046de75d7c70e45714d1ea6f64"
ROLE_TAR="vendor/ansible/ansible-role-for-splunk-v2.2.0.tar"
tmp="$(mktemp -d)"
git clone --quiet https://github.com/splunk/ansible-role-for-splunk.git "$tmp/role"
git -C "$tmp/role" checkout --quiet "$ROLE_REF"
git -C "$tmp/role" archive --format=tar --prefix=ansible-role-for-splunk/ HEAD > "$ROLE_TAR"
rm -rf "$tmp" vendor/ansible/roles/splunk
mkdir -p vendor/ansible/roles/splunk
tar -xf "$ROLE_TAR" --strip-components=3 -C vendor/ansible/roles/splunk ansible-role-for-splunk/roles/splunk

# 2. Download the 3 pinned Ansible collections via curl (zero pip / zero .venv required)
GALAXY="https://galaxy.ansible.com/api/v3/plugin/ansible/content/published/collections/artifacts"
while read -r expected name; do
  [ -n "$name" ] || continue
  curl -fL --progress-bar -o "vendor/collections/$name" "$GALAXY/$name"
  actual="$(shasum -a 256 "vendor/collections/$name" | awk '{print $1}')"
  [ "$actual" = "$expected" ] || { echo "SHA256 MISMATCH: $name"; exit 1; }
  echo "OK  vendor/collections/$name"
done < collections/SHA256SUMS
```

### 1.4 Download Splunk Binaries, Optional OTel RPM & Splunkbase Apps (Browser → `vendor/`)

1. **Save into `$STAGE/vendor/splunk/`** (from `splunk.com`):
   - Splunk Enterprise Linux x86_64 **`.tgz`** *(must be `.tgz`, not `.rpm`)*
   - Universal Forwarder: Linux x86_64 **`.tgz`**, Windows x64 **`.msi`**, macOS **`.tgz`**
2. *(Optional — leave blank to defer to Day 2)* **Save into `$STAGE/vendor/otel/`** (from `https://github.com/signalfx/splunk-otel-collector/releases`):
   - `splunk-otel-collector-<ver>.x86_64.rpm` *(runs central `http_check` + `tls_check` uptime and X.509 cert expiry probes on `hf01` → `hf01:8088` HEC)*
3. **Save into `$STAGE/vendor/apps/`** (from `splunkbase.splunk.com` — free, offline-safe, Splunk 9.x/10.x):

| App / TA | Extracted Dir (`name:`) | Targets (`apps-manifest.yml`) | Post-Deploy Step (Stage 6) |
|---|---|---|---|
| Splunk Add-on for AWS | `Splunk_TA_aws` | `deployment-apps`, `shcluster-apps` | SQS URLs in `org_aws_inputs` + IAM/VPC endpoints |
| Tenable Add-on for Splunk | `TA-tenable` | `deployment-apps`, `shcluster-apps` | Tenable API account on `hf01`, flip `disabled = 0` |
| Splunk Add-on for Windows | `Splunk_TA_windows` | `deployment-apps`, `manager-apps`, `shcluster-apps` | Optional: flip Perfmon metric stanzas `disabled = 0` |
| Splunk Add-on for Unix & Linux | `Splunk_TA_nix` | `deployment-apps`, `manager-apps`, `shcluster-apps` | Optional: flip `*_metric.sh` stanzas `disabled = 0` |
| Splunk Common Information Model | `Splunk_SA_CIM` | `shcluster-apps` | CIM Setup UI: scope `cim_*_indexes`; selective DMA |
| Lookup File Editor | `lookup_editor` | `shcluster-apps` | None (UI for CSV & `unified_assets_kv`) |
| Splunk Security Essentials | `Splunk_Security_Essentials` | `shcluster-apps` | None (runs offline) |
| Splunk IT Essentials Work | `itsi` (`bundle: true`, `exclude_dirs: [SA-IndexCreation]`) | `shcluster-apps` | OpenJDK installed on `sh01` by `site.yml`; size `sh01` 8–16 vCPU |
| Splunk App for Content Packs | `DA-ITSI-ContentLibrary` (`bundle: true`) | `shcluster-apps` | Enable Unix/Linux & Windows Content Packs in ITE Work UI |
| *Optional:* InfoSec Pack (all 3) | `Splunk_InfoSec_App`, `force_directed_viz`, `punchcard_app` | `shcluster-apps` | Requires CIM + `lookup_editor`; set `infosec-indexes` |

4. **Print filenames, extracted top-level directory names, and SHA-256s:**

```bash
cd "$STAGE"
echo "=== Splunk packages (copy filename + sha256 into versions.yml) ==="
shasum -a 256 vendor/splunk/*

if ls vendor/otel/*.rpm >/dev/null 2>&1; then
  echo "=== Optional OTel Collector RPM (copy version + filename + sha256 into versions.yml) ==="
  shasum -a 256 vendor/otel/*.rpm
fi

echo "=== Splunkbase apps (copy top-level dir + filename + sha256 into apps-manifest.yml) ==="
for f in vendor/apps/*.tgz vendor/apps/*.spl; do
  [ -f "$f" ] || continue
  printf '%s  %s  dir=%s\n' "$(shasum -a 256 "$f" | awk '{print $1}')" "$(basename "$f")" "$(tar -tzf "$f" | head -n 1 | cut -d/ -f1)"
done
```

5. **Update pins before bundling:**
   - Fill `splunk_enterprise_version`, `splunk_package`, `uf_version`, `uf_*_package`, and every mandatory `*_sha256` in `versions.yml` (plus `otel_collector_*` if you placed an `.rpm` in `vendor/otel/`).
   - Uncomment your apps in `apps-manifest.yml` with exact `name:`, `archive:`, and `sha256:`.
   - Uncomment matching TA lines in `deployment-server/serverclass.conf` (created in Step 1.5).

### 1.5 Stage Splunk `org_*` Apps, Dashboards, `serverclass.conf` & `bootstrap/`

**Baseline, Indexer Receiving (`9997`), and 18 Clustered Indexes (Core + K8s + ITE Work Metrics/Events):**

```bash
cat <<'SPLUNK_EOF' > apps/all-servers/org_offline_baseline/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org offline baseline

[launcher]
author = Splunk lab
version = 0.1.0
description = Stops Splunk servers from reaching the internet. Installed on every Splunk Enterprise server by Ansible.
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/all-servers/org_offline_baseline/default/server.conf
[applicationsManagement]
allowInternetAccess = false
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/all-servers/org_offline_baseline/default/web.conf
[settings]
updateCheckerBaseURL = 0
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/manager-apps/org_all_indexer_base/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org indexer base

[launcher]
author = Splunk lab
version = 0.1.0
description = Enables Splunk-to-Splunk receiving on indexer cluster peers
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/manager-apps/org_all_indexer_base/default/inputs.conf
# Enables Splunk-to-Splunk receiving on all indexer peers (port must match splunk_receiving_port).
[splunktcp://9997]
disabled = 0
connection_host = ip
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/manager-apps/org_all_indexes/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org all indexes

[launcher]
author = Splunk lab
version = 0.1.0
description = Index definitions for the indexer cluster, delivered by the cluster manager
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/manager-apps/org_all_indexes/default/indexes.conf
# Every index used by any input must be defined here (enforced by scripts/check-apps.py).
# repFactor = auto makes the indexer cluster replicate buckets (RF=2 / SF=2).

[os_linux]
homePath = $SPLUNK_DB/os_linux/db
coldPath = $SPLUNK_DB/os_linux/colddb
thawedPath = $SPLUNK_DB/os_linux/thaweddb
repFactor = auto
maxTotalDataSizeMB = 10240
frozenTimePeriodInSecs = 2592000

[os_windows]
homePath = $SPLUNK_DB/os_windows/db
coldPath = $SPLUNK_DB/os_windows/colddb
thawedPath = $SPLUNK_DB/os_windows/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000

[aws_cloudtrail]
homePath = $SPLUNK_DB/aws_cloudtrail/db
coldPath = $SPLUNK_DB/aws_cloudtrail/colddb
thawedPath = $SPLUNK_DB/aws_cloudtrail/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 7776000

[aws_s3]
homePath = $SPLUNK_DB/aws_s3/db
coldPath = $SPLUNK_DB/aws_s3/colddb
thawedPath = $SPLUNK_DB/aws_s3/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000

[tenable]
homePath = $SPLUNK_DB/tenable/db
coldPath = $SPLUNK_DB/tenable/colddb
thawedPath = $SPLUNK_DB/tenable/thaweddb
repFactor = auto
maxTotalDataSizeMB = 10240
frozenTimePeriodInSecs = 7776000

[assets]
homePath = $SPLUNK_DB/assets/db
coldPath = $SPLUNK_DB/assets/colddb
thawedPath = $SPLUNK_DB/assets/thaweddb
repFactor = auto
maxTotalDataSizeMB = 5120
frozenTimePeriodInSecs = 7776000

[lab_events]
homePath = $SPLUNK_DB/lab_events/db
coldPath = $SPLUNK_DB/lab_events/colddb
thawedPath = $SPLUNK_DB/lab_events/thaweddb
repFactor = auto
maxTotalDataSizeMB = 512
frozenTimePeriodInSecs = 604800

# --- Observability, Kubernetes & IT Essentials Work (ITE Work) Indexes ---
# Metric indexes use datatype = metric; all indexes enforce repFactor = auto so idx01-idx02
# replicate buckets cleanly (replacing unclustered SA-IndexCreation defaults).

[k8s_logs]
homePath = $SPLUNK_DB/k8s_logs/db
coldPath = $SPLUNK_DB/k8s_logs/colddb
thawedPath = $SPLUNK_DB/k8s_logs/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000

[itsi_im_metrics]
homePath = $SPLUNK_DB/itsi_im_metrics/db
coldPath = $SPLUNK_DB/itsi_im_metrics/colddb
thawedPath = $SPLUNK_DB/itsi_im_metrics/thaweddb
datatype = metric
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000

[itsi_summary_metrics]
homePath = $SPLUNK_DB/itsi_summary_metrics/db
coldPath = $SPLUNK_DB/itsi_summary_metrics/colddb
thawedPath = $SPLUNK_DB/itsi_summary_metrics/thaweddb
datatype = metric
repFactor = auto
maxTotalDataSizeMB = 10240
frozenTimePeriodInSecs = 7776000

[itsi_summary]
homePath = $SPLUNK_DB/itsi_summary/db
coldPath = $SPLUNK_DB/itsi_summary/colddb
thawedPath = $SPLUNK_DB/itsi_summary/thaweddb
repFactor = auto
maxTotalDataSizeMB = 10240
frozenTimePeriodInSecs = 7776000

[itsi_im_meta]
homePath = $SPLUNK_DB/itsi_im_meta/db
coldPath = $SPLUNK_DB/itsi_im_meta/colddb
thawedPath = $SPLUNK_DB/itsi_im_meta/thaweddb
repFactor = auto
maxTotalDataSizeMB = 2048
frozenTimePeriodInSecs = 2592000

[itsi_tracked_alerts]
homePath = $SPLUNK_DB/itsi_tracked_alerts/db
coldPath = $SPLUNK_DB/itsi_tracked_alerts/colddb
thawedPath = $SPLUNK_DB/itsi_tracked_alerts/thaweddb
repFactor = auto
maxTotalDataSizeMB = 5120
frozenTimePeriodInSecs = 7776000

[itsi_grouped_alerts]
homePath = $SPLUNK_DB/itsi_grouped_alerts/db
coldPath = $SPLUNK_DB/itsi_grouped_alerts/colddb
thawedPath = $SPLUNK_DB/itsi_grouped_alerts/thaweddb
repFactor = auto
maxTotalDataSizeMB = 5120
frozenTimePeriodInSecs = 7776000

[itsi_notable_audit]
homePath = $SPLUNK_DB/itsi_notable_audit/db
coldPath = $SPLUNK_DB/itsi_notable_audit/colddb
thawedPath = $SPLUNK_DB/itsi_notable_audit/thaweddb
repFactor = auto
maxTotalDataSizeMB = 5120
frozenTimePeriodInSecs = 7776000

[itsi_notable_archive]
homePath = $SPLUNK_DB/itsi_notable_archive/db
coldPath = $SPLUNK_DB/itsi_notable_archive/colddb
thawedPath = $SPLUNK_DB/itsi_notable_archive/thaweddb
repFactor = auto
maxTotalDataSizeMB = 10240
frozenTimePeriodInSecs = 15552000

[itsi_import_objects]
homePath = $SPLUNK_DB/itsi_import_objects/db
coldPath = $SPLUNK_DB/itsi_import_objects/colddb
thawedPath = $SPLUNK_DB/itsi_import_objects/thaweddb
repFactor = auto
maxTotalDataSizeMB = 2048
frozenTimePeriodInSecs = 7776000

[anomaly_detection]
homePath = $SPLUNK_DB/anomaly_detection/db
coldPath = $SPLUNK_DB/anomaly_detection/colddb
thawedPath = $SPLUNK_DB/anomaly_detection/thaweddb
repFactor = auto
maxTotalDataSizeMB = 5120
frozenTimePeriodInSecs = 2592000
SPLUNK_EOF
```

**Forwarder Deployment Apps, `serverclass.conf` & Bootstrap:**

```bash
cat <<'SPLUNK_EOF' > apps/deployment-apps/org_all_forwarder_outputs/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org all forwarder outputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Tells every forwarder where the indexers are
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_all_forwarder_outputs/default/outputs.conf
# Placeholder reference for static validation; rendered dynamically from inventory
# (groups['indexers']) onto the Deployment Server by playbooks/deliver-apps.yml.
[tcpout]
defaultGroup = primary_indexers

[tcpout:primary_indexers]
server = idx01.lab.internal:9997, idx02.lab.internal:9997
useACK = true
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_linux_os_inputs/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org Linux OS inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Example input: basic Linux system logs from every Linux forwarder
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_linux_os_inputs/default/inputs.conf
[monitor:///var/log/messages]
disabled = 0
index = os_linux
sourcetype = syslog

[monitor:///var/log/secure]
disabled = 0
index = os_linux
sourcetype = linux_secure

# Host performance metrics for IT Essentials Work (itsi_im_metrics).
# Flip disabled = 0 once Splunk_TA_nix is enabled in apps-manifest.yml and serverclass.conf.
[script://$SPLUNK_HOME/etc/apps/Splunk_TA_nix/bin/cpu_metric.sh]
disabled = 1
interval = 60
index = itsi_im_metrics
sourcetype = cpu_metric

[script://$SPLUNK_HOME/etc/apps/Splunk_TA_nix/bin/vmstat_metric.sh]
disabled = 1
interval = 60
index = itsi_im_metrics
sourcetype = vmstat_metric

[script://$SPLUNK_HOME/etc/apps/Splunk_TA_nix/bin/df_metric.sh]
disabled = 1
interval = 300
index = itsi_im_metrics
sourcetype = df_metric

[script://$SPLUNK_HOME/etc/apps/Splunk_TA_nix/bin/interfaces_metric.sh]
disabled = 1
interval = 60
index = itsi_im_metrics
sourcetype = interfaces_metric
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_windows_base_inputs/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org Windows base inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Baseline Windows Event Log inputs for all Windows forwarders
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_windows_base_inputs/default/inputs.conf
# Baseline Windows Event Logs collected from all Windows Universal Forwarders.
# Keep server-specific channels in separate scoped companion apps (see docs/how-tos/update-windows-ta-scoped-events.md).

[WinEventLog://Application]
disabled = 0
index = os_windows
start_from = oldest
current_only = 0
checkpointInterval = 5
renderXml = true

[WinEventLog://Security]
disabled = 0
index = os_windows
start_from = oldest
current_only = 0
checkpointInterval = 5
renderXml = true

[WinEventLog://System]
disabled = 0
index = os_windows
start_from = oldest
current_only = 0
checkpointInterval = 5
renderXml = true

# Host performance metrics for IT Essentials Work (itsi_im_metrics).
# Flip disabled = 0 once Splunk_TA_windows is enabled in apps-manifest.yml (including manager-apps)
# and serverclass.conf so indexers transform PerfmonMetrics:* into metric data points.
[perfmon://CPU]
disabled = 1
object = Processor
counters = % Processor Time;% User Time;% Privileged Time;% Idle Time
instances = *
interval = 60
mode = single
useEnglishOnly = true
index = itsi_im_metrics
sourcetype = PerfmonMetrics:CPU

[perfmon://Memory]
disabled = 1
object = Memory
counters = Available Bytes;Available MBytes;Committed Bytes;% Committed Bytes In Use
instances = *
interval = 60
mode = single
useEnglishOnly = true
index = itsi_im_metrics
sourcetype = PerfmonMetrics:Memory

[perfmon://LogicalDisk]
disabled = 1
object = LogicalDisk
counters = % Free Space;Free Megabytes;Disk Reads/sec;Disk Writes/sec
instances = *
interval = 300
mode = single
useEnglishOnly = true
index = itsi_im_metrics
sourcetype = PerfmonMetrics:LogicalDisk
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_aws_inputs/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org AWS inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Companion inputs for Splunk_TA_aws on the Heavy Forwarder (CloudTrail and S3 via SQS)
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_aws_inputs/default/inputs.conf
# Companion inputs for Splunk_TA_aws deployed ONLY to heavy_forwarders (hf01).
# Replace placeholder SQS URLs / region and flip disabled = 0 once AWS SQS queues and
# the hf01 EC2 IAM Instance Profile + VPC endpoints are ready.
# See docs/how-tos/ingest-aws-cloudtrail-and-s3.md.

[aws_sqs_based_s3://cloudtrail_lab]
disabled = 1
aws_account = EC2_Instance_Profile
aws_iam_role =
index = aws_cloudtrail
interval = 300
s3_file_decoder = CloudTrail
sourcetype = aws:cloudtrail
sqs_batch_size = 10
sqs_queue_region = us-east-1
sqs_queue_url = https://sqs.us-east-1.amazonaws.com/CHANGE_ME_ACCOUNT_ID/splunk-cloudtrail-ingest

[aws_sqs_based_s3://s3_app_logs]
disabled = 1
aws_account = EC2_Instance_Profile
aws_iam_role =
index = aws_s3
interval = 300
s3_file_decoder = CustomLogs
sourcetype = aws:s3:custom
sqs_batch_size = 10
sqs_queue_region = us-east-1
sqs_queue_url = https://sqs.us-east-1.amazonaws.com/CHANGE_ME_ACCOUNT_ID/splunk-s3-logs-ingest
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_tenable_inputs/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org Tenable inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Companion inputs for TA-tenable on the Heavy Forwarder (vulnerabilities and assets)
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_tenable_inputs/default/inputs.conf
# Companion inputs for TA-tenable deployed ONLY to a single Heavy Forwarder (hf01).
# Do NOT deploy stateful Tenable API inputs to more than one HF (causes duplicate ingestion).
# Configure the Tenable account credentials on hf01 (never commit API keys to Git),
# then flip disabled = 0 and match global_account to your configured account name.

[tenable_io://tenable_vuln_sync]
disabled = 1
index = tenable
interval = 3600
global_account = tenable_lab_account
lowest_severity_to_store = info
sync_since = 30
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_hf_hec_inputs/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org Heavy Forwarder HEC inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Enables HTTP Event Collector (:8088) on Heavy Forwarders for OpenTelemetry and Kubernetes telemetry.
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/deployment-apps/org_hf_hec_inputs/default/inputs.conf
# Placeholder reference for static validation; rendered dynamically with vault_hec_otel_token
# onto the Deployment Server by playbooks/deliver-apps.yml (never commit real HEC tokens).

[http]
disabled = 0
port = 8088
enableSSL = 1

[http://otel_collector]
disabled = 0
token = 00000000-0000-0000-0000-000000000000
index = k8s_logs
indexes = k8s_logs,itsi_im_metrics,lab_events
SPLUNK_EOF

cat <<'SPLUNK_EOF' > deployment-server/serverclass.conf
# Which forwarders (Universal and Heavy) get which apps. Installed on the deployment server
# by playbooks/deliver-apps.yml. Every app named here must exist in apps/deployment-apps/
# OR be declared with target 'deployment-apps' in apps-manifest.yml (enforced by ./lab validate).

[global]
restartSplunkd = true

# All forwarders (Universal + Heavy) forward to the indexer cluster
[serverClass:all_forwarders]
whitelist.0 = *

[serverClass:all_forwarders:app:org_all_forwarder_outputs]

# Dedicated Heavy Forwarder (hf01) for Python modular inputs (AWS, Tenable)
[serverClass:heavy_forwarders]
whitelist.0 = heavy_forwarder
whitelist.1 = hf*.lab.internal
machineTypesFilter = linux-x86_64

[serverClass:heavy_forwarders:app:org_aws_inputs]
[serverClass:heavy_forwarders:app:org_tenable_inputs]
[serverClass:heavy_forwarders:app:org_hf_hec_inputs]
# Uncomment after dropping the Splunkbase archives into shared-vendor/apps/ and apps-manifest.yml:
# [serverClass:heavy_forwarders:app:Splunk_TA_aws]
# [serverClass:heavy_forwarders:app:TA-tenable]

# Linux Universal Forwarders (exclude Heavy Forwarders)
[serverClass:linux_hosts]
whitelist.0 = *
blacklist.0 = heavy_forwarder
blacklist.1 = hf*.lab.internal
machineTypesFilter = linux-x86_64

[serverClass:linux_hosts:app:org_linux_os_inputs]
# Uncomment after dropping Splunk_TA_nix into shared-vendor/apps/ and apps-manifest.yml:
# [serverClass:linux_hosts:app:Splunk_TA_nix]

# Windows Universal Forwarders
[serverClass:windows_hosts]
whitelist.0 = *
machineTypesFilter = windows-x64

[serverClass:windows_hosts:app:org_windows_base_inputs]
# Uncomment after dropping Splunk_TA_windows into shared-vendor/apps/ and apps-manifest.yml:
# [serverClass:windows_hosts:app:Splunk_TA_windows]
SPLUNK_EOF

cat <<'SPLUNK_EOF' > bootstrap/org_all_deploymentclient/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org all deployment client

[launcher]
author = Splunk lab
version = 0.1.0
description = Installed with each forwarder. Points it at the deployment server, which supplies everything else.
SPLUNK_EOF

cat <<'SPLUNK_EOF' > bootstrap/org_all_deploymentclient/default/deploymentclient.conf
# Placeholder reference; match deployment_server in inventory/hosts.yml.
[deployment-client]

[target-broker:deploymentServer]
targetUri = mgmt01.lab.internal:8089
SPLUNK_EOF
```

**Search Head Apps (`org_asset_management` + `org_search_base` with Lab Overview, Infra Health & 6-Panel TA/App Tracking):**

```bash
cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_asset_management/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 1
label = Org Asset Management

[launcher]
author = Splunk lab
version = 0.1.0
description = Correlates assets across AWS, Tenable, and OS forwarders into a single unified inventory
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_asset_management/default/collections.conf
# KVStore collection backing the unified cross-source asset inventory.
[unified_assets_kv]
enforceTypes = true
field.asset_key = string
field.hostname = string
field.ip = string
field.mac = string
field.instance_id = string
field.os = string
field.sources = string
field.last_seen = number
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_asset_management/default/transforms.conf
[unified_assets_lookup]
external_type = kvstore
collection = unified_assets_kv
fields_list = _key, asset_key, hostname, ip, mac, instance_id, os, sources, last_seen
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_asset_management/default/savedsearches.conf
# Scheduled search stub that merges observed hosts across OS, AWS, and Tenable indexes
# into the unified_assets_lookup KVStore collection. Flip disabled = 0 once sources are live.

[Org - Build Unified Asset Inventory]
disabled = 1
cron_schedule = 15 * * * *
dispatch.earliest_time = -24h@h
dispatch.latest_time = now
search = (index=os_linux OR index=os_windows OR index=tenable OR index=aws_cloudtrail) | eval asset_key=lower(coalesce(hostname, host, dest, instance_id)) | where isnotnull(asset_key) | stats latest(_time) as last_seen values(index) as sources values(ip) as ip values(mac) as mac values(instance_id) as instance_id values(os) as os by asset_key | eval hostname=asset_key, sources=mvjoin(sources, ","), _key=asset_key | outputlookup unified_assets_lookup
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_search_base/default/app.conf
[install]
is_configured = 1

[ui]
is_visible = 1
label = Splunk Lab Operations

[launcher]
author = Splunk lab
version = 0.2.0
description = Search-tier landing dashboards, TA/app lifecycle tracking, and baseline navigation
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_search_base/default/data/ui/nav/default.xml
<nav search_view="search">
  <view name="lab_overview" default="true" />
  <view name="infra_health" />
  <view name="ta_app_tracking" />
  <view name="search" />
  <view name="dashboards" />
  <view name="reports" />
  <view name="alerts" />
</nav>
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_search_base/default/data/ui/views/lab_overview.xml
<form version="1.1">
  <label>Splunk Lab Overview</label>
  <description>Day-1 operational overview across Linux, Windows, AWS, Tenable, and unified asset inventory.</description>
  <fieldset submitButton="false">
    <input type="time" token="time_range">
      <label>Time Range</label>
      <default>
        <earliest>-24h@h</earliest>
        <latest>now</latest>
      </default>
    </input>
  </fieldset>

  <row>
    <panel>
      <title>Events by Index</title>
      <table>
        <search>
          <query><![CDATA[| tstats count WHERE index IN (os_linux, os_windows, aws_cloudtrail, aws_s3, tenable, assets, lab_events) BY index | sort - count]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">row</option>
      </table>
    </panel>
    <panel>
      <title>Active Hosts Reporting by Index</title>
      <table>
        <search>
          <query><![CDATA[| tstats dc(host) AS hosts latest(_time) AS last_event WHERE index IN (os_linux, os_windows, aws_cloudtrail, aws_s3, tenable, assets, lab_events) BY index | eval last_event=strftime(last_event, "%Y-%m-%d %H:%M:%S") | sort - hosts]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">row</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>Top Sourcetypes</title>
      <table>
        <search>
          <query><![CDATA[| tstats count dc(host) AS hosts WHERE index IN (os_linux, os_windows, aws_cloudtrail, aws_s3, tenable, assets, lab_events) BY index sourcetype | sort - count]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">row</option>
      </table>
    </panel>
    <panel>
      <title>Unified Asset Inventory (KVStore Preview)</title>
      <table>
        <search>
          <query><![CDATA[| inputlookup unified_assets_lookup | eval last_seen=strftime(last_seen, "%Y-%m-%d %H:%M:%S") | table hostname ip instance_id os sources last_seen | sort - last_seen | head 50]]></query>
          <earliest>-24h@h</earliest>
          <latest>now</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
  </row>
</form>
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_search_base/default/data/ui/views/infra_health.xml
<form version="1.1">
  <label>Splunk Infrastructure Health</label>
  <description>Native _internal and _introspection health across Splunk Enterprise tiers, forwarders, queues, license usage, and scheduler.</description>
  <fieldset submitButton="false">
    <input type="time" token="time_range">
      <label>Time Range</label>
      <default>
        <earliest>-24h@h</earliest>
        <latest>now</latest>
      </default>
    </input>
  </fieldset>

  <row>
    <panel>
      <title>Splunk Node Heartbeat (_internal)</title>
      <table>
        <search>
          <query><![CDATA[index=_internal | stats count AS internal_events latest(_time) AS last_seen BY host | eval last_seen=strftime(last_seen, "%Y-%m-%d %H:%M:%S") | sort host]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
    <panel>
      <title>Daily License Usage by Index (MB)</title>
      <table>
        <search>
          <query><![CDATA[index=_internal source=*license_usage.log type=Usage | stats sum(b) AS bytes BY idx | eval MB=round(bytes/1024/1024, 2) | table idx MB | sort - MB]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>Forwarder Ingestion Throughput (metrics.log)</title>
      <table>
        <search>
          <query><![CDATA[index=_internal source=*metrics.log group=tcpin_connections | stats sum(kb) AS total_kb avg(thruput) AS avg_kbps latest(_time) AS last_seen BY hostname sourceIp fwdType version | eval total_MB=round(total_kb/1024, 2), avg_kbps=round(avg_kbps, 2), last_seen=strftime(last_seen, "%Y-%m-%d %H:%M:%S") | table hostname sourceIp fwdType version total_MB avg_kbps last_seen | sort - total_MB]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>Indexer Pipeline Queue Health (Avg / Max Fill %)</title>
      <table>
        <search>
          <query><![CDATA[index=_internal source=*metrics.log group=queue name IN (parsingqueue, aggqueue, typingqueue, indexqueue) | eval fill_pct=round((current_size_kb/max_size_kb)*100, 1) | stats avg(fill_pct) AS avg_fill_pct max(fill_pct) AS max_fill_pct BY host name | eval avg_fill_pct=round(avg_fill_pct, 1) | sort - max_fill_pct]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
    <panel>
      <title>Scheduled Search Health (Skipped / Errors)</title>
      <table>
        <search>
          <query><![CDATA[index=_internal source=*scheduler.log status IN (skipped, continued, deferred) OR (status=completed run_time>60) | stats count max(run_time) AS max_run_sec BY app savedsearch_name status | eval max_run_sec=round(max_run_sec, 1) | sort - count]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>Splunk Stack TLS Certificate Health (_internal)</title>
      <table>
        <search>
          <query><![CDATA[index=_internal sourcetype=splunkd (component IN (CertificateData, SSLCommon, X509Verify) OR ("certificate" AND ("expire" OR "expiring" OR "expired" OR "invalid"))) | stats count latest(_time) AS last_seen latest(log_level) AS level latest(message) AS latest_message BY host component | eval last_seen=strftime(last_seen, "%Y-%m-%d %H:%M:%S") | sort level host]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
    <panel>
      <title>OTel Endpoint Uptime &amp; TLS Certificate Expiry (itsi_im_metrics)</title>
      <table>
        <search>
          <query><![CDATA[| mstats latest("tlscheck.time_left") AS tls_sec latest("httpcheck.tls.cert_remaining") AS http_sec avg("httpcheck.duration") AS avg_ms WHERE index=itsi_im_metrics BY "http.url" "server.address" "net.peer.name" fillnull_value="-" | eval endpoint=case('http.url'!="-", 'http.url', 'server.address'!="-", 'server.address', 1==1, 'net.peer.name'), cert_days_left=round(coalesce(tls_sec, http_sec)/86400, 1), avg_ms=round(avg_ms, 1) | table endpoint avg_ms cert_days_left | sort cert_days_left]]></query>
          <earliest>$time_range.earliest$</earliest>
          <latest>$time_range.latest$</latest>
        </search>
        <option name="drilldown">none</option>
      </table>
    </panel>
  </row>
</form>
SPLUNK_EOF

cat <<'SPLUNK_EOF' > apps/shcluster-apps/org_search_base/default/data/ui/views/ta_app_tracking.xml
<form version="1.1">
  <label>TA &amp; App Lifecycle Tracking</label>
  <description>Tracks Splunk TA/app addition, modification, synchronization, reload, and removal evidence from index=_internal (last 6 months, Splunk 9.3.5+ compatible).</description>
  <fieldset submitButton="true" autoRun="true">
    <input type="dropdown" token="target_host">
      <label>Target Host</label>
      <choice value="*">All Hosts (*)</choice>
      <default>*</default>
      <fieldForLabel>host</fieldForLabel>
      <fieldForValue>host</fieldForValue>
      <search>
        <query><![CDATA[index=_internal earliest=-24h@h latest=now | stats count by host | sort host]]></query>
      </search>
    </input>
  </fieldset>

  <row>
    <panel>
      <title>06 - Unified App Tracking Timeline</title>
      <table>
        <search>
          <query><![CDATA[index=_internal host="$target_host$" earliest=-6mon latest=now (
    "added app" OR "add app" OR "created app" OR "install app" OR "installed app" OR
    "updated app" OR "modified app" OR "changed app" OR "enabled app" OR "disabled app" OR "app.conf" OR "metadata/local.meta" OR
    "sync app" OR "synchronized app" OR "synchronizing app" OR "synchronization" OR "bundle replication" OR "bundle push" OR "deployment server" OR "deployed application" OR "shcluster" OR "search head cluster" OR "captain" OR "peer update" OR
    "reload app" OR "reloaded app" OR "app reload" OR "reload triggered" OR "conf reload" OR
    "removed app" OR "deleted app" OR "uninstall app" OR "uninstalled app" OR "purged app"
)
| eval raw_for_parse=_raw
| rex field=raw_for_parse max_match=1 "(?i)(?:app(?:lication)?|add-?on|package|bundle)[=:\s\"']+(?<app_from_key>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:apps|etc/apps|deployment-apps|shcluster/apps|slave-apps)/(?<app_from_path>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:added|adding|created|creating|installed|installing|updated|updating|modified|modifying|changed|changing|enabled|disabled|edited|saved|sync(?:ed|ing)?|synchroniz(?:ed|ing|ation)?|deploy(?:ed|ing)?|replicat(?:ed|ing|ion)?|reload(?:ed|ing)?|removed|removing|deleted|deleting|uninstalled|uninstalling|purged|purging)\s+(?:app(?:lication)?|add-?on|bundle)?\s*[\"']?(?<app_from_phrase>[A-Za-z0-9_.-]+)"
| eval app=coalesce(app_from_key, app_from_path, app_from_phrase, "unknown")
| eval action=case(
    match(_raw,"(?i)\buninstall(?:ed|ing)?\b|\bdelete(?:d|ing)?\b|\bremove(?:d|ing)?\b|\bpurge(?:d|ing)?\b"), "removed",
    match(_raw,"(?i)\breload(?:ed|ing)?\b|\brefresh(?:ed|ing)?\b"), "reloaded",
    match(_raw,"(?i)\breplicat(?:ed|ing|ion)\b|\bsynchroniz(?:ed|ing|ation)\b|\bsync(?:ed|ing)?\b|\bdeploy(?:ed|ing|ment)?\b|\bbundle push\b|\bpeer update\b|\bcaptain\b"), "synchronized",
    match(_raw,"(?i)\bdisable(?:d|ing)?\b"), "disabled",
    match(_raw,"(?i)\benable(?:d|ing)?\b"), "enabled",
    match(_raw,"(?i)\bupdate(?:d|ing)?\b|\bmodif(?:ied|ying)\b|\bmodify\b|\bchange(?:d|ing)?\b|\bedit(?:ed|ing)?\b|\bsav(?:ed|ing)?\b"), "modified",
    match(_raw,"(?i)\binstall(?:ed|ing)?\b|appinstall|\badd(?:ed|ing)?\b|\bcreat(?:ed|ing)?\b"), "added",
    true(), "unknown"
)
| table _time host source sourcetype app action _raw
| sort - _time]]></query>
        </search>
        <option name="count">20</option>
        <option name="wrap">true</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>01 - App Addition Evidence</title>
      <table>
        <search>
          <query><![CDATA[index=_internal host="$target_host$" earliest=-6mon latest=now (
    "added app" OR "add app" OR "created app" OR "install app" OR "installed app" OR "app install" OR "Installing app" OR "Adding app" OR "Created app" OR "AppInstall" OR "installing application" OR "created application"
)
| eval raw_for_parse=_raw
| rex field=raw_for_parse max_match=1 "(?i)(?:app(?:lication)?|add-?on|package|bundle)[=:\s\"']+(?<app_from_key>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:apps|etc/apps|deployment-apps|shcluster/apps|slave-apps)/(?<app_from_path>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:added|adding|created|creating|installed|installing)\s+(?:app(?:lication)?|add-?on)?\s*[\"']?(?<app_from_phrase>[A-Za-z0-9_.-]+)"
| eval app=coalesce(app_from_key, app_from_path, app_from_phrase, "unknown")
| eval action=case(
    match(_raw,"(?i)\binstall(?:ed|ing)?\b|appinstall"), "added",
    match(_raw,"(?i)\badd(?:ed|ing)?\b"), "added",
    match(_raw,"(?i)\bcreat(?:ed|ing)?\b"), "added",
    true(), "added"
)
| table _time host source sourcetype app action _raw
| sort - _time]]></query>
        </search>
        <option name="count">10</option>
      </table>
    </panel>
    <panel>
      <title>02 - App Modification Evidence</title>
      <table>
        <search>
          <query><![CDATA[index=_internal host="$target_host$" earliest=-6mon latest=now (
    "updated app" OR "update app" OR "modified app" OR "modify app" OR "changed app" OR "enabled app" OR "disabled app" OR "edited app" OR "saved app" OR "app.conf" OR "local/app.conf" OR "metadata/local.meta" OR "Updating app" OR "Changing app"
)
| eval raw_for_parse=_raw
| rex field=raw_for_parse max_match=1 "(?i)(?:app(?:lication)?|add-?on|package|bundle)[=:\s\"']+(?<app_from_key>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:apps|etc/apps|deployment-apps|shcluster/apps|slave-apps)/(?<app_from_path>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:updated|updating|modified|modifying|changed|changing|enabled|disabled|edited|saved)\s+(?:app(?:lication)?|add-?on)?\s*[\"']?(?<app_from_phrase>[A-Za-z0-9_.-]+)"
| eval app=coalesce(app_from_key, app_from_path, app_from_phrase, "unknown")
| eval action=case(
    match(_raw,"(?i)\bdisable(?:d|ing)?\b"), "disabled",
    match(_raw,"(?i)\benable(?:d|ing)?\b"), "enabled",
    match(_raw,"(?i)\bupdate(?:d|ing)?\b"), "modified",
    match(_raw,"(?i)\bmodif(?:ied|ying)\b|\bmodify\b"), "modified",
    match(_raw,"(?i)\bchange(?:d|ing)?\b|\bedit(?:ed|ing)?\b|\bsav(?:ed|ing)?\b"), "modified",
    true(), "modified"
)
| table _time host source sourcetype app action _raw
| sort - _time]]></query>
        </search>
        <option name="count">10</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>03 - App Sync &amp; Bundle Replication Evidence</title>
      <table>
        <search>
          <query><![CDATA[index=_internal host="$target_host$" earliest=-6mon latest=now (
    "sync app" OR "synced app" OR "synchronized app" OR "synchronizing app" OR "synchronization" OR "bundle replication" OR "bundle push" OR "bundle reload" OR "deployment server" OR "deployed application" OR "deploying app" OR "shcluster" OR "search head cluster" OR "captain" OR "peer update" OR "ConfReplication"
)
| eval raw_for_parse=_raw
| rex field=raw_for_parse max_match=1 "(?i)(?:app(?:lication)?|add-?on|package|bundle)[=:\s\"']+(?<app_from_key>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:apps|etc/apps|deployment-apps|shcluster/apps|slave-apps)/(?<app_from_path>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:sync(?:ed|ing)?|synchroniz(?:ed|ing|ation)?|deploy(?:ed|ing)?|replicat(?:ed|ing|ion)?)\s+(?:app(?:lication)?|add-?on|bundle)?\s*[\"']?(?<app_from_phrase>[A-Za-z0-9_.-]+)"
| eval app=coalesce(app_from_key, app_from_path, app_from_phrase, "unknown")
| eval action=case(
    match(_raw,"(?i)\breplicat(?:ed|ing|ion)\b"), "synchronized",
    match(_raw,"(?i)\bsynchroniz(?:ed|ing|ation)\b|\bsync(?:ed|ing)?\b"), "synchronized",
    match(_raw,"(?i)\bdeploy(?:ed|ing|ment)?\b|\bbundle push\b|\bpeer update\b|\bcaptain\b"), "synchronized",
    true(), "synchronized"
)
| table _time host source sourcetype app action _raw
| sort - _time]]></query>
        </search>
        <option name="count">10</option>
      </table>
    </panel>
    <panel>
      <title>04 - App Reload Evidence</title>
      <table>
        <search>
          <query><![CDATA[index=_internal host="$target_host$" earliest=-6mon latest=now (
    "reload app" OR "reloaded app" OR "app reload" OR "reload triggered" OR "reload deploy-server" OR "reload shcluster" OR "reload savedsearches" OR "AdminManager" OR "restmap" OR "conf reload" OR "Reloading app" OR "Application reload"
)
| eval raw_for_parse=_raw
| rex field=raw_for_parse max_match=1 "(?i)(?:app(?:lication)?|add-?on|package|bundle)[=:\s\"']+(?<app_from_key>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:apps|etc/apps|deployment-apps|shcluster/apps|slave-apps)/(?<app_from_path>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:reload(?:ed|ing)?)\s+(?:app(?:lication)?|add-?on|bundle)?\s*[\"']?(?<app_from_phrase>[A-Za-z0-9_.-]+)"
| eval app=coalesce(app_from_key, app_from_path, app_from_phrase, "unknown")
| eval action=case(
    match(_raw,"(?i)\breload(?:ed|ing)?\b"), "reloaded",
    match(_raw,"(?i)\brefresh(?:ed|ing)?\b"), "reloaded",
    true(), "reloaded"
)
| table _time host source sourcetype app action _raw
| sort - _time]]></query>
        </search>
        <option name="count">10</option>
      </table>
    </panel>
  </row>

  <row>
    <panel>
      <title>05 - App Removal Evidence</title>
      <table>
        <search>
          <query><![CDATA[index=_internal host="$target_host$" earliest=-6mon latest=now (
    "removed app" OR "remove app" OR "deleted app" OR "delete app" OR "uninstall app" OR "uninstalled app" OR "purged app" OR "Removing app" OR "Deleting app" OR "Uninstalling app" OR "disabled and removed" OR "app removal"
)
| eval raw_for_parse=_raw
| rex field=raw_for_parse max_match=1 "(?i)(?:app(?:lication)?|add-?on|package|bundle)[=:\s\"']+(?<app_from_key>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:apps|etc/apps|deployment-apps|shcluster/apps|slave-apps)/(?<app_from_path>[A-Za-z0-9_.-]+)"
| rex field=raw_for_parse max_match=1 "(?i)(?:removed|removing|deleted|deleting|uninstalled|uninstalling|purged|purging)\s+(?:app(?:lication)?|add-?on)?\s*[\"']?(?<app_from_phrase>[A-Za-z0-9_.-]+)"
| eval app=coalesce(app_from_key, app_from_path, app_from_phrase, "unknown")
| eval action=case(
    match(_raw,"(?i)\buninstall(?:ed|ing)?\b"), "removed",
    match(_raw,"(?i)\bdelete(?:d|ing)?\b"), "removed",
    match(_raw,"(?i)\bremove(?:d|ing)?\b"), "removed",
    match(_raw,"(?i)\bpurge(?:d|ing)?\b"), "removed",
    true(), "removed"
)
| table _time host source sourcetype app action _raw
| sort - _time]]></query>
        </search>
        <option name="count">10</option>
      </table>
    </panel>
  </row>
</form>
SPLUNK_EOF
```

### 1.6 Stage Ansible Playbooks, Templates, Placeholder Inventory & Helper Scripts

**Placeholder inventory (for optional local checks only), shared vars & Jinja2 templates:**

```bash
cat <<'SPLUNK_EOF' > inventory/hosts.yml
# Topology: Minimal Distributed Splunk stack (6 Splunk Enterprise nodes + 1 RHEL Ansible server).
# Placeholders here are used for local validation; real AWS hosts live ONLY on the RHEL
# management server at /etc/splunk-lab/inventory/hosts.yml (template: docs/inventory.example.yml).
# See docs/STACK_SPEC.md for sizing and the scale-up path to SHC or 3+ indexers.
---
all:
  vars:
    ansible_user: ec2-user
  children:
    management_server:
      hosts:
        localhost:                  # the RHEL 9 server that runs Ansible
          ansible_connection: local

    # Co-located License Manager + Monitoring Console + Deployment Server
    license_manager:
      hosts:
        mgmt01.lab.internal:
    deployment_server:
      hosts:
        mgmt01.lab.internal:

    cluster_manager:
      hosts:
        cm01.lab.internal:

    # Minimum 2 indexers for RF=2 / SF=2 (add idx03 later for full HA during node loss)
    indexers:
      hosts:
        idx01.lab.internal:
        idx02.lab.internal:

    # Empty by default for standalone Search Head mode.
    # To expand to a Search Head Cluster later, add dep01 here and sh02 + sh03 below.
    shc_deployer:
      hosts: {}

    search_heads:
      hosts:
        sh01.lab.internal:

    # Dedicated Heavy Forwarder for Python modular inputs (Splunk_TA_aws, TA-tenable)
    heavy_forwarders:
      hosts:
        hf01.lab.internal:

    uf_linux:
      hosts: {}

    uf_windows:
      hosts: {}

    uf_macos:
      hosts: {}

    # Parent group used by ansible-role-for-splunk for Linux Universal Forwarders
    uf:
      children:
        uf_linux:

    universal_forwarders:
      children:
        uf_linux:
        uf_windows:
        uf_macos:

    splunk_enterprise:
      children:
        license_manager:
        cluster_manager:
        indexers:
        shc_deployer:
        search_heads:
        deployment_server:
        heavy_forwarders:

    # Required by ansible-role-for-splunk ('full' in group_names enables THP tuning, firewalld, .ui_login)
    full:
      children:
        splunk_enterprise:
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/group_vars/all/main.yml
# Shared defaults loaded automatically by Ansible even when using an external inventory
# (-i /etc/splunk-lab/inventory/hosts.yml).
# Secrets never live in this repo: they stay on the management server in splunk_lab_secrets_file
# (template: docs/secrets.example.yml). AWS-specific overrides live in
# /etc/splunk-lab/inventory/group_vars/all/env.yml (template: docs/env.example.yml).
---
splunk_lab_secrets_file: /etc/splunk-lab/vault.yml

splunk_home: /opt/splunk
splunk_uf_home: /opt/splunkforwarder
splunk_os_user: splunk
splunk_admin_user: admin
splunk_lm_license_group: Trial
splunk_systemd_service: Splunkd
splunk_uf_systemd_service: SplunkForwarder

# Addresses derived from the inventory, so they never drift from it
license_manager_uri: "https://{{ groups['license_manager'][0] }}:8089"
cluster_manager_uri: "https://{{ groups['cluster_manager'][0] }}:8089"
deployment_server_host: "{{ groups['deployment_server'][0] }}"
shc_deployer_uri: >-
  {{ ('https://' ~ groups['shc_deployer'][0] ~ ':8089')
     if (groups['shc_deployer'] | default([]) | length > 0) else '' }}

# Indexer cluster
indexer_cluster_label: lab_idxc
replication_factor: 2
search_factor: 2

# Search head cluster (used automatically when shc_deployer + 3 search_heads are present)
shc_label: lab_shc
shc_replication_factor: 2

# Ports (must match the AWS security groups in docs/STACK_SPEC.md)
splunk_mgmt_port: 8089
splunk_web_port: 8000
splunk_hec_port: 8088
splunk_receiving_port: 9997
splunk_replication_port: 9887
splunk_kvstore_port: 8191

# Search Head Java runtime (required by IT Essentials Work / ITSI rules & anomaly engine)
search_head_openjdk_package: java-17-openjdk-headless

# Central OpenTelemetry synthetic & TLS certificate expiry probe on hf01 (used when otel_collector_rpm is pinned).
# Override target lists in /etc/splunk-lab/inventory/group_vars/all/env.yml with real VPC & Splunk URLs.
otel_probe_interval: 60s
otel_http_check_targets:
  - endpoint: "https://127.0.0.1:8089/services/server/health/splunkd"
    method: GET
    insecure_skip_verify: true
otel_tls_check_targets:
  - endpoint: "127.0.0.1:8089"
    insecure_skip_verify: true
  - endpoint: "127.0.0.1:8088"
    insecure_skip_verify: true

# Mapping to splunk/ansible-role-for-splunk (v2.2.0)
splunk_install_path: /opt
splunk_nix_user: "{{ splunk_os_user }}"
splunk_nix_group: "{{ splunk_os_user }}"
splunkd_port: "{{ splunk_mgmt_port }}"
splunk_mgmt_uri: "{{ inventory_hostname }}"
splunk_admin_username: "{{ splunk_admin_user }}"
splunk_admin_password: "{{ vault_splunk_admin_password }}"
splunk_uri_lm: "{{ license_manager_uri }}"
splunk_uri_cm: "{{ cluster_manager_uri }}"
splunk_uri_ds: "{{ deployment_server_host }}:{{ splunk_mgmt_port }}"
splunk_general_key: "{{ vault_idxc_pass4symmkey }}"
splunk_idxc_label: "{{ indexer_cluster_label }}"
splunk_idxc_rf: "{{ replication_factor }}"
splunk_idxc_sf: "{{ search_factor }}"
splunk_idxc_rep_port: "{{ splunk_replication_port }}"
splunk_idxc_key: "{{ vault_idxc_pass4symmkey }}"
splunk_shc_label: "{{ shc_label }}"
splunk_shc_rf: "{{ shc_replication_factor }}"
splunk_shc_deployer: "{{ groups['shc_deployer'][0] | default('') }}"
splunk_shc_target_group: search_heads
splunk_shc_key: "{{ vault_shc_pass4symmkey | default('') }}"
splunk_ds_key: "{{ vault_ds_pass4symmkey }}"
splunk_download_local: true
splunk_package_path: /tmp
splunk_package_url_full: "file://{{ playbook_dir }}/../vendor/splunk/{{ splunk_package }}"
splunk_package_url_uf: "file://{{ playbook_dir }}/../vendor/splunk/{{ uf_linux_package }}"
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/templates/outputs.conf.j2
# Rendered dynamically from Ansible inventory (groups['indexers']) by playbooks/deliver-apps.yml.
[tcpout]
defaultGroup = primary_indexers

[tcpout:primary_indexers]
server = {{ groups['indexers'] | map('regex_replace', '$', ':' ~ (splunk_receiving_port | string)) | join(', ') }}
useACK = true
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/templates/enterprise-outputs.conf.j2
# Rendered dynamically from Ansible inventory (groups['indexers']) by playbooks/deliver-apps.yml
# for non-indexer Splunk Enterprise servers (mgmt01, cm01, sh01, etc.).
[indexAndForward]
index = false

[tcpout]
defaultGroup = primary_indexers
forwardedindex.filter.disable = true
indexAndForward = false

[tcpout:primary_indexers]
server = {{ groups['indexers'] | map('regex_replace', '$', ':' ~ (splunk_receiving_port | string)) | join(', ') }}
useACK = true
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/templates/deploymentclient.conf.j2
# Rendered dynamically from Ansible inventory (groups['deployment_server'][0]) by playbooks/forwarders.yml.
[deployment-client]
clientName = {{ clientName | default(inventory_hostname) }}

[target-broker:deploymentServer]
targetUri = {{ groups['deployment_server'][0] }}:{{ splunk_mgmt_port }}
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/templates/hf-hec-inputs.conf.j2
# Managed by Ansible (playbooks/deliver-apps.yml) — do not edit by hand on the Deployment Server.
[http]
disabled = 0
port = {{ splunk_hec_port }}
enableSSL = 1

[http://otel_collector]
disabled = 0
token = {{ vault_hec_otel_token }}
index = k8s_logs
indexes = k8s_logs,itsi_im_metrics,lab_events
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/templates/otel-hf-config.yaml.j2
# Managed by Ansible (playbooks/site.yml --tags otel).
# Runs http_check and tls_check synthetic & X.509 expiry probes from hf01 and ships metrics
# to local Heavy Forwarder HEC (:{{ splunk_hec_port }}) -> idx01-idx02 (itsi_im_metrics).
receivers:
  http_check:
    collection_interval: {{ otel_probe_interval }}
    metrics:
      httpcheck.tls.cert_remaining:
        enabled: true
    targets:
{% for t in otel_http_check_targets %}
      - endpoint: "{{ t.endpoint }}"
        method: "{{ t.method | default('GET') }}"
        tls:
          insecure_skip_verify: {{ (t.insecure_skip_verify | default(true)) | lower }}
{% endfor %}
  tls_check:
    collection_interval: {{ otel_probe_interval }}
    targets:
{% for t in otel_tls_check_targets %}
      - endpoint: "{{ t.endpoint }}"
        tls:
          insecure_skip_verify: {{ (t.insecure_skip_verify | default(true)) | lower }}
{% endfor %}

processors:
  batch:

exporters:
  splunk_hec:
    token: "${SPLUNK_HEC_TOKEN}"
    endpoint: "https://127.0.0.1:{{ splunk_hec_port }}/services/collector"
    source: "otel:synthetic_probe"
    sourcetype: "otel:metrics"
    index: "itsi_im_metrics"
    tls:
      insecure_skip_verify: true

service:
  pipelines:
    metrics:
      receivers: [http_check, tls_check]
      processors: [batch]
      exporters: [splunk_hec]
SPLUNK_EOF
```

**Ansible Playbooks (`site.yml`, `deliver-apps.yml`, `forwarders.yml`, `verify.yml`):**

```bash
cat <<'SPLUNK_EOF' > playbooks/site.yml
---
# Full build, in dependency order. Each tier registers with the one before it.
# Uses the pinned splunk/ansible-role-for-splunk (v2.2.0) unpacked into vendor/ansible/roles/splunk.
#
# Supports BOTH:
#   - Minimal Distributed (initial): LM+MC+DS co-located, CM, 2+ indexers, 1 standalone SH, 1 HF
#   - Full Clustered (scale-up): add shc_deployer + 3 search_heads and/or dedicated DS in inventory;
#     SHC and dedicated DS plays activate automatically.
#
# Run all tiers at once OR tier-by-tier via --tags:
#   preflight -> prereqs -> lm -> cm -> idx -> shc_deployer -> sh -> ds -> hf -> mc -> apps -> otel

- name: Preflight - required settings, secrets, and package pins
  hosts: management_server
  tags: [preflight]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  gather_facts: false
  tasks:
    - name: Core secrets are loaded
      ansible.builtin.assert:
        that:
          - vault_splunk_admin_password is defined
          - vault_splunk_admin_password != "CHANGE_ME"
          - vault_idxc_pass4symmkey != "CHANGE_ME"
          - vault_ds_pass4symmkey != "CHANGE_ME"
          - vault_hec_otel_token is defined
          - vault_hec_otel_token != "CHANGE_ME"
        fail_msg: >-
          Fill in {{ splunk_lab_secrets_file }} on this server first
          (template: docs/secrets.example.yml).

    - name: SHC secret is loaded when Search Head Cluster is enabled
      ansible.builtin.assert:
        that:
          - vault_shc_pass4symmkey is defined
          - vault_shc_pass4symmkey != "CHANGE_ME"
        fail_msg: >-
          Set vault_shc_pass4symmkey in {{ splunk_lab_secrets_file }}
          when shc_deployer is configured.
      when: (groups['shc_deployer'] | default([]) | length) > 0

    - name: Splunk Enterprise .tgz package is pinned
      ansible.builtin.assert:
        that:
          - splunk_enterprise_version | length > 0
          - splunk_package | length > 0
          - splunk_package is match('.*\.tgz$')
        fail_msg: >-
          Pin splunk_enterprise_version and a Linux .tgz splunk_package in versions.yml
          (ansible-role-for-splunk installs from .tgz, not .rpm).

    - name: Optional OpenTelemetry Collector RPM pin is valid when enabled
      ansible.builtin.assert:
        that:
          - otel_collector_version | length > 0
          - otel_collector_rpm is match('.*\.rpm$')
        fail_msg: >-
          Set both otel_collector_version and a .rpm otel_collector_rpm in versions.yml
          (or leave all otel_collector_* keys blank to skip).
      when: (otel_collector_rpm | default('') | length) > 0

- name: "0. OS prerequisites on all Splunk Enterprise servers"
  hosts: splunk_enterprise
  tags: [prereqs]
  become: true
  tasks:
    - name: Ensure rsync is installed (required by deliver-apps.yml synchronize tasks)
      ansible.builtin.package:
        name: rsync
        state: present

- name: "1. License manager (+ Monitoring Console + co-located DS)"
  hosts: license_manager
  tags: [lm]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: "{{ splunk_lm_license_group | default('Trial') }}"
    splunk_package_version: "{{ splunk_enterprise_version }}"
  tasks:
    - name: Install and start Splunk Enterprise on license manager
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml

    - name: Ensure Splunkd is started before configuring pass4SymmKey
      ansible.builtin.meta: flush_handlers

    - name: Check existing general pass4SymmKey on license manager
      ansible.builtin.include_role:
        name: splunk
        tasks_from: check_decrypted_secret.yml
      vars:
        req_secret_conf: server
        req_secret_section: general
        req_secret_option: pass4SymmKey

    - name: Configure matching general pass4SymmKey on license manager
      community.general.ini_file:
        path: "{{ splunk_home }}/etc/system/local/server.conf"
        section: general
        option: pass4SymmKey
        value: "{{ splunk_general_key }}"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0644"
      become: true
      no_log: true
      when:
        - splunk_general_key != "undefined"
        - >-
          encrypted_secret_value.stdout == ""
          or (splunk_general_key != decrypted_secret_value.stdout | default(''))
      notify: Restart Splunkd
  handlers:
    - name: Restart Splunkd
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted
      become: true

- name: "2. Cluster manager - install and enable manager mode"
  hosts: cluster_manager
  tags: [cm]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: Peer
    splunk_package_version: "{{ splunk_enterprise_version }}"
  tasks:
    - name: Install and start Splunk Enterprise on cluster manager
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml

    - name: Ensure Splunkd is started before enabling manager mode
      ansible.builtin.meta: flush_handlers

    - name: Enable indexer cluster manager mode (RF/SF/pass4SymmKey)
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_idxc_manager.yml

- name: "3. Indexers - install and join cluster (rolling)"
  hosts: indexers
  serial: 1
  tags: [idx]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: Peer
    splunk_package_version: "{{ splunk_enterprise_version }}"
  tasks:
    - name: Install and start Splunk Enterprise on indexer
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml

    - name: Ensure Splunkd is started before joining indexer cluster
      ansible.builtin.meta: flush_handlers

    - name: Join indexer to cluster manager
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_idxc_member.yml

- name: "4. Search head cluster deployer - install and configure (SHC scale-up only)"
  hosts: shc_deployer
  tags: [shc_deployer]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: Peer
    splunk_package_version: "{{ splunk_enterprise_version }}"
  tasks:
    - name: Install Splunk Enterprise on SHC deployer
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml
      when: (groups['shc_deployer'] | default([]) | length) > 0

    - name: Ensure Splunkd is started before configuring SHC deployer
      ansible.builtin.meta: flush_handlers

    - name: Configure SHC deployer pass4SymmKey and label
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_shc_deployer.yml
      when: (groups['shc_deployer'] | default([]) | length) > 0

- name: "5. Search head(s) - install, optional SHC bootstrap, and link to indexer cluster"
  hosts: search_heads
  tags: [sh]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: Peer
    splunk_package_version: "{{ splunk_enterprise_version }}"
  tasks:
    - name: Install OpenJDK on search head(s) for IT Essentials Work
      ansible.builtin.package:
        name: "{{ search_head_openjdk_package }}"
        state: present
      become: true

    - name: Install and start Splunk Enterprise on search head(s)
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml

    - name: Ensure Splunkd is started before configuring search head(s)
      ansible.builtin.meta: flush_handlers

    - name: Initialize SHC members (SHC scale-up only)
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_shc_members.yml
      when:
        - (groups['shc_deployer'] | default([]) | length) > 0
        - (groups['search_heads'] | default([]) | length) >= 3

    - name: Restart SHC members before captain bootstrap
      ansible.builtin.meta: flush_handlers

    - name: Bootstrap SHC captain (SHC scale-up only)
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_shc_captain.yml
      when:
        - (groups['shc_deployer'] | default([]) | length) > 0
        - (groups['search_heads'] | default([]) | length) >= 3

    - name: Link search head(s) to indexer cluster
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_idxc_sh.yml

- name: "6. Deployment server - install (if dedicated) and configure pass4SymmKey"
  hosts: deployment_server
  tags: [ds]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: Peer
    splunk_package_version: "{{ splunk_enterprise_version }}"
  tasks:
    - name: Install dedicated deployment server (skipped when co-located on license_manager)
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml
      when: inventory_hostname not in (groups['license_manager'] | default([]))

    - name: Ensure Splunkd is started before configuring deployment pass4SymmKey
      ansible.builtin.meta: flush_handlers

    - name: Check existing deployment pass4SymmKey on deployment server
      ansible.builtin.include_role:
        name: splunk
        tasks_from: check_decrypted_secret.yml
      vars:
        req_secret_conf: server
        req_secret_section: deployment
        req_secret_option: pass4SymmKey

    - name: Configure matching deployment pass4SymmKey on deployment server
      community.general.ini_file:
        path: "{{ splunk_home }}/etc/system/local/server.conf"
        section: deployment
        option: pass4SymmKey
        value: "{{ splunk_ds_key }}"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0644"
      become: true
      no_log: true
      when:
        - splunk_ds_key != "undefined"
        - >-
          encrypted_secret_value.stdout == ""
          or (splunk_ds_key != decrypted_secret_value.stdout | default(''))
      notify: Restart Splunkd
  handlers:
    - name: Restart Splunkd
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted
      become: true

- name: "7. Heavy forwarder(s) - install and register with deployment server"
  hosts: heavy_forwarders
  tags: [hf]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: Peer
    splunk_package_version: "{{ splunk_enterprise_version }}"
    clientName: heavy_forwarder
  tasks:
    - name: Install and start Splunk Enterprise on heavy forwarder
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml

    - name: Ensure Splunkd is started before registering with deployment server
      ansible.builtin.meta: flush_handlers

    - name: Register heavy forwarder with the deployment server
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_deploymentclient.yml

    - name: Disable local indexing on heavy forwarder (forward only)
      community.general.ini_file:
        path: "{{ splunk_home }}/etc/system/local/outputs.conf"
        section: indexAndForward
        option: index
        value: "false"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0644"
      become: true
      notify: Restart Heavy Forwarder
  handlers:
    - name: Restart Heavy Forwarder
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted
      become: true

- name: "8. Monitoring Console - link to indexer cluster and register peers"
  hosts: license_manager
  tags: [mc]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: full
    splunk_license_group: "{{ splunk_lm_license_group | default('Trial') }}"
    splunk_package_version: "{{ splunk_enterprise_version }}"
    mc_non_indexer_peers: >-
      {{ groups['splunk_enterprise']
         | difference(groups['indexers'] | default([]))
         | difference([inventory_hostname]) }}
  tasks:
    - name: Link Monitoring Console to indexer cluster
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_idxc_sh.yml

    - name: List existing distributed search peers on Monitoring Console
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk list search-server
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become: true
      become_user: "{{ splunk_os_user }}"
      register: mc_existing_peers
      changed_when: false
      no_log: true

    - name: Register non-indexer Enterprise nodes as Monitoring Console peers
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk add search-server
        https://{{ item }}:{{ splunk_mgmt_port }}
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
        -remoteUsername {{ splunk_admin_user }}
        -remotePassword {{ vault_splunk_admin_password }}
      become: true
      become_user: "{{ splunk_os_user }}"
      loop: "{{ mc_non_indexer_peers }}"
      when: item not in mc_existing_peers.stdout
      changed_when: true
      no_log: true

    - name: Enable Monitoring Console distributed auto-config
      community.general.ini_file:
        path: >-
          {{ splunk_home }}/etc/apps/splunk_monitoring_console/local/splunk_monitoring_console_assets.conf
        section: settings
        option: mc_auto_config
        value: enabled
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0644"
      become: true
      notify: Restart Monitoring Console
  handlers:
    - name: Restart Monitoring Console
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted
      become: true

- name: "9. Deliver Git-managed and bundled apps and push cluster bundles"
  ansible.builtin.import_playbook: deliver-apps.yml
  tags: [apps]

- name: "10. Optional central OpenTelemetry synthetic & TLS probe on heavy forwarder(s)"
  hosts: heavy_forwarders
  tags: [otel]
  become: true
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  tasks:
    - name: Copy bundled splunk-otel-collector RPM to heavy forwarder
      ansible.builtin.copy:
        src: "{{ playbook_dir }}/../vendor/otel/{{ otel_collector_rpm }}"
        dest: "/tmp/{{ otel_collector_rpm }}"
        owner: root
        group: root
        mode: "0644"
      when: (otel_collector_rpm | default('') | length) > 0

    - name: Install splunk-otel-collector offline from local RPM
      ansible.builtin.dnf:
        name: "/tmp/{{ otel_collector_rpm }}"
        state: present
        disable_gpg_check: true
      when: (otel_collector_rpm | default('') | length) > 0

    - name: Ensure /etc/otel/collector directory exists
      ansible.builtin.file:
        path: /etc/otel/collector
        state: directory
        owner: root
        group: root
        mode: "0755"
      when: (otel_collector_rpm | default('') | length) > 0

    - name: Render central synthetic & TLS probe configuration on heavy forwarder
      ansible.builtin.template:
        src: "{{ playbook_dir }}/templates/otel-hf-config.yaml.j2"
        dest: /etc/otel/collector/otel-hf-config.yaml
        owner: root
        group: root
        mode: "0644"
      when: (otel_collector_rpm | default('') | length) > 0
      notify: Restart splunk-otel-collector

    - name: Configure splunk-otel-collector systemd environment file
      ansible.builtin.copy:
        dest: /etc/otel/collector/splunk-otel-collector.conf
        owner: root
        group: splunk-otel-collector
        mode: "0640"
        content: |
          SPLUNK_CONFIG=/etc/otel/collector/otel-hf-config.yaml
          SPLUNK_HEC_TOKEN={{ vault_hec_otel_token }}
      when: (otel_collector_rpm | default('') | length) > 0
      no_log: true
      notify: Restart splunk-otel-collector

    - name: Enable and start splunk-otel-collector systemd service
      ansible.builtin.systemd:
        name: splunk-otel-collector
        enabled: true
        state: started
        daemon_reload: true
      when: (otel_collector_rpm | default('') | length) > 0
  handlers:
    - name: Restart splunk-otel-collector
      ansible.builtin.systemd:
        name: splunk-otel-collector
        state: restarted
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/deliver-apps.yml
---
# Delivers the Git-managed apps (plus any Splunkbase archives unpacked by install-release.sh)
# to the server that owns each set, then tells that server to push them out.
# Safe to re-run: unchanged files cause no action.
#
#   apps/all-servers/      -> every Splunk Enterprise server, $SPLUNK_HOME/etc/apps/
#   internal outputs       -> non-indexer Enterprise servers forward _internal/_audit to indexers
#   apps/manager-apps/     -> cluster manager -> indexers
#   apps/shcluster-apps/   -> standalone search head ($SPLUNK_HOME/etc/apps/) OR
#                             SHC deployer -> search head cluster (when shc_deployer is configured)
#   apps/deployment-apps/  -> deployment server -> heavy & universal forwarders (per serverclass.conf)

- name: Baseline apps on every Splunk Enterprise server
  hosts: splunk_enterprise
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Copy all-servers apps
      ansible.builtin.copy:
        src: "{{ playbook_dir }}/../apps/all-servers/"
        dest: "{{ splunk_home }}/etc/apps/"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: u=rwX,g=rX,o=
      notify: Restart Splunk
  handlers:
    - name: Restart Splunk
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted

- name: Forward internal logs from non-indexer Enterprise servers to indexers
  hosts: "splunk_enterprise:!indexers:!heavy_forwarders"
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Ensure org_enterprise_forward_outputs app directory exists
      ansible.builtin.file:
        path: "{{ splunk_home }}/etc/apps/org_enterprise_forward_outputs/default"
        state: directory
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0750"

    - name: Install org_enterprise_forward_outputs app.conf
      ansible.builtin.copy:
        dest: "{{ splunk_home }}/etc/apps/org_enterprise_forward_outputs/default/app.conf"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0640"
        content: |
          [install]
          is_configured = 1

          [ui]
          is_visible = 0
          label = Org enterprise internal log forwarding

          [launcher]
          author = Splunk lab
          version = 0.1.0
          description = Forwards internal logs from management/search tiers to the indexer cluster
      notify: Restart Splunk

    - name: Render Enterprise outputs.conf from inventory indexers group
      ansible.builtin.template:
        src: "{{ playbook_dir }}/templates/enterprise-outputs.conf.j2"
        dest: "{{ splunk_home }}/etc/apps/org_enterprise_forward_outputs/default/outputs.conf"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0640"
      notify: Restart Splunk
  handlers:
    - name: Restart Splunk
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted

- name: Indexer cluster apps via the cluster manager
  hosts: cluster_manager
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Sync manager-apps from release (authoritative mirror)
      ansible.posix.synchronize:
        src: "{{ playbook_dir }}/../apps/manager-apps/"
        dest: "{{ splunk_home }}/etc/manager-apps/"
        delete: true
        recursive: true
        rsync_opts:
          - "--chown={{ splunk_os_user }}:{{ splunk_os_user }}"
          - "--chmod=Du=rwx,Dg=rx,Do=,Fu=rw,Fg=r,Fo="
      register: manager_apps
    - name: Push bundle to the indexers
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk apply cluster-bundle --answer-yes
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      when: manager_apps.changed
      changed_when: true
      no_log: true

- name: Search head apps via SHC deployer (SHC scale-up mode)
  hosts: shc_deployer
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Sync shcluster-apps from release (authoritative mirror)
      ansible.posix.synchronize:
        src: "{{ playbook_dir }}/../apps/shcluster-apps/"
        dest: "{{ splunk_home }}/etc/shcluster/apps/"
        delete: true
        recursive: true
        rsync_opts:
          - "--chown={{ splunk_os_user }}:{{ splunk_os_user }}"
          - "--chmod=Du=rwx,Dg=rx,Do=,Fu=rw,Fg=r,Fo="
      register: shc_apps
      when: (groups['shc_deployer'] | default([]) | length) > 0
    - name: Push bundle to the search head cluster
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk apply shcluster-bundle --answer-yes
        -target https://{{ groups['search_heads'][0] }}:{{ splunk_mgmt_port }}
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      when:
        - (groups['shc_deployer'] | default([]) | length) > 0
        - shc_apps.changed
      changed_when: true
      no_log: true

- name: Search head apps directly to standalone search head (minimal distributed mode)
  hosts: search_heads
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Copy search-tier apps to standalone search head
      ansible.builtin.copy:
        src: "{{ playbook_dir }}/../apps/shcluster-apps/"
        dest: "{{ splunk_home }}/etc/apps/"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: u=rwX,g=rX,o=
      when: (groups['shc_deployer'] | default([]) | length) == 0
      notify: Restart Standalone Search Head
  handlers:
    - name: Restart Standalone Search Head
      ansible.builtin.systemd:
        name: "{{ splunk_systemd_service }}"
        state: restarted

- name: Forwarder apps via the deployment server
  hosts: deployment_server
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Sync deployment-apps from release (authoritative mirror)
      ansible.posix.synchronize:
        src: "{{ playbook_dir }}/../apps/deployment-apps/"
        dest: "{{ splunk_home }}/etc/deployment-apps/"
        delete: true
        recursive: true
        rsync_opts:
          - "--exclude=org_all_forwarder_outputs/default/outputs.conf"
          - "--exclude=org_hf_hec_inputs/default/inputs.conf"
          - "--chown={{ splunk_os_user }}:{{ splunk_os_user }}"
          - "--chmod=Du=rwx,Dg=rx,Do=,Fu=rw,Fg=r,Fo="
      register: ds_apps
    - name: Render forwarder outputs.conf from inventory indexers group
      ansible.builtin.template:
        src: "{{ playbook_dir }}/templates/outputs.conf.j2"
        dest: "{{ splunk_home }}/etc/deployment-apps/org_all_forwarder_outputs/default/outputs.conf"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0640"
      register: ds_outputs
    - name: Render Heavy Forwarder HEC inputs.conf with vaulted token
      ansible.builtin.template:
        src: "{{ playbook_dir }}/templates/hf-hec-inputs.conf.j2"
        dest: "{{ splunk_home }}/etc/deployment-apps/org_hf_hec_inputs/default/inputs.conf"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0640"
      register: ds_hec
      no_log: true
    - name: Copy serverclass.conf
      ansible.builtin.copy:
        src: "{{ playbook_dir }}/../deployment-server/serverclass.conf"
        dest: "{{ splunk_home }}/etc/system/local/serverclass.conf"
        owner: "{{ splunk_os_user }}"
        group: "{{ splunk_os_user }}"
        mode: "0600"
      register: ds_classes
    - name: Reload the deployment server
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk reload deploy-server
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      when: ds_apps.changed or ds_outputs.changed or ds_hec.changed or ds_classes.changed
      changed_when: true
      no_log: true
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/forwarders.yml
---
# Installs and registers Splunk Universal Forwarders across Linux, Windows, and macOS lab hosts.
# All forwarder packages travel in the offline release bundle (vendor/splunk/); lab hosts never need S3.
#
# Usage (on the RHEL management server):
#   ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --check --diff --ask-vault-pass
#   ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --ask-vault-pass

- name: Preflight - verify Universal Forwarder secrets and package pins
  hosts: management_server
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  gather_facts: false
  tasks:
    - name: Core forwarder secrets are loaded
      ansible.builtin.assert:
        that:
          - vault_splunk_admin_password is defined
          - vault_splunk_admin_password != "CHANGE_ME"
          - vault_ds_pass4symmkey != "CHANGE_ME"
        fail_msg: "Fill in {{ splunk_lab_secrets_file }} before deploying Universal Forwarders."

    - name: Linux UF .tgz package is pinned when uf_linux hosts exist
      ansible.builtin.assert:
        that:
          - uf_version | length > 0
          - uf_linux_package | length > 0
          - uf_linux_package is match('.*\.tgz$')
        fail_msg: "Pin uf_version and a Linux .tgz uf_linux_package in versions.yml."
      when: (groups['uf_linux'] | default([]) | length) > 0

    - name: Windows UF .msi package is pinned when uf_windows hosts exist
      ansible.builtin.assert:
        that:
          - uf_version | length > 0
          - uf_windows_package | length > 0
          - uf_windows_package is match('.*\.msi$')
        fail_msg: "Pin uf_version and a Windows .msi uf_windows_package in versions.yml."
      when: (groups['uf_windows'] | default([]) | length) > 0

    - name: macOS UF package is pinned when uf_macos hosts exist
      ansible.builtin.assert:
        that:
          - uf_version | length > 0
          - uf_macos_package | length > 0
        fail_msg: "Pin uf_version and uf_macos_package in versions.yml."
      when: (groups['uf_macos'] | default([]) | length) > 0

- name: "1. Linux Universal Forwarders - install via ansible-role-for-splunk"
  hosts: uf_linux
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    splunk_install_type: uf
    splunk_package_version: "{{ uf_version }}"
    clientName: "{{ uf_client_name | default('linux_uf') }}"
  tasks:
    - name: Install and start Linux Universal Forwarder
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: check_splunk.yml

    - name: Register Linux Universal Forwarder with deployment server
      ansible.builtin.include_role:
        name: splunk
      vars:
        deployment_task: configure_deploymentclient.yml

- name: "2. Windows Universal Forwarders - install MSI and register with deployment server"
  hosts: uf_windows
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  vars:
    uf_win_stage_dir: 'C:\Windows\Temp\splunk-lab'
    uf_win_home: 'C:\Program Files\SplunkUniversalForwarder'
  tasks:
    - name: Ensure Windows staging directory exists
      ansible.windows.win_file:
        path: "{{ uf_win_stage_dir }}"
        state: directory

    - name: Copy Universal Forwarder MSI from release bundle
      ansible.windows.win_copy:
        src: "{{ playbook_dir }}/../vendor/splunk/{{ uf_windows_package }}"
        dest: "{{ uf_win_stage_dir }}\\{{ uf_windows_package }}"

    - name: Install Splunk Universal Forwarder MSI
      ansible.windows.win_package:
        path: "{{ uf_win_stage_dir }}\\{{ uf_windows_package }}"
        arguments: >-
          AGREETOLICENSE=Yes
          DEPLOYMENT_SERVER="{{ deployment_server_host }}:{{ splunk_mgmt_port }}"
          SPLUNKUSERNAME="{{ splunk_admin_user }}"
          SPLUNKPASSWORD="{{ vault_splunk_admin_password }}"
          SERVICESTARTTYPE=auto
          LAUNCHSPLUNK=1
          /quiet
        state: present
      no_log: true

    - name: Ensure bootstrap deploymentclient app directory exists on Windows UF
      ansible.windows.win_file:
        path: "{{ uf_win_home }}\\etc\\apps\\org_all_deploymentclient\\default"
        state: directory

    - name: Deploy bootstrap app.conf on Windows UF
      ansible.windows.win_copy:
        src: "{{ playbook_dir }}/../bootstrap/org_all_deploymentclient/default/app.conf"
        dest: "{{ uf_win_home }}\\etc\\apps\\org_all_deploymentclient\\default\\app.conf"

    - name: Render deploymentclient.conf pointing at inventory deployment server
      ansible.windows.win_template:
        src: "{{ playbook_dir }}/templates/deploymentclient.conf.j2"
        dest: "{{ uf_win_home }}\\etc\\apps\\org_all_deploymentclient\\default\\deploymentclient.conf"
      notify: Restart Windows SplunkForwarder

    - name: Configure matching deployment pass4SymmKey on Windows UF
      ansible.windows.win_powershell:
        script: |
          $conf = "{{ uf_win_home }}\etc\system\local\server.conf"
          $dir = Split-Path -Parent $conf
          if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
          $content = if (Test-Path $conf) { Get-Content $conf -Raw } else { "" }
          if ($content -notmatch '(?m)^\[deployment\]') {
              Add-Content -Path $conf -Value "`r`n[deployment]`r`npass4SymmKey = {{ vault_ds_pass4symmkey }}"
              $Ansible.Changed = $true
          } else {
              $Ansible.Changed = $false
          }
      no_log: true
      notify: Restart Windows SplunkForwarder
  handlers:
    - name: Restart Windows SplunkForwarder
      ansible.windows.win_service:
        name: SplunkForwarder
        state: restarted

- name: "3. macOS Universal Forwarders - unpack .tgz and register with deployment server"
  hosts: uf_macos
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
    - ../versions.yml
  become: true
  vars:
    uf_mac_home: /Applications/SplunkForwarder
  tasks:
    - name: Check if macOS Universal Forwarder is already installed
      ansible.builtin.stat:
        path: "{{ uf_mac_home }}/bin/splunk"
      register: mac_uf_bin

    - name: Assert macOS UF package is a .tgz archive for unattended install
      ansible.builtin.assert:
        that:
          - uf_macos_package is match('.*\.tgz$')
        fail_msg: "Unattended macOS UF install requires the .tgz macOS package in versions.yml."
      when: not mac_uf_bin.stat.exists

    - name: Unarchive macOS Universal Forwarder into /Applications
      ansible.builtin.unarchive:
        src: "{{ playbook_dir }}/../vendor/splunk/{{ uf_macos_package }}"
        dest: /Applications
      when: not mac_uf_bin.stat.exists

    - name: Create admin user-seed.conf on fresh macOS UF
      ansible.builtin.copy:
        dest: "{{ uf_mac_home }}/etc/system/local/user-seed.conf"
        mode: "0600"
        content: |
          [user_info]
          USERNAME = {{ splunk_admin_user }}
          PASSWORD = {{ vault_splunk_admin_password }}
      no_log: true
      when: not mac_uf_bin.stat.exists

    - name: Ensure bootstrap deploymentclient app directory exists on macOS UF
      ansible.builtin.file:
        path: "{{ uf_mac_home }}/etc/apps/org_all_deploymentclient/default"
        state: directory
        mode: "0755"

    - name: Copy bootstrap app.conf on macOS UF
      ansible.builtin.copy:
        src: "{{ playbook_dir }}/../bootstrap/org_all_deploymentclient/default/app.conf"
        dest: "{{ uf_mac_home }}/etc/apps/org_all_deploymentclient/default/app.conf"
        mode: "0644"

    - name: Render deploymentclient.conf on macOS UF
      ansible.builtin.template:
        src: "{{ playbook_dir }}/templates/deploymentclient.conf.j2"
        dest: "{{ uf_mac_home }}/etc/apps/org_all_deploymentclient/default/deploymentclient.conf"
        mode: "0644"
      notify: Restart macOS SplunkForwarder

    - name: Configure matching deployment pass4SymmKey on macOS UF
      community.general.ini_file:
        path: "{{ uf_mac_home }}/etc/system/local/server.conf"
        section: deployment
        option: pass4SymmKey
        value: "{{ vault_ds_pass4symmkey }}"
        mode: "0600"
      no_log: true
      when: not mac_uf_bin.stat.exists
      notify: Restart macOS SplunkForwarder

    - name: Accept license and start macOS Universal Forwarder on fresh install
      ansible.builtin.command: >-
        {{ uf_mac_home }}/bin/splunk start --accept-license --answer-yes --no-prompt
      when: not mac_uf_bin.stat.exists
      changed_when: true

    - name: Enable boot-start on macOS Universal Forwarder
      ansible.builtin.command: >-
        {{ uf_mac_home }}/bin/splunk enable boot-start --answer-yes --no-prompt
      when: not mac_uf_bin.stat.exists
      changed_when: true
  handlers:
    - name: Restart macOS SplunkForwarder
      ansible.builtin.command: "{{ uf_mac_home }}/bin/splunk restart"
      changed_when: true
SPLUNK_EOF

cat <<'SPLUNK_EOF' > playbooks/verify.yml
---
# Read-only smoke test to run after playbooks/site.yml or playbooks/deliver-apps.yml.
# Usage (on the RHEL management server):
#   ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml --ask-vault-pass

- name: Verify Splunk service and management port on every Splunk Enterprise node
  hosts: splunk_enterprise
  become: true
  tasks:
    - name: Check splunkd status
      ansible.builtin.command: "{{ splunk_home }}/bin/splunk status"
      become_user: "{{ splunk_os_user }}"
      register: splunk_status
      changed_when: false

    - name: Verify management port is listening
      ansible.builtin.wait_for:
        port: "{{ splunk_mgmt_port }}"
        timeout: 10

- name: Verify Indexer Cluster status on Cluster Manager
  hosts: cluster_manager
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Query cluster status
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk show cluster-status
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      register: idxc_status
      changed_when: false
      no_log: true

    - name: Show cluster summary
      ansible.builtin.debug:
        msg: "{{ idxc_status.stdout_lines | select('search', 'Replication factor|Searchable|Status|idx') | list }}"

    - name: Query cluster bundle status
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk show cluster-bundle-status
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      register: bundle_status
      changed_when: false
      no_log: true

    - name: Show bundle status
      ansible.builtin.debug:
        msg: "{{ bundle_status.stdout_lines }}"

- name: Verify Indexer receiving port
  hosts: indexers
  tasks:
    - name: Verify Splunk receiving port is listening
      ansible.builtin.wait_for:
        port: "{{ splunk_receiving_port }}"
        timeout: 10

- name: Verify Search Head Cluster status (SHC scale-up mode only)
  hosts: search_heads[0]
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: Query SHC status
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk show shcluster-status
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      register: shc_status
      changed_when: false
      no_log: true
      when: (groups['shc_deployer'] | default([]) | length) > 0

    - name: Show SHC summary
      ansible.builtin.debug:
        msg: "{{ shc_status.stdout_lines }}"
      when: (groups['shc_deployer'] | default([]) | length) > 0

- name: Verify Deployment Server clients
  hosts: deployment_server
  vars_files:
    - "{{ splunk_lab_secrets_file }}"
  become: true
  tasks:
    - name: List connected deployment clients
      ansible.builtin.command: >-
        {{ splunk_home }}/bin/splunk list deploy-clients
        -auth {{ splunk_admin_user }}:{{ vault_splunk_admin_password }}
      become_user: "{{ splunk_os_user }}"
      register: ds_clients
      changed_when: false
      no_log: true

    - name: Show connected deployment clients summary
      ansible.builtin.debug:
        msg: "{{ ds_clients.stdout_lines | select('search', 'hostname|clientName|applications|Total') | list }}"

- name: Verify Heavy Forwarder HEC, OTel probe, and connectivity to Indexers
  hosts: heavy_forwarders
  vars_files:
    - ../versions.yml
  tasks:
    - name: Verify Heavy Forwarder HEC port is listening
      ansible.builtin.wait_for:
        port: "{{ splunk_hec_port }}"
        timeout: 15

    - name: Check splunk-otel-collector service status when pinned
      ansible.builtin.command: systemctl is-active splunk-otel-collector
      changed_when: false
      when: (otel_collector_rpm | default('') | length) > 0

    - name: Check TCP connectivity from Heavy Forwarder to each indexer on receiving port
      ansible.builtin.wait_for:
        host: "{{ item }}"
        port: "{{ splunk_receiving_port }}"
        timeout: 10
      loop: "{{ groups['indexers'] }}"
SPLUNK_EOF
```

**Offline Unpack, Validation & RHEL Installer Scripts:**

```bash
cat <<'SPLUNK_EOF' > scripts/stage-vendor-apps.py
"""Manage drop-in Splunkbase app/TA archives declared in apps-manifest.yml.

Subcommands:
  check [--require-pinned]   Copy from SPLUNK_LAB_VENDOR_DIR/apps/ and verify SHA-256.
  unpack <release_root>      Unpack verified archives into <release_root>/apps/<target>/
                             (stripping any stray local/ directory; supports single-folder
                             TAs and `bundle: true` multi-folder archives like ITE Work).
"""
import hashlib
import os
import shutil
import sys
import tarfile
from pathlib import Path

VALID_TARGETS = {"all-servers", "manager-apps", "shcluster-apps", "deployment-apps"}
LIST_KEYS = {"targets", "exclude_dirs"}


def load_manifest(manifest_path: Path) -> list:
    if not manifest_path.is_file():
        return []
    try:
        import yaml  # type: ignore
    except ImportError:
        return _parse_simple_manifest(manifest_path)

    with manifest_path.open() as fh:
        data = yaml.safe_load(fh) or {}
    apps = data.get("splunkbase_apps") or []
    if not isinstance(apps, list):
        raise ValueError(f"{manifest_path}: 'splunkbase_apps' must be a list")
    return apps


def _parse_bool_or_str(raw_val: str):
    cleaned = raw_val.strip().strip('"').strip("'")
    if cleaned.lower() == "true":
        return True
    if cleaned.lower() == "false":
        return False
    return cleaned


def _parse_simple_manifest(manifest_path: Path) -> list:
    """Minimal fallback parser for apps-manifest.yml when PyYAML is not installed."""
    apps = []
    current = None
    active_list_key = None
    for raw in manifest_path.read_text().splitlines():
        line = raw.split("#", 1)[0].rstrip()
        if not line.strip() or line.strip() in ("---", "splunkbase_apps:", "splunkbase_apps: []"):
            continue
        stripped = line.strip()
        if stripped.startswith("- ") and ":" in stripped:
            current = {"targets": [], "exclude_dirs": []}
            apps.append(current)
            active_list_key = None
            key, val = stripped[2:].split(":", 1)
            current[key.strip()] = _parse_bool_or_str(val)
        elif current is not None and stripped.startswith("- ") and active_list_key:
            current[active_list_key].append(stripped[2:].strip().strip('"').strip("'"))
        elif current is not None and ":" in stripped:
            key, val = stripped.split(":", 1)
            key = key.strip()
            val = val.strip()
            if key in LIST_KEYS:
                current.setdefault(key, [])
                active_list_key = key
                if val.startswith("[") and val.endswith("]"):
                    items = [v.strip().strip('"').strip("'") for v in val[1:-1].split(",") if v.strip()]
                    current[key] = items
                    active_list_key = None
            else:
                active_list_key = None
                current[key] = _parse_bool_or_str(val)
    return apps


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def cmd_check(root: Path, require_pinned: bool = False) -> int:
    manifest = root / "apps-manifest.yml"
    apps = load_manifest(manifest)
    if not apps:
        print("OK          apps-manifest.yml (no Splunkbase drop-in apps declared yet)")
        return 0

    shared = os.environ.get("SPLUNK_LAB_VENDOR_DIR", "")
    vendor_apps = root / "vendor" / "apps"
    vendor_apps.mkdir(parents=True, exist_ok=True)
    problems = 0

    for entry in apps:
        name = str(entry.get("name", "")).strip()
        archive = str(entry.get("archive", "")).strip()
        expected = str(entry.get("sha256", "")).strip()
        targets = entry.get("targets") or []

        if not name or not archive or not targets:
            print(f"INVALID     manifest entry missing name/archive/targets: {entry}")
            problems += 1
            continue

        bad_targets = [t for t in targets if t not in VALID_TARGETS]
        if bad_targets:
            print(f"INVALID     {name}: unknown target(s) {bad_targets}")
            problems += 1
            continue

        dest = vendor_apps / archive
        if not dest.is_file() and shared:
            src = Path(shared) / "apps" / archive
            if src.is_file():
                print(f"COPY        apps/{archive} from shared folder")
                shutil.copy2(src, dest)

        if not dest.is_file():
            if shared:
                print(f"MISSING     apps/{archive} (drop it into {shared}/apps/)")
            else:
                print(f"MISSING     apps/{archive} (set SPLUNK_LAB_VENDOR_DIR in .lab.env)")
            problems += 1
            continue

        actual = sha256_file(dest)
        if not expected:
            print(f"UNPINNED    apps/{archive}  sha256: {actual}  (copy into apps-manifest.yml for {name})")
            problems += 1
        elif actual == expected:
            mode = "bundle" if entry.get("bundle") else "app"
            print(f"OK          apps/{archive} ({name} [{mode}] -> {', '.join(targets)})")
        else:
            print(f"MISMATCH    apps/{archive} (expected {expected}, got {actual})")
            problems += 1

    if require_pinned and problems:
        return 1
    return 1 if problems else 0


def _safe_extract(tar: tarfile.TarFile, dest: Path) -> None:
    dest_resolved = dest.resolve()
    for member in tar.getmembers():
        if member.isdev() or member.issym() or member.islnk():
            if member.issym() and os.path.isabs(member.linkname):
                raise ValueError(f"Refusing absolute symlink in archive: {member.name} -> {member.linkname}")
        target_path = (dest / member.name).resolve()
        if not str(target_path).startswith(str(dest_resolved) + os.sep) and target_path != dest_resolved:
            raise ValueError(f"Refusing path traversal in archive: {member.name}")
    if hasattr(tarfile, "data_filter"):
        tar.extractall(path=dest, filter="fully_trusted")
    else:
        tar.extractall(path=dest)


def _strip_local(app_dir: Path, label: str) -> None:
    local_dir = app_dir / "local"
    if local_dir.is_dir():
        shutil.rmtree(local_dir)
        print(f"   Stripped local/ from {label}")


def cmd_unpack(release_root: Path) -> int:
    manifest = release_root / "apps-manifest.yml"
    apps = load_manifest(manifest)
    if not apps:
        print("   No Splunkbase drop-in apps declared in apps-manifest.yml")
        return 0

    vendor_apps = release_root / "vendor" / "apps"
    for entry in apps:
        name = str(entry["name"]).strip()
        archive = str(entry["archive"]).strip()
        targets = entry["targets"]
        is_bundle = bool(entry.get("bundle", False))
        exclude_dirs = set(entry.get("exclude_dirs") or [])
        archive_path = vendor_apps / archive
        if not archive_path.is_file():
            print(f"ERROR: Missing bundled app archive: {archive_path}", file=sys.stderr)
            return 1

        for target in targets:
            if target not in VALID_TARGETS:
                print(f"ERROR: Invalid target '{target}' for {name}", file=sys.stderr)
                return 1
            tier_dir = release_root / "apps" / target
            tier_dir.mkdir(parents=True, exist_ok=True)
            tmp_dir = tier_dir / f".unpack_tmp_{name}"
            if tmp_dir.exists():
                shutil.rmtree(tmp_dir)
            tmp_dir.mkdir(parents=True, exist_ok=True)

            try:
                with tarfile.open(archive_path, "r:*") as tar:
                    _safe_extract(tar, tmp_dir)

                if not (tmp_dir / name).is_dir():
                    print(
                        f"ERROR: Archive {archive} did not unpack expected directory '{name}'",
                        file=sys.stderr,
                    )
                    return 1

                if is_bundle:
                    candidates = sorted(
                        p for p in tmp_dir.iterdir()
                        if p.is_dir() and not p.name.startswith(".") and p.name not in exclude_dirs
                    )
                else:
                    candidates = [tmp_dir / name]

                for src_dir in candidates:
                    dest_dir = tier_dir / src_dir.name
                    if dest_dir.exists():
                        shutil.rmtree(dest_dir)
                    shutil.move(str(src_dir), str(dest_dir))
                    _strip_local(dest_dir, f"{target}/{dest_dir.name}")
                unpacked_names = ", ".join(p.name for p in candidates)
                print(f"   Unpacked {archive} -> apps/{target}/ ({{{unpacked_names}}})")
            finally:
                if tmp_dir.exists():
                    shutil.rmtree(tmp_dir)

    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: stage-vendor-apps.py <check|unpack> [args]", file=sys.stderr)
        return 2
    cmd = sys.argv[1]
    root = Path(__file__).resolve().parents[1]
    if cmd == "check":
        return cmd_check(root, require_pinned="--require-pinned" in sys.argv[2:])
    if cmd == "unpack":
        target = Path(sys.argv[2]) if len(sys.argv) > 2 else root
        return cmd_unpack(target)
    print(f"Unknown command: {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
SPLUNK_EOF

cat <<'SPLUNK_EOF' > scripts/check-apps.py
"""Static checks for every Splunk .conf file in the repo.

- every .conf parses (no duplicate stanzas or keys)
- every app has default/app.conf
- every index used by an input is defined in manager-apps
- every app named in serverclass.conf exists in deployment-apps
Splunk's btool remains the authoritative runtime check.
"""
import importlib.util
import sys
from configparser import RawConfigParser
from pathlib import Path

root = Path(__file__).resolve().parents[1]
errors = []

_stage_spec = importlib.util.spec_from_file_location(
    "stage_vendor_apps", root / "scripts" / "stage-vendor-apps.py"
)
_stage_mod = importlib.util.module_from_spec(_stage_spec)
_stage_spec.loader.exec_module(_stage_mod)


def parse(path):
    parser = RawConfigParser(strict=True, interpolation=None)
    parser.optionxform = str
    try:
        with path.open() as source:
            parser.read_file(source)
    except Exception as exc:  # report every broken file, not just the first
        errors.append(f"{path.relative_to(root)}: {exc}")
        return None
    return parser


conf_files = sorted(
    p for p in root.rglob("*.conf")
    if not any(part in {"vendor", "dist", ".venv", ".git", "collections"} for part in p.parts)
)
parsed = {p: parse(p) for p in conf_files}

app_dirs = sorted(
    d for base in ("apps/all-servers", "apps/manager-apps", "apps/shcluster-apps",
                   "apps/deployment-apps", "bootstrap")
    for d in (root / base).glob("*") if d.is_dir()
)
for app in app_dirs:
    if not (app / "default" / "app.conf").is_file():
        errors.append(f"{app.relative_to(root)}: missing default/app.conf")

defined_indexes = set()
for path, cfg in parsed.items():
    if cfg and path.name == "indexes.conf" and "manager-apps" in path.parts:
        defined_indexes.update(s for s in cfg.sections() if s != "default")

for path, cfg in parsed.items():
    if cfg and path.name == "inputs.conf":
        for section in cfg.sections():
            index = cfg[section].get("index")
            if index and index not in defined_indexes:
                errors.append(f"{path.relative_to(root)} [{section}]: index '{index}' "
                              "is not defined in apps/manager-apps")
            indexes_csv = cfg[section].get("indexes")
            if indexes_csv:
                for item in (i.strip() for i in indexes_csv.split(",") if i.strip()):
                    if item not in defined_indexes:
                        errors.append(f"{path.relative_to(root)} [{section}]: HEC allowed index '{item}' "
                                      "is not defined in apps/manager-apps")

manifest_deployment_apps = set()
manifest_path = root / "apps-manifest.yml"
try:
    manifest_entries = _stage_mod.load_manifest(manifest_path)
except Exception as exc:
    errors.append(f"apps-manifest.yml: {exc}")
    manifest_entries = []

seen_manifest = set()
for entry in manifest_entries:
    name = (entry.get("name") or "").strip()
    archive = (entry.get("archive") or "").strip()
    targets = entry.get("targets") or []
    if not name or not archive or not targets:
        errors.append(f"apps-manifest.yml: entry missing name, archive, or targets: {entry}")
        continue
    for target in targets:
        if target not in _stage_mod.VALID_TARGETS:
            errors.append(f"apps-manifest.yml [{name}]: invalid target '{target}'")
            continue
        key = (target, name)
        if key in seen_manifest:
            errors.append(f"apps-manifest.yml [{name}]: duplicate target '{target}'")
        seen_manifest.add(key)
        if (root / "apps" / target / name).is_dir():
            errors.append(
                f"apps-manifest.yml [{name}]: collides with Git-committed apps/{target}/{name}"
            )
        if target == "deployment-apps":
            manifest_deployment_apps.add(name)

serverclass = root / "deployment-server" / "serverclass.conf"
cfg = parsed.get(serverclass)
if cfg:
    for section in cfg.sections():
        if ":app:" in section:
            app_name = section.split(":app:", 1)[1]
            in_git = (root / "apps" / "deployment-apps" / app_name).is_dir()
            in_manifest = app_name in manifest_deployment_apps
            if not in_git and not in_manifest:
                errors.append(
                    f"serverclass.conf [{section}]: app '{app_name}' "
                    "is not in apps/deployment-apps or apps-manifest.yml (deployment-apps)"
                )

if errors:
    print("App checks FAILED:")
    for error in errors:
        print(f"  - {error}")
    sys.exit(1)
print(f"App checks passed: {len(conf_files)} .conf files, {len(app_dirs)} apps, "
      f"{len(defined_indexes)} indexes")
SPLUNK_EOF

cat <<'SPLUNK_EOF' > scripts/install-release.sh
#!/usr/bin/env bash
# Runs on the RHEL management server (no internet). Installs one release bundle.
#
#   sudo bash install-release.sh /path/to/splunk-lab-<date>-<commit>.tar.gz
#
# Expects <bundle>.sha256 beside the bundle (both pulled from S3 with aws s3 cp).
# Verifies it, unpacks to /opt/splunk-lab/releases/<release>, installs the bundled
# Ansible collections into that release, checks the server-only secrets file, and
# only then points /opt/splunk-lab/current at it. Earlier releases stay, for rollback.
set -euo pipefail

bundle="${1:?usage: install-release.sh <bundle.tar.gz>}"
base="/opt/splunk-lab"
secrets="/etc/splunk-lab/vault.yml"
[ -f "$bundle" ] || { echo "No such file: $bundle"; exit 1; }
[ -f "$bundle.sha256" ] || { echo "Missing $bundle.sha256 (download it from S3 too)"; exit 1; }

echo "1. Checking prerequisites (from the Red Hat repositories)"
if ! command -v ansible-galaxy >/dev/null 2>&1; then
    echo "   ansible-core is not installed. Run: sudo dnf install -y ansible-core"; exit 1
fi
if ! command -v rsync >/dev/null 2>&1; then
    echo "   rsync is not installed. Run: sudo dnf install -y rsync"; exit 1
fi
ansible --version | head -n1

echo "2. Verifying bundle checksum"
(cd "$(dirname "$bundle")" && sha256sum -c "$(basename "$bundle").sha256")

release="$(basename "$bundle" .tar.gz)"
target="$base/releases/$release"
if [ -d "$target" ]; then
    echo "3. Release already unpacked: $target"
else
    echo "3. Unpacking to $target and verifying every file"
    mkdir -p "$base/releases"
    tar -xzf "$bundle" -C "$base/releases"
    (cd "$target" && sha256sum -c --quiet SHA256SUMS)
fi

echo "4. Unpacking Ansible role and installing bundled collections (offline)"
role_tar="$(find "$target/vendor/ansible" -maxdepth 1 -name '*.tar' | head -n1)"
if [ -n "$role_tar" ]; then
    rm -rf "$target/vendor/ansible/roles/splunk"
    mkdir -p "$target/vendor/ansible/roles/splunk"
    tar -xf "$role_tar" --strip-components=3 -C "$target/vendor/ansible/roles/splunk" ansible-role-for-splunk/roles/splunk
else
    echo "   No Ansible role archive in this bundle"; exit 1
fi
if ls "$target"/vendor/collections/*.tar.gz >/dev/null 2>&1; then
    ansible-galaxy collection install --force -p "$target/collections" "$target"/vendor/collections/*.tar.gz
else
    echo "   No collections in this bundle"; exit 1
fi

echo "4b. Unpacking bundled Splunkbase apps from apps-manifest.yml"
python3 "$target/scripts/stage-vendor-apps.py" unpack "$target"

echo "5. Checking the server-only secrets file"
if [ ! -f "$secrets" ]; then
    echo "   Missing $secrets. Create it from $target/docs/secrets.example.yml (see that file)."
    exit 1
fi
perms="$(stat -c '%a' "$secrets")"
case "$perms" in
    600|640|400|440) echo "   $secrets present ($perms)" ;;
    *) echo "   $secrets is mode $perms; restrict it: sudo chmod 0640 $secrets"; exit 1 ;;
esac

echo "6. Pointing $base/current at $release"
ln -sfn "$target" "$base/current"

cat <<EOF

Installed $release
Next:
  cd $base/current
  # Preview then apply (add --ask-vault-pass if /etc/splunk-lab/vault.yml is encrypted)
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml
  # Optional: deploy Universal Forwarders once UF hosts are in inventory
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --check --diff
Rollback: sudo bash install-release.sh <previous bundle>, then re-run the playbooks.
EOF
SPLUNK_EOF
chmod +x scripts/install-release.sh
```

### 1.7 Core Validation (Zero `pip` Required) & Optional Track B Testing

**Core validation (always run — Python 3 stdlib + bash only):**

```bash
cd "$STAGE"
python3 scripts/check-apps.py
python3 - <<'PY'
import glob, sys, xml.etree.ElementTree as ET
files = sorted(glob.glob("apps/**/*.xml", recursive=True))
for p in files:
    ET.parse(p)
print(f"XML OK: {len(files)} files")
PY
bash -n scripts/install-release.sh
python3 scripts/stage-vendor-apps.py check --require-pinned
```

**Optional Track B testing on MacBook (skip freely — never blocks Stage 1.8):**

```bash
# 1. Local Ansible syntax + yamllint + shellcheck (requires Homebrew + Python 3.11)
brew install python@3.11 shellcheck
python3.11 -m venv .venv
.venv/bin/pip install --quiet ansible-core==2.14.18 yamllint
ANSIBLE_HOME=/tmp/.ansible .venv/bin/ansible-galaxy collection install --force -p ./collections vendor/collections/*.tar.gz
.venv/bin/yamllint -d '{extends: relaxed, rules: {line-length: {max: 120}}}' versions.yml apps-manifest.yml inventory playbooks
shellcheck scripts/install-release.sh
for pb in playbooks/*.yml; do .venv/bin/ansible-playbook -i inventory/hosts.yml --syntax-check "$pb"; done

# 2. Optional Splunk AppInspect CLI (isolated venv — never collides with .venv)
brew install libmagic
python3 -m venv .venv-appinspect
.venv-appinspect/bin/pip install --quiet --upgrade splunk-appinspect
for d in apps/*/*; do .venv-appinspect/bin/splunk-appinspect inspect "$d" --included-tags splunk_appinspect; done
```

| `dev.splunk.com` Tool | Status | Reason |
|---|---|---|
| **Splunk AppInspect CLI** | Optional Track B above | Audits custom `org_*` apps locally; never blocks bundling |
| **Packaging Toolkit (`slim`)** | Defer | `deliver-apps.yml` syncs raw app dirs directly on Splunk Enterprise |
| **Admin Config Service (ACS)** | Exclude | Splunk Cloud SaaS only; not supported on self-managed EC2 |
| **UCC Framework** | Defer | Only needed when authoring a custom Python modular-input TA |
| **Enterprise SDK for Python** | Defer (Stage 8) | Optional later for scripted REST/KVStore checks |

### 1.8 Build the Offline Release Bundle (No `git` Repo Required)

```bash
cd "$STAGE"

# Verify all mandatory versions.yml pins are filled and match vendor/splunk/ (plus optional vendor/otel/)
empty="$(grep -E '^[a-z_]+: ""' versions.yml | grep -vE '(_url:|^otel_collector_)' | cut -d: -f1 | tr '\n' ' ' || true)"
[ -z "$empty" ] || { echo "Unpinned in versions.yml: $empty"; exit 1; }
python3 - <<'PY'
import hashlib, re, sys
from pathlib import Path
txt = Path("versions.yml").read_text()
val = lambda k: (re.search(rf'^{k}:\s*"?([^"#\n]*)"?', txt, re.M).group(1).strip())
for k in ("splunk_package", "uf_linux_package", "uf_windows_package", "uf_macos_package"):
    p = Path("vendor/splunk") / val(k)
    assert p.is_file(), f"Missing {p}"
    got = hashlib.sha256(p.read_bytes()).hexdigest()
    exp = val(f"{k}_sha256")
    assert got == exp, f"SHA256 mismatch for {p}: {got} != {exp}"
    print(f"OK  {p}")
otel_rpm = val("otel_collector_rpm")
otel_ver = val("otel_collector_version")
otel_sha = val("otel_collector_rpm_sha256")
if otel_rpm or otel_ver or otel_sha:
    assert otel_rpm and otel_ver and otel_sha, "Set all 3 otel_collector_{version,rpm,rpm_sha256} or leave all blank"
    p = Path("vendor/otel") / otel_rpm
    assert p.is_file(), f"Missing {p}"
    got = hashlib.sha256(p.read_bytes()).hexdigest()
    assert got == otel_sha, f"SHA256 mismatch for {p}: {got} != {otel_sha}"
    print(f"OK  {p} (v{otel_ver})")
else:
    print("SKIP vendor/otel (optional; left blank)")
PY

# Assemble dist/<release>.tar.gz + .sha256 + install-release.sh
RELEASE="splunk-lab-$(date -u +%Y%m%d)"
OUT="dist/$RELEASE"
rm -rf "$OUT" "dist/$RELEASE.tar.gz" "dist/$RELEASE.tar.gz.sha256"
mkdir -p "$OUT"

for item in ansible.cfg versions.yml apps-manifest.yml apps bootstrap collections/requirements.yml \
            collections/SHA256SUMS deployment-server inventory playbooks scripts; do
  parent="$(dirname "$item")"
  [ "$parent" = "." ] || mkdir -p "$OUT/$parent"
  cp -R "$item" "$OUT/$item"
done
rm -rf "$OUT/scripts/__pycache__"

mkdir -p "$OUT/vendor/splunk" "$OUT/vendor/apps" "$OUT/vendor/otel" "$OUT/vendor/ansible" "$OUT/vendor/collections"
cp -R vendor/splunk/. "$OUT/vendor/splunk/"
[ -n "$(ls -A vendor/apps 2>/dev/null || true)" ] && cp -R vendor/apps/. "$OUT/vendor/apps/"
[ -n "$(ls -A vendor/otel 2>/dev/null || true)" ] && cp -R vendor/otel/. "$OUT/vendor/otel/"
cp vendor/ansible/*.tar "$OUT/vendor/ansible/"
cp -R vendor/collections/. "$OUT/vendor/collections/"
cp scripts/install-release.sh dist/install-release.sh

(
  cd "$OUT"
  find . -type f ! -name SHA256SUMS | LC_ALL=C sort | while IFS= read -r f; do shasum -a 256 "$f"; done > SHA256SUMS
)
printf 'release: %s\nbuilt_utc: %s\n' "$RELEASE" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$OUT/RELEASE"
tar -C dist -czf "dist/$RELEASE.tar.gz" "$RELEASE"
(cd dist && shasum -a 256 "$RELEASE.tar.gz" > "$RELEASE.tar.gz.sha256")
ls -lh "dist/$RELEASE.tar.gz" "dist/$RELEASE.tar.gz.sha256" dist/install-release.sh
```

---

## Stage 2 — Transfer to AWS S3

Move these three files from `$STAGE/dist/` through your approved transfer process into `s3://<bucket>/releases/`:
- `splunk-lab-<YYYYMMDD>.tar.gz`
- `splunk-lab-<YYYYMMDD>.tar.gz.sha256`
- `install-release.sh` *(first release only)*

---

## Stage 3 — RHEL 9 Ansible Controller Setup (Offline AWS)

Run on the **RHEL 9 management server** inside the VPC.

### 3.1 Install Controller Packages & Verify Network/SSH

```bash
sudo dnf install -y ansible-core rsync
ansible --version   # confirm major.minor matches 2.14.x (collections work on >=2.14)

# Verify SSH + passwordless sudo to all 6 Splunk EC2s (replace hostnames with real AWS DNS/IPs)
for h in mgmt01 cm01 idx01 idx02 sh01 hf01; do
  ssh -o BatchMode=yes ec2-user@"$h" 'hostname && sudo id -u'
done
```

Required AWS EC2 sizing & Security Group ports before continuing:
- **Search Head (`sh01`) sizing:** Provision **`8–16 vCPU / 16–32 GB RAM`** upfront so IT Essentials Work + Content Packs coexist comfortably with `Splunk_SA_CIM` and `Splunk_Security_Essentials` without requiring a later EC2 stop/resize window.
- **Security Group ports:** `22` (mgmt→all), `8000` (users + `hf01` OTel probe→`sh01`,`mgmt01`), `8088` (future VPC K8s nodes / OTel collectors→`hf01` HEC), `8089` (all nodes+UFs+mgmt→all Splunk), `9997` (`hf01`+UFs+non-indexers→`idx*`), `9887` (`idx*`↔`idx*`), `8191` (`sh*`↔`sh*`), `443` (`hf01`→S3/SQS/STS VPC endpoints & Tenable; mgmt + `sh01`→Red Hat repos; mgmt→S3).

### 3.2 Pull Bundle from S3

```bash
mkdir -p ~/releases && cd ~/releases
RELEASE="splunk-lab-<YYYYMMDD>"
aws s3 cp "s3://<bucket>/releases/$RELEASE.tar.gz" .
aws s3 cp "s3://<bucket>/releases/$RELEASE.tar.gz.sha256" .
aws s3 cp "s3://<bucket>/releases/install-release.sh" .
```

### 3.3 Create Server-Only Secrets, Real AWS Inventory & Overrides (`/etc/splunk-lab/`)

*(Never staged on the MacBook — created once on the RHEL 9 controller.)*

```bash
sudo install -d -m 0750 -o root -g wheel /etc/splunk-lab/inventory/group_vars/all

# 1. Secrets file (generate a fresh UUID for vault_hec_otel_token, replace every CHANGE_ME, then encrypt)
uuidgen | tr '[:upper:]' '[:lower:]'
sudo tee /etc/splunk-lab/vault.yml >/dev/null <<'EOF'
vault_splunk_admin_password: "CHANGE_ME"
vault_idxc_pass4symmkey: "CHANGE_ME"
vault_ds_pass4symmkey: "CHANGE_ME"
vault_hec_otel_token: "CHANGE_ME"
vault_shc_pass4symmkey: "CHANGE_ME"
EOF
sudo vi /etc/splunk-lab/vault.yml
sudo ansible-vault encrypt /etc/splunk-lab/vault.yml
sudo chown root:wheel /etc/splunk-lab/vault.yml && sudo chmod 0640 /etc/splunk-lab/vault.yml

# 2. Real AWS inventory (replace *.aws.internal with real private DNS/IPs; KEEP 'full' and 'uf' groups!)
sudo tee /etc/splunk-lab/inventory/hosts.yml >/dev/null <<'EOF'
---
all:
  vars:
    ansible_user: ec2-user
  children:
    management_server:
      hosts:
        localhost:
          ansible_connection: local
    license_manager:
      hosts:
        mgmt01.aws.internal:
    deployment_server:
      hosts:
        mgmt01.aws.internal:
    cluster_manager:
      hosts:
        cm01.aws.internal:
    indexers:
      hosts:
        idx01.aws.internal:
        idx02.aws.internal:
    shc_deployer:
      hosts: {}
    search_heads:
      hosts:
        sh01.aws.internal:
    heavy_forwarders:
      hosts:
        hf01.aws.internal:
    uf_linux:
      hosts: {}
    uf_windows:
      hosts: {}
    uf_macos:
      hosts: {}
    uf:
      children:
        uf_linux:
    universal_forwarders:
      children:
        uf_linux:
        uf_windows:
        uf_macos:
    splunk_enterprise:
      children:
        license_manager:
        cluster_manager:
        indexers:
        shc_deployer:
        search_heads:
        deployment_server:
        heavy_forwarders:
    full:
      children:
        splunk_enterprise:
EOF
sudo vi /etc/splunk-lab/inventory/hosts.yml

# 3. AWS environment overrides & central OTel synthetic / TLS expiry probe targets
sudo tee /etc/splunk-lab/inventory/group_vars/all/env.yml >/dev/null <<'EOF'
---
use_tuned_thp: true
# splunk_db_path: /data/splunk
# splunk_lm_license_group: Enterprise

# Uncomment and customize when otel_collector_rpm is pinned (probes both VPC services & Splunk TLS ports):
# otel_http_check_targets:
#   - endpoint: "https://sh01.aws.internal:8000/en-US/account/login"
#     method: GET
#     insecure_skip_verify: true
#   - endpoint: "https://mgmt01.aws.internal:8000/en-US/account/login"
#     method: GET
#     insecure_skip_verify: true
#   - endpoint: "https://internal-app.aws.internal/healthz"
#     method: GET
#     insecure_skip_verify: true
# otel_tls_check_targets:
#   - endpoint: "mgmt01.aws.internal:8089"
#     insecure_skip_verify: true
#   - endpoint: "cm01.aws.internal:8089"
#     insecure_skip_verify: true
#   - endpoint: "idx01.aws.internal:8089"
#     insecure_skip_verify: true
#   - endpoint: "idx02.aws.internal:8089"
#     insecure_skip_verify: true
#   - endpoint: "sh01.aws.internal:8089"
#     insecure_skip_verify: true
#   - endpoint: "hf01.aws.internal:8088"
#     insecure_skip_verify: true
EOF
```

### 3.4 Install the Release Offline

```bash
cd ~/releases
sudo bash install-release.sh "$RELEASE.tar.gz"
# Verifies SHA-256s, unpacks role + collections + Splunkbase apps (stripping local/),
# checks /etc/splunk-lab/vault.yml perms, and points /opt/splunk-lab/current at the release.
```

---

## Stage 4 — Tier-by-Tier Splunk Deployment & Verification

Run from `/opt/splunk-lab/current`. Define a shortcut for brevity:

```bash
cd /opt/splunk-lab/current
INV="-i /etc/splunk-lab/inventory/hosts.yml --ask-vault-pass"
```

> **One-shot option:** `ansible-playbook $INV playbooks/site.yml` runs all tiers below automatically in dependency order. For first-time bringup, run tier-by-tier with `--tags` and verify each checkpoint:

### 4.1 Preflight & OS Prerequisites (`rsync` on all 6 Enterprise nodes)

```bash
ansible-playbook $INV playbooks/site.yml --tags preflight,prereqs
```

### 4.2 Tier 1 — License Manager (`mgmt01`)

Installs Splunk Enterprise, enables `Splunkd` systemd boot-start, configures `[general] pass4SymmKey`, disables THP (`full` group).

```bash
ansible-playbook $INV playbooks/site.yml --tags lm --check --diff
ansible-playbook $INV playbooks/site.yml --tags lm

# Verify on mgmt01:
ssh ec2-user@mgmt01.aws.internal 'sudo -u splunk /opt/splunk/bin/splunk status && ss -tlnp | grep 8089'
```

### 4.3 Tier 2 — Cluster Manager (`cm01`)

Installs Splunk Enterprise, peers to LM (`mgmt01`), enables `[clustering] mode = manager`, `RF=2 / SF=2`.

```bash
ansible-playbook $INV playbooks/site.yml --tags cm --check --diff
ansible-playbook $INV playbooks/site.yml --tags cm

# Verify on cm01:
ssh ec2-user@cm01.aws.internal 'sudo -u splunk /opt/splunk/bin/splunk btool server list clustering'
```

### 4.4 Tier 3 — Indexer Cluster (`idx01`, `idx02`, rolling `serial: 1`)

Installs Splunk Enterprise on each indexer, peers to LM, joins CM (`mode = peer`, replication port `9887`).

```bash
ansible-playbook $INV playbooks/site.yml --tags idx --check --diff
ansible-playbook $INV playbooks/site.yml --tags idx

# Verify cluster health on cm01 (both peers Up, RF=2 & SF=2 met):
ssh ec2-user@cm01.aws.internal 'sudo -u splunk /opt/splunk/bin/splunk show cluster-status'
# Verify THP disabled on indexers:
ssh ec2-user@idx01.aws.internal 'cat /sys/kernel/mm/transparent_hugepage/enabled'
```

### 4.5 Tier 4 — Search Head (`sh01`) *(or SHC `shc_deployer` + 3 SHs if populated)*

Installs OpenJDK 17 (`java-17-openjdk-headless` via `dnf` for IT Essentials Work), installs Splunk Enterprise, peers to LM, links to Indexer Cluster (`mode = searchhead`).

```bash
ansible-playbook $INV playbooks/site.yml --tags shc_deployer,sh --check --diff
ansible-playbook $INV playbooks/site.yml --tags shc_deployer,sh

# Verify OpenJDK + search head linked to IDXC on sh01:
ssh ec2-user@sh01.aws.internal 'java -version && sudo -u splunk /opt/splunk/bin/splunk show cluster-status'
```

### 4.6 Tier 5 — Deployment Server (`mgmt01` or dedicated `ds01`)

Configures matching `[deployment] pass4SymmKey` on the Deployment Server.

```bash
ansible-playbook $INV playbooks/site.yml --tags ds
```

### 4.7 Tier 6 — Heavy Forwarder (`hf01`)

Installs Splunk Enterprise, registers as `clientName = heavy_forwarder` against DS, sets `[indexAndForward] index = false`.

```bash
ansible-playbook $INV playbooks/site.yml --tags hf --check --diff
ansible-playbook $INV playbooks/site.yml --tags hf

# Verify hf01 phoned home to DS (mgmt01):
ssh ec2-user@mgmt01.aws.internal 'sudo -u splunk /opt/splunk/bin/splunk list deploy-clients'
```

### 4.8 Tier 7 — Monitoring Console Peering (`mgmt01`)

Links `mgmt01` to IDXC, adds non-indexer Enterprise peers (`cm01`, `sh01`, `hf01`), enables `mc_auto_config = enabled`.

```bash
ansible-playbook $INV playbooks/site.yml --tags mc

# Verify MC peers on mgmt01:
ssh ec2-user@mgmt01.aws.internal 'sudo -u splunk /opt/splunk/bin/splunk list search-server'
```

### 4.9 Tier 8 — Deliver Apps, Open Indexer Port `9997` / HF HEC `8088` & Push Cluster Bundles

Delivers `org_offline_baseline`, `org_enterprise_forward_outputs` (`_internal`/`_audit` forwarding), `manager-apps` (`org_all_indexer_base` `[splunktcp://9997]` + `org_all_indexes` incl. `itsi_im_metrics`/`k8s_logs`/`itsi_*` + `Splunk_TA_windows`/`Splunk_TA_nix` → `apply cluster-bundle`), `shcluster-apps` (dashboards + CIM + `lookup_editor` + SSE + ITE Work + Content Packs + TAs), and `deployment-apps` (dynamic `outputs.conf` + vaulted `org_hf_hec_inputs` `:8088` + `serverclass.conf` → `reload deploy-server`).

```bash
ansible-playbook $INV playbooks/deliver-apps.yml --check --diff
ansible-playbook $INV playbooks/deliver-apps.yml
```

### 4.10 Tier 9 — Optional Central OpenTelemetry Synthetic & TLS Expiry Probe (`hf01`)

*(Automatically skipped if `otel_collector_rpm` was left blank in `versions.yml`.)* Installs the bundled `splunk-otel-collector` `.rpm` offline on `hf01` and starts `http_check` + `tls_check` probes shipping metrics into `https://127.0.0.1:8088/services/collector` → `itsi_im_metrics`.

```bash
ansible-playbook $INV playbooks/site.yml --tags otel
```

### 4.11 Full Stack Smoke Verification

```bash
ansible-playbook $INV playbooks/verify.yml
# Confirms: splunkd & :8089 on all 6 nodes, IDXC RF/SF + bundle status on cm01,
# :9997 listening on idx01-idx02, DS clients on mgmt01, :8088 HEC + optional OTel service on hf01,
# and hf01 -> idx*:9997 TCP reachability.
```

---

## Stage 5 — Universal Forwarder Rollout (~100 Endpoints)

1. Add hosts under `uf_linux`, `uf_windows` (with `ansible_connection: winrm`, `ansible_winrm_transport: ntlm`), and `uf_macos` in `/etc/splunk-lab/inventory/hosts.yml`.
2. Preview and deploy (installs pinned packages from `/opt/splunk-lab/current/vendor/splunk/` — endpoints never need S3, and no second OTel agent is needed on EC2 hosts):

```bash
cd /opt/splunk-lab/current
ansible-playbook $INV playbooks/forwarders.yml --check --diff
ansible-playbook $INV playbooks/forwarders.yml

# Verify every UF appears on Deployment Server (mgmt01):
ssh ec2-user@mgmt01.aws.internal 'sudo -u splunk /opt/splunk/bin/splunk list deploy-clients | grep -E "hostname|clientName|applications|Total"'
```

3. Verify live ingestion on `sh01` (`https://sh01.aws.internal:8000` → **Splunk Lab Operations** → **Splunk Lab Overview** & **Splunk Infrastructure Health**):
   - `index=os_linux | stats count by host`
   - `index=os_windows | stats count by host`
   - `index=_internal | stats count by host` *(confirms all 6 Enterprise nodes forward `_internal`)*
   - `| mstats count WHERE index=itsi_im_metrics BY metric_name` *(confirms OTel `httpcheck.*`/`tlscheck.*` and TA host metrics)*

---

## Stage 6 — Post-Deploy Configuration (AWS-Only — Cannot Be Staged on MacBook)

| Component | Where | Action |
|---|---|---|
| **AWS Ingestion (`Splunk_TA_aws`)** | AWS + MacBook re-bundle | Attach IAM Instance Profile (`sqs:*`, `s3:GetObject/ListBucket`, `kms:Decrypt`) to `hf01` + S3/SQS/STS VPC endpoints; set real SQS URLs & `disabled = 0` in `apps/deployment-apps/org_aws_inputs/default/inputs.conf` → re-bundle → `deliver-apps.yml` |
| **Tenable Ingestion (`TA-tenable`)** | `hf01` UI + MacBook re-bundle | Configure `tenable_lab_account` API keys in `TA-tenable` on `hf01` (never put API keys in MacBook bundle); set `disabled = 0` in `org_tenable_inputs/default/inputs.conf` → re-bundle → `deliver-apps.yml` |
| **EC2 Host Metrics (`Splunk_TA_nix` / `Splunk_TA_windows`)** | MacBook re-bundle | Once `Splunk_TA_nix` & `Splunk_TA_windows` are active in `apps-manifest.yml` & `serverclass.conf`, set `disabled = 0` on the metric stanzas in `org_linux_os_inputs` and `org_windows_base_inputs` → re-bundle → `deliver-apps.yml` (routes host metrics to `itsi_im_metrics`) |
| **Enterprise & Splunk TLS Expiry / Uptime Probes** | RHEL 9 controller | Populate `otel_http_check_targets` (VPC apps + `sh01:8000`, `mgmt01:8000`) and `otel_tls_check_targets` (VPC TLS ports + Splunk `:8089`/`:8088`) in `/etc/splunk-lab/inventory/group_vars/all/env.yml`, then run `ansible-playbook $INV playbooks/site.yml --tags otel` |
| **IT Essentials Work & Content Packs** | `sh01` UI | Open **IT Essentials Work** → **Configuration → Data Integrations / Content Library** → enable Unix/Linux & Windows Content Packs (reads directly from `itsi_im_metrics` + `os_linux`/`os_windows`) |
| **CIM Indexing Scope (`Splunk_SA_CIM`)** | `sh01` UI | Apps → Manage Apps → Splunk Common Information Model → Set up → constrain `cim_*_indexes` macros to `os_linux, os_windows, aws_cloudtrail, aws_s3, tenable, assets`; enable Data Model Acceleration selectively |
| **Unified Asset KVStore (`org_asset_management`)** | MacBook re-bundle | Once OS/AWS/Tenable data flows, set `disabled = 0` in `apps/shcluster-apps/org_asset_management/default/savedsearches.conf` → re-bundle → `deliver-apps.yml` |
| **Enterprise License** | RHEL 9 controller | Place `.lic` file in role `files/`, set `splunk_lm_license_group: Enterprise` + `splunk_license_file` in `/etc/splunk-lab/inventory/group_vars/all/env.yml`, run `ansible-playbook $INV playbooks/site.yml --tags lm` |

---

## Stage 7 — Future VPC Kubernetes Onboarding (`signalfx/splunk-otel-collector-chart`)

When Kubernetes workload clusters enter the isolated VPC, Splunk Enterprise stays on the 6 RHEL 9 EC2s above and Kubernetes ships container logs (`k8s_logs`) and cluster/node/pod metrics (`itsi_im_metrics`) straight to `hf01:8088`:

1. **On your internet MacBook**, pull the pinned Helm chart and mirror the collector container image for ECR import:
   ```bash
   helm repo add splunk-otel-collector-chart https://signalfx.github.io/splunk-otel-collector-chart
   helm repo update
   helm pull splunk-otel-collector-chart/splunk-otel-collector
   ```
2. **Inside the isolated VPC**, push the collector image to private AWS ECR, ensure Security Groups allow the K8s node CIDR → `hf01:8088`, and deploy offline with `helm`:
   ```yaml
   # values-vpc-k8s.yaml (pass the same vault_hec_otel_token configured on hf01:8088)
   clusterName: "vpc-k8s-01"
   image:
     otelcol:
       repository: "<account>.dkr.ecr.<region>.amazonaws.com/splunk-otel-collector"
       tag: "<pinned-app-version>"
   splunkPlatform:
     endpoint: "https://hf01.aws.internal:8088/services/collector"
     token: "<vault_hec_otel_token>"
     index: "k8s_logs"
     metricsIndex: "itsi_im_metrics"
     metricsEnabled: true
     logsEnabled: true
     insecureSkipVerify: true
   logsEngine: "otel"
   ```
   ```bash
   helm upgrade --install splunk-otel ./splunk-otel-collector-<chart-ver>.tgz \
     --namespace splunk-otel --create-namespace -f values-vpc-k8s.yaml
   ```
