#!/usr/bin/env bash
# Runs on the RHEL management server (no internet). Installs one release bundle.
#
#   sudo bash install-release.sh /path/to/splunk-lab-<date>-<commit>.tar.gz
#
# Expects <bundle>.sha256 beside the bundle (both pulled from S3 with aws s3 cp).
# Verifies it, unpacks to /opt/splunk-lab/releases/<release>, installs the bundled
# Ansible collections into that release, checks the server-only secrets file, and
# only then points /opt/splunk-lab/current at it. Earlier releases stay, for rollback.
set -euo pipefail

bundle="${1:?usage: install-release.sh <bundle.tar.gz>}"
base="/opt/splunk-lab"
secrets="/etc/splunk-lab/vault.yml"
[ -f "$bundle" ] || { echo "No such file: $bundle"; exit 1; }
[ -f "$bundle.sha256" ] || { echo "Missing $bundle.sha256 (download it from S3 too)"; exit 1; }

echo "1. Checking prerequisites (from the Red Hat repositories)"
if ! command -v ansible-galaxy >/dev/null 2>&1; then
    echo "   ansible-core is not installed. Run: sudo dnf install -y ansible-core"; exit 1
fi
if ! command -v rsync >/dev/null 2>&1; then
    echo "   rsync is not installed. Run: sudo dnf install -y rsync"; exit 1
fi
ansible --version | head -n1

echo "2. Verifying bundle checksum"
(cd "$(dirname "$bundle")" && sha256sum -c "$(basename "$bundle").sha256")

release="$(basename "$bundle" .tar.gz)"
target="$base/releases/$release"
if [ -d "$target" ]; then
    echo "3. Release already unpacked: $target"
else
    echo "3. Unpacking to $target and verifying every file"
    mkdir -p "$base/releases"
    tar -xzf "$bundle" -C "$base/releases"
    (cd "$target" && sha256sum -c --quiet SHA256SUMS)
fi

echo "4. Unpacking Ansible role and installing bundled collections (offline)"
role_tar="$(find "$target/vendor/ansible" -maxdepth 1 -name '*.tar' | head -n1)"
if [ -n "$role_tar" ]; then
    rm -rf "$target/vendor/ansible/roles/splunk"
    mkdir -p "$target/vendor/ansible/roles/splunk"
    tar -xf "$role_tar" --strip-components=3 -C "$target/vendor/ansible/roles/splunk" ansible-role-for-splunk/roles/splunk
else
    echo "   No Ansible role archive in this bundle"; exit 1
fi
if ls "$target"/vendor/collections/*.tar.gz >/dev/null 2>&1; then
    ansible-galaxy collection install --force -p "$target/collections" "$target"/vendor/collections/*.tar.gz
else
    echo "   No collections in this bundle"; exit 1
fi

echo "4b. Unpacking bundled Splunkbase apps from apps-manifest.yml"
python3 "$target/scripts/stage-vendor-apps.py" unpack "$target"

echo "5. Checking the server-only secrets file"
if [ ! -f "$secrets" ]; then
    echo "   Missing $secrets. Create it from $target/docs/secrets.example.yml (see that file)."
    exit 1
fi
perms="$(stat -c '%a' "$secrets")"
case "$perms" in
    600|640|400|440) echo "   $secrets present ($perms)" ;;
    *) echo "   $secrets is mode $perms; restrict it: sudo chmod 0640 $secrets"; exit 1 ;;
esac

echo "6. Pointing $base/current at $release"
ln -sfn "$target" "$base/current"

cat <<EOF

Installed $release
Next:
  cd $base/current
  # Preview then apply (add --ask-vault-pass if /etc/splunk-lab/vault.yml is encrypted)
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml --check --diff
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/site.yml
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/verify.yml
  # Optional: deploy Universal Forwarders once UF hosts are in inventory
  ansible-playbook -i /etc/splunk-lab/inventory/hosts.yml playbooks/forwarders.yml --check --diff
Rollback: sudo bash install-release.sh <previous bundle>, then re-run the playbooks.
EOF
