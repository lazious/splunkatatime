Upgrade the current project files (`playbooks/`, `apps/`, `deployment-server/`, `docs/`, `scripts/`) and keep `MACBOOK_CLI_SETUP.md` (including all embedded heredocs) 100% synchronized to move the deployment from a basic Day 1 bring-up to a standardized, production-ready Splunk architecture covering TLS forwarding, auth/RBAC, EC2 disk/storage & Indexer HA, reliable ingestion & TA parsing, CIM compliance, reusable knowledge objects, and search performance.

Use the project's purpose-based naming throughout (`/opt/splunk-deploy`, `/etc/splunk-deploy`, `/var/cache/splunk-packages`, `splunk_secrets_file`, `splunk-release-<date>.tar.gz`).

---

### 1. Self-Signed Internal-CA TLS for Forwarder → Indexer (`:9997`) via Deployment Server
Simplify initial TLS deployment using a self-signed internal Root CA that graduates cleanly to enterprise PKI / AWS Private CA later with zero structural redesign:
- Add a controller-side certificate bootstrap task/script (Stage 3/4, storing private keys **only** under `/etc/splunk-deploy/certs/` on the RHEL 9 controller—never bundled from the MacBook) that idempotently generates an internal Root CA (`cacert.pem`) and signs an indexer server cert (with SANs for `idx01`, `idx02`, `idx03`) using `openssl` (SHA-256 / RSA 2048+ or ECDSA P-256, FIPS 140-3 compliant).
- **Indexers (`apps/manager-apps/org_all_indexer_base/default/inputs.conf` + `deliver-apps.yml`):** Configure `[splunktcp-ssl://9997]` (`disabled = 0`) and `[SSL]` (`serverCert`, `sslVersions = tls1.2`, FIPS-compliant `cipherSuite`, `requireClientCert = false` initially).
- **All Forwarders via Deployment Server (`apps/deployment-apps/org_all_forwarder_outputs/` + `outputs.conf.j2` + `enterprise-outputs.conf.j2`):** Stage **only the public `cacert.pem`** into `org_all_forwarder_outputs/auth/cacert.pem` (and `org_enterprise_forward_outputs/auth/cacert.pem` for non-indexer Enterprise nodes), and configure `useSSL = true`, `sslRootCAPath`, `sslVerifyServerCert = true`, and `useClientSSLCompression = true` (controlled by a variable such as `splunk_tls_9997_enabled: true` so it can be toggled or swapped to enterprise PKI certs on Day 2 simply by replacing the cert files).

---

### 2. Auth, RBAC & Splunk Security Baseline (File-Driven, Local `admin` Break-Glass Preserved)
Configure auth, RBAC, and Splunk STIG baseline declaratively in `.conf` files so no Web UI setup is needed for initial hardening and Day 2 SSO/LDAP activation is uncomment-only:
- **Create `apps/all-servers/org_security_baseline/`** (deployed to every Splunk Enterprise node):
  - `default/web.conf`: `enableSplunkWebSSL = true`, `sslVersions = tls1.2`, `tools.sessions.timeout = 15`, `x_frame_options_sameorigin = true`, `enable_autocomplete_login = false`, `minify_js = true`, and a `login_content` warning banner placeholder.
  - `default/authentication.conf`: Active `[splunk_auth]` password & lockout policy (`minPasswordLength = 15`, complexity requirements, `lockoutAttempts = 3`, `lockoutThresholdMins = 15`, `lockoutDuration = 900`, `passwordHistoryCount = 5`) plus **commented-out Day 2 SAML and LDAP stanzas** (`[authentication]`, `[roleMap_SAML]`, `[roleMap_LDAP]`). Document in Stage 6 that the local seeded `admin` account remains persistently available as break-glass via `/en-US/account/login?loginType=Splunk` and `:8089`.
- **Create `apps/shcluster-apps/org_rbac_base/`** (deployed to Search Head / SHC, and also applied to Monitoring Console `mgmt01` so RBAC is consistent across management UIs):
  - `default/authorize.conf`: Define least-privilege roles active from Day 1 (ready for Day 2 IdP group mapping) with explicit `srchIndexesAllowed` and `srchIndexesDefault` (no wildcard `*`) and explicit `srchJobsQuota`, `srchDiskQuota`, and `srchMaxTime` limits:
    - `role_org_splunk_admin`
    - `role_org_sec_analyst` (`os_linux`, `os_windows`, `aws_cloudtrail`, `aws_s3`, `tenable`, `assets`, `k8s_logs`)
    - `role_org_ops_engineer` (`os_linux`, `os_windows`, `k8s_logs`, `itsi_*`, `assets`)
    - `role_org_readonly` (dashboard/report viewing only, tight quotas)

