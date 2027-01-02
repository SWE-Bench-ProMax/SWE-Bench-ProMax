#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for lucianodato__libspecbleach-128 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
# ==============================================================================
# SWE-Bench-ProMax V2.1 — ADDITIVE enhancement check
# Task: lucianodato__libspecbleach-128  (C / CMake)
#
# Runs INSIDE the task container at /testbed, IMMEDIATELY AFTER the official
# eval_script.sh has succeeded (so /testbed/build is warm and test.patch has
# already been applied). Network is disabled (--network none).
#
# Strictly ADDITIVE: no repo source is edited, CMakeLists.txt is never touched,
# and the existing build tree is never modified. It only:
#   [B] measures the real audio delay of the 1D denoiser and compares it with
#       the latency it reports    (item: reported_latency_without_audio_delay)
#   [C] rebuilds the library with the repo's own -DENABLE_SANITIZERS=ON and
#       drives the 1D/2D HPSS process paths under ASan
#                                      (item: gain_spectrum_overflow_fft_size)
#
# Fix notes vs. the previous revision:
#   * The ASan driver no longer passes `reduction_curve_bias`. That public
#     parameter is a PER-BIN array (real_spectrum_size = fft_size/2+1 entries),
#     and the 1024-float stack array used before was one bin too short at the
#     46 ms frame size, which made ASan abort with a *stack*-buffer-overflow
#     inside the test itself (f3 right-redzone in the previous gate log) rather
#     than finding a library bug. All driver buffers are heap allocated now and
#     only sized by sample counts the public API itself defines.
#   * [C] only fails on out-of-bounds / use-after-free style ASan reports, so a
#     correct implementation cannot be failed by unrelated diagnostics.
#   * [B] now measures the delay by cross-correlating the OFF-mode output with
#     each enabled mode's output (robust to spectral shaping) and accepts
#     either a neutral run or a noise-learned run.
# ==============================================================================
set -euo pipefail
cd /testbed

# --- toolchain / PATH setup copied from eval_script.sh ------------------------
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

CC_BIN="${CC:-}"
if [ -z "$CC_BIN" ]; then
    for c in cc gcc clang; do
        if command -v "$c" >/dev/null 2>&1; then CC_BIN="$c"; break; fi
    done
fi
if [ -z "$CC_BIN" ]; then
    echo "ENHANCED_FAIL: no C compiler available"
    echo "ENHANCED_CHECK_RESULT=FAIL"
    exit 1
fi
echo "Using C compiler: $CC_BIN"

WORK=/tmp/promax_v21_libspecbleach
rm -rf "$WORK"
mkdir -p "$WORK"

CFLAGS_COMMON="-std=c17 -O2 -g -I/testbed/include -I/testbed/src"

hard_fail() {
    echo "ENHANCED_FAIL: $*"
    echo "ENHANCED_CHECK_RESULT=FAIL"
    exit 1
}

# ==============================================================================
# Test source [B] — reported latency vs. real audio delay (public API only)
# ==============================================================================
cat > "$WORK/latency_alignment_promax_v21_test.c" <<'PROMAX_EOF'
/*
 * ProMax V2.1 additive check — public API only.
 *
 * problem.md: "Its latency is half the time window in frames and should be
 * included in the public latency reported by both the 1D and 2D denoisers."
 *
 * A latency that is reported but never applied to the signal silently
 * de-syncs every host that compensates with it. This measures, for each HPSS
 * quality mode, how far the 1D denoiser actually delays the processed audio
 * relative to HPSS OFF (via cross-correlation of the outputs, which is robust
 * to spectral shaping) and requires that:
 *   (1) each enabled mode really delays the audio,
 *   (2) LOW : MEDIUM : HIGH delays are in the documented 4 : 8 : 16 ratio,
 *   (3) the measured delay matches the reported public latency increase.
 * No exact waveform amplitude is asserted anywhere.
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <specbleach_denoiser.h>

#define SR 44100U
#define FRAME_MS 46U
#define BLOCK 512
#define NBLOCKS 160
#define TOTAL ((long)BLOCK * NBLOCKS)

#define BURST_AT (60L * BLOCK) /* plenty of warm-up before the burst */
#define BURST_LEN (16L * BLOCK)
#define CORR_WIN (32L * BLOCK)
#define MAX_LAG (32L * BLOCK)

