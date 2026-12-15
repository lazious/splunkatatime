# Splunk Lab — Stack Specification (Minimal Distributed)

This document is the canonical build specification for the initial **Minimal Distributed** deployment of `splunk-lab`, plus the scale-up path to add clustering later without rebuilding.

---

## 1. Initial Deployment Topology (7 EC2s + Forwarders)

| # | Role | Inventory Group(s) | Hostname Placeholder | Splunk Install | Suggested EC2 Sizing (Lab) | Notes |
|---|---|---|---|---|---|---|
| 1 | **Management Server** | `management_server` | `localhost` (RHEL 9) | None (`ansible-core` via `dnf`) | 2 vCPU / 4 GB RAM | Pulls bundles from S3, runs Ansible over SSH |
| 1 | **License Manager + Monitoring Console + Deployment Server** | `license_manager`, `deployment_server` | `mgmt01.lab.internal` | Splunk Enterprise | 4 vCPU / 8 GB RAM | Co-located lightweight management roles (~100 UFs) |
| 1 | **Cluster Manager** | `cluster_manager` | `cm01.lab.internal` | Splunk Enterprise | 4 vCPU / 8 GB RAM | Manages Indexer Cluster & pushes `manager-apps` |
| 2 | **Indexers** | `indexers` | `idx01–idx02.lab.internal` | Splunk Enterprise | 4–8 vCPU / 16 GB RAM + EBS for `$SPLUNK_DB` | Indexer Cluster (`RF = 2`, `SF = 2`) |
| 1 | **Standalone Search Head** | `search_heads` | `sh01.lab.internal` | Splunk Enterprise | 4–8 vCPU / 16 GB RAM | Connected as search head to IDXC; no SHC/Deployer yet |
| 1 | **Heavy Forwarder** | `heavy_forwarders` | `hf01.lab.internal` | Splunk Enterprise | 4–8 vCPU / 8–16 GB RAM | Runs Python modular inputs (`Splunk_TA_aws`, `TA-tenable`), forwards to `idx01–idx02:9997` |
| ~100 | **Universal Forwarders** | `universal_forwarders` | Lab endpoints (Linux/Win/macOS) | Universal Forwarder | Existing hosts | Managed by `mgmt01` (DS) |

**Totals:** **6 Splunk Enterprise EC2s + 1 RHEL Ansible Management EC2 = 7 EC2s** (plus endpoints).

---

## 2. Scale-Up Path (Add Clustering Later Without Rebuilding)

The playbooks (`playbooks/site.yml` and `playbooks/deliver-apps.yml`) are pre-wired to scale up automatically when you add hosts to inventory:

| Expansion | What You Change in Inventory | What the Playbooks Do Automatically |
|---|---|---|
| **Add 3rd Indexer** (full RF 2 resilience during node loss) | Add `idx03` under `indexers` | `site.yml` joins `idx03` to the cluster; `deliver-apps.yml` updates `outputs.conf` across forwarders |
| **Promote Standalone SH → Search Head Cluster (SHC)** | Add `dep01` under `shc_deployer` and `sh02`, `sh03` under `search_heads` | `site.yml` activates the Deployer + SHC bootstrap plays; `deliver-apps.yml` switches `apps/shcluster-apps/` from direct copy to `apply shcluster-bundle` |
| **Split Deployment Server off LM/MC** | Move `deployment_server` to a dedicated `ds01` host | `site.yml` installs Splunk on `ds01` as a license peer; `deliver-apps.yml` targets `ds01` |
| **Scale Heavy Forwarders** | Add `hf02` under `heavy_forwarders` | Split stateful API pollers (e.g., `TA-tenable`) by server class so only 1 HF polls each API; SQS-Based S3 scales across multiple HFs safely |

---

## 3. AWS & Network Prerequisites (Isolated VPC)

### Security Group Port Matrix

