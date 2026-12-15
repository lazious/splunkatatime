# Setup runbook: from a blank MacBook to a deployable release

Follow this top to bottom on a new MacBook; no other help should be needed. Part A is for
every engineer. Part B is done once by the release owner to fill the shared folder.
Part C is the one-time setup of the RHEL management server in the lab.

> **Fast-path / zero-`pip` MacBook setup:** See [docs/MACBOOK_CLI_SETUP.md](MACBOOK_CLI_SETUP.md)
> for the terminal-only runbook separating **Essential Core Bundling** (works with macOS built-ins
> alone—no Homebrew, `pip`, `.venv`, or GitLab/GitHub credentials required) from **Optional MacBook
> Testing Tools** (`ansible-core` syntax checks, `yamllint`, `shellcheck`, and Splunk AppInspect CLI).

The Mac is the prep side only. It never connects to AWS or the lab; releases reach the lab
through the S3 import process. The team doc "Splunk lab: engineer setup guide" has the
same steps with diagrams.

## Workstation layout

```
~/my_apps/splunk/
├── splunk-lab/                   the Git repo (cloned from GitLab)
│   ├── .lab.env                  your workstation settings (git-ignored)
│   ├── .venv/                    Python 3.11 + ansible-core 2.14.18 (git-ignored)
│   ├── collections/              requirements.yml + SHA256SUMS (committed); installed copies (ignored)
│   ├── vendor/                   files copied from the shared folder (git-ignored)
│   └── dist/                     release bundles you build (git-ignored)
└── shared-vendor/                offline rehearsal only: stands in for the team share
    ├── splunk/                   Splunk Enterprise .tgz, forwarder .tgz (Linux/macOS) & .msi (Windows)
    ├── apps/                     Splunkbase TA & Search Head app archives (.tgz / .spl)
    ├── ansible/                  ansible-role-for-splunk archive
    └── collections/              Ansible collection archives
```

## Part A: engineer setup

Needs: developer access to the `splunk-lab` GitLab project, read access to the team shared
folder, admin rights on the Mac. No AWS access, no secrets.

1. **Homebrew.** If `brew --version` fails, install it from https://brew.sh and follow the
   two "Next steps" lines it prints (they add brew to your PATH).
2. **Get the repo.**
   ```bash
   brew install glab && glab auth login
   mkdir -p ~/my_apps/splunk
   glab repo clone <group>/splunk-lab ~/my_apps/splunk/splunk-lab
   cd ~/my_apps/splunk/splunk-lab
   ```
3. **Point at the shared folder.**
   ```bash
   cp lab.env.example .lab.env
   open -e .lab.env        # set SPLUNK_LAB_VENDOR_DIR to where the team share is mounted
   ```
4. **Install the tools:** `./lab setup`
   Installs the Brewfile tools (Git, Python 3.11, jq, shellcheck, GitLab CLI), creates
   `.venv` with ansible-core 2.14.18 and yamllint, then runs `./lab preflight`.
   Done when preflight ends with "Workstation ready".
5. **Get the vendor files:** `./lab vendor`
   Copies the Splunk packages, Ansible role and collections from the shared folder, checks
   every SHA-256 against the repo's pins, and installs the collections into `./collections`.
   Done when it ends with "Vendor files complete and verified".
6. **Check everything:** `./lab validate` must end with "Validation passed".
7. **Optional:** `./lab bundle` proves the whole toolchain. The bundle stays on your Mac.

Then read README.md and CONTRIBUTING.md.

## Part B: release owner, first time (fills the shared folder)

Do Part A steps 1 to 4 first. Needs a splunk.com account and internet access to
galaxy.ansible.com and github.com.

