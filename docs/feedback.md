please apply these follow-up adjustments and keep `MACBOOK_CLI_SETUP.md` in sync:

1. **Bundle cleanliness (Step 1.8):**
   - In Step 1.8 (and `MACBOOK_CLI_SETUP.md`), strip macOS `.DS_Store` files (`find "$OUT" -name '.DS_Store' -delete`) before generating `SHA256SUMS`.
   - Do not delete my extra files in `vendor/splunk/` automatically without listing them first—instead, print the exact list of extra files in `vendor/splunk/` (Enterprise Windows `.msi`, UF `.rpm`, `.sha256` files, `.DS_Store`) so I can remove or move them outside `vendor/splunk/` cleanly, leaving only the 4 pinned Splunk installers (plus `RPM-GPG-KEY-splunk.pub` if kept).

2. **Both Tenable Splunkbase packages (`apps-manifest.yml` & `deployment-server/serverclass.conf`):**
   - Inspect all archives currently in `vendor/apps/` with `tar -tzf <file> | head -n 5` and `shasum -a 256`—specifically accounting for **both** Tenable packages I downloaded:
     - **Tenable Add-on for Splunk** (archive filename e.g. `tenable_add_on_for_splunk_8.1.spl`, internal dir `TA-tenable` — verify exact dir name via `tar -tzf`): `targets: [deployment-apps, shcluster-apps]` and ensure `TA-tenable` is uncommented under `[serverClass:heavy_forwarders:app:TA-tenable]` in `deployment-server/serverclass.conf`.
     - **Tenable App for Splunk** (visualizations/dashboards — verify exact archive filename and internal top-level dir via `tar -tzf`): add as a separate entry in `apps-manifest.yml` with `targets: [shcluster-apps]` **only** (never `deployment-apps` or `manager-apps`).

3. **Create and bundle `docs/*.example.yml` templates:**
   - Create `docs/secrets.example.yml`, `docs/env.example.yml`, and `docs/inventory.example.yml` matching our current purpose-based paths (`/etc/splunk-deploy/`, `/opt/splunk-deploy/`, `/var/cache/splunk-packages/`, `splunk_secrets_file`) and variable names (`splunk_fips_mode`, `otel_*`, etc.).
   - Add heredocs for them in `MACBOOK_CLI_SETUP.md` and include `docs` in Step 1.8's bundle copy loop so `install-release.sh` finds `$target/docs/secrets.example.yml` offline on RHEL 9.

4. **Confirm Splunk 10.x FIPS & `verify.yml`:**
   - Confirm `splunk-fips-launch` sets `SPLUNK_FIPS_VERSION = 140-3` alongside `SPLUNK_FIPS = 1` when `splunk_package_version is version('10.0', '>=')`, `verify.yml` uses `splunk show fips-mode` as the primary check, and `MACBOOK_CLI_SETUP.md` Step 4.10 notes that `setcap -r` restores clean `rpm -V` (since `v0.166.0` adds capabilities in `postinstall.sh`, not the RPM header).

5. Re-run local validations (`check-apps.py`, `stage-vendor-apps.py check`, XML check, `yamllint`, `shellcheck`, `bash -n`, and `--syntax-check` once Galaxy collections are present) and report results.
