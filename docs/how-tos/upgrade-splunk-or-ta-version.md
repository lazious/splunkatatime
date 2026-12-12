# How-To: Upgrade a Vendor TA or Splunk Version

`splunk-lab` separates **third-party vendor TAs** (in `apps/`) from **org customizations** (`org_*` companion apps) and pins **Splunk binaries** in `versions.yml`. Follow the relevant section below.

---

## Part A — Upgrade a Third-Party Splunkbase TA (e.g., `Splunk_TA_windows`, `Splunk_TA_aws`)

Because lab-specific inputs and overrides live in separate `org_*` companion apps, upgrading a vendor TA is a clean drop-in replacement.

### 1. Download and Inspect on Your MacBook
1. Download the new TA archive from Splunkbase and unpack it in a temporary directory.
2. Read the TA release notes for:
   - Breaking sourcetype or CIM changes.
   - New minimum Splunk or Python version requirements.
   - Any removed/renamed `inputs.conf` parameters used by your `org_*` companion apps.
3. Confirm there is **no `local/` directory** inside the unpacked TA.

### 2. Replace the TA Across All Applicable Tiers
Check every tier where the TA exists in the repo:

```bash
find apps -maxdepth 2 -name "Splunk_TA_*"
```

Replace the TA directory in **every** tier where it is deployed (for example, both `apps/deployment-apps/Splunk_TA_windows/` and `apps/shcluster-apps/Splunk_TA_windows/`):

```bash
rm -rf apps/deployment-apps/Splunk_TA_windows
cp -R /tmp/Splunk_TA_windows apps/deployment-apps/Splunk_TA_windows

rm -rf apps/shcluster-apps/Splunk_TA_windows
cp -R /tmp/Splunk_TA_windows apps/shcluster-apps/Splunk_TA_windows
```

### 3. Validate, Commit, and Deploy
```bash
./lab validate
git status
```

Review the diff, commit (include the old → new TA version in the commit message), merge to `main`, build/import the release bundle, and deploy:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/deliver-apps.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/deliver-apps.yml --ask-vault-pass
```

Because `deliver-apps.yml` syncs with `delete: true`, stale files removed in the new TA version are automatically cleaned up on the delivery servers.

---

## Part B — Upgrade Splunk Enterprise or Universal Forwarder (Release Owner)

All package filenames and SHA-256 checksums are pinned in `versions.yml`.

### 1. Download Packages into the Shared Folder (MacBook)
1. Download the matching Splunk Enterprise Linux `.tgz` tarball and Universal Forwarder packages (Linux `.tgz`, Windows `.msi`, macOS `.tgz`) from splunk.com into your shared vendor folder's `splunk/` directory (`SPLUNK_LAB_VENDOR_DIR` in `.lab.env`).
2. Update `splunk_enterprise_version`, `uf_version`, and each `*_package` filename in `versions.yml` (clear the old `*_sha256` values to `""`).

### 2. Pin Checksums and Verify
Run:

```bash
./lab vendor
```

`./lab vendor` prints `UNPINNED ... sha256: <hash>` for each new package. Copy each SHA-256 into `versions.yml`, then re-run `./lab vendor` until it ends with `Vendor files complete and verified`.

### 3. Validate, Commit, and Build Release Bundle
```bash
./lab validate
```

Commit `versions.yml` (with a note explaining the upgrade), merge to `main`, then on clean `main`:

```bash
./lab vendor && ./lab bundle
git tag release-$(date +%Y-%m-%d) && git push --tags
```

Hand off `dist/<release>.tar.gz` and `.sha256` for S3 import.

### 4. Apply in Cluster Order on the RHEL Management Server
After pulling from S3 and running `sudo bash install-release.sh <release>.tar.gz`:

```bash
cd /opt/splunk-lab/current
ansible-playbook playbooks/site.yml --check --diff --ask-vault-pass
ansible-playbook playbooks/site.yml --ask-vault-pass
```

`playbooks/site.yml` upgrades tiers in Splunk's required dependency order:
1. License Manager / Monitoring Console
2. Cluster Manager
3. Indexers (`serial: 1` rolling upgrade)
4. SHC Deployer
5. Search Head Cluster members
6. Deployment Server
7. App delivery (`deliver-apps.yml`)

### 5. Rollback (If Needed)
Re-run `sudo bash install-release.sh <previous-release>.tar.gz` on the management server to point `/opt/splunk-lab/current` back at the previous release, then re-run `deliver-apps.yml` (for app/TA rollbacks). Note that Splunk binary downgrades are not supported in-place—restore from EBS snapshots if a Splunk Enterprise binary upgrade fails.