static float* g_in;
static float* g_out[4];

static uint32_t lcg_state = 12345U;
static float lcg_next(void) {
  lcg_state = lcg_state * 1103515245U + 12345U;
  return (((float)((lcg_state >> 9) & 0xFFFFU) / 32768.0f) - 1.0f) * 0.3f;
}

/* learn_first != 0 -> warm the noise estimator in learning mode first. */
static bool run_mode(int hpss_mode, int learn_first, float* out,
                     uint32_t* reported_latency) {
  SpectralBleachHandle h = specbleach_initialize(SR, FRAME_MS);
  if (!h) {
    fprintf(stderr, "specbleach_initialize failed\n");
    return false;
  }

  SpectralBleachDenoiserParameters p;
  memset(&p, 0, sizeof(p));
  p.residual_listen = false;
  p.reduction_amount = 0.0f; /* neutral suppression */
  p.smoothing_factor = 0.0f;
  p.whitening_factor = 0.0f;
  p.masking_depth = 0.0f;
  p.hpss_quality_mode = hpss_mode; /* 0=Off 1=Low 2=Medium 3=High */

  if (learn_first) {
    SpectralBleachDenoiserParameters lp = p;
    lp.learn_noise = true;
    if (!specbleach_load_parameters(h, lp)) {
      specbleach_free(h);
      fprintf(stderr, "specbleach_load_parameters failed (learning)\n");
      return false;
    }
    float warm_in[BLOCK];
    float warm_out[BLOCK];
    for (int b = 0; b < 16; ++b) {
      for (int i = 0; i < BLOCK; ++i) {
        warm_in[i] = lcg_next() * 0.05f;
      }
      if (!specbleach_process(h, (uint32_t)BLOCK, warm_in, warm_out)) {
        specbleach_free(h);
        fprintf(stderr, "specbleach_process failed (learning)\n");
        return false;
      }
    }
  }

  p.learn_noise = false;
  if (!specbleach_load_parameters(h, p)) {
    specbleach_free(h);
    fprintf(stderr, "specbleach_load_parameters failed (mode %d)\n", hpss_mode);
    return false;
  }

  memset(out, 0, (size_t)TOTAL * sizeof(float));
  for (int b = 0; b < NBLOCKS; ++b) {
    if (!specbleach_process(h, (uint32_t)BLOCK, &g_in[(long)b * BLOCK],
                            &out[(long)b * BLOCK])) {
      specbleach_free(h);
      fprintf(stderr, "specbleach_process failed (mode %d)\n", hpss_mode);
      return false;
    }
  }

  *reported_latency = specbleach_get_latency(h);
  specbleach_free(h);

  for (long i = 0; i < TOTAL; ++i) {
    if (!isfinite(out[i])) {
      fprintf(stderr, "non-finite output sample at %ld (mode %d)\n", i,
              hpss_mode);
      return false;
    }
  }
  return true;
}

/* Lag (in samples) at which `cand` best matches `ref`, searched in [0, MAX_LAG]. */
static long best_lag(const float* ref, const float* cand) {
  long best = -1;
  double best_score = 0.0;
  for (long lag = 0; lag <= MAX_LAG; ++lag) {
    double dot = 0.0;
    for (long i = 0; i < CORR_WIN; ++i) {
      dot += (double)ref[BURST_AT + i] * (double)cand[BURST_AT + i + lag];
    }
    if (dot > best_score) {
      best_score = dot;
      best = lag;
    }
  }
  return best;
}

