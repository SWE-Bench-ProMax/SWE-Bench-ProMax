#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for crabtalk__crabtalk-116 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 — compiler-verified black-box check for crabtalk__crabtalk-116
# Checks ONLY workspace compilation across crabtalk-model, crabtalk-daemon, and crabtalk CLI
# after the crabllm Openai provider kind migration required explicitly in problem.md.
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export RUSTC_BOOTSTRAP=1
export RUSTFLAGS='-Zcrate-attr=feature(round_char_boundary)'
export CARGO_NET_OFFLINE=true

LOG1="$(mktemp /tmp/promax_crabtalk116_XXXXXX.log)"
trap 'rm -f "$LOG1"' EXIT

FAILED=0
set +e
cargo check -p crabtalk-model -p crabtalk-daemon -p crabtalk >"$LOG1" 2>&1
rc1=$?
set -e
if [ "$rc1" -ne 0 ]; then
    tail -n 60 "$LOG1"
    echo "PROMAX_FAIL: workspace packages (crabtalk-model/daemon/cli) failed to compile"
    FAILED=1
else
    echo "PROMAX_PASS: workspace compile OK"
fi

if [ "$FAILED" -ne 0 ]; then
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi
echo "OMNIGRIL_EXIT_CODE=0"
exit 0
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: crabtalk__crabtalk-116 (Rust)
# Verifies Message::tool(content, tool_call_id, name) preserves opaque IDs and call_* names
# without heuristic argument swapping, including through JSON serialization.
set -euo pipefail
cd /testbed

for extra in "$HOME/.cargo/bin" /usr/local/cargo/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export RUSTC_BOOTSTRAP=1
export RUSTFLAGS='-Zcrate-attr=feature(round_char_boundary)'
export CARGO_NET_OFFLINE=true

TEST_FILE="/testbed/crates/core/tests/promax_r2_tool_args.rs"
trap 'rm -f "$TEST_FILE"' EXIT

cat > "$TEST_FILE" <<'EOF_RS'
use crabtalk_core::model::Message;

#[test]
fn tool_message_preserves_opaque_call_id_and_call_prefixed_name() {
    for (call_id, tool_name) in [("opaque", "call_weather"), ("abc", "call_search")] {
        let msg = Message::tool("out", call_id, tool_name);
        assert_eq!(msg.tool_call_id, call_id, "tool_call_id must not be swapped with name");
        assert_eq!(msg.name, tool_name, "name must not be swapped with tool_call_id");

        let json = serde_json::to_string(&msg).expect("serialize Message");
        let back: Message = serde_json::from_str(&json).expect("deserialize Message");
        assert_eq!(back.tool_call_id, call_id);
        assert_eq!(back.name, tool_name);
    }
}
EOF_RS

set +e
cargo test --offline -p crabtalk-core --test promax_r2_tool_args -- --nocapture
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"
