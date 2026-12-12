#!/usr/bin/env bash
# Static validation. Runs on the MacBook before every release. Needs no servers.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 1
strict=0
if [ "${1:-}" = "--strict" ]; then strict=1; fi
failed=0
step() { printf '\n== %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; failed=1; }
skip() { printf 'SKIP: %s (run: ./lab venv)\n' "$1"; }

if [ -x "$root/.venv/bin/python" ]; then
    export PATH="$root/.venv/bin:$PATH"
fi

step "Splunk app files"
python3 scripts/check-apps.py || fail "app checks"

step "No secrets in the repo"
# Secrets live only on the management server (/etc/splunk-lab/vault.yml).
leaks="$(find . -path ./.venv -prune -o -path ./vendor -prune -o -path ./dist -prune -o -path ./collections/ansible_collections -prune -o \
    -type f \( -name 'vault.yml' -o -name '*.vault.yml' \) -print)"
encrypted="$(grep -rlI --exclude-dir=.venv --exclude-dir=vendor --exclude-dir=dist --exclude-dir=.git --exclude-dir=ansible_collections '^[$]ANSIBLE_VAULT' . || true)"
if [ -n "$leaks$encrypted" ]; then
    fail "secrets file(s) in the repo; they belong only on the management server: $leaks $encrypted"
else
    echo "OK"
fi

step "Shell scripts"
for script in scripts/*.sh; do bash -n "$script" || fail "syntax: $script"; done
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck scripts/*.sh || fail "shellcheck"
else
    echo "SKIP: shellcheck not installed (brew install shellcheck)"
fi

step "YAML"
if command -v yamllint >/dev/null 2>&1; then
    yamllint -d '{extends: relaxed, rules: {line-length: {max: 120}}}' \
        versions.yml apps-manifest.yml inventory playbooks || fail "yamllint"
else
    skip "yamllint"
fi

step "Ansible"
if command -v ansible-playbook >/dev/null 2>&1; then
    ansible-inventory -i inventory/hosts.yml --graph >/dev/null || fail "inventory"
    if [ -d vendor/ansible/roles/splunk ] && [ -d collections/ansible_collections ]; then
        for playbook in playbooks/*.yml; do
            ansible-playbook -i inventory/hosts.yml --syntax-check "$playbook" >/dev/null \
                || fail "syntax: $playbook"
        done
        echo "Inventory and playbook syntax checked"
    elif [ "$strict" -eq 1 ]; then
        fail "vendor role/collections missing (run ./lab vendor before ./lab bundle)"
    else
        echo "Inventory checked (SKIP playbook syntax-check: vendor role/collections not staged in this clone)"
    fi
else
    skip "ansible"
fi

step "Pinned versions"
empty="$(grep -E '^[a-z_]+: ""' versions.yml | grep -v '_url:' | cut -d: -f1 | tr '\n' ' ')"
if [ -n "$empty" ]; then
    echo "WARN: not pinned yet: $empty(required before ./lab bundle)"
else
    echo "OK"
fi

printf '\n'
if [ "$failed" -ne 0 ]; then echo "Validation FAILED"; exit 1; fi
echo "Validation passed"