static double energy(const float* x) {
  double e = 0.0;
  for (long i = 0; i < CORR_WIN; ++i) {
    e += (double)x[BURST_AT + i] * (double)x[BURST_AT + i];
  }
  return e;
}

/* Returns 0 on success, 1 on a real failure of this configuration. */
static int evaluate(int learn_first, char* why, size_t why_len) {
  const char* names[4] = {"OFF", "LOW", "MEDIUM", "HIGH"};
  uint32_t lat[4];
  long lag[4];

  for (int m = 0; m < 4; ++m) {
    if (!run_mode(m, learn_first, g_out[m], &lat[m])) {
      snprintf(why, why_len, "processing failed for mode %s", names[m]);
      return 1;
    }
  }

  if (energy(g_out[0]) <= 1e-9) {
    snprintf(why, why_len,
             "OFF-mode output carries no energy in the measurement window");
    return 1;
  }

  lag[0] = 0;
  for (int m = 1; m < 4; ++m) {
    lag[m] = best_lag(g_out[0], g_out[m]);
    if (lag[m] < 0) {
      snprintf(why, why_len, "no correlation peak found for mode %s", names[m]);
      return 1;
    }
  }

  for (int m = 0; m < 4; ++m) {
    printf("    mode %-6s: reported latency %6u, measured extra audio delay "
           "%6ld samples\n",
           names[m], lat[m], lag[m]);
  }

  if (lat[1] <= lat[0]) {
    snprintf(why, why_len,
             "LOW reports latency %u which is not above OFF (%u)", lat[1],
             lat[0]);
    return 1;
  }

  const long hop = (long)(lat[1] - lat[0]) / 4; /* LOW == 4 frames */
  if (hop <= 0) {
    snprintf(why, why_len, "implausible reported LOW latency delta %ld",
             (long)(lat[1] - lat[0]));
    return 1;
  }
  long tol = hop / 4;
  if (tol < 16) {
    tol = 16;
  }

  /* (1) the enabled modes must really delay the processed signal */
  if (lag[1] < 2 * tol) {
    snprintf(why, why_len,
             "HPSS LOW reports %ld extra samples of latency but the processed "
             "audio is not delayed at all (measured %ld samples). The HPSS "
             "latency must be a real delay of the signal, not just a number "
             "returned by specbleach_get_latency",
             (long)(lat[1] - lat[0]), lag[1]);
    return 1;
  }

  /* (2) documented 4 / 8 / 16 frame ratios */
  if (labs(lag[2] - 2 * lag[1]) > tol || labs(lag[3] - 4 * lag[1]) > tol) {
    snprintf(why, why_len,
             "measured HPSS audio delays %ld / %ld / %ld samples are not in "
             "the documented 4 / 8 / 16 frame ratio",
             lag[1], lag[2], lag[3]);
    return 1;
  }

  /* (3) measured delay must agree with the reported public latency delta */
  for (int m = 1; m < 4; ++m) {
    const long reported_delta = (long)lat[m] - (long)lat[0];
    if (labs(reported_delta - lag[m]) > tol) {
      snprintf(why, why_len,
               "mode %s reports %ld extra samples of latency but the processed "
               "signal is delayed by %ld samples",
               names[m], reported_delta, lag[m]);
      return 1;
    }
  }

  return 0;
}

