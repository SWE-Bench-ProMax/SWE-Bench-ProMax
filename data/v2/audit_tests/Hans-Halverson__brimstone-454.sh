#!/bin/bash
set -euo pipefail
cd /testbed

# ---- env, copied from eval_script.sh ----
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done
export CARGO_NET_OFFLINE=true

fail() { echo "ENHANCED_FAIL: $*"; echo "OMNIGRIL_EXIT_CODE=1"; exit 1; }

# =====================================================================
# Bug: BuiltinFunction::install_common_properties unconditionally stamps
#      the `Closure` common shape, clobbering a caller-supplied
#      [[Prototype]].  Black-box: builtins that must NOT be rooted at
#      Function.prototype.
# =====================================================================

JS_FILE="$(mktemp /tmp/promax_brim454_XXXXXX.js)"
BUILD_LOG="$(mktemp /tmp/promax_brim454_build_XXXXXX.log)"
trap 'rm -f "$JS_FILE" "$BUILD_LOG"' EXIT

cat > "$JS_FILE" <<'JS_EOF'
var fails = [];
function ck(cond, msg) { if (!cond) { fails.push(msg); } }

var FP = Function.prototype;

// %AsyncFunction%, %GeneratorFunction%, %AsyncGeneratorFunction% all have
// [[Prototype]] === %Function% (the Function constructor), not Function.prototype.
ck(Object.getPrototypeOf((async function () {}).constructor) === Function,
   "AsyncFunction.[[Prototype]] !== Function");
ck(Object.getPrototypeOf((function* () {}).constructor) === Function,
   "GeneratorFunction.[[Prototype]] !== Function");
ck(Object.getPrototypeOf((async function* () {}).constructor) === Function,
   "AsyncGeneratorFunction.[[Prototype]] !== Function");

// Typed array constructors inherit from %TypedArray%, not Function.prototype.
var ta = Object.getPrototypeOf(Int8Array);
ck(ta !== FP, "Int8Array.[[Prototype]] collapsed to Function.prototype");
ck(ta === Object.getPrototypeOf(Uint8Array), "typed array ctors differ in [[Prototype]]");
ck(Object.getPrototypeOf(ta) === FP, "%TypedArray%.[[Prototype]] !== Function.prototype");

// length / name descriptors on a builtin must stay configurable, non-writable,
// non-enumerable (the fast shape init must preserve descriptors).
["length", "name"].forEach(function (k) {
  [Int8Array, Function, Object, (async function () {}).constructor].forEach(function (f, i) {
    var d = Object.getOwnPropertyDescriptor(f, k);
    ck(!!d, "missing " + k + " on builtin #" + i);
    if (d) {
      ck(d.configurable === true, k + " not configurable on builtin #" + i);
      ck(d.writable === false, k + " writable on builtin #" + i);
      ck(d.enumerable === false, k + " enumerable on builtin #" + i);
    }
  });
});

// Plain builtins are still rooted at Function.prototype.
ck(Object.getPrototypeOf(Object.prototype.hasOwnProperty) === FP, "hasOwnProperty proto wrong");
ck(Object.getPrototypeOf(Array.prototype.map) === FP, "Array.prototype.map proto wrong");

if (fails.length > 0) {
  console.log("ENHANCED_JS_FAIL " + fails.join(" | "));
} else {
  console.log("ENHANCED_JS_OK");
}
JS_EOF

# ---- locate (or build) an offline JS runner ----
RUNNER=""
for cand in target/debug/bs target/release/bs \
            target/debug/brimstone target/release/brimstone \
            target/debug/brimstone_cli target/release/brimstone_cli; do
    if [ -x "$cand" ]; then RUNNER="$cand"; break; fi
done

if [ -z "$RUNNER" ]; then
    echo "ENHANCED_INFO: building JS runner offline..."
    cargo build --offline --bins >"$BUILD_LOG" 2>&1 || true
    for cand in target/debug/bs target/release/bs \
                target/debug/brimstone target/release/brimstone \
                target/debug/brimstone_cli target/release/brimstone_cli; do
        if [ -x "$cand" ]; then RUNNER="$cand"; break; fi
    done
fi

if [ -n "$RUNNER" ]; then
    echo "ENHANCED_INFO: runner=$RUNNER"
    set +e
    OUT="$("$RUNNER" "$JS_FILE" 2>&1)"
    RC=$?
    set -e
    echo "$OUT"
    if [ $RC -ne 0 ]; then fail "JS runner exited $RC"; fi
    case "$OUT" in
        *ENHANCED_JS_FAIL*) fail "prototype/descriptor regression in builtins" ;;
        *ENHANCED_JS_OK*)   echo "ENHANCED_PASS: builtin [[Prototype]] + descriptors preserved" ;;
        *)                  fail "JS check produced no verdict" ;;
    esac
else
    tail -n 40 "$BUILD_LOG" || true
    fail "could not locate or build brimstone JS runner offline"
fi

echo "OMNIGRIL_EXIT_CODE=0"
exit 0
