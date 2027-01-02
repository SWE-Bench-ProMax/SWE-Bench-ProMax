#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: lucianodato__libspecbleach-86 (C)
# Uses the repo's exact meson test target (tests/test_suppression_engine.c, backed up & restored) to:
# Narrowed (SOP v2.2 Stage 5): Verify suppression_engine_calculate accepts a standard C11 compound literal by value
#    (SuppressionParameters){ .type = ..., .strength = ..., .undersubtraction = ... }
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

ORIG_TEST="/testbed/tests/test_suppression_engine.c"
WORK="$(mktemp -d /tmp/promax_r2_sb86_XXXXXX)"
BACKUP="$WORK/test_suppression_engine.c.bak"

cleanup() {
    if [ -f "$BACKUP" ]; then
        cp "$BACKUP" "$ORIG_TEST"
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

cp "$ORIG_TEST" "$BACKUP"

python3 - "$ORIG_TEST" <<'EOF_PY'
import pathlib, sys

p = pathlib.Path(sys.argv[1])
src = p.read_text(encoding="utf-8")

extra_fn = r'''
static void test_promax_r2_masking_scaling_and_compound_literal(void) {
  uint32_t size = 10;
  uint32_t sample_rate = 44100;
  SuppressionEngine* se = suppression_engine_initialize(
      size, sample_rate, OPUS_SCALE, POWER_SPECTRUM);
  TEST_ASSERT(se != NULL, "Promax R2 init failed");

  float ref[10];
  float noise[10];
  float alpha[10];
  float beta[10];

  for (uint32_t i = 0; i < size; i++) {
    ref[i] = 10.0F;
    noise[i] = 1e-12F;
  }

  /* Exercises standard C11 compound literal passed by value as 4th argument (problem.md:L9) */
  suppression_engine_calculate(
      se, ref, noise,
      (SuppressionParameters){.type = SUPPRESSION_MASKING_THRESHOLDS,
                              .strength = 1.0F,
                              .undersubtraction = 0.0F},
      alpha, beta);
  printf("Promax R2 compound literal call -> alpha[0]=%.6f beta[0]=%.6f\n", alpha[0], beta[0]);
  TEST_ASSERT(isfinite(alpha[0]), "Expected finite alpha[0]");

  suppression_engine_free(se);
  printf("PROMAX_R2_PASS: C11 compound literal struct-by-value API OK\n");
}
'''

marker = "int main(void) {"
assert marker in src, "Expected int main(void) { in test_suppression_engine.c"
src = src.replace(
    marker,
    extra_fn + "\n" + marker + "\n  test_promax_r2_masking_scaling_and_compound_literal();",
    1,
)
p.write_text(src, encoding="utf-8")
EOF_PY

set +e
meson compile -C build test_suppression_engine
rc1=$?
if [ "$rc1" -eq 0 ]; then
    meson test -C build --print-errorlogs suppression_engine
    rc2=$?
else
    rc2=1
fi
set -e
rc=$(( rc1 != 0 || rc2 != 0 ? 1 : 0 ))
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