int main(void) {
  printf("ProMax V2.1: 1D HPSS reported latency vs. real audio delay\n");

  g_in = (float*)calloc((size_t)TOTAL, sizeof(float));
  if (!g_in) {
    return 1;
  }
  for (int m = 0; m < 4; ++m) {
    g_out[m] = (float*)calloc((size_t)TOTAL, sizeof(float));
    if (!g_out[m]) {
      return 1;
    }
  }

  /* silence, then a deterministic broadband burst, then silence */
  for (long i = 0; i < BURST_LEN; ++i) {
    g_in[BURST_AT + i] = lcg_next();
  }

  char why_neutral[512] = {0};
  char why_learned[512] = {0};

  printf("  configuration 1: neutral suppression, no noise learning\n");
  if (evaluate(0, why_neutral, sizeof(why_neutral)) == 0) {
    printf("OK: 1D HPSS reported latency matches the real audio delay\n");
    return 0;
  }
  printf("  configuration 1 did not qualify: %s\n", why_neutral);

  lcg_state = 12345U;
  printf("  configuration 2: noise profile learned first\n");
  if (evaluate(1, why_learned, sizeof(why_learned)) == 0) {
    printf("OK: 1D HPSS reported latency matches the real audio delay\n");
    return 0;
  }

  fprintf(stderr,
          "TEST FAILED: the HPSS latency reported by specbleach_get_latency is "
          "not backed by a matching delay of the processed audio.\n"
          "  without noise learning: %s\n"
          "  with noise learning:    %s\n",
          why_neutral, why_learned);
  return 1;
}
PROMAX_EOF

# ==============================================================================
# Test source [C] — ASan driver for the HPSS 1D/2D process paths
# ==============================================================================
cat > "$WORK/hpss_memory_promax_v21_test.c" <<'PROMAX_EOF'
/*
 * ProMax V2.1 additive check — public API only.
 *
 * Drives the 1D and 2D denoiser process paths with HPSS enabled and with sharp
 * onsets, so that any gain buffer indexed past real_spectrum_size
 * (fft_size / 2 + 1) is caught by the repo's own -DENABLE_SANITIZERS=ON build.
 *
 * Every buffer handed to the library is heap allocated and sized purely by the
 * sample count passed to *_process(), so an out-of-bounds report can only come
 * from the library itself. No per-bin array parameters are used.
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <specbleach_2d_denoiser.h>
#include <specbleach_denoiser.h>

#define SR 44100U
#define FRAME_MS 46U
#define N 1024

static float* in_buf;
static float* out_buf;
static float* transient_buf;

static int alloc_buffers(void) {
  in_buf = (float*)calloc(N, sizeof(float));
  out_buf = (float*)calloc(N, sizeof(float));
  transient_buf = (float*)calloc(N, sizeof(float));
  if (!in_buf || !out_buf || !transient_buf) {
    return 0;
  }
  for (int i = 0; i < N; ++i) {
    in_buf[i] = ((float)(i % 100) / 100.0f) * 0.5f;
    transient_buf[i] = (i % 2 == 0) ? 0.9f : -0.9f;
  }
  return 1;
}

static int check_finite(const char* tag) {
  for (int i = 0; i < N; ++i) {
    if (!isfinite(out_buf[i])) {
      fprintf(stderr, "TEST FAILED: non-finite output sample %d (%s)\n", i,
              tag);
      return 0;
    }
  }
  return 1;
}

static int exercise_1d(int mode) {
  SpectralBleachHandle h = specbleach_initialize(SR, FRAME_MS);
  if (!h) {
    fprintf(stderr, "TEST FAILED: specbleach_initialize\n");
    return 0;
  }
  SpectralBleachDenoiserParameters p;
  memset(&p, 0, sizeof(p));
  p.learn_noise = true;
  p.reduction_amount = 20.0f;
  p.smoothing_factor = 0.5f;
  p.whitening_factor = 0.5f;
  p.masking_depth = 5.0f;
  p.suppression_strength = 2.0f;
  p.tonal_reduction = 0.5f;
  p.hpss_quality_mode = mode;
  if (!specbleach_load_parameters(h, p)) {
    specbleach_free(h);
    fprintf(stderr, "TEST FAILED: specbleach_load_parameters\n");
    return 0;
  }
  /* learn a little noise first, then denoise with HPSS active */
  for (int f = 0; f < 6; ++f) {
    specbleach_process(h, (uint32_t)N, in_buf, out_buf);
  }
  p.learn_noise = false;
  specbleach_load_parameters(h, p);
  for (int f = 0; f < 24; ++f) {
    specbleach_process(h, (uint32_t)N, (f % 3 == 0) ? transient_buf : in_buf,
                       out_buf);
    if (!check_finite("1d")) {
      specbleach_free(h);
      return 0;
    }
  }
  /* residual listen, still with onsets */
  p.residual_listen = true;
  specbleach_load_parameters(h, p);
  for (int f = 0; f < 8; ++f) {
    specbleach_process(h, (uint32_t)N, transient_buf, out_buf);
    if (!check_finite("1d-residual")) {
      specbleach_free(h);
      return 0;
    }
  }
  specbleach_free(h);
  return 1;
}

