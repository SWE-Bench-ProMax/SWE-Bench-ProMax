#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive targeted Node 22 TS harness: openmemind__memind-43 (TS)
# Note: The memind-43 Docker image omits node/pnpm; caller mounts host Node 22+ read-only at
# /usr/local/bin/node (or puts node in PATH) with --network none.
# Verifies two behavioral bugs in memind-ui TypeScript utilities:
# 1) use-table-url-state.ts: ensurePageInRange(3, { resetTo: 'last' }) with defaultPage=5 on page 9
#    sets pageKey to 3 rather than deleting pageKey (which would revert to out-of-range defaultPage=5)
# 2) api-client.ts: apiPost('/api/v1/notes', { title: 'note', body: 'remember this' }, ...)
#    serializes the full object as JSON body (both with and without a 3rd query arg) and preserves
#    ?trace=true when passed (catches 'body'-key options sniffing)
set -euo pipefail
cd /testbed

for extra in /usr/local/bin /usr/bin /opt/node/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

NODE_BIN="$(command -v node || true)"
if [ -z "$NODE_BIN" ]; then
    echo "PROMAX_R2_FAIL: node binary not found in container PATH (mount host Node 22+ read-only at /usr/local/bin/node)"
    exit 1
fi
NODE_MAJOR="$("$NODE_BIN" -p "process.versions.node.split('.')[0]" 2>/dev/null || echo 0)"
if [ "$NODE_MAJOR" -lt 22 ]; then
    echo "PROMAX_R2_FAIL: Node 22+ required for --experimental-strip-types (found $NODE_MAJOR)"
    exit 1
fi

WORK="$(mktemp -d /tmp/promax_r2_m43_XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/loader.mjs" <<'EOF_LOADER'
import { readFileSync, existsSync, statSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

function tryResolveFile(basePath) {
  const exts = ['', '.ts', '.tsx', '.js', '.mjs', '/index.ts', '/index.tsx', '/index.js', '/index.mjs'];
  for (const ext of exts) {
    const p = basePath + ext;
    if (existsSync(p) && statSync(p).isFile()) {
      return pathToFileURL(p).href;
    }
  }
  return null;
}

export async function resolve(specifier, context, nextResolve) {
  if (specifier === 'react') {
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(
        'export function useMemo(fn){return fn();}' +
        'export function useState(init){let v=typeof init==="function"?init():init; return [v,(nv)=>{v=typeof nv==="function"?nv(v):nv;}];}' +
        'export function useCallback(fn){return fn;}' +
        'export function useEffect(){}' +
        'export function useRef(v){return {current:v};}'
      ),
    };
  }
  if (specifier === 'react-router-dom' || specifier === 'react-router') {
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(
        'export function useInRouterContext(){return true;}' +
        'export function useSearchParams(){' +
        '  const sp = globalThis.__PROMAX_SP || new URLSearchParams();' +
        '  const setSp = (next) => {' +
        '    globalThis.__PROMAX_SP_SET = true;' +
        '    const cur = new URLSearchParams(globalThis.__PROMAX_SP || sp);' +
        '    const res = typeof next === "function" ? next(cur) : next;' +
        '    globalThis.__PROMAX_SP = res instanceof URLSearchParams ? res : new URLSearchParams(res);' +
        '  };' +
        '  return [sp, setSp];' +
        '}'
      ),
    };
  }
  if (specifier.endsWith('/mock-api') || specifier === './mock-api' || specifier === '@/lib/mock-api' || specifier === '@/mocks/mock-api') {
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(
        'export function isMockApiEnabled(){return false;}' +
        'export async function mockApiRequest(){throw new Error("mock disabled");}' +
        'export async function mockRequest(){throw new Error("mock disabled");}' +
        'export async function handleMockRequest(){throw new Error("mock disabled");}'
      ),
    };
  }
  if (specifier.startsWith('@/')) {
    const resolved = tryResolveFile(path.resolve('/testbed/memind-ui/src', specifier.slice(2)));
    if (resolved) return { shortCircuit: true, url: resolved };
  }
  if (specifier.startsWith('./') || specifier.startsWith('../')) {
    const base = context.parentURL ? path.dirname(fileURLToPath(context.parentURL)) : '/testbed/memind-ui/src';
    const resolved = tryResolveFile(path.resolve(base, specifier));
    if (resolved) return { shortCircuit: true, url: resolved };
  }
  return nextResolve(specifier, context);
}

export async function load(url, context, nextLoad) {
  if (url.startsWith('file://') && (url.endsWith('.ts') || url.endsWith('.tsx'))) {
    let src = readFileSync(fileURLToPath(url), 'utf8');
    // Stub Vite import.meta.env safely for Node execution
    src = src.replaceAll('import.meta.env', '({ VITE_MEMIND_MOCK_API: "false", DEV: false, MODE: "test" })');
    return { format: 'module-typescript', shortCircuit: true, source: src };
  }
  return nextLoad(url, context);
}
EOF_LOADER

