#!/usr/bin/env bash
# Static validation. Runs on the MacBook before every release. Needs no servers.
# Clearly separates:
#   - Core checks (Python 3 stdlib + bash; ALWAYS run and ALWAYS enforced)
#   - Optional MacBook testing tools (shellcheck, yamllint, ansible-playbook;
#     run automatically when installed, skipped cleanly when absent so missing
#     pip/Homebrew tools never block cutting an AWS release bundle)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 1
strict=0
if [ "${1:-}" = "--strict" ]; then strict=1; fi
failed=0
step() { printf '\n== %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; failed=1; }
skip() { printf 'SKIP (optional test tool): %s\n' "$1"; }

if [ -x "$root/.venv/bin/python" ]; then
    export PATH="$root/.venv/bin:$PATH"
fi

# --- Core checks (zero pip / zero Homebrew required) ---

step "Splunk app files (core)"
python3 scripts/check-apps.py || fail "app checks"

step "Splunk XML dashboards & nav (core)"
python3 - <<'PY' || fail "XML syntax"
import glob, sys, xml.etree.ElementTree as ET
xml_files = sorted(glob.glob("apps/**/*.xml", recursive=True))
for path in xml_files:
    try:
        ET.parse(path)
    except ET.ParseError as exc:
        print(f"XML ERROR {path}: {exc}", file=sys.stderr)
        sys.exit(1)
print(f"XML checks passed: {len(xml_files)} files")
PY

step "No secrets in the repo (core)"
# Secrets live only on the management server (/etc/splunk-lab/vault.yml).
leaks="$(find . -path ./.venv -prune -o -path ./.venv-appinspect -prune -o -path ./vendor -prune -o -path ./dist -prune -o -path ./collections/ansible_collections -prune -o \
    -type f \( -name 'vault.yml' -o -name '*.vault.yml' \) -print)"
encrypted="$(grep -rlI --exclude-dir=.venv --exclude-dir=.venv-appinspect --exclude-dir=vendor --exclude-dir=dist --exclude-dir=.git --exclude-dir=ansible_collections '^[$]ANSIBLE_VAULT' . || true)"
if [ -n "$leaks$encrypted" ]; then
    fail "secrets file(s) in the repo; they belong only on the management server: $leaks $encrypted"
else
    echo "OK"
fi

step "Shell syntax (core) & shellcheck (optional)"
bash -n lab || fail "syntax: lab"
for script in scripts/*.sh; do bash -n "$script" || fail "syntax: $script"; done
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck lab scripts/*.sh; then
        echo "bash -n and shellcheck passed"
    else
        fail "shellcheck"
    fi
else
    echo "bash -n passed"
    skip "shellcheck not installed (brew install shellcheck)"
fi

# --- Optional MacBook testing checks (run automatically when installed) ---

step "YAML lint (optional)"
if command -v yamllint >/dev/null 2>&1; then
    if yamllint -d '{extends: relaxed, rules: {line-length: {max: 120}}}' \
        versions.yml apps-manifest.yml inventory playbooks; then
        echo "yamllint passed"
    else
        fail "yamllint"
    fi
else
    skip "yamllint not installed (run ./lab venv to enable)"
fi

step "Ansible syntax check (optional unless .venv is installed)"
if command -v ansible-playbook >/dev/null 2>&1; then
    ansible-inventory -i inventory/hosts.yml --graph >/dev/null || fail "inventory"
    if [ -d vendor/ansible/roles/splunk ] && [ -d collections/ansible_collections ]; then
        for playbook in playbooks/*.yml; do
            ansible-playbook -i inventory/hosts.yml --syntax-check "$playbook" >/dev/null \
                || fail "syntax: $playbook"
        done
        echo "Inventory and playbook syntax checked"
    elif [ "$strict" -eq 1 ] && [ -x "$root/.venv/bin/ansible-galaxy" ]; then
        fail "vendor role/collections missing (run ./lab vendor before ./lab bundle)"
    else
        echo "Inventory checked (SKIP playbook syntax-check: role/collections not unpacked locally)"
    fi
else
    skip "ansible-playbook not installed (run ./lab venv to enable local syntax checks)"
fi

step "Pinned versions (core)"
empty="$(grep -E '^[a-z_]+: ""' versions.yml | grep -v '_url:' | cut -d: -f1 | tr '\n' ' ' || true)"
if [ -n "$empty" ]; then
    echo "WARN: not pinned yet: $empty(required before ./lab bundle)"
else
    echo "OK"
fi

printf '\n'
if [ "$failed" -ne 0 ]; then echo "Validation FAILED"; exit 1; fi
echo "Validation passed"