| Port | Protocol | Source | Destination | Purpose |
|---|---|---|---|---|
| `22` | TCP | Management Server | All Splunk Linux servers | Ansible SSH |
| `8000` | TCP | Admin / Analysts | `sh01`, `mgmt01` (MC) | Splunk Web |
| `8089` | TCP | All Splunk nodes, UFs, Mgmt Server | `mgmt01` (LM/MC/DS), `cm01`, `idx*`, `sh*`, `hf01` | Splunk management / DS phone-home / clustering |
| `9997` | TCP | `hf01`, all UFs | `idx01`, `idx02` | Splunk-to-Splunk data forwarding |
| `9887` | TCP | `idx01`, `idx02` | `idx01`, `idx02` | Indexer cluster bucket replication |
| `8191` | TCP | `sh*` | `sh*` | KVStore (and SHC KVStore replication if scaled) |
| `8100` | TCP | `sh*` | `sh*` | SHC replication port (only needed when expanding to SHC) |
| `443` | TCP | `hf01` | AWS VPC Endpoints, Tenable endpoint | AWS S3/SQS/STS APIs and Tenable API |
| `443` | TCP | Management Server | S3 VPC Endpoint + Red Hat repos | Pulling release bundles & `dnf install ansible-core` |

### Required AWS Resources for `hf01` (Heavy Forwarder)
- **VPC Endpoints** (for internet-free AWS ingestion):
  - S3 Gateway Endpoint (`com.amazonaws.<region>.s3`)
  - SQS Interface Endpoint (`com.amazonaws.<region>.sqs`)
  - STS Interface Endpoint (`com.amazonaws.<region>.sts`, if assuming cross-account IAM roles)
- **EC2 IAM Instance Profile** attached to `hf01` with least-privilege permissions:
  - `sqs:ReceiveMessage`, `sqs:DeleteMessage`, `sqs:GetQueueAttributes`, `sqs:GetQueueUrl`, `sqs:ChangeMessageVisibility`
  - `s3:GetObject`, `s3:ListBucket`
  - `kms:Decrypt` (if CloudTrail/S3 buckets use SSE-KMS)

---

## 4. App & TA Placement Matrix

Third-party Splunkbase archives are dropped into `shared-vendor/apps/` and declared in `apps-manifest.yml` (never committed unpacked into Git). Org-authored configs (`org_*`) live in Git under `apps/`.

| App / TA | Source | Heavy Forwarder (`deployment-apps`) | Universal Forwarders (`deployment-apps`) | Indexers (`manager-apps`) | Search Head (`shcluster-apps`) |
|---|---|---|---|---|---|
| `org_offline_baseline` | Git (`apps/all-servers/`) | Yes (via `all-servers`) | — | Yes (via `all-servers`) | Yes (via `all-servers`) |
| `org_all_indexer_base` | Git (`apps/manager-apps/`) | — | — | **Yes** (`splunktcp://9997`) | — |
| `org_all_indexes` | Git (`apps/manager-apps/`) | — | — | **Yes** | — |
| `org_all_forwarder_outputs` | Git (`apps/deployment-apps/`, templated) | **Yes** | **Yes** | — | — |
| `org_linux_os_inputs` | Git (`apps/deployment-apps/`) | — | Linux UFs | — | — |
| `Splunk_TA_nix` | Drop-in (`apps-manifest.yml`) | — | Linux UFs | **Yes** (index-time) | **Yes** (search-time) |
| `org_windows_base_inputs` | Git (`apps/deployment-apps/`) | — | Windows UFs | — | — |
| `Splunk_TA_windows` | Drop-in (`apps-manifest.yml`) | — | Windows UFs | **Yes** (index-time) | **Yes** (search-time) |
| `Splunk_TA_aws` | Drop-in (`apps-manifest.yml`) | **Yes** | — | — | **Yes** (search-time) |
| `org_aws_inputs` | Git (`apps/deployment-apps/`) | **Yes** | — | — | — |
| `TA-tenable` | Drop-in (`apps-manifest.yml`) | **Yes** | — | — | **Yes** (search-time) |
| `org_tenable_inputs` | Git (`apps/deployment-apps/`) | **Yes** | — | — | — |
| `Splunk_SA_CIM` / `lookup_editor` / `Splunk_Security_Essentials` | Drop-in (`apps-manifest.yml`) | — | — | — | **Yes** (official SH apps) |
| `org_asset_management` | Git (`apps/shcluster-apps/`) | — | — | — | **Yes** (KVStore + searches + UI) |
| `org_search_base` | Git (`apps/shcluster-apps/`) | — | — | — | **Yes** (Lab Overview + Infra Health + TA Tracking) |
