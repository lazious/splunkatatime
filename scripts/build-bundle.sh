#!/usr/bin/env bash
# Builds one offline release: dist/<release>.tar.gz plus its .sha256.
# Contains the committed repo (git archive of HEAD) and the pinned vendor files.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
value() { grep -E "^$1:" versions.yml | head -n1 | sed -E 's/^[^:]+:[[:space:]]*"?([^"#]*)"?.*$/\1/' | sed 's/[[:space:]]*$//'; }

# 1. Everything pinned
empty="$(grep -E '^[a-z_]+: ""' versions.yml | grep -v '_url:' | cut -d: -f1 | tr '\n' ' ' || true)"
[ -z "$empty" ] || { echo "Not pinned in versions.yml: $empty"; exit 1; }

# 2. Release comes from a clean, committed tree
[ -d .git ] || { echo "Not a git repo (git init -b main)"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Uncommitted changes. Commit first."; exit 1; }

# 3. Vendor files present and matching their pinned checksums, then strict validation
bash scripts/fetch-vendor.sh
bash scripts/validate.sh --strict

# 4. Assemble
release="$(value release_name)-$(date -u +%Y%m%d)-$(git rev-parse --short HEAD)"
stage="dist/$release"
mkdir -p "$stage"
git archive --format=tar HEAD | tar -x -C "$stage"
mkdir -p "$stage/vendor/splunk" "$stage/vendor/apps" "$stage/vendor/ansible" "$stage/vendor/collections"
cp -R vendor/splunk/. "$stage/vendor/splunk/"
if [ -d vendor/apps ] && [ -n "$(ls -A vendor/apps 2>/dev/null || true)" ]; then
    cp -R vendor/apps/. "$stage/vendor/apps/"
fi
cp vendor/ansible/*.tar "$stage/vendor/ansible/"
cp -R vendor/collections/. "$stage/vendor/collections/"
cp scripts/install-release.sh "dist/install-release.sh"
(
    cd "$stage"
    find . -type f ! -name SHA256SUMS | LC_ALL=C sort > ../.filelist
    while IFS= read -r file; do sha256 "$file"; done < ../.filelist > SHA256SUMS
    rm -f ../.filelist
)
cat > "$stage/RELEASE" <<EOF
release: $release
commit: $(git rev-parse HEAD)
built_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
tar -C dist -czf "dist/$release.tar.gz" "$release"
(cd dist && sha256 "$release.tar.gz" > "$release.tar.gz.sha256")
echo "Built dist/$release.tar.gz"
echo "Hand off for import to S3 releases/: dist/$release.tar.gz and dist/$release.tar.gz.sha256"
echo "(first time only, also dist/install-release.sh)"
