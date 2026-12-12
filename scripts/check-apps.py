"""Static checks for every Splunk .conf file in the repo.

- every .conf parses (no duplicate stanzas or keys)
- every app has default/app.conf
- every index used by an input is defined in manager-apps
- every app named in serverclass.conf exists in deployment-apps
Splunk's btool remains the authoritative runtime check.
"""
import importlib.util
import sys
from configparser import RawConfigParser
from pathlib import Path

root = Path(__file__).resolve().parents[1]
errors = []

_stage_spec = importlib.util.spec_from_file_location(
    "stage_vendor_apps", root / "scripts" / "stage-vendor-apps.py"
)
_stage_mod = importlib.util.module_from_spec(_stage_spec)
_stage_spec.loader.exec_module(_stage_mod)


def parse(path):
    parser = RawConfigParser(strict=True, interpolation=None)
    parser.optionxform = str
    try:
        with path.open() as source:
            parser.read_file(source)
    except Exception as exc:  # report every broken file, not just the first
        errors.append(f"{path.relative_to(root)}: {exc}")
        return None
    return parser


conf_files = sorted(
    p for p in root.rglob("*.conf")
    if not any(part in {"vendor", "dist", ".venv", ".git", "collections"} for part in p.parts)
)
parsed = {p: parse(p) for p in conf_files}

app_dirs = sorted(
    d for base in ("apps/all-servers", "apps/manager-apps", "apps/shcluster-apps",
                   "apps/deployment-apps", "bootstrap")
    for d in (root / base).glob("*") if d.is_dir()
)
for app in app_dirs:
    if not (app / "default" / "app.conf").is_file():
        errors.append(f"{app.relative_to(root)}: missing default/app.conf")

defined_indexes = set()
for path, cfg in parsed.items():
    if cfg and path.name == "indexes.conf" and "manager-apps" in path.parts:
        defined_indexes.update(s for s in cfg.sections() if s != "default")

for path, cfg in parsed.items():
    if cfg and path.name == "inputs.conf":
        for section in cfg.sections():
            index = cfg[section].get("index")
            if index and index not in defined_indexes:
                errors.append(f"{path.relative_to(root)} [{section}]: index '{index}' "
                              "is not defined in apps/manager-apps")

manifest_deployment_apps = set()
manifest_path = root / "apps-manifest.yml"
try:
    manifest_entries = _stage_mod.load_manifest(manifest_path)
except Exception as exc:
    errors.append(f"apps-manifest.yml: {exc}")
    manifest_entries = []

seen_manifest = set()
for entry in manifest_entries:
    name = (entry.get("name") or "").strip()
    archive = (entry.get("archive") or "").strip()
    targets = entry.get("targets") or []
    if not name or not archive or not targets:
        errors.append(f"apps-manifest.yml: entry missing name, archive, or targets: {entry}")
        continue
    for target in targets:
        if target not in _stage_mod.VALID_TARGETS:
            errors.append(f"apps-manifest.yml [{name}]: invalid target '{target}'")
            continue
        key = (target, name)
        if key in seen_manifest:
            errors.append(f"apps-manifest.yml [{name}]: duplicate target '{target}'")
        seen_manifest.add(key)
        if (root / "apps" / target / name).is_dir():
            errors.append(
                f"apps-manifest.yml [{name}]: collides with Git-committed apps/{target}/{name}"
            )
        if target == "deployment-apps":
            manifest_deployment_apps.add(name)

serverclass = root / "deployment-server" / "serverclass.conf"
cfg = parsed.get(serverclass)
if cfg:
    for section in cfg.sections():
        if ":app:" in section:
            app_name = section.split(":app:", 1)[1]
            in_git = (root / "apps" / "deployment-apps" / app_name).is_dir()
            in_manifest = app_name in manifest_deployment_apps
            if not in_git and not in_manifest:
                errors.append(
                    f"serverclass.conf [{section}]: app '{app_name}' "
                    "is not in apps/deployment-apps or apps-manifest.yml (deployment-apps)"
                )

if errors:
    print("App checks FAILED:")
    for error in errors:
        print(f"  - {error}")
    sys.exit(1)
print(f"App checks passed: {len(conf_files)} .conf files, {len(app_dirs)} apps, "
      f"{len(defined_indexes)} indexes")
