#!/bin/bash
set -euo pipefail
cd /testbed

# ---------------------------------------------------------------------------
# PATH / toolchain setup (copied from eval_script.sh)
# ---------------------------------------------------------------------------
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

resolve_python() {
    if [ -n "${PROMAX_ENV_PYTHON:-}" ] && [ -x "${PROMAX_ENV_PYTHON}" ]; then
        echo "${PROMAX_ENV_PYTHON}"
        return
    fi
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python /usr/local/bin/python /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            if "$candidate" -c "import pytest" >/dev/null 2>&1; then
                echo "$candidate"
                return
            fi
        fi
    done
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python /usr/local/bin/python /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            echo "$candidate"
            return
        fi
    done
    echo python3
}

PYTHON="$(resolve_python)"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

# ---------------------------------------------------------------------------
# ADDITIVE enhancement test file (never touches existing tests)
# ---------------------------------------------------------------------------
TEST_FILE="/testbed/tests/v1/test_task_fields_promax_v21_test.py"
trap 'rm -f "$TEST_FILE"' EXIT
cat > "$TEST_FILE" <<'PROMAX_V21_TEST_EOF'
"""ProMax V2.1 additive black-box checks for the public `Task` / `WireTask` prompt contract.

Covers the base-commit contract preserved across the field rename:
  `WireTask` (the permissive wire/disk task type) only relaxes *extra* fields; `prompt`
  itself stays required, so a malformed wire payload missing it fails validation instead
  of silently becoming `prompt=None` (which means "no opening prompt" elsewhere).

Only public API is used: `vf.Task`, `vf.WireTask`, `vf.WireTrace`.
"""

import json

import pytest
from pydantic import ValidationError

import verifiers.v1 as vf


def test_task_prompt_field_is_public_and_required():
    task = vf.Task(idx=0, prompt="q")
    assert task.prompt == "q"
    assert task.idx == 0

    # `prompt` is required: no implicit default.
    with pytest.raises(ValidationError):
        vf.Task(idx=0)


def test_wire_task_keeps_prompt_required():
    """`WireTask` relaxes only unknown/extra fields — `prompt` stays required."""
    wt = vf.WireTask(idx=0, prompt="q", answer="gold")
    assert wt.prompt == "q"
    assert wt.model_extra == {"answer": "gold"}

    with pytest.raises(ValidationError):
        vf.WireTask(idx=0)

    with pytest.raises(ValidationError):
        vf.WireTask(idx=0, answer="gold")


def test_wire_trace_rejects_task_without_prompt():
    tr = vf.Trace(task=vf.Task(idx=0, prompt="q"))
    data = json.loads(tr.model_dump_json(exclude_none=True))

    # sanity: the well-formed dump loads
    assert vf.WireTrace.model_validate(data).task.prompt == "q"

    del data["task"]["prompt"]
    with pytest.raises(ValidationError):
        vf.WireTrace.model_validate(data)
PROMAX_V21_TEST_EOF

# ---------------------------------------------------------------------------
# Run only the new file (offline, no installs; same runner as eval_script.sh)
# ---------------------------------------------------------------------------
set +e
uv run pytest tests/v1/test_task_fields_promax_v21_test.py -vv -m "not prime_sandbox" -p no:cacheprovider --no-cov --tb=short
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
