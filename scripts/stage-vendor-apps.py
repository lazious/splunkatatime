"""Manage drop-in Splunkbase app/TA archives declared in apps-manifest.yml.

Subcommands:
  check [--require-pinned]   Copy from SPLUNK_LAB_VENDOR_DIR/apps/ and verify SHA-256.
  unpack <release_root>      Unpack verified archives into <release_root>/apps/<target>/
                             (stripping any stray local/ directory).
"""
import hashlib
import os
import shutil
import sys
import tarfile
from pathlib import Path

VALID_TARGETS = {"all-servers", "manager-apps", "shcluster-apps", "deployment-apps"}


def load_manifest(manifest_path: Path) -> list:
    if not manifest_path.is_file():
        return []
    try:
        import yaml  # type: ignore
    except ImportError:
        return _parse_simple_manifest(manifest_path)

    with manifest_path.open() as fh:
        data = yaml.safe_load(fh) or {}
    apps = data.get("splunkbase_apps") or []
    if not isinstance(apps, list):
        raise ValueError(f"{manifest_path}: 'splunkbase_apps' must be a list")
    return apps


def _parse_simple_manifest(manifest_path: Path) -> list:
    """Minimal fallback parser for apps-manifest.yml when PyYAML is not installed."""
    apps = []
    current = None
    in_targets = False
    for raw in manifest_path.read_text().splitlines():
        line = raw.split("#", 1)[0].rstrip()
        if not line.strip() or line.strip() in ("---", "splunkbase_apps:", "splunkbase_apps: []"):
            continue
        stripped = line.strip()
        if stripped.startswith("- ") and ":" in stripped:
            current = {"targets": []}
            apps.append(current)
            in_targets = False
            key, val = stripped[2:].split(":", 1)
            current[key.strip()] = val.strip().strip('"').strip("'")
        elif current is not None and stripped.startswith("- ") and in_targets:
            current["targets"].append(stripped[2:].strip().strip('"').strip("'"))
        elif current is not None and ":" in stripped:
            key, val = stripped.split(":", 1)
            key = key.strip()
            val = val.strip()
            if key == "targets":
                in_targets = True
                if val.startswith("[") and val.endswith("]"):
                    items = [v.strip().strip('"').strip("'") for v in val[1:-1].split(",") if v.strip()]
                    current["targets"] = items
                    in_targets = False
            else:
                in_targets = False
                current[key] = val.strip('"').strip("'")
    return apps


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def cmd_check(root: Path, require_pinned: bool = False) -> int:
    manifest = root / "apps-manifest.yml"
    apps = load_manifest(manifest)
    if not apps:
        print("OK          apps-manifest.yml (no Splunkbase drop-in apps declared yet)")
        return 0

    shared = os.environ.get("SPLUNK_LAB_VENDOR_DIR", "")
    vendor_apps = root / "vendor" / "apps"
    vendor_apps.mkdir(parents=True, exist_ok=True)
    problems = 0

    for entry in apps:
        name = entry.get("name", "").strip()
        archive = entry.get("archive", "").strip()
        expected = entry.get("sha256", "").strip()
        targets = entry.get("targets") or []

        if not name or not archive or not targets:
            print(f"INVALID     manifest entry missing name/archive/targets: {entry}")
            problems += 1
            continue

        bad_targets = [t for t in targets if t not in VALID_TARGETS]
        if bad_targets:
            print(f"INVALID     {name}: unknown target(s) {bad_targets}")
            problems += 1
            continue

        dest = vendor_apps / archive
        if not dest.is_file() and shared:
            src = Path(shared) / "apps" / archive
            if src.is_file():
                print(f"COPY        apps/{archive} from shared folder")
                shutil.copy2(src, dest)

        if not dest.is_file():
            if shared:
                print(f"MISSING     apps/{archive} (drop it into {shared}/apps/)")
            else:
                print(f"MISSING     apps/{archive} (set SPLUNK_LAB_VENDOR_DIR in .lab.env)")
            problems += 1
            continue

        actual = sha256_file(dest)
        if not expected:
            print(f"UNPINNED    apps/{archive}  sha256: {actual}  (copy into apps-manifest.yml for {name})")
            problems += 1
        elif actual == expected:
            print(f"OK          apps/{archive} ({name} -> {', '.join(targets)})")
        else:
            print(f"MISMATCH    apps/{archive} (expected {expected}, got {actual})")
            problems += 1

    if require_pinned and problems:
        return 1
    return 1 if problems else 0


def _safe_extract(tar: tarfile.TarFile, dest: Path) -> None:
    dest_resolved = dest.resolve()
    for member in tar.getmembers():
        if member.isdev() or member.issym() or member.islnk():
            # Allow relative symlinks only if they stay inside dest
            if member.issym() and os.path.isabs(member.linkname):
                raise ValueError(f"Refusing absolute symlink in archive: {member.name} -> {member.linkname}")
        target_path = (dest / member.name).resolve()
        if not str(target_path).startswith(str(dest_resolved) + os.sep) and target_path != dest_resolved:
            raise ValueError(f"Refusing path traversal in archive: {member.name}")
    tar.extractall(path=dest)


def cmd_unpack(release_root: Path) -> int:
    manifest = release_root / "apps-manifest.yml"
    apps = load_manifest(manifest)
    if not apps:
        print("   No Splunkbase drop-in apps declared in apps-manifest.yml")
        return 0

    vendor_apps = release_root / "vendor" / "apps"
    for entry in apps:
        name = entry["name"].strip()
        archive = entry["archive"].strip()
        targets = entry["targets"]
        archive_path = vendor_apps / archive
        if not archive_path.is_file():
            print(f"ERROR: Missing bundled app archive: {archive_path}", file=sys.stderr)
            return 1

        for target in targets:
            if target not in VALID_TARGETS:
                print(f"ERROR: Invalid target '{target}' for {name}", file=sys.stderr)
                return 1
            tier_dir = release_root / "apps" / target
            tier_dir.mkdir(parents=True, exist_ok=True)
            app_dir = tier_dir / name
            if app_dir.exists():
                shutil.rmtree(app_dir)

            with tarfile.open(archive_path, "r:*") as tar:
                _safe_extract(tar, tier_dir)

            if not app_dir.is_dir():
                print(f"ERROR: Archive {archive} did not unpack expected directory '{name}' in {tier_dir}",
                      file=sys.stderr)
                return 1

            local_dir = app_dir / "local"
            if local_dir.is_dir():
                shutil.rmtree(local_dir)
                print(f"   Stripped local/ from {target}/{name}")
            print(f"   Unpacked {archive} -> apps/{target}/{name}")

    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: stage-vendor-apps.py <check|unpack> [args]", file=sys.stderr)
        return 2
    cmd = sys.argv[1]
    root = Path(__file__).resolve().parents[1]
    if cmd == "check":
        return cmd_check(root, require_pinned="--require-pinned" in sys.argv[2:])
    if cmd == "unpack":
        target = Path(sys.argv[2]) if len(sys.argv) > 2 else root
        return cmd_unpack(target)
    print(f"Unknown command: {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
