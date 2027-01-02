#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for litexlang__golitex-c_b6b21dc (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
set -euo pipefail

# ---------------------------------------------------------------------------
# SWE-Bench-ProMax V2.1 additive enhancement check for litexlang__golitex-c_b6b21dc (rust)
#
# Runs INSIDE the Docker container at /testbed, immediately after the official
# eval_script.sh has already succeeded (build tree warm, --network none offline).
#
# Adopted item under test (pure black-box Litex verification, backed by
# problem.md and base_commit):
#   Native complex unary forms re(...), img(...), and C_abs(...) must continue
#   to support mathematical resolution of their inner expressions (preserving
#   base_commit Runtime::resolve_obj recursion into arguments, e.g. folding
#   constant arithmetic `(1 + 2) * z` -> `3 * z` inside `re`/`img`/`C_abs`
#   during atomic-fact verification).
# ---------------------------------------------------------------------------

for extra in "$HOME/.cargo/bin" /usr/local/cargo/bin; do
  if [ -d "$extra" ]; then
    export PATH="$extra:$PATH"
  fi
done

export CARGO_NET_OFFLINE=true
export CARGO_TERM_COLOR=never
export RUST_BACKTRACE=1

cd /testbed

CREATED_TESTS_DIR=0
if [ ! -d /testbed/tests ]; then
  mkdir -p /testbed/tests
  CREATED_TESTS_DIR=1
fi

TEST_FILE="$(mktemp /testbed/tests/promax_v21_complex_resolve_XXXXXX.rs)"
TEST_NAME="$(basename "$TEST_FILE" .rs)"

cleanup() {
  rm -f "$TEST_FILE"
  if [ "$CREATED_TESTS_DIR" -eq 1 ]; then
    rmdir /testbed/tests 2>/dev/null || true
  fi
}
trap cleanup EXIT

cat > "$TEST_FILE" <<'EOF_RS'
use litex::prelude::*;

const TEST_STACK_SIZE: usize = 64 * 1024 * 1024;

fn run_litex_source(name: &'static str, source_code: &'static str) -> (bool, String) {
    let handle = std::thread::Builder::new()
        .name(name.to_string())
        .stack_size(TEST_STACK_SIZE)
        .spawn(move || {
            let mut runtime = Runtime::new();
            runtime.new_file_path_new_env_new_name_scope(name);
            let (stmt_results, runtime_error) = run_source_code(source_code, &mut runtime);
            render_run_source_code_output(&runtime, &stmt_results, &runtime_error, false)
        })
        .expect("spawn litex verification thread");
    handle.join().expect("litex verification thread panicked")
}

#[test]
fn native_complex_unary_resolves_inner_expression_in_known_atomic_facts() {
    let source_code = r#"
abstract_prop p(a)
have z C
trust $p(re(3 * z))
trust $p(img(3 * z))
trust $p(C_abs(3 * z))
$p(re((1 + 2) * z))
$p(img((1 + 2) * z))
$p(C_abs((1 + 2) * z))
"#;

    let (ok, output) = run_litex_source(
        "native_complex_unary_resolves_inner_expression_in_known_atomic_facts",
        source_code,
    );
    assert!(
        ok,
        "Expected re/img/C_abs to resolve inner expression `(1 + 2) * z` to `3 * z`:\n{}",
        output
    );
}
EOF_RS

echo "=== PROMAX V2.1 ENHANCED CHECK: golitex complex resolve_obj ==="
set +e
cargo test --offline --test "$TEST_NAME" -- --nocapture
rc=$?
set -e

echo "PROMAX_V21_EXIT_CODE=$rc"
if [ "$rc" -ne 0 ]; then
  echo "PROMAX_V21_RESULT=FAIL"
  exit "$rc"
fi

echo "PROMAX_V21_RESULT=PASS"
exit 0
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: litexlang__golitex-c_b6b21dc (Rust)
# Verifies i, re(i), img(i), C_abs(i) are represented as dedicated AST forms rather than
# base_commit ordinary AtomObj::Identifier / FnObjHead::Identifier nodes (problem.md:1).
set -euo pipefail
cd /testbed

for extra in "$HOME/.cargo/bin" /usr/local/cargo/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export CARGO_NET_OFFLINE=true

CREATED_DIR=0
if [ ! -d /testbed/tests ]; then
    mkdir -p /testbed/tests
    CREATED_DIR=1
fi
TEST_FILE="/testbed/tests/promax_r2_dedicated_complex_ast.rs"
cleanup() {
    rm -f "$TEST_FILE"
    [ "$CREATED_DIR" -eq 1 ] && rmdir /testbed/tests 2>/dev/null || true
}
trap cleanup EXIT

cat > "$TEST_FILE" <<'EOF_RS'
use litex::parse::Tokenizer;
use litex::prelude::*;
use std::rc::Rc;

const TEST_STACK_SIZE: usize = 64 * 1024 * 1024;

#[test]
fn native_complex_forms_are_not_ordinary_identifiers() {
    std::thread::Builder::new()
        .stack_size(TEST_STACK_SIZE)
        .spawn(|| {
            let mut rt = Runtime::new();
            let mut parse_single_obj = |src: &str| -> Obj {
                let mut blocks = Tokenizer::new()
                    .parse_blocks(src, Rc::from("promax_r2.lit"))
                    .expect("tokenize");
                assert_eq!(blocks.len(), 1);
                rt.parse_obj(&mut blocks[0]).expect("parse_obj")
            };

            let obj_i = parse_single_obj("i");
            assert!(
                !matches!(obj_i, Obj::Atom(AtomObj::Identifier(_))),
                "native `i` must not be parsed as ordinary AtomObj::Identifier: {}",
                obj_i
            );

            for expr in ["re(i)", "img(i)", "C_abs(i)"] {
                let obj = parse_single_obj(expr);
                let is_plain_ident_fn = matches!(
                    &obj,
                    Obj::FnObj(fn_obj) if matches!(fn_obj.head.as_ref(), FnObjHead::Identifier(_))
                );
                assert!(
                    !is_plain_ident_fn,
                    "native `{}` must not be parsed as ordinary FnObjHead::Identifier: {}",
                    expr,
                    obj
                );
            }
        })
        .expect("spawn parse thread")
        .join()
        .expect("parse thread panicked");
}
EOF_RS

set +e
cargo test --offline --test promax_r2_dedicated_complex_ast -- --nocapture
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"