cat > "$WORK/check.mjs" <<'EOF_TEST'
import assert from 'node:assert/strict';
import { register } from 'node:module';
import { pathToFileURL } from 'node:url';

register(pathToFileURL(process.argv[2]).href);

// 1) Check use-table-url-state.ts ensurePageInRange(3, { resetTo: 'last' }) with defaultPage=5 on page 9
const tableMod = await import(
  pathToFileURL('/testbed/memind-ui/src/hooks/use-table-url-state.ts').href
);
const useTableUrlState = tableMod.useTableUrlState;
assert.equal(typeof useTableUrlState, 'function', 'useTableUrlState must be exported');

function probeEnsurePageInRange(...args) {
  let navResult = null;
  let spResult = null;
  const initialSearch = { pageNo: 9 };
  globalThis.__PROMAX_SP = new URLSearchParams('pageNo=9');
  globalThis.__PROMAX_SP_SET = false;

  const state = useTableUrlState({
    search: initialSearch,
    navigate: (opts) => {
      navResult = typeof opts.search === 'function' ? opts.search({ ...initialSearch }) : opts.search;
    },
    searchParams: new URLSearchParams('pageNo=9'),
    setSearchParams: (updater) => {
      const res = typeof updater === 'function' ? updater(new URLSearchParams('pageNo=9')) : updater;
      spResult = res instanceof URLSearchParams ? res : new URLSearchParams(res);
    },
    pagination: { pageKey: 'pageNo', defaultPage: 5 },
  });

  assert.equal(typeof state.ensurePageInRange, 'function', 'useTableUrlState must return ensurePageInRange');
  state.ensurePageInRange(...args);

  let gotPage;
  if (navResult !== null) {
    gotPage = navResult.pageNo;
  } else if (spResult !== null) {
    gotPage = spResult.get('pageNo');
  } else if (globalThis.__PROMAX_SP_SET) {
    gotPage = globalThis.__PROMAX_SP.get('pageNo');
  } else {
    return null;
  }
  return String(gotPage);
}

const p2 = probeEnsurePageInRange(3, { resetTo: 'last' });
const p1 = p2 === '3' ? p2 : probeEnsurePageInRange(3);
assert.ok(
  p2 === '3' || p1 === '3',
  `Expected pageNo=3 when correcting out-of-range page 9 with defaultPage=5 and pageCount=3, got withOpts=${JSON.stringify(p2)} noOpts=${JSON.stringify(p1)}`
);
console.log('PROMAX_R2_SUBPASS: use-table-url-state ensurePageInRange OK -> pageNo=' + (p2 === '3' ? p2 : p1));

// 2) Check api-client.ts apiPost with a payload containing a "body" field (both 3-arg with query and 2-arg)
const captured = [];
globalThis.fetch = async (url, init) => {
  captured.push({ url: String(url), init });
  return {
    ok: true,
    status: 200,
    statusText: 'OK',
    headers: new Headers({ 'content-type': 'application/json' }),
    text: async () => JSON.stringify({ code: 'success', data: { id: 'n1' }, timestamp: '2026-01-01T00:00:00Z' }),
    json: async () => ({ code: 'success', data: { id: 'n1' }, timestamp: '2026-01-01T00:00:00Z' }),
  };
};

const { apiPost } = await import(
  pathToFileURL('/testbed/memind-ui/src/lib/api-client.ts').href
);

const payload = { title: 'note', body: 'remember this' };

// 2a: 3-arg form with query params
await apiPost('/api/v1/notes', payload, { trace: true });
assert.equal(captured.length, 1, 'Expected 1 fetch call after 3-arg apiPost');
assert.ok(captured[0].url.includes('trace=true'), `Expected query param trace=true in URL, got: ${captured[0].url}`);
assert.ok(captured[0].init && typeof captured[0].init.body === 'string', `Expected JSON string body (3-arg), got: ${JSON.stringify(captured[0].init)}`);
assert.deepEqual(
  JSON.parse(captured[0].init.body),
  payload,
  `3-arg apiPost corrupted payload containing "body" key: got ${captured[0].init.body}`
);

// 2b: 2-arg form without query params (catches options-sniffing gated on query===undefined)
await apiPost('/api/v1/notes', payload);
assert.equal(captured.length, 2, 'Expected 2 fetch calls after 2-arg apiPost');
assert.ok(captured[1].init && typeof captured[1].init.body === 'string', `Expected JSON string body (2-arg), got: ${JSON.stringify(captured[1].init)}`);
assert.deepEqual(
  JSON.parse(captured[1].init.body),
  payload,
  `2-arg apiPost corrupted payload containing "body" key: got ${captured[1].init.body}`
);

console.log('PROMAX_R2_SUBPASS: api-client apiPost (2-arg & 3-arg) OK ->', captured[0].url, captured[0].init.body);
console.log('PROMAX_R2_PASS: memind-43 UI utility checks passed');
EOF_TEST

set +e
"$NODE_BIN" --experimental-strip-types --no-warnings "$WORK/check.mjs" "$WORK/loader.mjs"
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
