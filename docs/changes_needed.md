The project directory and scaffold are already set up, and dependencies are currently being staged into `vendor/` (`ansible-core==2.14.18` and `yamllint` are installed in `.venv` via a globally configured JFrog PyPI index; Galaxy collections will be fetched next).

Update the project files (`ansible.cfg`, `versions.yml`, `playbooks/`, `apps/`, `scripts/`) and keep `MACBOOK_CLI_SETUP.md` fully synchronized with the following DISA RHEL 9 STIG, auto-detected FIPS 140-3, and offline GPG verification updates:

### 1. Auto-Detected FIPS 140-3 & DISA RHEL 9 STIG Hardening (Splunk Enterprise, UFs & Ansible)
All STIG/FIPS tasks must be **guarded/auto-detected** so they apply automatically on hardened FIPS hosts without breaking non-FIPS hosts:

- **Auto-detected Splunk FIPS (`RHEL-09-671010` / `671015`):**
  - Add `splunk_fips_mode: auto` (`auto` | `enabled` | `disabled`) in `playbooks/group_vars/all/main.yml`.
  - In `playbooks/site.yml` (Play 0 `prereqs` on `splunk_enterprise`) and `playbooks/forwarders.yml` (Play 1 on `uf_linux`), **before** `check_splunk.yml` runs, inspect `/proc/sys/crypto/fips_enabled`. When `splunk_fips_mode == 'enabled'` or (`splunk_fips_mode == 'auto'` and `/proc/sys/crypto/fips_enabled == '1'`), pre-seed `{{ splunk_home }}/etc/splunk-launch.conf` (and `{{ splunk_uf_home }}/etc/splunk-launch.conf` on `uf_linux`, owned `splunk:splunk`, mode `0640`) with `SPLUNK_FIPS=1` **without** creating `bin/splunk` so Splunk initializes in FIPS mode on first start. Skip cleanly when OS FIPS is `0` under `auto`.
  - In `apps/all-servers/org_offline_baseline/default/`, set `web.conf` (`enableSplunkWebSSL = true`, `sslVersions = tls1.2`) and `server.conf` (`[sslConfig]` `sslVersions = tls1.2`).
  - In `playbooks/verify.yml`, verify `{{ splunk_home }}/bin/splunk show fips` when FIPS is active.
- **`fapolicyd` allow-listing (`RHEL-09-433015` / `433016`):**
  - Guarded to run only when `fapolicyd` is active:
    - Before Splunk install on `splunk_enterprise` (Play 0): write `/etc/fapolicyd/rules.d/40-splunk.rules` scoped to `/opt/splunk/`, run `fagenrules --load`, and reload `fapolicyd`.
    - Before UF install on `uf_linux` (`playbooks/forwarders.yml` Play 1): write `/etc/fapolicyd/rules.d/40-splunkforwarder.rules` scoped to `/opt/splunkforwarder/`, run `fagenrules --load`, and reload `fapolicyd`.
    - On `hf01` (when swapping `/usr/bin/otelcol` with `otelcol-fips_linux_amd64`): register `/usr/bin/otelcol` via `fapolicyd-cli --file add /usr/bin/otelcol && fapolicyd-cli --update`.
    - Add a Stage 3 note in `MACBOOK_CLI_SETUP.md` to trust `/opt/splunk-lab/` if `fapolicyd` blocks scripts/collections on the Ansible controller.
- **Tier-scoped `firewalld` rules (`RHEL-09-251010` / `251015`):**
  - Guarded to run only when `firewalld` is active, open only each tier's required TCP ports via `ansible.posix.firewalld`:
    - `splunk_enterprise`: `{{ splunk_mgmt_port }}/tcp` (`8089`)
    - `search_heads` + `license_manager`: `{{ splunk_web_port }}/tcp` (`8000`), `{{ splunk_kvstore_port }}/tcp` (`8191`)
    - `indexers`: `{{ splunk_receiving_port }}/tcp` (`9997`), `{{ splunk_replication_port }}/tcp` (`9887`)
    - `heavy_forwarders`: `{{ splunk_hec_port }}/tcp` (`8088`)
- **`/tmp`, sudo `use_pty`, permissions & service account aging:**
  - Move `splunk_package_path` (`playbooks/group_vars/all/main.yml`) and OTel RPM staging (`playbooks/site.yml`) from `/tmp` to `/var/cache/splunk-lab` (`0750 root:root`) (`RHEL-09-231120` / `231130`).
  - Update `ansible.cfg`: `local_tmp = ~/.ansible/tmp`, `remote_tmp = ~/.ansible/tmp`, and `pipelining = False` (avoids failures under STIG `Defaults use_pty`, `RHEL-09-432025`).
  - Tighten modes in `playbooks/site.yml` from `0644` to `0600`/`0640` on `server.conf`, `outputs.conf`, `splunk_monitoring_console_assets.conf`, and `/etc/otel/collector/otel-hf-config.yaml` (`root:splunk-otel-collector`).
  - Set `splunk_nix_pass_max_days: -1` in `playbooks/group_vars/all/main.yml` (`RHEL-09-411065`) and install `acl` alongside `rsync` in Play 0 `prereqs`.

