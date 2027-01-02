#!/bin/bash
set -euo pipefail
cd /testbed

# ---- toolchain setup (mirrors eval_script.sh) ----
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

# ---- additive test file (never touches existing tests) ----
mkdir -p tests/unit
TEST_FILE="tests/unit/test_tree_parsing_promax_v21_test.py"
trap 'rm -f "$TEST_FILE"' EXIT
cat > "$TEST_FILE" <<'PROMAX_V21_TEST_EOF'
# -*- coding: utf-8 -*-
"""Additive black-box tests: table-row proxy extraction behaviour."""

from lxml import etree

from fetcher.baseFetcher import BaseFetcher


class TestLabeledPortCell(object):
    """A port cell carrying a label must still be recognised."""

    def test_labeled_port_cell(self):
        html = "<table><tr><td>1.2.3.4</td><td>Port: 8080</td></tr></table>"
        result = BaseFetcher.parseProxiesFromTree(etree.HTML(html))
        assert set(result) == {"1.2.3.4:8080"}, result

    def test_labeled_port_cell_with_trailing_text(self):
        html = ("<table><tr><td>Host 10.20.30.40</td>"
                "<td>端口 8081 (HTTP)</td></tr></table>")
        result = BaseFetcher.parseProxiesFromTree(etree.HTML(html))
        assert set(result) == {"10.20.30.40:8081"}, result


class TestPortBeforeIpCell(object):
    """Column order between IP cell and port cell must not matter."""

    def test_port_cell_precedes_ip_cell(self):
        html = ("<table>"
                "<tr><td>3128</td><td>5.6.7.8</td></tr>"
                "<tr><td>1.2.3.4</td><td>8080</td></tr>"
                "</table>")
        result = BaseFetcher.parseProxiesFromTree(etree.HTML(html))
        assert set(result) == {"5.6.7.8:3128", "1.2.3.4:8080"}, result


class TestRegressionGuards(object):
    """Behaviour already covered by the graded suite must stay intact."""

    def test_plain_rows_still_parse(self):
        html = ("<table><tr><th>IP</th><th>Port</th></tr>"
                "<tr><td>1.2.3.4</td><td>8080</td></tr>"
                "<tr><td>5.6.7.8</td><td>3128</td></tr></table>")
        result = BaseFetcher.parseProxiesFromTree(etree.HTML(html))
        assert set(result) == {"1.2.3.4:8080", "5.6.7.8:3128"}, result

    def test_none_and_empty_tree(self):
        assert BaseFetcher.parseProxiesFromTree(None) == []
        assert BaseFetcher.parseProxiesFromTree(etree.HTML("<table></table>")) == []

    def test_row_with_single_cell_ignored(self):
        html = "<table><tr><td>1.2.3.4</td></tr></table>"
        assert BaseFetcher.parseProxiesFromTree(etree.HTML(html)) == []
PROMAX_V21_TEST_EOF

set +e
$PYTHON -m pytest tests/unit/test_tree_parsing_promax_v21_test.py -p no:cacheprovider --no-cov -v --tb=short
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
