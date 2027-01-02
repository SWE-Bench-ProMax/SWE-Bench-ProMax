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
    echo python3
}
PYTHON="$(resolve_python)"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

# ---------------------------------------------------------------------------
# ADDITIVE enhancement test (100% black box).
#
# Adopted item: ref_response_object_resolution
#   An operation whose response for a status code is a `$ref` to
#   `#/components/responses/*` must parse exactly as if the referenced response
#   object had been written inline: the referenced `description` must reach the
#   emitted response node, every declared response content type must be
#   emitted, and the referenced media-type schemas must actually be parsed
#   (not degraded to the empty / `any` fallback). Resolution must also work
#   when a global `contentType` option is configured, and must not mutate the
#   source document (problem.md: "The parser should not depend on mutating the
#   source OpenAPI document ... Repeated reads of path items, parameters,
#   request bodies, responses, schemas, and operations should resolve
#   references consistently without changing the original parsed document.").
#
# This drives only the very same test-facing API the graded
# `packages/adapter-oas/src/parser.test.ts` already drives:
#   `createRefs`                from `./refs.ts`
#   `getOperations`             from `./operation.ts`
#   `createSchemaParser`        from `./parser.ts`
#   `DEFAULT_PARSER_OPTIONS`    from `./constants.ts`
# so it adds no architectural requirement beyond the official suite. It mirrors
# the official `$ref requestBody` test one-for-one, on responses.
#
# NOTE: no existing test file is touched; one new file is added and removed
# again on exit.
# ---------------------------------------------------------------------------

TEST_FILE="packages/adapter-oas/src/responseRef.promax_v21.test.ts"
cleanup() { rm -f "/testbed/${TEST_FILE}"; }
trap cleanup EXIT

cat > "/testbed/${TEST_FILE}" <<'PROMAX_V21_TEST_EOF'
import type { ast } from '@kubb/ast'
import { describe, expect, it } from 'vitest'
import { DEFAULT_PARSER_OPTIONS } from './constants.ts'
import { getOperations } from './operation.ts'
import { createSchemaParser } from './parser.ts'
import { createRefs } from './refs.ts'
import type { ContentType, Document } from './types.ts'

// Same shape as the helper used by parser.test.ts: parse a whole document into
// operation nodes through the public parser seam.
function parseOperations(document: Document, options: { contentType?: ContentType } = {}): Array<ast.OperationNode> {
  const { contentType } = options
  const mergedOptions = { ...DEFAULT_PARSER_OPTIONS }

  const refs = createRefs(document)
  const { parseOperation } = createSchemaParser({ document, refs, contentType })

  return getOperations(document, refs)
    .map((operation) => parseOperation(mergedOptions, operation))
    .filter((op): op is ast.OperationNode => op !== null && op !== undefined)
}

const documentWithRefResponse = {
  openapi: '3.1.0',
  info: { title: 'Test', version: '1.0.0' },
  paths: {
    '/things': {
      get: {
        operationId: 'getThing',
        responses: { '200': { $ref: '#/components/responses/ThingResponse' } },
      },
    },
  },
  components: {
    responses: {
      ThingResponse: {
        description: 'a thing',
        content: {
          'application/json': { schema: { type: 'object', properties: { id: { type: 'string' } } } },
          'application/xml': { schema: { type: 'string' } },
        },
      },
    },
  },
} as unknown as Document

function getThing(options: { contentType?: ContentType } = {}): ast.OperationNode {
  const document = JSON.parse(JSON.stringify(documentWithRefResponse)) as Document
  const op = parseOperations(document, options).find((o) => o.operationId === 'getThing')

  expect(op).toBeDefined()

  return op as ast.OperationNode
}

describe('$ref response resolution', () => {
  it('resolves the description of a $ref response', () => {
    const op = getThing()

    expect(op.responses).toHaveLength(1)
    expect(op.responses[0]!.description).toBe('a thing')
  })

  it('emits every content type declared on a $ref response', () => {
    const op = getThing()
    const contentTypes = (op.responses[0]!.content ?? []).map((c) => c.contentType).sort()

    expect(contentTypes).toStrictEqual(['application/json', 'application/xml'])
  })

  it('parses the media type schemas of a $ref response instead of the empty fallback', () => {
    const op = getThing()
    const content = op.responses[0]!.content ?? []

    const jsonEntry = content.find((c) => c.contentType === 'application/json')
    expect(jsonEntry).toBeDefined()
    expect(jsonEntry!.schema.type).toBe('object')

    const xmlEntry = content.find((c) => c.contentType === 'application/xml')
    expect(xmlEntry).toBeDefined()
    expect(xmlEntry!.schema.type).toBe('string')
  })

  it('still resolves a $ref response when a global contentType option is set', () => {
    const op = getThing({ contentType: 'application/json' })

    expect(op.responses[0]!.description).toBe('a thing')

    const jsonEntry = (op.responses[0]!.content ?? []).find((c) => c.contentType === 'application/json')
    expect(jsonEntry).toBeDefined()
    expect(jsonEntry!.schema.type).toBe('object')
  })

  it('does not mutate the source document while resolving the $ref response, and parses identically on a repeated read', () => {
    const document = JSON.parse(JSON.stringify(documentWithRefResponse)) as Document
    const before = JSON.stringify(document)

    const first = parseOperations(document)
    expect(JSON.stringify(document)).toBe(before)

    const second = parseOperations(document)
    expect(JSON.stringify(document)).toBe(before)
    expect(second).toEqual(first)
  })
})
PROMAX_V21_TEST_EOF

# ---------------------------------------------------------------------------
# Run ONLY the new file. `pnpm test -- <file>` would forward the path after a
# bare `--`, which vitest treats as pass-through argv (the whole suite runs and
# the filter is silently ignored), so invoke the cached local vitest binary
# directly with the repo's own config. No network, no installs.
# ---------------------------------------------------------------------------
VITEST_BIN=""
for candidate in /testbed/node_modules/.bin/vitest /testbed/packages/adapter-oas/node_modules/.bin/vitest; do
    if [ -x "$candidate" ]; then
        VITEST_BIN="$candidate"
        break
    fi
done

LOG=/tmp/promax_v21_responseref.log

echo "=== Running PROMAX V2.1 enhancement tests ==="
set +e
if [ -n "$VITEST_BIN" ]; then
    "$VITEST_BIN" run --config ./configs/vitest.config.ts --reporter=verbose "${TEST_FILE}" 2>&1 | tee "$LOG"
    exit_code=${PIPESTATUS[0]}
else
    pnpm exec vitest run --config ./configs/vitest.config.ts --reporter=verbose "${TEST_FILE}" 2>&1 | tee "$LOG"
    exit_code=${PIPESTATUS[0]}
fi
set -e

# Guard against a vacuous pass (filter matched nothing / file not collected).
if [ "$exit_code" -eq 0 ]; then
    if ! grep -q "responseRef.promax_v21.test.ts" "$LOG"; then
        echo "PROMAX_V21_ERROR: enhancement test file was not collected by vitest"
        exit_code=1
    elif ! grep -qE "Tests[[:space:]]+.*[1-9]" "$LOG"; then
        echo "PROMAX_V21_ERROR: no tests were executed"
        exit_code=1
    fi
fi

echo "OMNIGRIL_ENHANCED_EXIT_CODE=${exit_code}"
exit $exit_code