---

### 3. EC2 Storage Layout, Volume Automation, Indexer HA & Index Management
Build storage and indexer HA correctly from Day 1:
- **3-Indexer HA Default:** Update `docs/inventory.example.yml`, `docs/env.example.yml`, and `MACBOOK_CLI_SETUP.md` (Stage 3/4) to standardize on **3 indexers (`idx01`, `idx02`, `idx03`)** with `RF=2 / SF=2` so rolling RHEL patching never degrades replication factor.
- **EC2 EBS Specification & Ansible Disk Automation:**
  - Document exact per-tier EC2 EBS sizing in `MACBOOK_CLI_SETUP.md` (separate root `gp3` 80–100 GB for STIG OS partitions + dedicated data `gp3` EBS mounted at `/data/splunk` with `xfs`: Indexers 500 GB–2 TB @ 3,000–6,000 IOPS; Search Head 150–300 GB @ 3,000+ IOPS for KVStore/dispatch/DMA; Heavy Forwarder 50–100 GB for persistent queues; CM/LM optional 50 GB).
  - Add guarded disk-prep tasks in `playbooks/site.yml` Play 0 (`prereqs`): when `splunk_data_device` (e.g., `/dev/nvme1n1`) is defined in `host_vars`/`env.yml`, idempotently format as `xfs` (`community.general.filesystem`), mount persistently in `/etc/fstab` at `{{ splunk_db_path }}` (`/data/splunk`) with `defaults,noatime,nodev,nosuid` (`ansible.posix.mount`), chown `splunk:splunk` (`0750`), and run `restorecon`.
  - Add a **fail-safe preflight check**: whenever `splunk_db_path != '/opt/splunk/var/lib/splunk'`, assert that `{{ splunk_db_path }}` is an actual mounted filesystem (`ansible_mounts`) so Ansible refuses to silently write Splunk buckets onto the root OS disk.
  - Also document the Day 1 option for a vaulted shared `splunk.secret` (`splunk_configure_secret: true` + `splunk_secret_content` in `/etc/splunk-deploy/vault.yml`) in `docs/secrets.example.yml` and `docs/env.example.yml`.
- **Production Index Management (`apps/manager-apps/org_all_indexes/default/indexes.conf`):**
  - Define `[volume:primary]` pointing to `$SPLUNK_DB` with `maxVolumeDataSizeMB` (e.g., 80–85% of `/data/splunk` capacity, documented for sizing adjustment per EBS size) so the combined footprint of all indexes can never fill the disk to 100%.
  - Configure `[default]` with `repFactor = auto`, `enableDataIntegrityControl = true` (SHA-256 bucket integrity verification), and `tsidxWritingLevel = 4`.
  - Point every index's `homePath` and `coldPath` to `volume:primary/<index>/db` and `volume:primary/<index>/colddb` (keeping `thawedPath = $SPLUNK_DB/<index>/thaweddb`), set `maxDataSize = auto_high_volume` on high-ingest indexes (`os_windows`, `aws_cloudtrail`, `k8s_logs`, `itsi_im_metrics`) and `auto` on standard indexes, and preserve `datatype = metric` on `itsi_im_metrics` and `itsi_summary_metrics`.

---

