# Roadmap

Status key: [x] done, [~] partly done, [ ] not started.

## The process in one line

MacBook prepares and builds a release -> import process puts it in S3 -> RHEL management
server pulls it, installs Ansible from Red Hat repos, and deploys Splunk.

| Where | Has | Does |
|---|---|---|
| MacBook | Internet, this repo | Edit, validate, download vendor files, build release bundles |
| Import process | Approved transfer into the lab | Moves release bundles into the S3 bucket |
| S3 bucket | Releases | The only way non-Red Hat files enter the lab |
| RHEL management server | Red Hat repos via dnf, S3 read, SSH to all servers | Installs releases, runs Ansible |
| Splunk servers + lab hosts | Red Hat repos via dnf | Receive Splunk and config from the management server |

## Decisions

| Decision | Options | Needed by |
|---|---|---|
| Splunk version | Pick one current release and pin it (newest seen: 10.6.1) | Stage 3 |
| How the management server reads S3 | Settled: AWS CLI (`aws s3 cp`) | Stage 5 |
| OSes among the 100 lab hosts | Settled: Windows, macOS and Linux (forwarder package per OS; WinRM for Windows) | Stage 3 |
| SSH access from the management server | Key-based SSH to every server, with sudo | Stage 5 |
| Instance sizes | Small lab sizes vs Splunk reference sizes (cost vs realism) | Stage 5 |

---

## Stage 0 - MacBook prep workstation  (now)

- [ ] `git init -b main`, first commit, push to the team GitLab project (team members clone from it)
- [ ] `./lab setup` (Brewfile tools, `.venv`, preflight)
- [ ] Pin tool versions: `.venv/bin/pip freeze > requirements-dev.lock`, commit it
- [ ] Team shared folder for vendor files; release owner has a splunk.com account to fill it
- [ ] Each new engineer follows `docs/ONBOARDING.md`

Done when: `./lab preflight` prints "Workstation ready" and `./lab validate` passes.

## Stage 1 - Repository and conventions  [x]

- [x] Layout: inventory, settings, apps sorted by delivery server, bootstrap, scripts
- [x] `versions.yml` as the single place versions are pinned
- [x] Validation, bundle builder, release installer for the management server
- [x] App delivery playbook (`playbooks/deliver-apps.yml`)
- [ ] Team review of naming conventions (`org_*` apps, `*.lab.internal` hosts)

## Stage 2 - Configuration content  (now, with placeholders)  [~]

- [~] Indexes in `apps/manager-apps/org_all_indexes`; add the ones your data needs
- [~] Forwarder apps in `apps/deployment-apps`; host groups in `deployment-server/serverclass.conf`
- [x] Offline baseline on every Splunk server (`apps/all-servers/org_offline_baseline`)
- [ ] Secrets: on the management server only, `/etc/splunk-lab/vault.yml` from `docs/secrets.example.yml` (never in the repo)
- [ ] When real host names exist: replace `*.lab.internal` in inventory, `outputs.conf`, `deploymentclient.conf`

## Stage 3 - Vendor files and the first bundle  (now, after Stage 0)

- [ ] Pin Splunk Enterprise (`.tgz`) and forwarder packages (Linux `.tgz`, Windows `.msi`, macOS `.tgz`) in `versions.yml`; `./lab vendor` prints each checksum to pin
- [ ] Drop Splunkbase TAs & official SH apps into `shared-vendor/apps/`, pin in `apps-manifest.yml`, uncomment in `deployment-server/serverclass.conf`
- [x] Pin `ansible-role-for-splunk` (v2.2.0 commit) and its collections (`collections/requirements.yml`, chosen for ansible-core 2.14)
- [x] Release owner: `./lab collections`, commit `collections/SHA256SUMS`
- [ ] `./lab bundle`; review `dist/`

## Stage 4 - Wire the Splunk install into the playbooks  [x]

- [x] Map the pinned role's variables to `playbooks/group_vars/all/main.yml`
- [x] Wire `playbooks/site.yml` tier by tier (LM+MC+DS, CM, Indexers, SH, HF, plus SHC scale-up)
- [x] Add `playbooks/forwarders.yml` for Linux (`.tgz`), Windows (`.msi`), and macOS (`.tgz`) Universal Forwarders
- [x] Add `apps/manager-apps/org_all_indexer_base` (`splunktcp://9997`) and Search Head dashboards in `org_search_base`
- [ ] Optional rehearsal on throwaway RHEL VMs

## Stage 5 - Lab environment readiness (with the AWS team)

- [ ] RHEL management server: dnf access to Red Hat repos (`ansible-core`, `rsync`), read access to the S3 bucket
- [ ] 6 RHEL 9 Splunk Enterprise servers (`mgmt01`, `cm01`, `idx01–02`, `sh01`, `hf01`); SSH + sudo from the management server
- [ ] Security groups for 8000, 8089, 9997, 9887, 8191 (and 22 from the management server; 443 from `hf01` to AWS VPC endpoints / Tenable)
- [ ] Time sync and DNS working; create `/etc/splunk-lab/inventory/hosts.yml` (from `docs/inventory.example.yml`) and `/etc/splunk-lab/vault.yml`
- [ ] Import process tested with a small file end to end

## Stage 6 - First deployment

- [ ] Import the first release; on the management server pull it, `sudo bash install-release.sh <bundle>`
- [ ] `sudo dnf install -y ansible-core rsync`; confirm `ansible --version` matches `versions.yml`
- [ ] `ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff --ask-vault-pass`, then apply
- [ ] Run `ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml --ask-vault-pass`
- [ ] Checkpoints: license manager sees all peers; 2 indexer peers with RF=2/SF=2 met; port 9997 open; Monitoring Console shows every role; Search Head displays Lab Overview & TA Tracking dashboards

## Stage 7 - Forwarders on the lab hosts

- [ ] Populate `uf_linux`, `uf_windows`, `uf_macos` in `/etc/splunk-lab/inventory/hosts.yml` and run `playbooks/forwarders.yml`
- [ ] Deployment server lists every host; apps arrive per `serverclass.conf`
- [ ] Data appears: `index=os_linux | stats count by host` and `index=os_windows | stats count by host`

## Stage 8 - Operating the lab

- [ ] Change process: edit, validate, commit, bundle, import, install, deploy, verify
- [ ] Upgrades: new pins in `versions.yml`, rolling restarts in cluster order
- [ ] Rollback: reinstall the previous release and re-run
- [ ] Backups: EBS snapshots for indexers and management servers
