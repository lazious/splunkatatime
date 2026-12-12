# vendor/

Downloaded files that go into every release bundle. They are not committed to Git
(they're large and come from vendors). `versions.yml` records exactly which ones are used,
and `./lab vendor` fetches what it can and verifies every file's SHA-256, so every
engineer ends up with identical files.

| Folder | What goes here | Where it comes from |
|---|---|---|
| `splunk/` | Splunk Enterprise RPM (Linux x86_64); Universal Forwarder packages for Linux (RPM), Windows (MSI) and macOS | The team shared folder (`SPLUNK_LAB_VENDOR_DIR`), copied by `./lab vendor`. The release owner downloads new versions from splunk.com into it and pins their SHA-256 in `versions.yml`. |
| `apps/` | Third-party Splunkbase app and TA archives (`.tgz`, `.tar.gz`, `.spl`), such as `Splunk_TA_aws`, `TA-tenable`, `Splunk_TA_windows` | Drop downloaded archives into `<SPLUNK_LAB_VENDOR_DIR>/apps/` and declare them in `apps-manifest.yml`; `./lab vendor` copies and verifies SHA-256, and `install-release.sh` unpacks them into target tiers on the management server. |
| `ansible/` | `ansible-role-for-splunk` at the pinned tag, as an archive, plus any Ansible collections it needs that RHEL doesn't provide | The shared folder if present there, otherwise cloned by `./lab vendor` from github.com/splunk/ansible-role-for-splunk at `splunk_role_ref` |

Rule: nothing in the lab is ever downloaded at deploy time. If a file is needed in the
lab, it must be here, pinned in `versions.yml`, and inside the bundle.

Not bundled: anything the management server can install from the Red Hat repositories
(`ansible-core`, Python, `git`, `tar`). Those come from `dnf`.

Also copied by `./lab vendor`: `collections/`, the Ansible collection archives pinned in
`collections/requirements.yml` and `collections/SHA256SUMS` (release owner: `./lab collections`).
