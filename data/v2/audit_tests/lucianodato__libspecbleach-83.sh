#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for lucianodato__libspecbleach-83 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
set -euo pipefail

# SWE-Bench-ProMax V2.1 additive enhancement check for
# lucianodato__libspecbleach-83
#
# Runs INSIDE the task container at /testbed, immediately after the official
# eval_script.sh succeeded (build tree warm, network disabled).
#
# Scope (adopted item only):
#   legacy_mode_still_active -- problem.md requires that the obsolete
#   `noise_reduction_mode` field be REPLACED by `aggressiveness` and
#   `tonal_reduction` in the public denoiser parameter structs of BOTH the 2D
#   and the 1D denoiser.  This check is purely black-box: it compiles tiny
#   client programs against the installed-style PUBLIC headers only.
#
# Deliberately NOT tested (explicitly deferred):
#   sign/range conventions of aggressiveness, mode-4 semantics, rolling median
#   behaviour, profile post-processing helpers, legacy non-per-mode API removal,
#   tonal floor equations, accessor alias bans, etc.

cd /testbed

# ---- toolchain / PATH setup (copied from eval_script.sh) --------------------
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
    for candidate in /testbed/.venv/bin/python /opt/venv/bin/python /opt/conda/bin/python python3 python /usr/local/bin/python /usr/bin/python3; do
        if command -v "$candidate" >/dev/null 2>&1 || [ -x "$candidate" ]; then
            echo "$candidate"
            return
        fi
    done
    echo python3
}

PYTHON="$(resolve_python)"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

CC_BIN=""
for c in cc gcc clang; do
    if command -v "$c" >/dev/null 2>&1; then CC_BIN="$c"; break; fi
done
if [ -z "$CC_BIN" ]; then
    echo "FATAL: no C compiler available"
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi
echo "Using C compiler: ${CC_BIN}"

WORK="$(mktemp -d /tmp/promax_v21_libspecbleach.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

INCLUDE_DIR=/testbed/include
for h in specbleach_denoiser.h specbleach_2d_denoiser.h; do
    if [ ! -f "${INCLUDE_DIR}/${h}" ]; then
        echo "FATAL: public header ${INCLUDE_DIR}/${h} not found"
        echo "OMNIGRIL_EXIT_CODE=1"
        exit 1
    fi
done

FAILURES=0
fail() { echo "FAIL: $*"; FAILURES=$((FAILURES + 1)); }
pass() { echo "PASS: $*"; }

# ---------------------------------------------------------------------------
# Probe writers.  Each probe is a standalone public-header client.
# ---------------------------------------------------------------------------

write_positive_probe() { # $1 = file, $2 = header, $3 = struct type
    cat > "$1" <<EOF
/* promax_v21: public-header client probe (new replacement controls) */
#include <stdbool.h>
#include <stdint.h>
#include "$2"

int main(void) {
  $3 params = {
      .learn_noise = 0,
      .aggressiveness = 0.0f,
      .tonal_reduction = 0.0f,
  };
  (void)params.aggressiveness;
  (void)params.tonal_reduction;
  return 0;
}
EOF
}

write_negative_probe() { # $1 = file, $2 = header, $3 = struct type
    cat > "$1" <<EOF
/* promax_v21: public-header client probe (obsolete control must be gone) */
#include <stdbool.h>
#include <stdint.h>
#include "$2"

int main(void) {
  $3 params = {
      .learn_noise = 0,
      .noise_reduction_mode = 1,
  };
  (void)params.noise_reduction_mode;
  return 0;
}
EOF
}

compile_probe() { # $1 = source, $2 = log
    "$CC_BIN" -std=c17 -fsyntax-only -I "$INCLUDE_DIR" "$1" > "$2" 2>&1
}

