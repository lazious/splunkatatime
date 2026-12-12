# How-To: Add a New Index to the Indexer Cluster

Add a replicated index to all indexers via the Cluster Manager (`apps/manager-apps/`).

---

## 1. Edit `indexes.conf`

Open `apps/manager-apps/org_all_indexes/default/indexes.conf` and add a new stanza:

```ini
[firewall]
homePath = $SPLUNK_DB/firewall/db
coldPath = $SPLUNK_DB/firewall/colddb
thawedPath = $SPLUNK_DB/firewall/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000
```

**Required conventions:**
- **`repFactor = auto`** — mandatory so the 3-node indexer cluster replicates buckets (RF 2 / SF 2).
- **Paths** — always use `$SPLUNK_DB/<index_name>/{db,colddb,thaweddb}` (never hardcode `/opt/splunk/var/lib/splunk`).
- **Retention & size** — set both `maxTotalDataSizeMB` and `frozenTimePeriodInSecs` (e.g., `604800` = 7 days, `2592000` = 30 days, `7776000` = 90 days).
- **Built-in indexes** — do not redefine `main`, `_internal`, `_audit`, `_introspection`, `_telemetry`, `_metrics`, `_metrics_rollup`, or `summary`.
- **Order of operations** — if you are also adding forwarder inputs that write to this index, add the index in the same MR (or earlier). `scripts/check-apps.py` fails `./lab validate` if any `inputs.conf` references an undefined index.

---

## 2. Validate Locally

```bash
./lab validate
```

Confirm `App checks passed` shows the updated index count.

---

## 3. Commit, Release, and Deploy

Commit and merge to `main`, build and import the release bundle, then run on the RHEL management server:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --ask-vault-pass
```

`deliver-apps.yml` syncs `apps/manager-apps/` to `$SPLUNK_HOME/etc/manager-apps/` on the Cluster Manager (`cm01`) and runs:

```bash
splunk apply cluster-bundle --answer-yes
```

*(If you only want to run the Cluster Manager play, add `--limit cluster_manager`.)*

---

## 4. Verify in the Lab

On the Cluster Manager (`cm01`):

```bash
/opt/splunk/bin/splunk show cluster-bundle-status
```

Wait until `cluster_status=None` (bundle push complete) and all peers show the latest bundle ID.

On a Search Head:

```spl
| eventcount summarize=false index=firewall
```

Or check via REST:

```spl
| rest /services/data/indexes splunk_server=idx* | search title=firewall | table splunk_server title repFactor maxTotalDataSizeMB frozenTimePeriodInSecs
```
