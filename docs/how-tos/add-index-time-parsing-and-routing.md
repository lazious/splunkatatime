# How-To: Add Index-Time Parsing, Filtering, or Masking

Configure index-time `props.conf` and `transforms.conf` rules—such as custom line breaking, timestamp extraction, dropping noisy events (`nullQueue`), or masking sensitive values (`SEDCMD`)—on the **first full Splunk Enterprise tier that parses the data**.

---

## Where Do Index-Time Rules Live?

| Data Path | Where Parsing Happens | Repo Directory |
|---|---|---|
| Universal Forwarder → Indexer Cluster | **Indexers** | `apps/manager-apps/org_<source>_props/` |
| Heavy Forwarder → Indexer Cluster (e.g., `Splunk_TA_aws`) | **Heavy Forwarder** | `apps/deployment-apps/org_<source>_props/` (assigned to `heavy_forwarders` in `serverclass.conf`) |

> **Important:** Index-time rules do **not** run on Universal Forwarders and do **not** run on Search Heads. If data comes from a Universal Forwarder, put index-time `props.conf`/`transforms.conf` in `apps/manager-apps/`.

---

## Step 1 — Create the Parsing App (`apps/manager-apps/`)

Example: parsing a custom JSON/multiline app log, masking SSNs, and dropping noisy health-check events before indexing.

```bash
mkdir -p apps/manager-apps/org_myapp_props/default
```

### 1a. `default/app.conf` (required)

```ini
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org MyApp index-time parsing

[launcher]
author = Splunk lab
version = 0.1.0
description = Line breaking, timestamp parsing, masking, and nullQueue filtering for myapp logs
```

### 1b. `default/props.conf`

Always explicitly set the "Magic 6" line-breaking/timestamp attributes so Splunk doesn't guess:

```ini
[myapp:json]
SHOULD_LINEMERGE = false
LINE_BREAKER = ([\r\n]+)
TRUNCATE = 65536
TIME_PREFIX = "timestamp"\s*:\s*"
TIME_FORMAT = %Y-%m-%dT%H:%M:%S.%3N%Z
MAX_TIMESTAMP_LOOKAHEAD = 32
TZ = UTC

# Mask sensitive values before writing to disk
SEDCMD-mask_ssn = s/\b\d{3}-\d{2}-\d{4}\b/XXX-XX-XXXX/g

# Drop noisy health checks to nullQueue
TRANSFORMS-drop_healthcheck = drop_myapp_healthcheck
```

### 1c. `default/transforms.conf`

```ini
[drop_myapp_healthcheck]
REGEX = "path"\s*:\s*"/healthz"
DEST_KEY = queue
FORMAT = nullQueue
```

---

## Step 2 — Validate Locally

```bash
./lab validate
```

Checks `.conf` INI syntax (no duplicate stanzas/keys) and ensures `default/app.conf` exists.

---

## Step 3 — Commit, Release, and Deploy

Commit, merge to `main`, build/import the release bundle, and apply on the RHEL management server:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --limit cluster_manager --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --limit cluster_manager --ask-vault-pass
```

*(If your parsing app targets Heavy Forwarders in `apps/deployment-apps/`, run `--limit deployment_server` instead.)*

---

## Step 4 — Verify in the Lab

On an Indexer (`idx01`):

```bash
/opt/splunk/bin/splunk btool props list myapp:json --debug
/opt/splunk/bin/splunk btool transforms list drop_myapp_healthcheck --debug
```

On a Search Head (remember: index-time changes only affect **new** events ingested after the bundle push):

```spl
# Confirm health checks are no longer arriving
index=lab_events sourcetype=myapp:json "/healthz" earliest=-15m

# Confirm timestamp parsing has no DateParserVerbose warnings
index=_internal sourcetype=splunkd component=DateParserVerbose "myapp:json" earliest=-15m
```

---

## Common Pitfalls

- **Putting index-time rules in `apps/shcluster-apps/`:** Search Heads only execute search-time settings (`EXTRACT-`, `REPORT-`, `EVAL-`, `FIELDALIAS-`, `LOOKUP-`). `LINE_BREAKER`, `TIME_FORMAT`, `SEDCMD`, and `TRANSFORMS-*` (`nullQueue`) are ignored on Search Heads.
- **Forgetting Heavy Forwarder precedence:** If data passes through a Heavy Forwarder, parsing happens on the HF and is **not** re-parsed on the indexers. Place index-time rules on the HF in that case.
- **No retroactive effect:** `SEDCMD` and `nullQueue` only apply to newly ingested events; existing indexed buckets are unchanged.