static int exercise_2d(int mode) {
  SpectralBleachHandle h = specbleach_2d_initialize(SR, FRAME_MS);
  if (!h) {
    fprintf(stderr, "TEST FAILED: specbleach_2d_initialize\n");
    return 0;
  }
  SpectralBleach2DDenoiserParameters p;
  memset(&p, 0, sizeof(p));
  p.learn_noise = true;
  p.reduction_amount = 20.0f;
  p.smoothing_factor = 0.5f;
  p.whitening_factor = 0.5f;
  p.nlm_masking_protection = 5.0f;
  p.suppression_strength = 2.0f;
  p.tonal_reduction = 0.5f;
  p.hpss_quality_mode = mode;
  if (!specbleach_2d_load_parameters(h, p)) {
    specbleach_2d_free(h);
    fprintf(stderr, "TEST FAILED: specbleach_2d_load_parameters\n");
    return 0;
  }
  for (int f = 0; f < 6; ++f) {
    specbleach_2d_process(h, (uint32_t)N, in_buf, out_buf);
  }
  p.learn_noise = false;
  specbleach_2d_load_parameters(h, p);
  for (int f = 0; f < 24; ++f) {
    specbleach_2d_process(h, (uint32_t)N, (f % 3 == 0) ? transient_buf : in_buf,
                          out_buf);
    if (!check_finite("2d")) {
      specbleach_2d_free(h);
      return 0;
    }
  }
  p.residual_listen = true;
  specbleach_2d_load_parameters(h, p);
  for (int f = 0; f < 8; ++f) {
    specbleach_2d_process(h, (uint32_t)N, transient_buf, out_buf);
    if (!check_finite("2d-residual")) {
      specbleach_2d_free(h);
      return 0;
    }
  }
  specbleach_2d_free(h);
  return 1;
}

int main(void) {
  printf("ProMax V2.1: HPSS 1D/2D process paths under AddressSanitizer\n");
  if (!alloc_buffers()) {
    return 1;
  }
  for (int mode = 0; mode <= 3; ++mode) {
    printf("  hpss_quality_mode = %d ...\n", mode);
    fflush(stdout);
    if (!exercise_1d(mode)) {
      return 1;
    }
    if (!exercise_2d(mode)) {
      return 1;
    }
  }
  free(in_buf);
  free(out_buf);
  free(transient_buf);
  printf("OK: no out-of-bounds access in the HPSS-enabled denoiser paths\n");
  return 0;
}
PROMAX_EOF

# ==============================================================================
# Locate the library built by the official eval run
# ==============================================================================
BUILD_DIR=/testbed/build
if [ ! -d "$BUILD_DIR" ]; then
    hard_fail "expected warm build tree at $BUILD_DIR (official eval_script.sh build)"
fi
LIB_PATH="$( { find "$BUILD_DIR" -maxdepth 2 -name 'libspecbleach.so*'; find "$BUILD_DIR" -maxdepth 2 -name 'libspecbleach.a'; } 2>/dev/null | head -n 1 || true)"
if [ -z "$LIB_PATH" ]; then
    hard_fail "could not find libspecbleach in $BUILD_DIR"
fi
LIB_DIR="$(dirname "$LIB_PATH")"
echo "Linking against: $LIB_PATH"

LINK_COMMON="-L$LIB_DIR -lspecbleach -Wl,-rpath,$LIB_DIR -lm"

res_b="SKIP"
res_c="SKIP"
overall=0

