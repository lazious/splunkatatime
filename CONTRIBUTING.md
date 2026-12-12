# Contributing

New to the project? Set up your MacBook first: `docs/ONBOARDING.md`.

## Everyday change

1. `git switch main && git pull`
2. `git switch -c <your-name>/<short-topic>` (for example `jlora/add-firewall-index`)
3. Edit. Most changes are in `apps/`, `deployment-server/serverclass.conf` or `inventory/`.
4. `./lab validate` until it passes.
5. Commit with a message that says what changes in the lab, then push and open a merge request.
6. GitLab CI (`.gitlab-ci.yml`) runs the same `./lab validate`. One other engineer reviews and approves.
7. Merge to `main`. Nothing reaches the lab until the release owner builds a release.

Review checklist:
- Every new input writes to an index defined in `apps/manager-apps/` (validate checks this).
- Host names and ports match `inventory/hosts.yml` and the topology in README.md.
- No secrets anywhere in the repo, encrypted or not: they live only on the management server (`docs/secrets.example.yml` lists the names).
- A `versions.yml` change comes with updated checksums and a note on why.

## New Splunk or forwarder versions (release owner)

1. Download the new packages from splunk.com into the team shared folder's `splunk/`.
2. In a merge request, update the file names and SHA-256 values in `versions.yml`
   (`./lab vendor` prints each new checksum).
3. Everyone gets them on their next `./lab vendor`.

## New Ansible collection versions (release owner)

1. Change the versions in `collections/requirements.yml`. Each must support the management
   server's ansible-core (`ansible_core_version` in `versions.yml`).
2. `./lab collections` downloads them into the shared folder and rewrites `collections/SHA256SUMS`.
3. Commit both files in a merge request.

## Releases (release owner)

1. On an up-to-date `main` with a clean tree: `./lab vendor`, then `./lab bundle`.
2. Tag the commit: `git tag release-<date> && git push --tags`.
3. Hand off `dist/<release>.tar.gz` and its `.sha256` for import to S3 `releases/`.
4. On the management server: pull both with `aws s3 cp`, run
   `sudo bash install-release.sh <bundle>`, then the playbooks.

Any engineer can build a bundle locally to test; only the release owner hands one off.

## Never

- Commit `vendor/` contents, `dist/`, `.venv/`, `.lab.env`, or any secrets file (`./lab validate` refuses them).
- Edit files on the management server. Fix it in the repo and release again.
- Download anything inside the lab at deploy time. If the lab needs a file, it goes in
  `versions.yml` and the bundle.
