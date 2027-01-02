#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for lumina-layer-studio__Lumina-Layers-c_2442e44 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

resolve_python() {
    if [ -n "${PROMAX_ENV_PYTHON:-}" ] && [ -x "${PROMAX_ENV_PYTHON}" ]; then
        echo "${PROMAX_ENV_PYTHON}"; return
    fi
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python /usr/local/bin/python /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            if "$candidate" -c "import pytest" >/dev/null 2>&1; then echo "$candidate"; return; fi
        fi
    done
    echo python3
}
PYTHON="$(resolve_python)"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

WORK="$(mktemp -d /tmp/promax_lum244_XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/test_enhanced_color_mode.py" <<'ENH_EOF'
"""Pure black-box checks for LUTMetadata color_mode serialization, preservation, and propagation."""
import inspect
import json
import os
import tempfile

import numpy as np
import pytest

from config import LUTMetadata, PaletteEntry
from utils.lut_manager import LUTManager


def test_none_color_mode_and_legacy_dict_restore_none():
    meta = LUTMetadata(
        palette=[PaletteEntry(color="White", material="PLA Basic")],
        color_mode=None,
    )
    d = meta.to_dict()
    assert d.get("color_mode") is None
    assert LUTMetadata.from_dict(d).color_mode is None


# ---------------------------------------------------------------------------
# Bug: stored_mode_alias_rewritten
# problem.md: keyed JSON must load back with the SAME color_mode string;
#             an explicit top-level "color_mode" wins over any inference.
# ---------------------------------------------------------------------------

def _write_keyed_json(stored_mode):
    data = {
        "color_mode": stored_mode,
        "palette": {
            "White": {"material": "PLA Basic"},
            "Cyan": {"material": "PLA Basic"},
            "Magenta": {"material": "PLA Basic"},
            "Yellow": {"material": "PLA Basic"},
        },
        "max_color_layers": 5,
        "entries": [{"rgb": [255, 255, 255], "recipe": ["White"]}],
    }
    fd, path = tempfile.mkstemp(suffix=".json")
    os.close(fd)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False)
    return path


@pytest.mark.parametrize("stored_mode", ["RYBW", "8-Color", "My Custom Mode 42"])
def test_stored_color_mode_string_is_not_rewritten(stored_mode):
    path = _write_keyed_json(stored_mode)
    try:
        _rgb, _stacks, meta = LUTManager._load_keyed_json(path, "lumina_lut")
        assert meta.color_mode == stored_mode, (
            f"_load_keyed_json rewrote stored color_mode: "
            f"{meta.color_mode!r} != {stored_mode!r}"
        )
        inferred = LUTManager._infer_color_mode_from_json(path)
        assert inferred == stored_mode, (
            f"_infer_color_mode_from_json rewrote stored color_mode: "
            f"{inferred!r} != {stored_mode!r}"
        )
    finally:
        os.unlink(path)


# ---------------------------------------------------------------------------
# End-to-end: LUTManager.infer_default_metadata accepts caller-supplied mode
# and persists it through save_keyed_json / load_lut_with_metadata.
# ---------------------------------------------------------------------------

def test_infer_default_metadata_records_passed_mode_for_merge_modes():
    sig = inspect.signature(LUTManager.infer_default_metadata)
    params = list(sig.parameters.values())
    for mode in ("5-Color Extended", "8-Color Max"):
        if "color_mode" in sig.parameters:
            meta = LUTManager.infer_default_metadata(
                "lumina_lut", "/tmp/lumina_lut.json", 0, color_mode=mode
            )
        elif len(params) >= 4:
            meta = LUTManager.infer_default_metadata(
                "lumina_lut", "/tmp/lumina_lut.json", 0, mode
            )
        else:
            pytest.fail(
                f"infer_default_metadata has no 4th parameter to pass known color_mode: {sig}"
            )
        assert meta.color_mode == mode
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "lumina_lut.json")
            n_pal = max(len(meta.palette), 1)
            rgb = np.zeros((4, 3), dtype=np.uint8)
            stacks = np.zeros((4, max(meta.max_color_layers, 1)), dtype=np.int32)
            stacks[:] = 0
            assert n_pal >= 1
            LUTManager.save_keyed_json(p, rgb, stacks, meta)
            with open(p, "r", encoding="utf-8") as f:
                raw = json.load(f)
            assert raw.get("color_mode") == mode, (
                f"saved LUT JSON must record color_mode={mode!r}, got {raw.get('color_mode')!r}"
            )
            _r, _s, loaded = LUTManager.load_lut_with_metadata(p)
            assert loaded.color_mode == mode