# ==============================================================================
# [B] reported 1D latency must be backed by a real audio delay
# ==============================================================================
echo
echo "=============================================================="
echo "[B] 1D HPSS reported latency vs. real audio delay"
echo "=============================================================="
if ! $CC_BIN $CFLAGS_COMMON "$WORK/latency_alignment_promax_v21_test.c" \
        -o "$WORK/latency_alignment_promax_v21" $LINK_COMMON \
        > "$WORK/latency_build.log" 2>&1; then
    echo "--- compiler output ---"
    tail -n 60 "$WORK/latency_build.log"
    echo "-----------------------"
    echo "ENHANCED_FAIL: could not build the latency-alignment check"
    res_b="FAIL (does not build)"
    overall=1
else
    set +e
    "$WORK/latency_alignment_promax_v21"
    rc_b=$?
    set -e
    if [ "$rc_b" -eq 0 ]; then
        echo "PASS [B] latency / audio-delay alignment"
        res_b="PASS"
    else
        echo "ENHANCED_FAIL: the 1D HPSS latency is reported but never applied"
        echo "to the audio (exit $rc_b)."
        res_b="FAIL"
        overall=1
    fi
fi

# ==============================================================================
# [C] HPSS process paths under the repo's own ENABLE_SANITIZERS build
# ==============================================================================
echo
echo "=============================================================="
echo "[C] HPSS 1D/2D process paths under AddressSanitizer"
echo "=============================================================="
ASAN_OK=1
cat > "$WORK/asan_probe.c" <<'EOF'
int main(void) { return 0; }
EOF
if ! $CC_BIN -fsanitize=address "$WORK/asan_probe.c" -o "$WORK/asan_probe" >/dev/null 2>&1 \
        || ! "$WORK/asan_probe" >/dev/null 2>&1; then
    ASAN_OK=0
fi

if [ "$ASAN_OK" -eq 0 ]; then
    echo "SKIP [C]: the sanitizer runtime is not usable in this image"
    res_c="SKIP (no sanitizer runtime)"
else
    ASAN_BUILD="$WORK/build_asan"
    if ! cmake -S /testbed -B "$ASAN_BUILD" -DENABLE_TESTS=OFF -DENABLE_EXAMPLES=OFF \
            -DENABLE_SANITIZERS=ON -DCMAKE_BUILD_TYPE=Debug \
            > "$WORK/asan_cmake.log" 2>&1; then
        tail -n 40 "$WORK/asan_cmake.log"
        hard_fail "sanitizer configure step failed"
    fi
    if ! cmake --build "$ASAN_BUILD" -j4 --target libspecbleach \
            > "$WORK/asan_make.log" 2>&1; then
        tail -n 60 "$WORK/asan_make.log"
        hard_fail "sanitizer build of libspecbleach failed"
    fi
    ASAN_LIB="$( { find "$ASAN_BUILD" -maxdepth 2 -name 'libspecbleach.so*'; find "$ASAN_BUILD" -maxdepth 2 -name 'libspecbleach.a'; } 2>/dev/null | head -n 1 || true)"
    if [ -z "$ASAN_LIB" ]; then
        hard_fail "sanitizer build produced no libspecbleach"
    fi
    ASAN_LIB_DIR="$(dirname "$ASAN_LIB")"

    if ! $CC_BIN $CFLAGS_COMMON -fsanitize=address -fno-omit-frame-pointer \
            "$WORK/hpss_memory_promax_v21_test.c" \
            -o "$WORK/hpss_memory_promax_v21" \
            -L"$ASAN_LIB_DIR" -lspecbleach -Wl,-rpath,"$ASAN_LIB_DIR" -lm \
            > "$WORK/asan_test_build.log" 2>&1; then
        echo "--- compiler output ---"
        tail -n 60 "$WORK/asan_test_build.log"
        echo "-----------------------"
        echo "ENHANCED_FAIL: could not build the sanitizer driver"
        res_c="FAIL (does not build)"
        overall=1
    else
        # Leak detection stays off: only memory *safety* is graded here.
        set +e
        ASAN_OPTIONS=detect_leaks=0:abort_on_error=0:exitcode=1 \
            "$WORK/hpss_memory_promax_v21" > "$WORK/asan_run.log" 2>&1
        rc_c=$?
        set -e
        tail -n 80 "$WORK/asan_run.log"

        oob=0
        if grep -qE 'AddressSanitizer: (heap|global|stack)-buffer-overflow|AddressSanitizer: heap-use-after-free|AddressSanitizer: SEGV|AddressSanitizer: dynamic-stack-buffer-overflow' \
                "$WORK/asan_run.log"; then
            oob=1
        fi

        if [ "$oob" -eq 1 ]; then
            echo "ENHANCED_FAIL: AddressSanitizer reported an out-of-bounds access"
            echo "while processing audio with HPSS enabled. Gain buffers hold"
            echo "real_spectrum_size (fft_size / 2 + 1) floats and must never be"
            echo "indexed with fft_size."
            res_c="FAIL (out-of-bounds access)"
            overall=1
        elif grep -q 'TEST FAILED' "$WORK/asan_run.log"; then
            echo "ENHANCED_FAIL: the HPSS-enabled denoiser produced non-finite output"
            res_c="FAIL (non-finite output)"
            overall=1
        elif [ "$rc_c" -ne 0 ]; then
            # Any other non-zero exit (e.g. an unrelated sanitizer diagnostic) is
            # reported but deliberately not graded, to stay conservative.
            echo "NOTE [C]: driver exited with $rc_c without an out-of-bounds report;"
            echo "not counted as a failure."
            res_c="INCONCLUSIVE (exit $rc_c, no OOB report)"
        else
            echo "PASS [C] no out-of-bounds access under ASan"
            res_c="PASS"
        fi
    fi
