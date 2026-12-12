# How-To: Update the Windows TA for One Set of Servers (New Event Log Channel)

This guide shows how to monitor **additional events under a previously unmonitored Windows Event Log channel** on **only a specific subset of Windows servers** (for example, Domain Controllers), without affecting the rest of the Windows fleet or modifying the vendor `Splunk_TA_windows` package.

---

## Why Not Edit `Splunk_TA_windows` Directly?

- **Blast radius:** Editing `Splunk_TA_windows/default/inputs.conf` pushes the new input to *every* Windows forwarder that receives the TA, inflating license volume and noise.
- **Upgrade pain:** Copying or editing the vendor TA creates a forked copy you have to merge every time `Splunk_TA_windows` is upgraded.

### The Right Pattern: Clean Vendor TA + Scoped Companion App

Keep three layers separate in `apps/deployment-apps/`:

| App | Purpose | Assigned To (in `serverclass.conf`) |
|---|---|---|
| `Splunk_TA_windows` | Unmodified vendor TA (base configs/binaries) | All Windows hosts (`windows_hosts`) |
| `org_windows_base_inputs` | Baseline Windows inputs shared by all Windows servers | All Windows hosts (`windows_hosts`) |
| `org_windows_dc_inputs` *(new)* | Scoped inputs for Domain Controllers only | Only Domain Controllers (`windows_domain_controllers`) |

Splunk merges `inputs.conf` stanzas across all enabled apps on the forwarder. Because the new channel stanza only exists in `org_windows_dc_inputs`, only Domain Controllers monitor it.

---

## Scenario Example

- **Target hosts:** Domain Controllers (`dc-*.lab.internal`)
- **New channel:** `Microsoft-Windows-PowerShell/Operational` (not currently monitored)
- **Events to collect:** Event IDs `4103` (Module Logging) and `4104` (Script Block Logging)
- **Target index:** `os_windows`

*(Swap the channel name, Event IDs, host pattern, and index for your actual requirement.)*

---

## Step 1 — Ensure the Target Index Exists on the Indexer Cluster

`scripts/check-apps.py` fails `./lab validate` if any `inputs.conf` references an index that is not defined in `apps/manager-apps/`.

Check `apps/manager-apps/org_all_indexes/default/indexes.conf`. If `os_windows` is not defined yet, add it:

```ini
[os_windows]
homePath = $SPLUNK_DB/os_windows/db
coldPath = $SPLUNK_DB/os_windows/colddb
thawedPath = $SPLUNK_DB/os_windows/thaweddb
repFactor = auto
maxTotalDataSizeMB = 20480
frozenTimePeriodInSecs = 2592000
```

> See [Add a new index to the indexer cluster](add-indexer-cluster-index.md) for sizing and retention details.

---

## Step 2 — Create the Scoped Companion App

Create a new app under `apps/deployment-apps/org_windows_dc_inputs/default/`:

```bash
mkdir -p apps/deployment-apps/org_windows_dc_inputs/default
```

### 2a. `default/app.conf` (required by `./lab validate`)

Create `apps/deployment-apps/org_windows_dc_inputs/default/app.conf`:

```ini
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org Windows DC inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Additional Windows Event Log channels collected only from Domain Controllers
```

### 2b. `default/inputs.conf`

Create `apps/deployment-apps/org_windows_dc_inputs/default/inputs.conf`:

```ini
[WinEventLog://Microsoft-Windows-PowerShell/Operational]
disabled = 0
index = os_windows
sourcetype = XmlWinEventLog:Microsoft-Windows-PowerShell/Operational
start_from = oldest
current_only = 0
checkpointInterval = 5
renderXml = true
whitelist = 4103,4104
```

**Notes on settings:**
- **Always put Git-managed settings in `default/`**, not `local/` (repo standard).
- **Exact channel name:** Must match the Windows Event Log channel name (you can verify on a Windows host with `wevtutil el | findstr /i powershell`).
- **Event filtering:** Use `whitelist = 4103,4104` (or `whitelist1 = EventCode="4103|4104"` for regex/multi-field filtering) to avoid ingesting noisy events from the channel.
- **`renderXml = true`:** Recommended for modern Windows Operational/Audit channels and matches `Splunk_TA_windows` XML parsing (`XmlWinEventLog:*`). If your search-time props expect classic text format, omit `renderXml = true` and use `WinEventLog:Microsoft-Windows-PowerShell/Operational`.
- **Overriding an already-monitored channel:** If you ever need to override a stanza that *is* already defined in `Splunk_TA_windows` or `org_windows_base_inputs` for one server group, remember Splunk's reverse-lexicographical app precedence (`z_` beats `org_` beats `Splunk_TA_windows` when merging identical stanza names in `default/`). For a brand-new unmonitored channel, standard `org_<scope>_inputs` naming has no conflict.

---

## Step 3 — Scope the App in `deployment-server/serverclass.conf`

Edit `deployment-server/serverclass.conf` to assign the companion app **only** to the target server group.

