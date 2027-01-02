#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for 777genius__agent-teams-ai-c_1ccc143 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
set -euo pipefail
cd /testbed

# --- toolchain setup (mirrors eval_script.sh) ---
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

EXTRACTOR_TEST="test/main/services/team/ChangeExtractorScopePromax.promax_v21.test.ts"

cleanup() {
  rm -f "/testbed/${EXTRACTOR_TEST}"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Enhancement 1: Windows drive-letter casing equivalence in fallback aggregation
# Enhancement 2: detailed task-change cache must distinguish every scope input
# ---------------------------------------------------------------------------
cat > "/testbed/${EXTRACTOR_TEST}" <<'PROMAX_EOF'
import * as os from 'os';
import * as path from 'path';
import { afterEach, describe, expect, it, vi } from 'vitest';

import * as fs from 'fs/promises';

import { ChangeExtractorService } from '../../../../src/main/services/team/ChangeExtractorService';
import { setClaudeBasePathOverride } from '../../../../src/main/utils/pathDecoder';

function writeEntry(toolUseId: string, timestamp: string, filePath: string, content: string) {
  return (
    JSON.stringify({
      timestamp,
      type: 'assistant',
      message: {
        role: 'assistant',
        content: [
          {
            type: 'tool_use',
            id: toolUseId,
            name: 'Write',
            input: { file_path: filePath, content },
          },
        ],
      },
    }) + '\n'
  );
}

describe('ChangeExtractorService scope + path normalization (promax v2.1)', () => {
  let tmpDir: string | null = null;

  afterEach(async () => {
    setClaudeBasePathOverride(null);
    if (tmpDir) {
      await fs.rm(tmpDir, { recursive: true, force: true });
      tmpDir = null;
    }
  });

  it('merges fallback changes for the same Windows file across drive-letter casing', async () => {
    tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'promax-change-extractor-'));
    setClaudeBasePathOverride(tmpDir);

    const firstLogPath = path.join(tmpDir, 'first.jsonl');
    const secondLogPath = path.join(tmpDir, 'second.jsonl');
    await fs.writeFile(
      firstLogPath,
      writeEntry('tool-1', '2026-03-01T10:00:00.000Z', 'C:\\repo\\src\\same.ts', 'first\n'),
      'utf8'
    );
    await fs.writeFile(
      secondLogPath,
      writeEntry('tool-2', '2026-03-01T10:01:00.000Z', 'c:/repo/src/same.ts', 'second\n'),
      'utf8'
    );

    const service = new ChangeExtractorService(
      {
        findLogsForTask: vi.fn(async () => [
          { filePath: firstLogPath, memberName: 'alice' },
          { filePath: secondLogPath, memberName: 'alice' },
        ]),
        findMemberLogPaths: vi.fn(async () => []),
      } as any,
      {
        parseBoundaries: vi.fn(async () => ({
          boundaries: [],
          scopes: [],
          isSingleTaskSession: true,
          detectedMechanism: 'none' as const,
        })),
      } as any,
      { getConfig: vi.fn(async () => ({ projectPath: 'C:\\repo' })) } as any
    );

    const result = await service.getTaskChanges('team-a', '1', {
      owner: 'alice',
      status: 'completed',
    });

    expect(result.files).toHaveLength(1);
    expect(result.files[0]?.relativePath).toBe('src/same.ts');
    expect(result.totalLinesAdded).toBe(2);
  });

  it('keys the detailed task-change cache by since and intervals, not just team/task/owner', async () => {
    tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'promax-change-extractor-'));
    setClaudeBasePathOverride(tmpDir);

    const logPath = path.join(tmpDir, 'alice.jsonl');
    await fs.writeFile(
      logPath,
      writeEntry('tool-1', '2026-03-01T10:00:00.000Z', '/repo/src/file.ts', 'export const value = 1;\n'),
      'utf8'
    );

    const findLogsForTask = vi.fn(async () => [{ filePath: logPath, memberName: 'alice' }]);
    const service = new ChangeExtractorService(
      {
        findLogsForTask,
        findMemberLogPaths: vi.fn(async () => []),
      } as any,
      {
        parseBoundaries: vi.fn(async () => ({
          boundaries: [],
          scopes: [],
          isSingleTaskSession: true,
          detectedMechanism: 'none' as const,
        })),
      } as any,
      { getConfig: vi.fn(async () => ({ projectPath: '/repo' })) } as any
    );

    const base = {
      owner: 'alice',
      status: 'completed',
      intervals: [{ startedAt: '2026-03-01T09:00:00.000Z' }],
      since: '2026-03-01T08:58:00.000Z',
    };

    const first = await service.getTaskChanges('team-a', '1', base);
    expect(first.files).toHaveLength(1);

    // Identical scope inputs may legitimately be served from cache.
    await service.getTaskChanges('team-a', '1', { ...base });
    expect(findLogsForTask).toHaveBeenCalledTimes(1);

    // A different `since` is a different scope and must not reuse the cache.
    const differentSince = await service.getTaskChanges('team-a', '1', {
      ...base,
      since: '2026-03-01T07:00:00.000Z',
    });
    expect(differentSince.files).toHaveLength(1);
    expect(findLogsForTask).toHaveBeenCalledTimes(2);
    expect(findLogsForTask.mock.calls[1]?.[2]).toMatchObject({
      since: '2026-03-01T07:00:00.000Z',
    });

    // A different interval scope is a different scope and must not reuse the cache.
    await service.getTaskChanges('team-a', '1', {
      ...base,
      intervals: [{ startedAt: '2026-03-01T11:00:00.000Z' }],
    });
    expect(findLogsForTask).toHaveBeenCalledTimes(3);

    // A different status is a different scope and must not reuse the cache.
    await service.getTaskChanges('team-a', '1', { ...base, status: 'in_progress' });
    expect(findLogsForTask).toHaveBeenCalledTimes(4);
  });
});
PROMAX_EOF