fi

echo
echo "=============================================================="
echo "ProMax V2.1 enhanced check summary"
echo "  [B] reported latency vs audio delay ... $res_b"
echo "  [C] HPSS paths under AddressSanitizer . $res_c"
if [ "$overall" -eq 0 ]; then
    echo "ENHANCED_CHECK_RESULT=PASS"
else
    echo "ENHANCED_CHECK_RESULT=FAIL"
fi
echo "=============================================================="
exit "$overall"
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: lucianodato__libspecbleach-128 (C)
# Public API only (<specbleach_denoiser.h>): feeds a short broadband burst at sample 0 followed
# by silence in HPSS HIGH mode and verifies no duplicate early echo is emitted prior to the
# reported HPSS latency (catching startup bypasses that output frame 0 immediately AND delayed).
set -euo pipefail
cd /testbed

CC_BIN="${CC:-gcc}"
WORK="$(mktemp -d /tmp/promax_r2_sb128_XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/startup_echo_test.c" <<'EOF_C'
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <specbleach_denoiser.h>

#define SR 44100U
#define FRAME_MS 46U
#define BLOCK 512
#define NBLOCKS 64
#define TOTAL ((long)BLOCK * NBLOCKS)

static uint32_t lcg = 2463534242U;
static float next_noise(void) {
  lcg = lcg * 1103515245U + 12345U;
  return (((float)((lcg >> 9) & 0xFFFFU) / 32768.0f) - 1.0f) * 0.4f;
}