```ini
# Broad Windows class (all Windows forwarders get the clean TA + base inputs)
[serverClass:windows_hosts]
whitelist.0 = *
machineTypesFilter = windows-x64

[serverClass:windows_hosts:app:Splunk_TA_windows]
[serverClass:windows_hosts:app:org_windows_base_inputs]

# Scoped class (only Domain Controllers get the additional channel)
[serverClass:windows_domain_controllers]
whitelist.0 = dc-*.lab.internal
machineTypesFilter = windows-x64

[serverClass:windows_domain_controllers:app:org_windows_dc_inputs]
```

**Scoping options for `whitelist.0`:**
- **Hostname pattern:** `whitelist.0 = dc-*.lab.internal` (matches hostnames/DNS names).
- **`clientName` matching (recommended when hostnames don't follow a pattern):** Set `clientName` in the UF's `deploymentclient.conf` (configured via Ansible `group_vars/` on the management server) and match on it, e.g., `whitelist.0 = win_dc_*`.
- **Keep `machineTypesFilter = windows-x64`:** Prevents accidental delivery to Linux/macOS forwarders if a hostname pattern is ever too broad.
- **`restartSplunkd = true`:** Already set under `[global]` in `deployment-server/serverclass.conf`, so forwarders will restart automatically when the new app arrives.

---

## Step 4 — Check Indexer & Search Head Tiers (Multi-Tier TA Check)

Adding a new Windows channel on forwarders is only useful if indexers and search heads know how to parse and extract fields from it:

1. **Indexers (`apps/manager-apps/`):**
   - Index exists in `org_all_indexes/default/indexes.conf` (Step 1).
   - If the channel requires custom index-time linebreaking or timestamping not covered by `Splunk_TA_windows`, add `props.conf` under `apps/manager-apps/`.
2. **Search Heads (`apps/shcluster-apps/`):**
   - Confirm `Splunk_TA_windows` is deployed in `apps/shcluster-apps/` so built-in XML/WinEventLog field extractions and CIM mappings apply at search time.
   - If the new channel needs custom field extractions or CIM aliases not shipped by `Splunk_TA_windows`, add them in a search-time org app under `apps/shcluster-apps/` (see [Update a Search Head Cluster app](update-search-head-cluster-app.md)).

---

## Step 5 — Validate, Commit, and Deploy

Run static validation on your MacBook:

```bash
./lab validate
```

`scripts/check-apps.py` verifies:
- Every `.conf` file parses cleanly (no duplicate stanzas or keys).
- `org_windows_dc_inputs/default/app.conf` exists.
- `index = os_windows` exists in `apps/manager-apps/`.
- `org_windows_dc_inputs` named in `serverclass.conf` exists in `apps/deployment-apps/`.

Commit, open an MR, and once merged and released to the RHEL management server, preview and apply:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --ask-vault-pass
```

`deliver-apps.yml` automatically:
1. Pushes the new index (if added) to indexers via the Cluster Manager.
2. Pushes any search-time TA/props updates to the Search Head Cluster via the Deployer.
3. Syncs `apps/deployment-apps/` + `serverclass.conf` to the Deployment Server and runs `splunk reload deploy-server`.

---

## Step 6 — Verify in the Lab

### 1. Confirm Deployment Server Targeting
On the Deployment Server (`ds01`), verify only the intended hosts matched `windows_domain_controllers`:

```bash
/opt/splunk/bin/splunk list deploy-clients
```

Check that `dc-*` hosts list `org_windows_dc_inputs`, and non-DC Windows hosts do **not**.

### 2. Confirm Effective Config on a Target Forwarder
On a Domain Controller (PowerShell / cmd):

```powershell
& "C:\Program Files\SplunkUniversalForwarder\bin\splunk.exe" btool inputs list "WinEventLog://Microsoft-Windows-PowerShell/Operational" --debug
```

Confirm `disabled = 0`, `index = os_windows`, and `whitelist = 4103,4104` come from `etc\apps\org_windows_dc_inputs\default\inputs.conf`. Running the same command on a non-DC Windows host should return nothing.

### 3. Confirm Events in Splunk Search
On a Search Head, run:

```spl
index=os_windows source="XmlWinEventLog:Microsoft-Windows-PowerShell/Operational"
| stats count by host, EventCode
```

Confirm:
- Only `dc-*` hosts appear.
- Only EventCodes `4103` and `4104` are ingested.

---

## Common Pitfalls

- **Event channel is disabled in Windows:** Operational/Audit channels (like PowerShell or DNS Audit) may be disabled at the Windows OS level by default. Enabling the input in Splunk will not generate events unless Windows auditing/logging for that channel is enabled via GPO.
- **Typo in channel name:** Splunk silently ignores nonexistent channels unless you check `index=_internal sourcetype=splunkd "WinEventLog"` for errors.
- **Removing the app later:** Because `deliver-apps.yml` syncs `apps/deployment-apps/` with `delete: true`, if you ever retire `org_windows_dc_inputs`, remove both the app folder and its stanza in `deployment-server/serverclass.conf` in the same commit.
