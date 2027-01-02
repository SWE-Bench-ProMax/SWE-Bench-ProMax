#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: netease-youdao__LobsterAI-2080 (TS)
# 1) buildSelectedKitContextPrompt([], populatedMarketplace, {}) returns undefined
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

TEST_FILE="src/renderer/components/cowork/selectedKitContextPrompt.promax_r2.test.ts"
if [ -e "/testbed/$TEST_FILE" ]; then echo "Refusing to overwrite existing $TEST_FILE" >&2; exit 2; fi
trap 'rm -f "/testbed/$TEST_FILE"' EXIT

cat > "/testbed/$TEST_FILE" <<'EOF_TS'
import { describe, expect, it } from 'vitest';
import { buildSelectedKitContextPrompt } from './selectedKitContextPrompt';
import type { MarketplaceKit } from '../../types/kit';

describe('Promax R2: selectedKitContextPrompt edge cases', () => {
  it('produces no Kit context prompt when kitIds is empty even if marketplace has kits', () => {
    const marketplaceKits: MarketplaceKit[] = [
      {
        id: 'design',
        name: 'Design Kit',
        description: 'Design workflows',
        version: '1.0.0',
        skills: {
          bundle: 'design-bundle',
          list: [{ id: 'ui-review', name: 'UI Review' }],
        },
        mcpServers: [{ id: 'figma', name: 'Figma' }],
        connectors: [{ id: 'github', name: 'GitHub' }],
      } as MarketplaceKit,
    ];
    const prompt = buildSelectedKitContextPrompt([], marketplaceKits, {});
    expect(prompt).toBeUndefined();
  });

});
EOF_TS

set +e
./node_modules/.bin/vitest run "$TEST_FILE"
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
