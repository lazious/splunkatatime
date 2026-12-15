#!/usr/bin/env bash
# Gets every vendor file the release needs into vendor/ and checks it.
# Safe to re-run: files already present are only re-checked.
#   1. Copies missing files from the team shared folder (SPLUNK_LAB_VENDOR_DIR,
#      set in .lab.env), laid out like vendor/: splunk/, ansible/, collections/.
#   2. Otherwise downloads a Splunk package if its *_url is set in versions.yml,
#      and clones the Ansible role from GitHub at the pinned ref into the shared folder.
#   3. Installs the verified collections into ./collections for local syntax checks.
# Exits non-zero if anything is missing or does not match its pinned checksum.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root" || exit 1

sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
value() { grep -E "^$1:" versions.yml | head -n1 | sed -E 's/^[^:]+:[[:space:]]*"?([^"#]*)"?.*$/\1/' | sed 's/[[:space:]]*$//'; }
shared="${SPLUNK_LAB_VENDOR_DIR:-}"
problems=0
mkdir -p vendor/splunk vendor/apps vendor/ansible vendor/collections

if [ -n "$shared" ] && [ ! -d "$shared" ]; then
    echo "WARN        shared folder not found: $shared"
fi

from_shared() {  # from_shared <subdir> <file> -> copies into vendor/<subdir>/ if the share has it
    [ -n "$shared" ] && [ -f "$shared/$1/$2" ] || return 1
    echo "COPY        $1/$2 from shared folder"
    cp "$shared/$1/$2" "vendor/$1/$2"
}

package() {  # package <key prefix>, e.g. splunk_package
    local name sha url path actual
    name="$(value "$1")"; sha="$(value "$1_sha256")"; url="$(value "$1_url")"
    if [ -z "$name" ]; then echo "NOT PINNED  $1 (set it in versions.yml)"; problems=1; return; fi
    path="vendor/splunk/$name"
    if [ ! -f "$path" ]; then from_shared splunk "$name"; fi
    if [ ! -f "$path" ] && [ -n "$url" ]; then
        echo "DOWNLOAD    $name"
        curl -fL --progress-bar -o "$path.part" "$url" && mv "$path.part" "$path"
    fi
    if [ ! -f "$path" ]; then
        if [ -n "$shared" ]; then echo "MISSING     $name (not in $shared/splunk/)"
        else echo "MISSING     $name (set SPLUNK_LAB_VENDOR_DIR in .lab.env to the shared folder)"; fi
        problems=1; return
    fi
    actual="$(sha256 "$path" | cut -d' ' -f1)"
    if [ -z "$sha" ]; then
        echo "UNPINNED    $name  sha256: $actual  (copy into $1_sha256)"; problems=1
    elif [ "$actual" = "$sha" ]; then
        echo "OK          $name"
    else
        echo "MISMATCH    $name (expected $sha, got $actual)"; problems=1
    fi
}

role() {
    local ref archive path tmp
    ref="$(value splunk_role_ref)"; archive="$(value splunk_role_archive)"
    if [ -z "$ref" ] || [ -z "$archive" ]; then
        echo "NOT PINNED  splunk_role_ref / splunk_role_archive"; problems=1; return
    fi
    path="vendor/ansible/$archive"
    if [ ! -f "$path" ]; then from_shared ansible "$archive"; fi
    if [ ! -f "$path" ]; then
        echo "CLONE       ansible-role-for-splunk at $ref"
        tmp="$(mktemp -d)"
        if git clone --quiet https://github.com/splunk/ansible-role-for-splunk.git "$tmp/role" \
            && git -C "$tmp/role" checkout --quiet "$ref"; then
            git -C "$tmp/role" archive --format=tar --prefix=ansible-role-for-splunk/ HEAD > "$path"
            if [ -n "$shared" ]; then mkdir -p "$shared/ansible" && cp "$path" "$shared/ansible/$archive"; fi
            echo "OK          $archive ($(git -C "$tmp/role" rev-parse --short HEAD), also saved to the shared folder)"
        else
            echo "FAILED      could not fetch ansible-role-for-splunk at $ref"; problems=1
        fi
        rm -rf "$tmp"
    else
        echo "OK          $archive"
    fi
    if [ -f "$path" ]; then
        rm -rf vendor/ansible/roles/splunk
        mkdir -p vendor/ansible/roles/splunk
        tar -xf "$path" --strip-components=3 -C vendor/ansible/roles/splunk ansible-role-for-splunk/roles/splunk
        echo "UNPACKED    vendor/ansible/roles/splunk (for local syntax checks)"
    fi
}

collections() {
    local sums=collections/SHA256SUMS sha name actual count=0 col_problems=0
    if [ ! -s "$sums" ]; then
        echo "NOT PINNED  Ansible collections (release owner: ./lab collections, then commit $sums)"
        problems=1; return
    fi
    while read -r sha name; do
        [ -n "$name" ] || continue
        count=$((count + 1))
        [ -f "vendor/collections/$name" ] || from_shared collections "$name"
        if [ ! -f "vendor/collections/$name" ]; then
            local url="https://galaxy.ansible.com/api/v3/plugin/ansible/content/published/collections/artifacts/$name"
            echo "DOWNLOAD    collections/$name from Galaxy"
            if curl -fL --progress-bar -o "vendor/collections/$name.part" "$url"; then
                mv "vendor/collections/$name.part" "vendor/collections/$name"
                if [ -n "$shared" ]; then
                    mkdir -p "$shared/collections" && cp "vendor/collections/$name" "$shared/collections/$name"
                fi
            else
                rm -f "vendor/collections/$name.part"
                echo "MISSING     $name (not in ${shared:-the shared folder}/collections/ and Galaxy download failed)"
                col_problems=1; problems=1; continue
            fi
        fi
        actual="$(sha256 "vendor/collections/$name" | cut -d' ' -f1)"
        if [ "$actual" = "$sha" ]; then echo "OK          $name"
        else echo "MISMATCH    $name (expected $sha, got $actual)"; col_problems=1; problems=1; fi
    done < "$sums"
    if [ "$col_problems" -eq 0 ] && [ -x .venv/bin/ansible-galaxy ] && [ "$count" -gt 0 ]; then
        ANSIBLE_HOME=/tmp/.ansible .venv/bin/ansible-galaxy collection install --force -p ./collections vendor/collections/*.tar.gz >/dev/null \
            && echo "INSTALLED   $count collections into ./collections (for local syntax checks)"
    elif [ "$col_problems" -eq 0 ] && [ "$count" -gt 0 ]; then
        echo "NOTE        $count collection tarballs verified (local .venv not installed; RHEL server installs them offline)"
    fi
}

apps() {
    local py=python3
    [ -x "$root/.venv/bin/python" ] && py="$root/.venv/bin/python"
    "$py" scripts/stage-vendor-apps.py check || problems=1
}

package splunk_package
package uf_linux_package
package uf_windows_package
package uf_macos_package
apps
role
collections

if [ "$problems" -ne 0 ]; then echo; echo "Vendor files incomplete."; exit 1; fi
echo; echo "Vendor files complete and verified."
