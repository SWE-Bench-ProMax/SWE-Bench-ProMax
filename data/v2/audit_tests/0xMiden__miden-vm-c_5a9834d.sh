#!/bin/bash
# =============================================================================
# SWE-Bench-ProMax V2.1 — ADDITIVE enhancement check
# Task: 0xMiden__miden-vm-c_5a9834d  (Plonky3 0.5.x -> 0.6.0 upgrade)
#
# Runs INSIDE the task container at /testbed, IMMEDIATELY AFTER the official
# eval_script.sh has already succeeded (warm build tree, `--network none`).
#
# Adopted enhancement under test
#   [MAJOR] unmigrated_field_consumers
#     The Plonky3  0.6.0 upgrade must also carry the other workspace members
#     that consume the extension-algebra surface (`miden-field`,
#     `miden-crypto`).  The official command only exercises
#     `miden-lifted-stark`, so a submission can bump the workspace-wide
#     `p3-*` pins to 0.6.0 and still leave those crates referencing the
#     removed 0.5 API — the workspace then no longer compiles.
#
# Fairness / black-box contract
#   * We only require that the repository's OWN workspace members still build
#     and that `miden-field`'s existing (unrun by the official command) test
#     suite still passes.  We never grep for, or prescribe, any particular
#     trait name, re-export list, or implementation body — any correct
#     migration to the 0.6.0 surface satisfies this check.
#   * No new source files are added to the repository; we invoke existing
#     repo targets/tests only.  Existing tests are never modified.
#   * Deferred items (CHANGELOG, upstream-helper adoption, fused coset LDE,
#     exact dependency spellings / lockfiles, internal optimisations,
#     miden-bench p3-lookup migration, fuzz lockfiles, batch benchmark,
#     specific replacement re-export names, periodic-count override policy)
#     are NOT tested here.
# =============================================================================
set -euo pipefail
cd /testbed

# --- toolchain / PATH setup (copied from eval_script.sh) ----------------------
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

# Stay strictly offline: the container runs with --network none, so any
# accidental registry access must fail loudly rather than hang.
export CARGO_NET_OFFLINE=true
export CARGO_TERM_COLOR=never
export RUST_BACKTRACE=1

LOG_DIR="$(mktemp -d)"
FAILURES=0
declare -a FAILED_CHECKS=()

note() { printf '\n==================== %s ====================\n' "$1"; }

# run_check <name> <fatal:yes|no> -- <cmd...>
run_check() {
    local name="$1"; shift
    local fatal="$1"; shift
    [ "${1:-}" = "--" ] && shift
    local log="${LOG_DIR}/${name}.log"

    note "CHECK: ${name}"
    echo "\$ $*"
    set +e
    "$@" >"$log" 2>&1
    local rc=$?
    set -e

    if [ $rc -eq 0 ]; then
        echo "RESULT: ${name} PASS"
        return 0
    fi

    tail -n 120 "$log" || true

    # Distinguish a genuine source-level failure from an offline/cache
    # limitation of the evaluation image (which must never be graded).
    if grep -Eq "no matching package|failed to download|unable to get packages|registry index was not found|attempting to make an HTTP request|Network is unreachable|failed to get .* as a dependency|requires offline|perhaps a crate was updated" "$log"; then
        if [ "$fatal" = "no" ]; then
            echo "RESULT: ${name} SKIPPED (offline dependency cache limitation, not graded)"
            return 0
        fi
    fi

    if [ "$fatal" = "no" ]; then
        echo "RESULT: ${name} NON-FATAL FAILURE (informational only)"
        return 0
    fi

    echo "RESULT: ${name} FAIL"
    FAILURES=$((FAILURES + 1))
    FAILED_CHECKS+=("${name}")
    return 0
}

# -----------------------------------------------------------------------------
# Sanity: the crates we grade must actually exist as workspace members.
# -----------------------------------------------------------------------------
note "PRECONDITION"
for crate_dir in miden-field miden-crypto; do
    if [ ! -f "${crate_dir}/Cargo.toml" ]; then
        echo "PRECONDITION FAILED: ${crate_dir}/Cargo.toml not found at /testbed"
        echo "OMNIGRIL_EXIT_CODE=1"
        exit 1
    fi
done
echo "miden-field and miden-crypto manifests present."

# -----------------------------------------------------------------------------
# CHECK 1 (graded) — miden-field must still compile (lib + all targets) against
# the upgraded Plonky3 stack.  This is the crate that implements the extension
# algebra interface for `Felt`; an un-migrated implementation fails here.
# -----------------------------------------------------------------------------
run_check "miden-field-check-all-targets" yes -- \
    cargo check --offline -p miden-field --all-targets

# -----------------------------------------------------------------------------
# CHECK 2 (graded) — miden-crypto must still compile.  It publicly re-exports
# the extension-algebra surface from miden-field; a stale re-export name fails
# here.  Default features only (the repo's `persistent-forest`/rocksdb feature
# needs a C toolchain build that is irrelevant to this upgrade).
# -----------------------------------------------------------------------------
run_check "miden-crypto-check-lib-and-tests" yes -- \
    cargo check --offline -p miden-crypto --all-targets

# -----------------------------------------------------------------------------
# CHECK 3 (graded) — the repository's existing `miden-field` test suite, which
# the official evaluation command never runs.  Behaviour of the field /
# extension arithmetic must be preserved by the migration.
# -----------------------------------------------------------------------------
run_check "miden-field-tests" yes -- \
    cargo test --offline --no-fail-fast -p miden-field

# -----------------------------------------------------------------------------
# CHECK 4 (graded) — the repository's existing no-default-features (no_std)
# build compatibility for the same two crates, kept as a separate check per the
# project's `build-no-std` convention.
# -----------------------------------------------------------------------------
run_check "no-default-features-compat" yes -- \
    cargo check --offline -p miden-field -p miden-crypto --no-default-features

# -----------------------------------------------------------------------------
# CHECK 5 (informational) — the broader all-features surface of miden-field.
# Not graded, because `--all-features` can activate optional dependencies whose
# sources may not be present in the offline vendor cache.
# -----------------------------------------------------------------------------
run_check "miden-field-check-all-features" no -- \
    cargo check --offline -p miden-field --all-targets --all-features

# -----------------------------------------------------------------------------
note "SUMMARY"
if [ "$FAILURES" -ne 0 ]; then
    echo "Failed graded checks (${FAILURES}):"
    for c in "${FAILED_CHECKS[@]}"; do echo "  - ${c}"; done
    echo
    echo "The Plonky3 0.6.0 upgrade left one or more workspace members on the"
    echo "removed 0.5 extension-algebra API, so the repository no longer builds."
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi

echo "All graded enhancement checks passed."
echo "OMNIGRIL_EXIT_CODE=0"
exit 0
