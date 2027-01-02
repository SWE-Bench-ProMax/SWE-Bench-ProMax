#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive structured-artifact check:
#   lumina-layer-studio__Lumina-Layers-c_9bccaf3 (Python)
# Validates the shipped BambuStudio A1 mini 3MF slicer profile JSON directly (without depending on
# golden.patch's unwired bambu_3mf_writer.py printer_id kwarg):
# 1) Locates the A1 mini BambuStudio slicer profile JSON on disk (excluding OrcaSlicer & metadata JSONs)
# 2) If it is a partial overlay missing printable_area/printable_height, merges it onto the repo's
#    base bambu_config_template.json (matching runtime overlay behavior)
# 3) Asserts resolved printable_area bbox == 180x180 and printable_height == 180 (not H2D 350x320x325)
set -euo pipefail
cd /testbed

for extra in /opt/venv/bin /testbed/.venv/bin /opt/conda/bin /usr/local/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

PY_BIN="$(command -v python3 || command -v python)"

set +e
"$PY_BIN" - <<'EOF_PY'
import json
import pathlib
import sys

root = pathlib.Path("/testbed")

# Load base H2D template if present (used by overlay-style implementations)
base_tpl = {}
for cand in [
    root / "utils" / "bambu_config_template.json",
    root / "bambu_config_template.json",
    *root.rglob("bambu_config_template.json"),
]:
    if cand.is_file():
        base_tpl = json.loads(cand.read_text(encoding="utf-8"))
        break

# Find all A1 mini BambuStudio slicer template JSONs (exclude tests, node_modules, .git, orca, metadata)
slicer_jsons = []
for p in sorted(root.rglob("*.json")):
    rel = str(p.relative_to(root))
    low = rel.lower()
    if any(skip in low for skip in [".git/", "node_modules/", "tests/", "frontend/", "orca"]):
        continue
    if "a1" not in low or "mini" not in low:
        continue
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        continue
    if not isinstance(data, dict):
        continue
    # Skip pure printer registry metadata JSONs (which declare "id" / "bed_width" rather than slicer settings)
    is_metadata = ("id" in data and "bed_width" in data and "printable_area" not in data and "print_compatible_printers" not in data)
    if is_metadata:
        continue
    # Must look like a BambuStudio slicer config/overlay (has at least one BambuStudio setting key)
    slicer_markers = {
        "printable_area", "printable_height", "print_compatible_printers",
        "printer_settings_id", "printer_model", "gcode_flavor", "nozzle_diameter",
        "machine_start_gcode", "layer_height", "inherits",
    }
    if not (slicer_markers & set(data.keys())):
        continue
    slicer_jsons.append((rel, data))

# Prefer explicit bambustudio filename if multiple exist alongside generic ones
explicit = [x for x in slicer_jsons if "bambustudio" in x[0].lower()]
targets = explicit if explicit else slicer_jsons

if not targets:
    print("PROMAX_R2_FAIL: no BambuStudio A1 mini slicer template JSON found in repository")
    sys.exit(1)

def parse_bbox(area):
    if not isinstance(area, list) or len(area) < 4:
        return None
    xs, ys = [], []
    for pt in area:
        if not isinstance(pt, str) or "x" not in pt:
            return None
        a, b = pt.split("x", 1)
        xs.append(float(a))
        ys.append(float(b))
    return (max(xs) - min(xs), max(ys) - min(ys))

errors = []
for rel, raw in targets:
    merged = dict(base_tpl)
    merged.update(raw)

    bbox = parse_bbox(merged.get("printable_area"))
    ph_raw = merged.get("printable_height")
    try:
        ph = float(ph_raw) if ph_raw is not None else None
    except (TypeError, ValueError):
        ph = None

    compat = merged.get("print_compatible_printers")
    if isinstance(compat, str):
        compat_list = [compat]
    elif isinstance(compat, list):
        compat_list = [str(x) for x in compat]
    else:
        compat_list = []

    print(
        f"CHECK {rel}: keys={len(raw)} bbox={bbox} printable_height={ph} "
        f"print_compatible_printers={compat_list}"
    )

    if bbox != (180.0, 180.0):
        errors.append(f"{rel}: expected printable_area bbox (180.0, 180.0), got {bbox} (raw={raw.get('printable_area')})")
    if ph != 180.0:
        errors.append(f"{rel}: expected printable_height 180.0, got {ph} (raw={raw.get('printable_height')})")

if errors:
    for e in errors:
        print("PROMAX_R2_FAIL:", e)
    sys.exit(1)

print(f"PROMAX_R2_PASS: verified {len(targets)} A1 mini BambuStudio profile JSON(s) (180x180x180 printable volume)")
EOF_PY
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
