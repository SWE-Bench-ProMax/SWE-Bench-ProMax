#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive compiler check: iced-rs__iced-3278 (Rust)
# Verifies workspace benchmark benches/wgpu.rs compiles cleanly offline with required canvas feature.
set -euo pipefail
cd /testbed

for extra in "$HOME/.cargo/bin" /usr/local/cargo/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export CARGO_NET_OFFLINE=true

set +e
cargo check --offline --bench wgpu --features canvas
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    echo "PROMAX_R2_FAIL: cargo check --offline --bench wgpu --features canvas failed"
else
    echo "PROMAX_R2_PASS: benches/wgpu.rs compiles cleanly"
fi
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