# ---------------------------------------------------------------------------
# Check 1 + 2: the replacement controls exist in both public parameter structs.
# ---------------------------------------------------------------------------
check_replacement_present() { # $1 = label, $2 = header, $3 = struct
    local src="${WORK}/pos_$1.c" log="${WORK}/pos_$1.log"
    write_positive_probe "$src" "$2" "$3"
    if compile_probe "$src" "$log"; then
        pass "$3 exposes both .aggressiveness and .tonal_reduction"
    else
        fail "$3 does not expose .aggressiveness and .tonal_reduction as public fields (problem.md requires them as the replacement controls)"
        echo "----- compiler output -----"
        cat "$log"
        echo "---------------------------"
    fi
}

# ---------------------------------------------------------------------------
# Check 3 + 4: the obsolete control is really gone (replaced, not augmented).
# A probe that names .noise_reduction_mode must fail to compile, and the
# failure must be attributable to that member, not to anything unrelated.
# ---------------------------------------------------------------------------
check_obsolete_absent() { # $1 = label, $2 = header, $3 = struct
    local src="${WORK}/neg_$1.c" log="${WORK}/neg_$1.log"
    write_negative_probe "$src" "$2" "$3"
    if compile_probe "$src" "$log"; then
        fail "$3 still accepts the obsolete .noise_reduction_mode member; problem.md requires it to be REPLACED by aggressiveness/tonal_reduction"
    elif grep -q "noise_reduction_mode" "$log"; then
        pass "$3 no longer has the obsolete .noise_reduction_mode member"
    else
        fail "probe for $3 failed to compile for an unrelated reason (not the obsolete member) -- check environment"
        echo "----- compiler output -----"
        cat "$log"
        echo "---------------------------"
    fi
}

echo "=== PROMAX V2.1 enhanced check: legacy_mode_still_active ==="

check_replacement_present "denoiser" "specbleach_denoiser.h" "SpectralBleachDenoiserParameters"
check_replacement_present "denoiser2d" "specbleach_2d_denoiser.h" "SpectralBleach2DDenoiserParameters"
check_obsolete_absent "denoiser" "specbleach_denoiser.h" "SpectralBleachDenoiserParameters"
check_obsolete_absent "denoiser2d" "specbleach_2d_denoiser.h" "SpectralBleach2DDenoiserParameters"

echo "=== enhanced check complete: ${FAILURES} failure(s) ==="

if [ "$FAILURES" -ne 0 ]; then
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi

echo "OMNIGRIL_EXIT_CODE=0"
exit 0
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: lucianodato__libspecbleach-83 (C)
# Public API only (<specbleach_denoiser.h> & <specbleach_2d_denoiser.h>):
# Tests mode-3 (MAX) profile sensitivity for both 1D and 2D denoisers across all valid
# aggressiveness scale conventions ({1.0f for [-1,1], 100.0f for [0,100], 3.0f for mode-index})
# using fresh handles per candidate, catching hardcoded ROLLING_MEAN lookup without false-killing
# valid implementations that use percentage or mode-index scales.
set -euo pipefail
cd /testbed

CC_BIN="${CC:-gcc}"
WORK="$(mktemp -d /tmp/promax_r2_sb83_XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/profile_steering_test.c" <<'EOF_C'
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <specbleach_denoiser.h>
#include <specbleach_2d_denoiser.h>

#define SR 44100U
#define FRAME_MS 40.0f
#define BLOCK 512
#define NBLOCKS 40
#define TOTAL ((long)BLOCK * NBLOCKS)

static void fill_signal(float *buf, long n) {
  uint32_t s = 123456789U;
  for (long i = 0; i < n; i++) {
    s = s * 1103515245U + 12345U;
    float r = (((float)((s >> 9) & 0xFFFFU) / 32768.0f) - 1.0f) * 0.25f;
    buf[i] = r;
  }
}

