# splunk-lab

Ansible automation and Splunk app configs for our isolated AWS Splunk environment.

Changes are built and packaged on a MacBook, imported into S3, and deployed from an offline RHEL 9 management server inside the VPC.

New to the repo? Start with [docs/MACBOOK_CLI_SETUP.md](docs/MACBOOK_CLI_SETUP.md) (terminal setup separating essential bundling from optional testing tools), [docs/ONBOARDING.md](docs/ONBOARDING.md), and [CONTRIBUTING.md](CONTRIBUTING.md). For routine app/index updates, see [docs/how-tos/README.md](docs/how-tos/README.md).

## Workflow

```text
MacBook (internet)              Import          S3 bucket           RHEL 9 mgmt server (offline)
------------------              ------          ---------           ----------------------------
edit -> ./lab validate ->
git commit -> ./lab bundle  ->  transfer   ->   releases/<name> ->  install-release.sh -> ansible-playbook
```

1. Edit configs on a branch, run `./lab validate`, and open a Merge Request.
2. Once merged to `main`, the release owner runs `./lab vendor && ./lab bundle` to build `dist/<release>.tar.gz` and `.sha256`.
3. Transfer the bundle (plus `dist/install-release.sh` on the first release) to `s3://<bucket>/releases/`.
4. On the RHEL 9 management server, pull the files and run `sudo bash install-release.sh <bundle>.tar.gz`.
5. Deploy from `/opt/splunk-lab/current` using `-i /etc/splunk-lab/inventory/hosts.yml` (always `--check --diff` first).

**Keep in mind:**
- Real AWS hostnames, overrides, and secrets live **only** on the RHEL management server under `/etc/splunk-lab/` (see `docs/*.example.yml`). Never commit them.
- Don't hotfix files directly on the management server or Splunk nodes—app sync uses `delete: true` and will overwrite untracked changes on the next deploy.

## Topology

Initial minimal distributed layout (see [docs/STACK_SPEC.md](docs/STACK_SPEC.md) for sizing, security groups, and scaling up to SHC / 3+ indexers):

| Role | Host(s) | Purpose |
|---|---|---|
| License Manager + Monitoring Console + Deployment Server | `mgmt01` | Licensing, cluster visibility, and app delivery to HF + ~100 UFs |
| Cluster Manager | `cm01` | Indexer cluster orchestration and `manager-apps` |
| Indexers | `idx01–idx02` | Clustered storage (RF 2 / SF 2) and receiving (`9997`) |
| Search Head | `sh01` | User search, dashboards, KVStore *(scales to SHC automatically if `shc_deployer` is added)* |
| Heavy Forwarder | `hf01` | AWS SQS/S3 and Tenable modular inputs, forwards to indexers |
| Universal Forwarders | `uf_linux`, `uf_windows`, `uf_macos` | Endpoint log collection managed by `mgmt01` |
| RHEL 9 Management Server | `localhost` | Runs Ansible over SSH/WinRM (no Splunk installed) |

## Repo Layout

| Path | What's inside |
|---|---|
| `versions.yml` | Pinned Splunk Enterprise (`.tgz`), UF (`.tgz`/`.msi`), role, and `ansible-core` versions + SHA-256s |
| `apps-manifest.yml` | Splunkbase TAs and Search Head apps (`Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows`, `Splunk_TA_nix`, CIM, etc.) |
| `inventory/hosts.yml` | Placeholder topology for local validation (`full` + `uf` groups) |
| `playbooks/` | `site.yml` (full build), `deliver-apps.yml` (app sync), `forwarders.yml` (UFs), `verify.yml` (health check) |
| `apps/manager-apps/` | Indexer receiving (`org_all_indexer_base`) and indexes (`org_all_indexes`) |
| `apps/deployment-apps/` | Forwarder inputs and templated outputs |
| `deployment-server/serverclass.conf` | Maps forwarder groups to deployment apps |
| `apps/shcluster-apps/` | Search-tier apps (`org_search_base`, `org_asset_management`) |
| `apps/all-servers/` | Offline baseline settings (`org_offline_baseline`) |
| `bootstrap/` | Deployment-client bootstrap app for Universal Forwarders |

## Quick Reference

**MacBook (`./lab`):**
- *Essential bundle path (no pip/Homebrew/Git creds required):*
  - `./lab preflight` — Check core bundle tools (and report optional local test tools)
  - `./lab vendor` — Pull pinned Splunk packages, Splunkbase apps, role, and collections from `$SPLUNK_LAB_VENDOR_DIR` (set in `.lab.env`)
  - `./lab validate` — Run core `.conf`/XML/secret/shell checks (+ any installed optional test tools)
  - `./lab bundle` — Build the offline release tarball in `dist/`
- *Optional MacBook testing tools (never block bundling):*
  - `./lab setup` / `./lab venv` — Install `Brewfile` tools + Python 3.11 `.venv` (`ansible-core`, `yamllint`)
  - `./lab appinspect` — Run Splunk AppInspect CLI against custom `apps/*/*`

**RHEL 9 Management Server (inside `/opt/splunk-lab/current`):**

```bash
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --ask-vault-pass
ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml --ask-vault-pass
```
