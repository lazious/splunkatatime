# How-To: Update or Deploy a Search Head Cluster App

Deploy search-time configurations (`props.conf`, `transforms.conf`, macros, lookups, dashboards, saved searches, or search-time vendor TAs) to the Search Head Cluster via the Deployer (`apps/shcluster-apps/`).

---

## 1. Choose the Right App Directory

Under `apps/shcluster-apps/`:
- **Org-authored search-time configs:** Create or update an `org_*` app (for example, `apps/shcluster-apps/org_search_base/` for shared baseline settings, or `apps/shcluster-apps/org_firewall_search/` for a specific data source).
- **Third-party Splunkbase TAs:** Keep the original TA directory name (for example, `apps/shcluster-apps/Splunk_TA_windows/`).

Every app **must** contain `default/app.conf`, and all Git-managed settings must live in `default/` (not `local/`).

### Example: Add Search-Time Field Extractions

```bash
mkdir -p apps/shcluster-apps/org_firewall_search/default
```

`apps/shcluster-apps/org_firewall_search/default/app.conf`:

```ini
[install]
is_configured = 1

[ui]
is_visible = 0
label = Org firewall search-time configs

[launcher]
author = Splunk lab
version = 0.1.0
description = Search-time field extractions and CIM aliases for firewall logs
```

`apps/shcluster-apps/org_firewall_search/default/props.conf`:

```ini
[pan:traffic]
EVAL-app_tier = "perimeter"
```

---

## 2. Validate Locally

```bash
./lab validate
```

Checks `.conf` INI syntax (no duplicate stanzas/keys) and verifies `default/app.conf` is present.

---

## 3. Commit, Release, and Deploy

Commit and merge to `main`, build and import the release bundle, then run on the RHEL management server:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --ask-vault-pass
```

`deliver-apps.yml` syncs `apps/shcluster-apps/` to `$SPLUNK_HOME/etc/shcluster/apps/` on the Deployer (`dep01`) with `delete: true` and runs:

```bash
splunk apply shcluster-bundle --answer-yes -target https://<sh01>:8089
```

*(To run only the SHC Deployer play, add `--limit shc_deployer`.)*

---

## 4. Verify in the Lab

On a Search Head (`sh01`):

```bash
# Confirm SHC health and captain status
/opt/splunk/bin/splunk show shcluster-status

# Confirm the new search-time config is active
/opt/splunk/bin/splunk btool props list pan:traffic --debug
```

---

## Notes & Gotchas

- **Removing an app:** Because `deliver-apps.yml` syncs with `delete: true`, deleting an app directory from `apps/shcluster-apps/` in Git removes it from the Deployer and from the Search Heads on the next bundle push.
- **No index definitions here:** `indexes.conf` belongs in `apps/manager-apps/`, not `apps/shcluster-apps/`.
- **No inputs here:** Forwarder `inputs.conf` belongs in `apps/deployment-apps/`, not `apps/shcluster-apps/`.