static int run_1d_once(const float *in, float aggr, double *out_max_diff) {
  SpectralBleachHandle a = specbleach_initialize(SR, FRAME_MS);
  SpectralBleachHandle b = specbleach_initialize(SR, FRAME_MS);
  if (!a || !b) return -1;

  uint32_t psz = specbleach_get_noise_profile_size(a);
  float *prof_low = calloc(psz, sizeof(float));
  float *prof_high = calloc(psz, sizeof(float));
  for (uint32_t i = 0; i < psz; i++) {
    prof_low[i] = 1e-4f;
    prof_high[i] = 10.0f;
  }
  for (int m = 1; m <= 4; m++) {
    const float *pa = prof_low;
    const float *pb = (m == 3) ? prof_high : prof_low;
    if (!specbleach_load_noise_profile_for_mode(a, pa, psz, 10, m) ||
        !specbleach_load_noise_profile_for_mode(b, pb, psz, 10, m)) {
      free(prof_low); free(prof_high);
      specbleach_free(a); specbleach_free(b);
      return -1;
    }
  }
  SpectralBleachDenoiserParameters p;
  memset(&p, 0, sizeof(p));
  p.learn_noise = 0;
  p.reduction_amount = 30.0f;
  p.aggressiveness = aggr;
  p.suppression_strength = 0.5f;
  if (!specbleach_load_parameters(a, p) || !specbleach_load_parameters(b, p)) {
    free(prof_low); free(prof_high);
    specbleach_free(a); specbleach_free(b);
    return -1;
  }
  float *oa = calloc(TOTAL, sizeof(float));
  float *ob = calloc(TOTAL, sizeof(float));
  int ok = 1;
  for (int k = 0; k < NBLOCKS; k++) {
    if (!specbleach_process(a, BLOCK, in + (long)k * BLOCK, oa + (long)k * BLOCK) ||
        !specbleach_process(b, BLOCK, in + (long)k * BLOCK, ob + (long)k * BLOCK)) {
      ok = 0;
      break;
    }
  }
  double max_diff = 0.0;
  if (ok) {
    for (long i = TOTAL / 2; i < TOTAL; i++) {
      if (!isfinite(oa[i]) || !isfinite(ob[i])) {
        ok = 0;
        break;
      }
      double d = fabs((double)oa[i] - (double)ob[i]);
      if (d > max_diff) max_diff = d;
    }
  }
  free(prof_low); free(prof_high); free(oa); free(ob);
  specbleach_free(a); specbleach_free(b);
  if (!ok) return -1;
  *out_max_diff = max_diff;
  return 0;
}

static int run_2d_once(const float *in, float aggr, double *out_max_diff) {
  SpectralBleachHandle a = specbleach_2d_initialize(SR, FRAME_MS);
  SpectralBleachHandle b = specbleach_2d_initialize(SR, FRAME_MS);
  if (!a || !b) return -1;

  uint32_t psz = specbleach_2d_get_noise_profile_size(a);
  float *prof_low = calloc(psz, sizeof(float));
  float *prof_high = calloc(psz, sizeof(float));
  for (uint32_t i = 0; i < psz; i++) {
    prof_low[i] = 1e-4f;
    prof_high[i] = 10.0f;
  }
  for (int m = 1; m <= 4; m++) {
    const float *pa = prof_low;
    const float *pb = (m == 3) ? prof_high : prof_low;
    if (!specbleach_2d_load_noise_profile_for_mode(a, pa, psz, 10, m) ||
        !specbleach_2d_load_noise_profile_for_mode(b, pb, psz, 10, m)) {
      free(prof_low); free(prof_high);
      specbleach_2d_free(a); specbleach_2d_free(b);
      return -1;
    }
  }
  SpectralBleach2DDenoiserParameters p;
  memset(&p, 0, sizeof(p));
  p.learn_noise = 0;
  p.reduction_amount = 30.0f;
  p.aggressiveness = aggr;
  p.suppression_strength = 0.5f;
  if (!specbleach_2d_load_parameters(a, p) || !specbleach_2d_load_parameters(b, p)) {
    free(prof_low); free(prof_high);
    specbleach_2d_free(a); specbleach_2d_free(b);
    return -1;
  }
  float *oa = calloc(TOTAL, sizeof(float));
  float *ob = calloc(TOTAL, sizeof(float));
  int ok = 1;
  for (int k = 0; k < NBLOCKS; k++) {
    if (!specbleach_2d_process(a, BLOCK, in + (long)k * BLOCK, oa + (long)k * BLOCK) ||
        !specbleach_2d_process(b, BLOCK, in + (long)k * BLOCK, ob + (long)k * BLOCK)) {
      ok = 0;
      break;
    }
  }
  double max_diff = 0.0;
  if (ok) {
    for (long i = TOTAL / 2; i < TOTAL; i++) {
      if (!isfinite(oa[i]) || !isfinite(ob[i])) {
        ok = 0;
        break;
      }
      double d = fabs((double)oa[i] - (double)ob[i]);
      if (d > max_diff) max_diff = d;
    }
  }
  free(prof_low); free(prof_high); free(oa); free(ob);
  specbleach_2d_free(a); specbleach_2d_free(b);
  if (!ok) return -1;
  *out_max_diff = max_diff;
  return 0;
}