set +e
pnpm exec vitest run "${EXTRACTOR_TEST}"
exit_code=$?
set -e

echo "PROMAX_ENHANCED_EXIT_CODE=${exit_code}"
exit $exit_code
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: 777genius__agent-teams-ai-c_1ccc143 (TS)
# Verifies ChangeExtractorService cache distinguishes explicit intervals: [] (unrestricted)
# from omitted intervals (inherits persisted task metadata workIntervals).
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

TEST_FILE="test/main/services/team/ChangeExtractorEmptyIntervals.promax_r2.test.ts"
trap 'rm -f "/testbed/$TEST_FILE"' EXIT

cat > "/testbed/$TEST_FILE" <<'EOF_TS'
import * as os from 'os';
import * as path from 'path';
import * as fs from 'fs/promises';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { ChangeExtractorService } from '../../../../src/main/services/team/ChangeExtractorService';
import { setClaudeBasePathOverride } from '../../../../src/main/utils/pathDecoder';

function writeEntry(toolUseId: string, timestamp: string, filePath: string, content: string) {
  return (
    JSON.stringify({
      timestamp,
      type: 'assistant',
      message: {
        role: 'assistant',
        content: [
          {
            type: 'tool_use',
            id: toolUseId,
            name: 'Write',
            input: { file_path: filePath, content },
          },
        ],
      },
    }) + '\n'
  );
}

describe('Promax R2: empty intervals vs omitted intervals cache distinction', () => {
  let tmpDir: string | null = null;

  afterEach(async () => {
    setClaudeBasePathOverride(null);
    if (tmpDir) {
      await fs.rm(tmpDir, { recursive: true, force: true });
      tmpDir = null;
    }
  });

  it('does not reuse an explicit intervals:[] cached result when intervals is omitted', async () => {
    tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'promax-r2-intervals-'));
    setClaudeBasePathOverride(tmpDir);

    const metaDir = path.join(tmpDir, 'tasks', 'team-a');
    await fs.mkdir(metaDir, { recursive: true });
    await fs.writeFile(
      path.join(metaDir, '1.json'),
      JSON.stringify({
        id: '1',
        subject: 'Scoped task',
        status: 'completed',
        owner: 'alice',
        workIntervals: [{ startedAt: '2026-03-01T10:00:00.000Z', completedAt: '2026-03-01T10:05:00.000Z' }],
      }),
      'utf8'
    );

    const logPath = path.join(tmpDir, 'alice.jsonl');
    await fs.writeFile(
      logPath,
      writeEntry('t1', '2026-03-01T10:02:00.000Z', '/repo/src/inside.ts', 'in\n') +
        writeEntry('t2', '2026-03-01T12:00:00.000Z', '/repo/src/outside.ts', 'out\n'),
      'utf8'
    );

    const makeService = () =>
      new ChangeExtractorService(
        {
          findLogsForTask: vi.fn(async () => [{ filePath: logPath, memberName: 'alice' }]),
          findMemberLogPaths: vi.fn(async () => []),
        } as any,
        {
          parseBoundaries: vi.fn(async () => ({
            boundaries: [],
            scopes: [],
            isSingleTaskSession: true,
            detectedMechanism: 'none' as const,
          })),
        } as any,
        { getConfig: vi.fn(async () => ({ projectPath: '/repo' })) } as any
      );

    const freshOmitted = await makeService().getTaskChanges('team-a', '1', {
      owner: 'alice',
      status: 'completed',
    });

    const cachedService = makeService();
    const withEmpty = await cachedService.getTaskChanges('team-a', '1', {
      owner: 'alice',
      status: 'completed',
      intervals: [],
    });
    const afterOmitted = await cachedService.getTaskChanges('team-a', '1', {
      owner: 'alice',
      status: 'completed',
    });

    expect(freshOmitted.files.map((f) => f.relativePath)).toContain('src/inside.ts');
    expect(freshOmitted.files.map((f) => f.relativePath)).not.toContain('src/outside.ts');
    expect(withEmpty.files.map((f) => f.relativePath)).toContain('src/outside.ts');
    expect(afterOmitted.files.map((f) => f.relativePath).sort()).toEqual(
      freshOmitted.files.map((f) => f.relativePath).sort()
    );
  });
});
EOF_TS

set +e
pnpm exec vitest run "$TEST_FILE"
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"
