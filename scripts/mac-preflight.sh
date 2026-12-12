#!/usr/bin/env bash
# Reports what this MacBook has and is missing for the build workstation role.
# Read-only: installs nothing, changes nothing.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
missing=0

have() { command -v "$1" >/dev/null 2>&1; }
row() { printf '%-9s %-26s %s\n' "$1" "$2" "$3"; }
check() {  # check <command> <label> <install hint> [required|optional]
    if have "$1"; then
        row "OK" "$2" "$(command -v "$1")"
    elif [ "${4:-required}" = "optional" ]; then
        row "optional" "$2" "$3"
    else
        row "MISSING" "$2" "$3"; missing=1
    fi
}

printf 'macOS %s on %s\n\n' "$(sw_vers -productVersion 2>/dev/null || echo '?')" "$(uname -m)"
check brew        "Homebrew"                "https://brew.sh"
check git         "Git"                     "xcode-select --install"
check python3     "Python 3"                "brew install python@3.11"
check docker      "Docker (optional rehearsal)" "Docker Desktop: https://docs.docker.com/desktop/setup/install/mac-install/" optional
check jq          "jq"                      "brew install jq"
check shellcheck  "shellcheck"              "brew install shellcheck"
check glab        "GitLab CLI"              "brew install glab" optional

printf '\n'
py=python3.11
if have "$py"; then
    pyver="$("$py" -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
    if "$py" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)'; then
        row "OK" "Python 3.11" "$pyver ($py)"
    else
        row "MISSING" "Python 3.11" "found $pyver; brew install python@3.11"; missing=1
    fi
else
    row "MISSING" "Python 3.11" "brew install python@3.11 (ansible-core 2.14 needs 3.11 or older)"; missing=1
fi
if [ -x "$root/.venv/bin/ansible-playbook" ]; then
    want="$(grep -E '^ansible_core_version:' "$root/versions.yml" | sed -E 's/^[^"]*"([^"]*)".*/\1/')"
    have_ver="$("$root/.venv/bin/python" -c 'from ansible.release import __version__; print(__version__)' 2>/dev/null)"
    if [ "$have_ver" = "$want" ]; then
        row "OK" "Project venv ansible-core" "$have_ver (matches versions.yml)"
    else
        row "MISSING" "Project venv ansible-core" "has $have_ver, versions.yml pins $want: ./lab venv"; missing=1
    fi
else
    row "MISSING" "Project venv (ansible)" "./lab venv"; missing=1
fi
if [ -d "$root/.git" ]; then row "OK" "Git repo" "$root"
else row "MISSING" "Git repo" "clone from GitLab (offline rehearsal: git init -b main)"; missing=1; fi
if [ -n "${SPLUNK_LAB_VENDOR_DIR:-}" ] && [ -d "$SPLUNK_LAB_VENDOR_DIR" ]; then
    row "OK" "Shared vendor folder" "$SPLUNK_LAB_VENDOR_DIR"
else
    row "MISSING" "Shared vendor folder" "cp lab.env.example .lab.env and set SPLUNK_LAB_VENDOR_DIR"; missing=1
fi

printf '\nFree disk: %s\n' "$(df -h "$root" | awk 'NR==2 {print $4}')"
printf 'Release owner only: a splunk.com account to download new Splunk versions into the shared folder.\n'
printf 'Note: this Mac never connects to AWS. Releases leave it through the S3 import process.\n\n'
if [ "$missing" -ne 0 ]; then echo "Some items are missing (see hints above)."; exit 1; fi
echo "Workstation ready."