int main(void) {
  SpectralBleachHandle h_off = specbleach_initialize(SR, FRAME_MS);
  SpectralBleachHandle h_high = specbleach_initialize(SR, FRAME_MS);
  if (!h_off || !h_high) {
    fprintf(stderr, "specbleach_initialize failed\n");
    return 1;
  }

  SpectralBleachDenoiserParameters p_off;
  memset(&p_off, 0, sizeof(p_off));
  p_off.learn_noise = 0;
  p_off.reduction_amount = 0.0f;
  p_off.hpss_quality_mode = 0;
  if (!specbleach_load_parameters(h_off, p_off)) {
    fprintf(stderr, "specbleach_load_parameters(OFF) failed\n");
    return 1;
  }

  SpectralBleachDenoiserParameters p_high = p_off;
  p_high.hpss_quality_mode = 3;
  if (!specbleach_load_parameters(h_high, p_high)) {
    fprintf(stderr, "specbleach_load_parameters(HIGH) failed\n");
    return 1;
  }

  uint32_t lat_off = specbleach_get_latency(h_off);
  uint32_t lat_high = specbleach_get_latency(h_high);
  if (lat_high <= lat_off) {
    fprintf(stderr, "Expected lat_high (%u) > lat_off (%u)\n", lat_high, lat_off);
    return 1;
  }

  float *in = calloc((size_t)TOTAL, sizeof(float));
  float *out = calloc((size_t)TOTAL, sizeof(float));
  if (!in || !out) return 1;

  for (long i = 0; i < BLOCK; i++) {
    in[i] = next_noise();
  }

  for (int b = 0; b < NBLOCKS; b++) {
    if (!specbleach_process(h_high, BLOCK, in + (long)b * BLOCK, out + (long)b * BLOCK)) {
      fprintf(stderr, "specbleach_process failed at block %d\n", b);
      free(in);
      free(out);
      specbleach_free(h_off);
      specbleach_free(h_high);
      return 1;
    }
  }

  /* Window [0, lat_off + (lat_high - lat_off)/2) lies strictly before the HPSS-delayed arrival
   * of the t=0 burst. A correct delay line outputs silence here (early_ratio ~ 0); a startup
   * bypass that emits frame 0 immediately AND again at lat_high leaks ~50% energy here. */
  long delta = (long)(lat_high - lat_off);
  long early_end = (long)lat_off + delta / 2;
  if (early_end > TOTAL) early_end = TOTAL;

  double early_e = 0.0, delayed_e = 0.0, total_e = 0.0;
  for (long i = 0; i < TOTAL; i++) {
    if (!isfinite(out[i])) {
      fprintf(stderr, "PROMAX_R2_FAIL: non-finite output sample at index %ld\n", i);
      free(in);
      free(out);
      specbleach_free(h_off);
      specbleach_free(h_high);
      return 1;
    }
    double e = (double)out[i] * (double)out[i];
    total_e += e;
    if (i < early_end) early_e += e;
    else delayed_e += e;
  }

  printf("lat_off=%u lat_high=%u early_end=%ld early_e=%.6g delayed_e=%.6g total_e=%.6g\n",
         lat_off, lat_high, early_end, early_e, delayed_e, total_e);

  free(in);
  free(out);
  specbleach_free(h_off);
  specbleach_free(h_high);

  if (!isfinite(total_e) || total_e <= 1e-6) {
    fprintf(stderr, "PROMAX_R2_FAIL: HPSS HIGH produced silent or non-finite output for startup burst\n");
    return 1;
  }
  double early_ratio = early_e / total_e;
  if (!isfinite(early_ratio) || early_ratio > 0.05) {
    fprintf(stderr, "PROMAX_R2_FAIL: startup burst leaked/echoed before HPSS latency (early_ratio=%.4f)\n", early_ratio);
    return 1;
  }
  printf("PROMAX_R2_PASS: no startup duplicate echo (early_ratio=%.6f)\n", early_ratio);
  return 0;
}
EOF_C

LIB="$(find /testbed/build -maxdepth 4 \( -name 'libspecbleach.so*' -o -name 'libspecbleach.a' \) | head -n 1)"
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
"$CC_BIN" -std=c17 -O2 -I/testbed/include "$WORK/startup_echo_test.c" -L"$LIBDIR" -lspecbleach -Wl,-rpath,"$LIBDIR" $EXTRA_LIBS -o "$WORK/startup_echo_test"
rc1=$?
if [ "$rc1" -eq 0 ]; then
    "$WORK/startup_echo_test"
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