### 4. Reliable Ingestion, Routing, TA Pipeline Placement & Event Parsing Quality
Ensure our staged TAs (`Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows`, `Splunk_TA_nix`, `tenable_app_for_splunk`, `Splunk_SA_CIM`, `Splunk_Security_Essentials`) collect, parse, route, and enrich cleanly:
- **Enable Pinned TAs in `deployment-server/serverclass.conf`:** Uncomment `Splunk_TA_aws`, `Splunk_TA_nix`, and `Splunk_TA_windows` alongside `TA-tenable` (safe because TA and companion metric/API inputs default to `disabled = 1`).
- **Forwarding, Load Balancing & Backpressure:**
  - In `outputs.conf.j2` / `enterprise-outputs.conf.j2` / `org_all_forwarder_outputs`: add `autoLBFrequency = 30`, `forceTimebasedAutoLB = true`, `useACK = true`, and `maxQueueSize = 50MB`.
  - Add `EVENT_BREAKER_ENABLE = true` + safe `EVENT_BREAKER = ([\r\n]+)` defaults (via `org_all_forwarder_outputs/default/props.conf` or companion UF input apps) so `forceTimebasedAutoLB = true` switches indexers cleanly **only** at event boundaries and never splits multi-line events.
  - Add `limits.conf` throughput tuning: `[thruput] maxKBps = 2048` for Universal Forwarders (avoiding Splunk's legacy `256 KBps` cap that silently delays/drops Windows Event Logs) and a separate HF override (`org_hf_hec_inputs/default/limits.conf` or `org_hf_base`) setting `[thruput] maxKBps = 0` (unlimited) on `hf01`.
  - Add `persistentQueueSize = 5GB` on `hf01` HEC/modular input stanzas (`org_hf_hec_inputs`, `org_aws_inputs`, `org_tenable_inputs`) so events spool to `/data/splunk` instead of dropping during indexer maintenance.
- **Explicit Index-Time Parsing Guardrails (Timestamps, Event Boundaries & Line Breaking):**
  - Document the exact 3-tier TA responsibility matrix in `MACBOOK_CLI_SETUP.md` (Collection: UFs + `hf01`; Index-Time Parsing: Indexers `manager-apps` for UF data, `hf01` `deployment-apps` for HF/HEC data; Search-Time Extraction & CIM Enrichment: Search Head `shcluster-apps`).
  - Create **`apps/manager-apps/org_parsing_overrides/`** (for UF/indexer-parsed custom or generic inputs like `syslog`, `linux_secure`, and placeholder custom sourcetypes) and **`apps/deployment-apps/org_hf_parsing_overrides/`** (deployed to `heavy_forwarders` for HF-parsed custom inputs like `aws:s3:custom` and `k8s_logs`) defining Splunk's explicit index-time parsing settings (`SHOULD_LINEMERGE`, `LINE_BREAKER`, `TIME_PREFIX`, `TIME_FORMAT`, `MAX_TIMESTAMP_LOOKAHEAD`, `TRUNCATE`, `TZ`) so custom/non-TA streams never fall back to expensive heuristic timestamp guessing or bad line breaks—while leaving official TA sourcetypes (`XmlWinEventLog:*`, `aws:cloudtrail`, `tenable:*`) untouched so vendor TA `props.conf`/`transforms.conf` remain authoritative.

---

### 5. CIM Compliance, Cross-Vendor Interoperability, Data Models, Knowledge Objects & Search Performance
Build standardized analytical and search-performance layers on the Search Head (`apps/shcluster-apps/`):
- **CIM Compliance & Scoped Data Models — Create `apps/shcluster-apps/org_cim_config/`:**
  - `metadata/default.meta`: `export = system` so CIM scoping macros are globally shared across `Splunk_Security_Essentials`, `tenable_app_for_splunk`, `org_search_base`, and ITE Work.
  - `default/macros.conf`: Explicitly scope CIM index macros to our exact indexes (eliminating `index=*` scans):
    - `cim_Authentication_indexes` → `(index=os_linux OR index=os_windows OR index=aws_cloudtrail)`
    - `cim_Change_indexes` → `(index=aws_cloudtrail OR index=os_windows OR index=os_linux)`
    - `cim_Endpoint_indexes` → `(index=os_linux OR index=os_windows)`
    - `cim_Vulnerabilities_indexes` → `(index=tenable)`
    - `cim_Inventory_indexes` → `(index=assets OR index=os_linux OR index=os_windows OR index=tenable)`
    - `cim_Compute_Inventory_indexes` → `(index=assets OR index=os_linux OR index=os_windows)`
  - `default/datamodels.conf`: Pre-configure selective, bounded Data Model Acceleration stanzas for `Authentication`, `Change`, `Endpoint`, and `Vulnerabilities` (`acceleration = false` initially so empty Day 1 indexes waste zero CPU, with bounded `acceleration.earliest_time = -7d`, `acceleration.max_time = 300`, `acceleration.hunk.dfs_block_size` omitted, and staggered `acceleration.cron_schedule` offsets ready to flip `acceleration = true` in Stage 6 once data is validated).
- **Cross-Vendor Data Interoperability & Reusable Knowledge Objects — Create `apps/shcluster-apps/org_analytics_common/`:**
  - `metadata/default.meta`: `export = system` (document KO governance: only `org_analytics_common` and `org_cim_config` export globally; all other apps keep private KOs scoped locally; prefix custom KOs with `org_`).
  - `default/macros.conf`: Reusable cross-vendor analytical components shared by all dashboards/detections:
    - `org_normalize_host(1)` (normalizes FQDNs/uppercase hostnames across Windows, Linux, AWS, and Tenable to a canonical lowercase short hostname for joins)
    - `org_enrich_asset(1)` (enriches any event stream via `unified_assets_lookup` with owner, environment, criticality, OS, and cloud account)
    - `org_prod_indexes` (explicit list of active production event indexes — no `index=*`)
    - `org_cim_field_audit(1)` (reusable audit macro checking non-null % of core CIM fields for any sourcetype)
  - `default/props.conf` & `default/eventtypes.conf` / `default/tags.conf`: Document and provide clean companion field-normalization hooks (`FIELDALIAS` / `EVAL`) ensuring canonical join fields (`dest`, `src`, `user`, `action`, `severity`, `signature`, `vendor_product`) align across `os_linux`, `os_windows`, `aws_cloudtrail`, and `tenable` without modifying vendor TA directories.
- **Search Performance & Workload Guardrails — Create `apps/shcluster-apps/org_search_performance/` (or integrate with `org_search_base` + `org_asset_management`):**
  - `default/limits.conf`: Guardrail settings for search memory (`max_mem_usage_mb`), base/max concurrent searches, subsearch caps, and DMA/summarization concurrency limits so heavy ad-hoc or scheduled searches cannot starve the cluster.
  - Update `apps/shcluster-apps/org_asset_management/default/savedsearches.conf` (and any other scheduled searches) to include `allow_skew = 5m`, `schedule_window = auto`, and staggered `cron_schedule` offsets (avoiding `:00` thundering-herd collisions).
  - Standardize dashboards and detections to use `tstats` against accelerated CIM Data Models (and `mstats` against `itsi_im_metrics`) wherever possible rather than raw event scans.
- **Data Onboarding, Parsing & CIM Verification Dashboard (`apps/shcluster-apps/org_search_base/`):**
  - Add a SimpleXML dashboard **`org_data_onboarding_health.xml`** (and add it to `default/data/ui/nav/default.xml` + Stage 6 checklist) covering 5 verification panels:
    1. Ingestion volume, host coverage & indexer balance (`idx01–idx03`) using `tstats`.
    2. Timestamp & timezone accuracy (`_indextime - _time` min/avg/p95/max lag by `index, sourcetype`).
    3. Parsing, line-breaking & truncation errors (`index=_internal (LineBreakingProcessor OR AggregatorMiningProcessor OR DateParserVerbose OR TcpInputProc) (log_level=WARN OR log_level=ERROR)`).
    4. Forwarder queue & encrypted `:9997` health (`group=queue blocked=true`, `group=tcpin_connections` checking `ssl=true`).
    5. CIM compliance & field-normalization coverage (% populated for `user`, `src`, `dest`, `action`, `signature`, `severity`, `tag` per source).

---

### 6. Validation, Tooling Alignment & Housekeeping
- Update `scripts/check-apps.py` so:
  - `[volume:*]` stanzas in `indexes.conf` are excluded from `defined_indexes` (and keep `RawConfigParser` strict syntax passing across all new `.conf` and `.meta` files).
  - Index references in `authorize.conf` (`srchIndexesAllowed` / `srchIndexesDefault`, excluding `_`-prefixed internal indexes) are also checked against `defined_indexes`.
- Remove dead comment references to `docs/STACK_SPEC.md` in `inventory/hosts.yml` and `playbooks/group_vars/all/main.yml` (point to the Stage 4 port table in `MACBOOK_CLI_SETUP.md` instead).
- Ensure every new app has `default/app.conf` and clean `RawConfigParser`-compatible syntax (no duplicate stanzas/keys), sync all heredocs in `MACBOOK_CLI_SETUP.md`, and run all available local validations (`python3 scripts/check-apps.py`, XML validation, `yamllint`, `shellcheck`, `bash -n`, and `ansible-playbook --syntax-check` if collections are installed). Report all changes and validation outcomes clearly.
