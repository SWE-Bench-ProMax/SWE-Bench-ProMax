#!/bin/bash
set -euo pipefail
cd /testbed

# --- Toolchain setup (mirrors eval_script.sh) ---------------------------------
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

# --- Additive, black-box enhancement test ------------------------------------
# Runs AFTER the official eval_script.sh succeeded (tree already built).
# Only new file(s) are added; no existing test is modified.

TEST_REL="src/ui/key/keyBindings_promax_v21.test.ts"
TEST_ABS="/testbed/packages/cli/${TEST_REL}"

cleanup() {
    rm -f "${TEST_ABS}"
}
trap cleanup EXIT

if [ ! -d "/testbed/packages/cli/src/ui/key" ]; then
    echo "MISSING_UNIFIED_KEY_MODULE_DIR: packages/cli/src/ui/key"
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi

cat > "${TEST_ABS}" <<'PROMAX_V21_TEST_EOF'
/**
 * @license
 * Copyright 2025 Google LLC
 * SPDX-License-Identifier: Apache-2.0
 */

// SWE-Bench-ProMax V2.1 additive enhancement tests.
// Black-box: only uses the public `KeyBinding` API documented in the task
// statement (packages/cli/src/ui/key/keyBindings.ts).

import { describe, it, expect } from 'vitest';
import { KeyBinding } from './keyBindings.js';

describe('KeyBinding parsing (promax v2.1 enhancements)', () => {
  // Enhancement: inherited_modifier_prefix
  // Only the documented modifier prefixes (ctrl/alt/shift/cmd + option/opt/meta
  // aliases) may be stripped. Inherited JavaScript object properties such as
  // `constructor` are NOT modifiers, so the whole remainder is the key name and
  // must be rejected as an invalid key.
  describe('inherited object properties are not modifier prefixes', () => {
    it('rejects "constructor+a"', () => {
      expect(() => new KeyBinding('constructor+a')).toThrow(
        'Invalid keybinding key: "constructor+a" in "constructor+a"',
      );
    });

    it('rejects "ctrl+constructor+a"', () => {
      expect(() => new KeyBinding('ctrl+constructor+a')).toThrow(
        'Invalid keybinding key: "constructor+a" in "ctrl+constructor+a"',
      );
    });

    it('rejects other inherited properties used as prefixes', () => {
      expect(() => new KeyBinding('hasOwnProperty+a')).toThrow(
        'Invalid keybinding key: ',
      );
      expect(() => new KeyBinding('toString+a')).toThrow(
        'Invalid keybinding key: ',
      );
    });

    // Control: genuine modifier prefixes (including the documented aliases)
    // still parse successfully.
    it('still accepts real modifier prefixes', () => {
      const binding = new KeyBinding('ctrl+option+a');
      expect(binding.key).toBe('a');
      expect(binding.ctrl).toBe(true);
      expect(binding.alt).toBe(true);
      expect(binding.shift).toBe(false);
      expect(binding.cmd).toBe(false);
    });
  });
});
PROMAX_V21_TEST_EOF

echo "=== Running additive promax v2.1 keybinding tests ==="
set +e
npm run test --workspace @google/gemini-cli -- "${TEST_REL}" --reporter=verbose
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
