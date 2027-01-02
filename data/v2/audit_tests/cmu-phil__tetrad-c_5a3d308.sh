#!/bin/bash
# SWE-Bench-ProMax V2.1 — ADDITIVE enhancement check
# Task: cmu-phil__tetrad-c_5a3d308  (DataSet.getColumn(Node) -> getColumnIndex(Node) migration)
#
# Runs AFTER the official eval_script.sh has succeeded, inside /testbed, offline.
#
# Adopted enhancements verified here (black-box, bytecode-level):
#   1. unmigrated_simulation_lookups  — Gdistance / Hsim / HsimContinuous must no longer
#      resolve a variable's column index through the obsolete DataSet.getColumn(Node) API.
#   2. unmigrated_method_references   — LinearQRRegressor must not retain the obsolete API
#      in its stream method references (data::getColumn) either.
#
# problem.md basis: "Update all usages that are intended to retrieve a variable's column
# index from a DataSet to call getColumnIndex(...) instead of getColumn(...)."
#
# Deliberately NOT asserted (deferred items):
#   * whether a deprecated getColumn(Node) alias still exists on DataSet
#   * the getColumn(String) name-based overload / its rename
#   * any latent-parent-recovery feature from the golden patch
#   * Matrix/Vector getColumn(int) usages are explicitly preserved (never flagged)

set -euo pipefail

cd /testbed

# ---- toolchain setup (mirrors eval_script.sh) --------------------------------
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
            echo "$candidate"
            return
        fi
    done
    echo python3
}
PYTHON="$(resolve_python)"
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

# ---- locate javap ------------------------------------------------------------
JAVAP=""
if [ -n "${JAVA_HOME:-}" ] && [ -x "${JAVA_HOME}/bin/javap" ]; then
    JAVAP="${JAVA_HOME}/bin/javap"
elif command -v javap >/dev/null 2>&1; then
    JAVAP="$(command -v javap)"
else
    for cand in /usr/lib/jvm/*/bin/javap /opt/java/*/bin/javap /usr/local/openjdk*/bin/javap; do
        if [ -x "$cand" ]; then JAVAP="$cand"; break; fi
    done
fi
if [ -z "$JAVAP" ]; then
    echo "ENHANCED_CHECK: FATAL - javap not found in image"
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi
echo "ENHANCED_CHECK: using javap at ${JAVAP}"

CLASSES_DIR="/testbed/tetrad-lib/target/classes"

# Production classes must already be compiled by the official eval run; if the
# build tree was cleaned, recompile offline from the local Maven repository.
if [ ! -d "$CLASSES_DIR" ] || [ ! -f "$CLASSES_DIR/edu/cmu/tetrad/simulation/Gdistance.class" ]; then
    echo "ENHANCED_CHECK: compiled classes missing; recompiling tetrad-lib offline"
    if ! mvn -B -ntp -o -q -pl tetrad-lib -am -DskipTests compile; then
        echo "ENHANCED_CHECK: FATAL - could not compile tetrad-lib production sources"
        echo "OMNIGRIL_EXIT_CODE=1"
        exit 1
    fi
fi

# ---- bytecode scan -----------------------------------------------------------
# A reference to the obsolete API shows up in the constant pool / bootstrap method
# table as  <Owner>.getColumn:(Ledu/cmu/tetrad/graph/Node;)I  — this catches both
# ordinary invocations and LambdaMetafactory method handles (data::getColumn).
OBSOLETE_SIG='getColumn:(Ledu/cmu/tetrad/graph/Node;)I'
MIGRATED_SIG='getColumnIndex:(Ledu/cmu/tetrad/graph/Node;)I'

# Classes under test, with the enhancement item each one anchors.
TARGETS="\
edu/cmu/tetrad/simulation/Gdistance|unmigrated_simulation_lookups
edu/cmu/tetrad/simulation/Hsim|unmigrated_simulation_lookups
edu/cmu/tetrad/simulation/HsimContinuous|unmigrated_simulation_lookups
edu/cmu/tetrad/search/unmix/LinearQRRegressor|unmigrated_method_references"

failures=0
checked=0

while IFS='|' read -r cls item; do
    [ -n "$cls" ] || continue
    class_file="${CLASSES_DIR}/${cls}.class"
    simple_name="${cls##*/}"

    if [ ! -f "$class_file" ]; then
        echo "FAIL [${item}] ${simple_name}: compiled class not found at ${class_file}"
        failures=$((failures + 1))
        continue
    fi

    # Include nested/synthetic classes of the same outer class (lambda bodies etc.).
    dump=""
    for f in "$class_file" "${CLASSES_DIR}/${cls}"\$*.class; do
        [ -f "$f" ] || continue
        dump="${dump}$("$JAVAP" -v -p -cp "$CLASSES_DIR" -c "$f" 2>/dev/null || true)"$'\n'
    done

    if [ -z "$dump" ]; then
        echo "FAIL [${item}] ${simple_name}: javap produced no output"
        failures=$((failures + 1))
        continue
    fi

    checked=$((checked + 1))

    bad_count=$(printf '%s' "$dump" | grep -F -c "$OBSOLETE_SIG" || true)
    good_count=$(printf '%s' "$dump" | grep -F -c "$MIGRATED_SIG" || true)

    if [ "$bad_count" -gt 0 ]; then
        echo "FAIL [${item}] ${simple_name}: still references the obsolete column-index API"
        echo "      expected 0 references to  ${OBSOLETE_SIG}  but found ${bad_count}"
        echo "      problem.md requires all DataSet variable column-index lookups to call getColumnIndex(...)"
        printf '%s' "$dump" | grep -F "$OBSOLETE_SIG" | sed 's/^/      > /' | sort -u | head -10
        failures=$((failures + 1))
    elif [ "$good_count" -eq 0 ]; then
        echo "FAIL [${item}] ${simple_name}: no reference to the migrated API"
        echo "      expected at least one reference to  ${MIGRATED_SIG}"
        failures=$((failures + 1))
    else
        echo "PASS [${item}] ${simple_name}: ${good_count} migrated lookup reference(s), 0 obsolete"
    fi
done <<< "$TARGETS"

if [ "$checked" -eq 0 ]; then
    echo "ENHANCED_CHECK: FATAL - no target classes could be inspected"
    failures=$((failures + 1))
fi

# ---- informational guard: unrelated matrix getColumn(int) must survive --------
# Purely informational (never fails the run) so that a legitimate Matrix/Vector
# column accessor is visibly preserved rather than renamed along with the API.
matrix_hits=$(grep -rlF 'getColumn' "$CLASSES_DIR" 2>/dev/null | wc -l || true)
echo "ENHANCED_CHECK: note - ${matrix_hits} class file(s) still reference some 'getColumn' symbol (matrix/vector accessors are intentionally untouched)"

echo "-----------------------------------------------------------------"
if [ "$failures" -ne 0 ]; then
    echo "ENHANCED_CHECK: FAILED (${failures} enhancement assertion(s) failed, ${checked} class(es) inspected)"
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi

echo "ENHANCED_CHECK: PASSED (${checked} class(es) inspected, all column-index lookups migrated)"
echo "OMNIGRIL_EXIT_CODE=0"
exit 0
