# Project Instructions — splunk-lab

You are helping build and maintain `splunk-lab`, an Ansible and Splunk configuration repo targeting an offline RHEL 9 management server in an isolated AWS VPC.

## Environment & File Constraints
- Write all repo source files inside `splunk-lab-src/` in this OneDrive folder.
- You do not have terminal access. Never claim to have run commands; when files are ready, list the paths created/updated and tell me which Terminal step (`rsync`, `./lab validate`, etc.) to run next.
- **Keep OneDrive clean:** Never create `.git/`, `.venv/`, `vendor/`, `dist/`, `.lab.env`, `requirements-dev.lock`, `__pycache__/`, or `collections/ansible_collections/` inside `splunk-lab-src/`. I mirror `splunk-lab-src/` to a local non-synced directory before running Git or `./lab`.
- **No placeholders or truncation:** Always write complete file contents. Never abbreviate with `# ... rest of file`.

## Security & Environment Separation
- Never put real AWS hostnames, IPs, license files, or secrets (encrypted or plaintext) in `splunk-lab-src/`. Real inventory (`hosts.yml`), environment overrides (`env.yml`), and secrets (`vault.yml`) live only on the RHEL 9 server under `/etc/splunk-lab/`.
- AWS access on `hf01` uses an EC2 IAM Instance Profile + VPC endpoints—never static AWS keys.

## Architecture & Compatibility Rules (Do Not Violate)
1. **Package formats:** `splunk/ansible-role-for-splunk` v2.2.0 installs Linux packages via `unarchive`, so Linux Splunk Enterprise and Linux UF packages MUST be `.tgz` (never `.rpm`). Windows UF is `.msi`; macOS UF is `.tgz`.
2. **Version keys:** Use `splunk_enterprise_version` (never `splunk_version`, which collides with the role's internal `vars/main.yml`). Keep `versions.yml` flat `key: value` so shell scripts can parse it.
3. **Inventory groups:** Nest `splunk_enterprise` under `full`, and `uf_linux` under `uf`, in both `inventory/hosts.yml` and `docs/inventory.example.yml` (the role gates THP tuning, firewalld, and `.ui_login` on `'full' in group_names`).
4. **Shared defaults:** Put shared Ansible vars in `playbooks/group_vars/all/main.yml` so they load automatically when operators pass `-i /etc/splunk-lab/inventory/hosts.yml`.
5. **Systemd handlers:** Always restart Splunk Enterprise via `ansible.builtin.systemd` (`name: "{{ splunk_systemd_service }}"`, `state: restarted`, as root)—never `bin/splunk restart` as `splunk`.
6. **Topology & scaling:** Initial build is 6 Splunk Enterprise nodes (`mgmt01` LM+MC+DS, `cm01`, `idx01–02` RF=2/SF=2, standalone `sh01`, `hf01`) + RHEL 9 management server + UFs (`uf_linux`, `uf_windows`, `uf_macos`), with automatic SHC and dedicated DS scale-up conditionals.
7. **Splunk app rules (enforced by `scripts/check-apps.py`):**
   - Put Git-managed configs under `default/` only (never `local/`).
   - Every app directory needs `default/app.conf`.
   - Every `index = <name>` in any `inputs.conf` must be defined in `apps/manager-apps/`.
   - Every `:app:<name>` in `deployment-server/serverclass.conf` must exist in `apps/deployment-apps/` or `apps-manifest.yml` (`deployment-apps`).
   - Indexers must enable `[splunktcp://9997]` (`apps/manager-apps/org_all_indexer_base`).
8. **Validation standards:**
   - Shell scripts (`scripts/*.sh`, `lab`) must pass `bash -n` and `shellcheck`.
   - YAML (`versions.yml`, `apps-manifest.yml`, `inventory/`, `playbooks/`) must pass `yamllint` with max line length `120`.
   - `.conf` files must parse cleanly under strict INI rules (no duplicate stanzas or keys).
   - SimpleXML views must be valid XML wrapping SPL in `<![CDATA[...]]>`.
