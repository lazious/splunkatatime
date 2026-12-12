# How-To: Add a Forwarder Input and Server Class

Collect a new log source from Universal Forwarders via the Deployment Server (`apps/deployment-apps/` + `deployment-server/serverclass.conf`).

> **Working with a vendor TA (like `Splunk_TA_windows`) for only one set of servers?** See the dedicated walkthrough: [Update the Windows TA for One Set of Servers](update-windows-ta-scoped-events.md).

---

## 1. Ensure the Target Index Exists

Every `index = <name>` referenced in `inputs.conf` **must** exist in `apps/manager-apps/org_all_indexes/default/indexes.conf` (enforced by `./lab validate`). If it does not exist yet, follow [Add a new index to the indexer cluster](add-indexer-cluster-index.md) in the same MR.

---

## 2. Create the Forwarder App

Create a new `org_*` app under `apps/deployment-apps/`:

```bash
mkdir -p apps/deployment-apps/org_nginx_inputs/default
```

### `default/app.conf` (required)

```ini
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org NGINX inputs

[launcher]
author = Splunk lab
version = 0.1.0
description = Collects NGINX access and error logs from web servers
```

### `default/inputs.conf`

```ini
[monitor:///var/log/nginx/access.log]
disabled = 0
index = os_linux
sourcetype = nginx:plus:access

[monitor:///var/log/nginx/error.log]
disabled = 0
index = os_linux
sourcetype = nginx:plus:error
```

Put all Git-managed settings in `default/`, not `local/`.

---

## 3. Map the App in `deployment-server/serverclass.conf`

Add a server class targeting the relevant forwarders:

```ini
[serverClass:web_servers]
whitelist.0 = web*.lab.internal
machineTypesFilter = linux-x86_64

[serverClass:web_servers:app:org_nginx_inputs]
```

**Notes:**
- `restartSplunkd = true` is already set in `[global]`, so matched forwarders automatically restart to pick up the new `inputs.conf`.
- Use `machineTypesFilter` (`linux-x86_64`, `windows-x64`, `darwin-x86_64`, `darwin-arm64`) to avoid pushing OS-specific paths to the wrong platform.
- If hostnames do not follow a clean naming pattern, match on `clientName` (set in UF `group_vars/` on the Ansible server).

---

## 4. Validate, Commit, and Deploy

```bash
./lab validate
```

Commit, merge to `main`, release, and run on the RHEL management server:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --ask-vault-pass
```

`deliver-apps.yml` syncs `apps/deployment-apps/` (`delete: true`), copies `serverclass.conf`, and reloads the Deployment Server (`splunk reload deploy-server`).

*(To run only the Deployment Server play, add `--limit deployment_server`.)*

---

## 5. Verify in the Lab

On the Deployment Server (`ds01`):

```bash
/opt/splunk/bin/splunk list deploy-clients
```

On a matched forwarder:

```bash
/opt/splunkforwarder/bin/splunk btool inputs list monitor:///var/log/nginx/access.log --debug
```

On a Search Head:

```spl
index=os_linux sourcetype="nginx:plus:*" | stats count by host, sourcetype
```

---

## Retiring a Forwarder App

Because `deliver-apps.yml` syncs `apps/deployment-apps/` with `delete: true`, always remove the app directory **and** its `[serverClass:...:app:<name>]` stanza from `deployment-server/serverclass.conf` in the same commit (`./lab validate` catches dangling references).