1. **Confirm the server's Ansible version.** On the management server run
   `ansible --version`. If it is not 2.14.18, change `ansible_core_version` in
   `versions.yml` and the `ansible-core==` line in `requirements-dev.txt` to match, re-run
   `./lab venv`, and re-check the collection versions in `collections/requirements.yml`
   (each file's comments say which ansible-core versions it supports).
2. **Splunk packages.** Sign in at splunk.com and download, for one Splunk version:
   Splunk Enterprise for Linux x86_64 (`.tgz`), and the Universal Forwarder for Linux
   x86_64 (`.tgz`), Windows x64 (`.msi`), and macOS (`.tgz`). Save them in the shared
   folder's `splunk/`. In `versions.yml`, set `splunk_enterprise_version`, `uf_version`,
   and each `*_package` file name. (Note: `ansible-role-for-splunk` installs Linux
   Splunk/UF from `.tgz` tarballs, not `.rpm`.)
3. **Ansible collections:** `./lab collections`
   Downloads the versions pinned in `collections/requirements.yml` from Galaxy into the
   shared folder's `collections/` and writes their checksums to `collections/SHA256SUMS`.
4. **Ansible role and checksums:** `./lab vendor`
   Clones `ansible-role-for-splunk` at `splunk_role_ref` into the shared folder if it is
   missing, and prints `UNPINNED ... sha256: <value>` for each Splunk package. Copy each
   value into the matching `*_sha256` line in `versions.yml`, then run `./lab vendor` again
   until it ends with "Vendor files complete and verified".
5. **Commit the pins:** `./lab validate`, then commit `versions.yml`,
   `collections/SHA256SUMS` and any version changes, and push a merge request.
6. **Build the release:** on an up-to-date `main` with a clean tree, `./lab bundle`.
   Hand off `dist/<release>.tar.gz`, its `.sha256`, and (first time only)
   `dist/install-release.sh` for import to the S3 bucket's `releases/`.

## Part C: management server, first time (RHEL 9, no internet)

1. `sudo dnf install -y ansible-core rsync` and confirm `ansible --version` matches `versions.yml`.
2. Pull the release with the AWS CLI:
   `aws s3 cp s3://<bucket>/releases/<release>.tar.gz .` (and the `.sha256`, and
   `install-release.sh` the first time).
3. Create the secrets file. It exists only on this server, never in Git or a bundle:
   ```bash
   sudo install -d -m 0750 -o root -g wheel /etc/splunk-lab
   tar -xzf <release>.tar.gz --to-stdout <release>/docs/secrets.example.yml | sudo tee /etc/splunk-lab/vault.yml >/dev/null
   sudo vi /etc/splunk-lab/vault.yml                     # replace every CHANGE_ME
   sudo ansible-vault encrypt /etc/splunk-lab/vault.yml  # optional, recommended
   sudo chown root:wheel /etc/splunk-lab/vault.yml && sudo chmod 0640 /etc/splunk-lab/vault.yml
   ```
   Keep a recovery copy of the values in the approved team password manager entry.
4. `sudo bash install-release.sh <release>.tar.gz`
   Verifies the bundle, unpacks it to `/opt/splunk-lab/releases/`, installs the bundled
   collections, checks the secrets file, and points `/opt/splunk-lab/current` at it.
5. Check the secrets load:
   `cd /opt/splunk-lab/current && ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --limit management_server`
   (add `--ask-vault-pass` if you encrypted the file).

## Offline rehearsal (no GitLab or AWS access)

- Part A step 2: put the repo files in `~/my_apps/splunk/splunk-lab`, then
  `git init -b main && git add -A && git commit -m "Initial lab scaffold"`.
- Part A step 3: `mkdir -p ~/my_apps/splunk/shared-vendor/{splunk,ansible,collections}`;
  the default `.lab.env` already points there.
- Pushing, merge requests, CI and Part C wait for real access; everything else is identical.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `HTTPSConnection.__init__() got an unexpected keyword argument 'cert_file'` | ansible-core 2.14 is running on Python 3.12 or newer. `rm -rf .venv && ./lab venv` (it uses python3.11). |
| `Python 3.11 is required` | `brew install python@3.11`, then re-run. |
| `./lab collections` cannot reach Galaxy | A proxy or firewall blocks galaxy.ansible.com. Set `HTTPS_PROXY`, or download each pinned version from its galaxy.ansible.com page into the shared folder's `collections/` and write `collections/SHA256SUMS` with `shasum -a 256 *.tar.gz` there. |
| `MISSING ... (not in .../splunk/)` | The file isn't in the shared folder, or its name differs from `versions.yml`. |
| `MISMATCH` | The file differs from the pinned one. Copy it again from the shared folder; never re-pin to make it pass. |
| Homebrew asks for a password | Normal for first installs; it's your Mac login password. |
