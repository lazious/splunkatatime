Update this `splunk-lab` project—both the live repo files (`versions.yml`, `playbooks/`, `scripts/`) and the self-contained CLI runbook (`docs/MACBOOK_CLI_SETUP.md`, including all embedded heredocs so they stay 100% in sync with the repo)—to incorporate DISA RHEL 9 STIG / OS FIPS hardening, offline GPG key verification for all RPM installs, and locked-down MacBook staging improvements.

Make the following specific changes:

### 1. Offline GPG Key Handling Across All RPM Installs (`RHEL-09-214020` / `localpkg_gpgcheck=1`)
- Audit **every** playbook, role, and script in the repo for `dnf`, `yum`, `rpm`, or `disable_gpg_check: true`. Do **not** leave `disable_gpg_check: true` anywhere.
- For **Splunk OpenTelemetry Collector** (`vendor/otel/`):
  - Source the **signed** RPM from Splunk's official YUM repo (`https://splunk.jfrog.io/splunk/otel-collector-rpm/release/x86_64/splunk-otel-collector-<ver>-1.x86_64.rpm`) rather than relying on an unsigned GitHub Release RPM.
  - Bundle Splunk's official OTel RPM GPG public key (`https://splunk.jfrog.io/splunk/otel-collector-rpm/splunk-B3CD4420.pub`) in `vendor/otel/`.
  - Add `otel_collector_gpg_key` and `otel_collector_gpg_key_sha256` to `versions.yml` (required whenever `otel_collector_rpm` is populated; verified by `scripts/fetch-vendor.sh`, `scripts/build-bundle.sh`, and Step 1.8 of `docs/MACBOOK_CLI_SETUP.md`).
  - In `playbooks/site.yml` (Play 10 `otel`), copy the bundled GPG key to `/etc/pki/rpm-gpg/RPM-GPG-KEY-splunk-otel` (`root:root`, `0644`), import it offline via `ansible.builtin.rpm_key` (`state: present`), and **remove `disable_gpg_check: true`** from `ansible.builtin.dnf` so RHEL 9 enforces `localpkg_gpgcheck=1`.
- If any other vendor RPMs or third-party packages are installed anywhere in the project (including future/optional products), follow the same pattern: bundle the vendor `.pub`/`.asc` GPG key in `vendor/`, pin its SHA-256 in `versions.yml`, copy it to `/etc/pki/rpm-gpg/`, import via `ansible.builtin.rpm_key`, and keep GPG verification enabled.
- Add a macOS-safe `python3` RPM signature header inspection snippet in `docs/MACBOOK_CLI_SETUP.md` (Step 1.4/1.7) so engineers can verify `GPG_SIGNED: True` (RPM header tags `267`/`268`/`1002`/`1005`) on their Mac before bundling, plus the authoritative RHEL 9 `rpm -Kv` verification command.

### 2. DISA RHEL 9 STIG & OS FIPS Hardening for `splunk-otel-collector`
The upstream `splunk-otel-collector-<ver>-1.x86_64.rpm` installs a non-FIPS Go binary (`otelcol_linux_amd64`) and its `postinstall.sh` grants `CAP_SYS_PTRACE` and `CAP_DAC_READ_SEARCH` via `setcap`. Update `versions.yml`, `playbooks/site.yml`, `playbooks/verify.yml`, `playbooks/group_vars/all/main.yml`, `scripts/fetch-vendor.sh`, `scripts/build-bundle.sh`, and `docs/MACBOOK_CLI_SETUP.md`:
- **FIPS 140-3 Binary Swap (`RHEL-09-671010` / `RHEL-09-671015`):**
  - Add optional (recommended for STIG/FIPS) pins `otel_collector_fips_binary` (e.g., `otelcol-fips_linux_amd64` from `signalfx/splunk-otel-collector` GitHub Releases, built with `GOFIPS140=v1.0.0`) and `otel_collector_fips_binary_sha256` to `versions.yml`, staged in `vendor/otel/`.
  - Add `otel_fips_mode: "on"` (configurable to `"only"`) in `playbooks/group_vars/all/main.yml`.
  - In `playbooks/site.yml`, when `otel_collector_fips_binary` is pinned:
    1. Install the signed RPM first (creates `splunk-otel-collector` user/group, systemd unit, `/etc/otel/collector`, `/var/lib/otelcol`).
    2. Copy `vendor/otel/{{ otel_collector_fips_binary }}` over `/usr/bin/otelcol` (`root:root`, `0755`, notifying service restart).
    3. Restore SELinux file context (`restorecon -v /usr/bin/otelcol` for `RHEL-09-431015`).
    4. **Handle `fapolicyd` (`RHEL-09-433015` / `RHEL-09-433016`):** Because overwriting `/usr/bin/otelcol` changes its SHA-256 hash relative to `rpmdb`, check if `fapolicyd` is installed/active and register `/usr/bin/otelcol` in `fapolicyd` trust (`fapolicyd-cli --file add /usr/bin/otelcol && fapolicyd-cli --update`, idempotently) before starting the service so `fapolicyd` does not block execution.
    5. Add `GODEBUG=fips140={{ otel_fips_mode }}` to `/etc/otel/collector/splunk-otel-collector.conf`.