### 2. Offline Vendor GPG Key Imports (`RHEL-09-214020` / `localpkg_gpgcheck=1`)
- Remove `disable_gpg_check: true` (and ensure no `--nogpgcheck` exists) across all playbooks and scripts.
- Establish the offline GPG import pattern for all vendor RPMs (starting with `splunk-otel-collector`):
  - Use the signed OTel RPM from `https://splunk.jfrog.io/splunk/otel-collector-rpm/release/x86_64/splunk-otel-collector-<ver>-1.x86_64.rpm` and bundle `https://splunk.jfrog.io/splunk/otel-collector-rpm/splunk-B3CD4420.pub` in `vendor/otel/`.
  - Add `otel_collector_gpg_key` and `otel_collector_gpg_key_sha256` to `versions.yml` (required when `otel_collector_rpm` is set; validated in Step 1.8).
  - In `playbooks/site.yml`, copy the key to `/etc/pki/rpm-gpg/RPM-GPG-KEY-splunk-otel` (`root:root`, `0644`), import it offline via `ansible.builtin.rpm_key`, and install the RPM via `ansible.builtin.dnf` with GPG checking enabled.
  - Add a macOS `python3` RPM signature header check (`GPG_SIGNED: True`) in Step 1.4/1.7 of `MACBOOK_CLI_SETUP.md`, plus RHEL 9 `rpm -Kv` verification.

### 3. OpenTelemetry Collector FIPS & Capability Hardening (`hf01`)
- Add optional `otel_collector_fips_binary` (`otelcol-fips_linux_amd64`, compiled with `GOFIPS140=v1.0.0`) and `otel_collector_fips_binary_sha256` to `versions.yml` (staged in `vendor/otel/`), plus `otel_fips_mode: "on"` in `playbooks/group_vars/all/main.yml`.
- When `otel_collector_fips_binary` is pinned (and OS FIPS is active or `splunk_fips_mode == 'enabled'`): install the signed RPM first, replace `/usr/bin/otelcol` with the FIPS binary (`root:root`, `0755`), run `restorecon -v /usr/bin/otelcol`, register it in `fapolicyd` if active, and set `GODEBUG=fips140={{ otel_fips_mode }}` in `/etc/otel/collector/splunk-otel-collector.conf`.
- Idempotently strip unnecessary capabilities set by the RPM's `postinstall.sh` (`CAP_SYS_PTRACE`, `CAP_DAC_READ_SEARCH`) via `setcap -r` on `/usr/bin/otelcol`, `/usr/bin/otelcollauncher`, and `/usr/bin/opampsupervisor` (`RHEL-09-654215`).
- Extend `playbooks/verify.yml` to confirm `splunk-otel-collector` is active, `getcap` returns empty for `/usr/bin/otelcol*`, and `GODEBUG=fips140=` is set when the FIPS binary is deployed.

### 4. Documentation Updates (`MACBOOK_CLI_SETUP.md`) & Validation
- **Step 1.3:** Include the browser-download option for `splunk/ansible-role-for-splunk` v2.2.0 (`Source code (tar.gz)` → rename top-level dir to `ansible-role-for-splunk` → tar into `vendor/ansible/ansible-role-for-splunk-v2.2.0.tar` → verify extraction).
- **Step 1.4:** Note that Splunk Linux x86_64 `.tgz` packages use `*-linux-amd64.tgz` (`amd64` = `x86_64` on RHEL 9), and clarify that no separate `.sha256`/`.sha512` files need to be downloaded from splunk.com (hashes are computed locally via `shasum -a 256` and pasted into `versions.yml`, and Step 1.8 generates the bundle checksums used by `install-release.sh`).
- **Track B / Step 1.7:** Briefly document setting a global JFrog PyPI index via `pip config set global.index-url "<jfrog-url-with-token>"` and `chmod 600 ~/.config/pip/pip.conf`.
- Sync every embedded heredoc in `MACBOOK_CLI_SETUP.md` with the updated project files, run all applicable local validations (`check-apps.py`, XML check, `bash -n`, `yamllint` via `.venv`, plus `ansible-playbook --syntax-check` if collections are already present), and summarize the changes.