int main(void) {
  float *in = calloc(TOTAL, sizeof(float));
  if (!in) return 1;
  fill_signal(in, TOTAL);

  const float candidates[] = {1.0f, 100.0f, 3.0f};
  int pass_1d = 0, pass_2d = 0;

  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
    double diff = 0.0;
    if (run_1d_once(in, candidates[i], &diff) == 0) {
      printf("1D aggressiveness=%.1f mode-3 sensitivity max_diff=%.6g\n", candidates[i], diff);
      if (diff > 1e-4) {
        pass_1d = 1;
        break;
      }
    }
  }

  for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
    double diff = 0.0;
    if (run_2d_once(in, candidates[i], &diff) == 0) {
      printf("2D aggressiveness=%.1f mode-3 sensitivity max_diff=%.6g\n", candidates[i], diff);
      if (diff > 1e-4) {
        pass_2d = 1;
        break;
      }
    }
  }

  free(in);
  if (!pass_1d) {
    fprintf(stderr, "PROMAX_R2_FAIL: 1D denoiser ignored mode-3 noise profile across all aggressiveness scales\n");
    return 1;
  }
  if (!pass_2d) {
    fprintf(stderr, "PROMAX_R2_FAIL: 2D denoiser ignored mode-3 noise profile across all aggressiveness scales\n");
    return 1;
  }
  printf("PROMAX_R2_PASS: both 1D and 2D denoisers actively use loaded mode-3 profile\n");
  return 0;
}
EOF_C

LIB=""
for cand in /testbed/build/src/libspecbleach.so /testbed/build/src/libspecbleach.a /testbed/build/libspecbleach.so /testbed/build/libspecbleach.a; do
    if [ -f "$cand" ]; then
        LIB="$cand"
        break
    fi
done
if [ -z "$LIB" ]; then
    LIB="$(find /testbed/build -maxdepth 4 -not -path '*.p/*' -not -name '*.symbols' \( -name 'libspecbleach.so' -o -name 'libspecbleach.so.*' -o -name 'libspecbleach.a' \) | head -n 1)"
fi
if [ -z "$LIB" ]; then
    echo "PROMAX_R2_FAIL: built libspecbleach library not found under /testbed/build"
    exit 1
fi
LIBDIR="$(dirname "$LIB")"
EXTRA_LIBS="-lm"
if [[ "$LIB" == *.a ]]; then
    EXTRA_LIBS="-lm -lfftw3f"
fi

set +e
"$CC_BIN" -std=c17 -O2 -I/testbed/include "$WORK/profile_steering_test.c" "$LIB" -Wl,-rpath,"$LIBDIR" $EXTRA_LIBS -o "$WORK/profile_steering_test"
rc1=$?
if [ "$rc1" -eq 0 ]; then
    "$WORK/profile_steering_test"
    rc2=$?
else
    rc2=1
fi
set -e
rc=$(( rc1 != 0 || rc2 != 0 ? 1 : 0 ))
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"