- **Strip Unnecessary Elevated File Capabilities (`RHEL-09-654215` / least privilege):**
  - Since `hf01` only runs `http_check` and `tls_check` probes to local HEC, strip the `CAP_SYS_PTRACE` and `CAP_DAC_READ_SEARCH` file capabilities added by the RPM's `postinstall.sh` by running `setcap -r` on `/usr/bin/otelcol`, `/usr/bin/otelcollauncher`, and `/usr/bin/opampsupervisor` (idempotent check via `getcap` first).
  - Tighten `/etc/otel/collector/otel-hf-config.yaml` permissions from `0644` to `0640` (`root:splunk-otel-collector`).
- **Verification (`playbooks/verify.yml`):**
  - Extend the `otel` verification tasks to verify:
    - `splunk-otel-collector` service is active.
    - `getcap` reports no elevated capabilities on `/usr/bin/otelcol`, `/usr/bin/otelcollauncher`, or `/usr/bin/opampsupervisor`.
    - When `otel_collector_fips_binary` is pinned, confirm `GODEBUG=fips140=` is present in `/etc/otel/collector/splunk-otel-collector.conf`.

### 3. Locked-Down MacBook CLI Setup Guide Improvements (`docs/MACBOOK_CLI_SETUP.md`)
- **Browser-only (no-`git`) download option for `ansible-role-for-splunk` v2.2.0 (Step 1.3):**
  - Add an explicit browser-download alternative for MacBooks without GitHub CLI/git access: download `Source code (tar.gz)` from `https://github.com/splunk/ansible-role-for-splunk/releases/tag/v2.2.0`, rename the top-level directory from `ansible-role-for-splunk-2.2.0` to `ansible-role-for-splunk`, repackage as `vendor/ansible/ansible-role-for-splunk-v2.2.0.tar` (so `install-release.sh`'s `--strip-components=3 ansible-role-for-splunk/roles/splunk` works cleanly), and verify extraction locally.
- **Enterprise JFrog Artifactory PyPI config & `pip`-blocked fallbacks (Track B / Step 1.7):**
  - Add a short note showing how to point `pip` globally at an internal JFrog PyPI mirror (`pip config set global.index-url ...`, `chmod 600 ~/.config/pip/pip.conf`, optional `global.cert`) when public PyPI is blocked, plus note the Homebrew-only partial linting fallback (`brew install shellcheck yamllint ansible-core`) and remind readers that Track A bundling needs zero `pip` or Homebrew.
- **Splunk Linux `.tgz` architecture naming note (Step 1.4 & `versions.yml`):**
  - Explicitly note that Splunk's Linux x86_64 `.tgz` downloads are named `*-linux-amd64.tgz` (`amd64` = `x86_64` for RHEL 9 x86_64 EC2s; `.tgz` is mandatory for `ansible-role-for-splunk`, never `.rpm` or `.deb`).

### 4. Sync & Validate Everything
- Ensure all embedded file heredocs in `docs/MACBOOK_CLI_SETUP.md` (`versions.yml`, `playbooks/site.yml`, `playbooks/verify.yml`, `playbooks/group_vars/all/main.yml`, `scripts/install-release.sh`, and Step 1.8 validation script) match the updated repo files exactly.
- Run all available local validations (`python3 scripts/check-apps.py`, `bash -n` on all `.sh` scripts, XML checks, and if Track B tools are installed: `yamllint`, `shellcheck`, and `ansible-playbook -i inventory/hosts.yml --syntax-check playbooks/*.yml`) and report the summary of changes and validation results.
