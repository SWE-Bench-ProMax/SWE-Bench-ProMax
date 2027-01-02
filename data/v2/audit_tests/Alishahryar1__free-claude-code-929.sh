#!/bin/bash
set -euo pipefail
cd /testbed

# --- toolchain setup (copied from eval_script.sh) --------------------------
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
    echo python3
}

PYTHON="$(resolve_python)"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

TEST_FILE="/testbed/tests/providers/test_promax_v21_enhance.py"
trap 'rm -f "$TEST_FILE"' EXIT

# --- additive enhancement tests -------------------------------------------
cat > "$TEST_FILE" <<'PROMAX_V21_TEST_EOF'
"""PROMAX v2.1 additive enhancement checks (black-box, production code paths).

These tests use only symbols that exist in the pre-refactor repository
(provider client classes, ``ProviderConfig``, ``InvalidRequestError``) and the
behaviour the problem statement requires to be preserved.
"""

from __future__ import annotations

from typing import Any

import pytest

from providers.base import ProviderConfig
from providers.cerebras.client import CerebrasProvider
from providers.exceptions import InvalidRequestError
from providers.fireworks.client import FireworksProvider

_OPAQUE = frozenset(
    {
        "model_dump",
        "model_dump_json",
        "model_copy",
        "model_fields",
        "model_fields_set",
        "model_extra",
        "dict",
        "json",
        "copy",
    }
)


class _Msg:
    """Lightweight Anthropic-shaped message."""

    def __init__(self, role: str = "user", content: Any = "hi", name: str | None = None):
        self.role = role
        self.content = content
        if name is not None:
            self.name = name

    def __getattr__(self, item: str) -> Any:
        if item.startswith("_") or item in _OPAQUE:
            raise AttributeError(item)
        return None


class _Req:
    """Lightweight Anthropic-shaped Messages request."""

    def __init__(self, **kwargs: Any):
        self.model = "promax-test-model"
        self.messages = [_Msg(name="alice")]
        self.max_tokens = 1024
        self.system = None
        self.tools = None
        self.stream = True
        self.extra_body = None
        self.thinking = None
        for key, value in kwargs.items():
            setattr(self, key, value)

    def __getattr__(self, item: str) -> Any:
        if item.startswith("_") or item in _OPAQUE:
            raise AttributeError(item)
        return None


def _fireworks() -> FireworksProvider:
    return FireworksProvider(ProviderConfig(api_key="promax_test_key"))


def _cerebras() -> CerebrasProvider:
    return CerebrasProvider(ProviderConfig(api_key="promax_test_key"))


# --- Fireworks: validate-then-merge extra_body policy ----------------------


def test_fireworks_extra_body_rejects_reserved_field_override() -> None:
    req = _Req(extra_body={"model": "hijack"})
    with pytest.raises(InvalidRequestError, match="model"):
        _fireworks()._build_request_body(req, thinking_enabled=False)


def test_fireworks_extra_body_merges_provider_specific_keys() -> None:
    req = _Req(extra_body={"custom_flag": True})

    body = _fireworks()._build_request_body(req, thinking_enabled=False)

    assert body["custom_flag"] is True
    assert body["model"] == "promax-test-model"
    assert body["stream"] is True


# --- Cerebras: real (unmocked) request-body construction -------------------


def test_cerebras_build_request_body_unmocked_production_path() -> None:
    req = _Req(extra_body={"cerebras_opt": 1})

    body = _cerebras()._build_request_body(req, thinking_enabled=False)

    assert body["max_completion_tokens"] == 1024
    assert "max_tokens" not in body
    assert body["extra_body"] == {"cerebras_opt": 1}

    messages = body["messages"]
    assert isinstance(messages, list) and messages
PROMAX_V21_TEST_EOF

# --- run: migrated-provider suites that the official eval never executes ---
if command -v uv >/dev/null 2>&1; then
    RUNNER=(uv run pytest)
else
    RUNNER=("$PYTHON" -m pytest)
fi

set +e
"${RUNNER[@]}" \
    tests/providers/test_promax_v21_enhance.py \
    tests/providers/test_zai.py \
    tests/providers/test_kimi.py \
    tests/providers/test_fireworks.py \
    tests/providers/test_mistral.py \
    tests/providers/test_codestral.py \
    tests/providers/test_deepseek.py \
    tests/providers/test_converter.py \
    -p no:cacheprovider -n0 -q --tb=short
exit_code=$?
set -e

echo "PROMAX_V21_ENHANCED_EXIT_CODE=${exit_code}"
exit $exit_code