ENH_EOF

set +e
"$PYTHON" -m pytest "$WORK/test_enhanced_color_mode.py" -p no:randomly -v --tb=short
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: lumina-layer-studio__Lumina-Layers-c_2442e44
# Verifies api/routers/extractor.py merge endpoints propagate known color_mode
# ("5-Color Extended" and "8-Color Max") into the saved keyed LUT JSON on disk.
set -euo pipefail
cd /testbed

for extra in /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

resolve_python() {
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            if "$candidate" -c "import pytest, fastapi, numpy" >/dev/null 2>&1; then
                echo "$candidate"; return
            fi
        fi
    done
    echo python3
}
PYTHON="$(resolve_python)"

WORK="$(mktemp -d /tmp/promax_r2_lum244_XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/test_merge_propagation.py" <<'EOF_PY'
import json
import os
import sys
from unittest.mock import MagicMock

sys.path.insert(0, "/testbed")

import config
import api.routers.extractor as extractor_mod
from api.routers.extractor import extractor_merge_5color_extended, extractor_merge_8color


def _write_page(path, colors, rgb_rows):
    data = {
        "palette": {c: {"material": "PLA Basic"} for c in colors},
        "max_color_layers": 1,
        "entries": [{"rgb": r, "recipe": [colors[0]]} for r in rgb_rows],
    }
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f)


def _make_mocks():
    store = MagicMock()
    store.create.return_value = "promax-session-1"
    registry = MagicMock()
    registry.register_path.return_value = "promax-file-1"
    registry.register_bytes.return_value = "promax-prev-1"
    return store, registry


def test_merge_5color_extended_records_color_mode(monkeypatch, tmp_path):
    assets = tmp_path / "assets"
    assets.mkdir()
    pal5 = ["White", "Cyan", "Magenta", "Yellow", "Black"]
    _write_page(assets / "temp_5c_ext_page_1.json", pal5, [[10, 20, 30], [40, 50, 60]])
    _write_page(assets / "temp_5c_ext_page_2.json", pal5, [[70, 80, 90], [100, 110, 120]])

    out_lut = str(tmp_path / "merged_5c.json")
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(config, "LUT_FILE_PATH", out_lut)
    monkeypatch.setattr(extractor_mod, "LUT_FILE_PATH", out_lut, raising=False)

    store, registry = _make_mocks()
    extractor_merge_5color_extended(store=store, registry=registry)
    assert os.path.exists(out_lut)
    saved = json.load(open(out_lut, encoding="utf-8"))
    assert saved.get("color_mode") == "5-Color Extended", f"Expected '5-Color Extended', got {saved.get('color_mode')!r}"


def test_merge_8color_records_color_mode(monkeypatch, tmp_path):
    assets = tmp_path / "assets"
    assets.mkdir()
    pal8 = ["White", "Cyan", "Magenta", "Yellow", "Black", "Red", "Green", "Blue"]
    _write_page(assets / "temp_8c_page_1.json", pal8, [[10, 20, 30], [40, 50, 60]])
    _write_page(assets / "temp_8c_page_2.json", pal8, [[70, 80, 90], [100, 110, 120]])

    out_lut = str(tmp_path / "merged_8c.json")
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(config, "LUT_FILE_PATH", out_lut)
    monkeypatch.setattr(extractor_mod, "LUT_FILE_PATH", out_lut, raising=False)

    store, registry = _make_mocks()
    extractor_merge_8color(store=store, registry=registry)
    assert os.path.exists(out_lut)
    saved = json.load(open(out_lut, encoding="utf-8"))
    assert saved.get("color_mode") == "8-Color Max", f"Expected '8-Color Max', got {saved.get('color_mode')!r}"
EOF_PY

set +e
"$PYTHON" -m pytest "$WORK/test_merge_propagation.py" -v --tb=short
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"
