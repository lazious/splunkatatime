#!/usr/bin/env bash
# Reports what this MacBook has and is missing, clearly separating:
#   1. Essential Core (required to stage vendor files and build an AWS release bundle)
#   2. Optional MacBook Testing & Dev Tools (never block vendor staging or bundling)
# Read-only: installs nothing, changes nothing.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
missing_core=0

have() { command -v "$1" >/dev/null 2>&1; }
row() { printf '%-10s %-28s %s\n' "$1" "$2" "$3"; }
check_core() {  # check_core <command> <label> <install hint>
    if have "$1"; then
        row "OK" "$2" "$(command -v "$1")"
    else
        row "MISSING" "$2" "$3"; missing_core=1
    fi
}
check_opt() {  # check_opt <command> <label> <install hint>
    if have "$1"; then
        row "OK" "$2" "$(command -v "$1")"
    else
        row "optional" "$2" "$3"
    fi
}

printf 'macOS %s on %s\n\n' "$(sw_vers -productVersion 2>/dev/null || echo '?')" "$(uname -m)"

printf '== Essential (required for vendor staging & AWS release bundle)\n'
check_core git     "Git"       "xcode-select --install"
check_core python3 "Python 3"  "xcode-select --install"
check_core curl    "curl"      "built into macOS"
check_core tar     "tar"       "built into macOS"
if have sha256sum || have shasum; then
    row "OK" "SHA-256 tool" "$(command -v sha256sum 2>/dev/null || command -v shasum)"
else
    row "MISSING" "SHA-256 tool" "shasum (built into macOS)"; missing_core=1
fi
if [ -d "$root/.git" ]; then
    row "OK" "Local Git repo" "$root"
else
    row "MISSING" "Local Git repo" "git init -b main && git add -A && git commit -m 'Initial'"
    missing_core=1
fi
if [ -n "${SPLUNK_LAB_VENDOR_DIR:-}" ] && [ -d "$SPLUNK_LAB_VENDOR_DIR" ]; then
    row "OK" "Vendor staging folder" "$SPLUNK_LAB_VENDOR_DIR"
else
    row "MISSING" "Vendor staging folder" "cp lab.env.example .lab.env and create SPLUNK_LAB_VENDOR_DIR"
    missing_core=1
fi

printf '\n== Optional MacBook Testing & Dev Tools (never block ./lab vendor or ./lab bundle)\n'
check_opt brew       "Homebrew"            "https://brew.sh"
check_opt shellcheck "shellcheck"          "brew install shellcheck"
check_opt jq         "jq"                  "brew install jq"
check_opt glab       "GitLab CLI"          "brew install glab"
check_opt gh         "GitHub CLI"          "brew install gh"
check_opt docker     "Docker (rehearsal)"  "https://docs.docker.com/desktop/setup/install/mac-install/"

if have python3.11; then
    pyver="$(python3.11 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
    row "OK" "Python 3.11 (for .venv)" "$pyver (python3.11)"
else
    row "optional" "Python 3.11 (for .venv)" "brew install python@3.11 (needed only for local ansible-core 2.14)"
fi

if [ -x "$root/.venv/bin/ansible-playbook" ]; then
    want="$(grep -E '^ansible_core_version:' "$root/versions.yml" | sed -E 's/^[^"]*"([^"]*)".*/\1/')"
    have_ver="$("$root/.venv/bin/python" -c 'from ansible.release import __version__; print(__version__)' 2>/dev/null)"
    if [ "$have_ver" = "$want" ]; then
        row "OK" "Local Ansible (.venv)" "$have_ver (matches versions.yml)"
    else
        row "optional" "Local Ansible (.venv)" "has $have_ver, versions.yml pins $want (refresh with: ./lab venv)"
    fi
else
    row "optional" "Local Ansible (.venv)" "./lab venv (enables local playbook --syntax-check & yamllint)"
fi

if [ -x "$root/.venv-appinspect/bin/splunk-appinspect" ]; then
    row "OK" "Splunk AppInspect CLI" "$root/.venv-appinspect/bin/splunk-appinspect"
elif have splunk-appinspect; then
    row "OK" "Splunk AppInspect CLI" "$(command -v splunk-appinspect)"
else
    row "optional" "Splunk AppInspect CLI" "brew install libmagic && python3 -m venv .venv-appinspect && .venv-appinspect/bin/pip install splunk-appinspect"
fi

printf '\nFree disk: %s\n' "$(df -h "$root" | awk 'NR==2 {print $4}')"
printf 'Note: This Mac never connects to AWS. GitHub/GitLab credentials and pip tools are optional for bundling.\n\n'
if [ "$missing_core" -ne 0 ]; then
    echo "Essential items are missing (see hints above)."
    exit 1
fi
echo "Core bundle workstation ready."
