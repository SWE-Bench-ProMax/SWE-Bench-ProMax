#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive compiler check: duckdb__duckdb-21978 (C++17)
# Verifies core_functions' QuantileSortTree::WindowList compiles cleanly against
# the refactored const FlatVector::GetData<T> / mutable FlatVector::GetDataMutable<T> API.
set -euo pipefail
cd /testbed

WORK="$(mktemp -d /tmp/promax_r2_duck21978_XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/check_quantile_sort_tree.cpp" <<'EOF_CPP'
#include "core_functions/aggregate/quantile_sort_tree.hpp"

namespace duckdb {
template void QuantileSortTree::WindowList<int32_t, int32_t, true>(
    QuantileCursor<int32_t> &, const SubFrames &, const idx_t, Vector &,
    const idx_t, const QuantileBindData &);
}
EOF_CPP

CXX_BIN="${CXX:-g++}"
set +e
"$CXX_BIN" -std=c++17 -fsyntax-only \
    -I/testbed/src/include \
    -I/testbed/extension/core_functions/include \
    -I/testbed/third_party/fmt/include \
    -I/testbed/third_party/utf8proc/include \
    -I/testbed/third_party/re2 \
    -I/testbed/third_party/yyjson/include \
    -I/testbed/third_party/concurrentqueue \
    -I/testbed/third_party/pcg \
    -I/testbed/third_party/fast_float \
    -I/testbed/third_party/fsst \
    -I/testbed/third_party/hyperloglog \
    -I/testbed/third_party/miniz \
    -I/testbed/third_party/skiplist \
    -I/testbed/third_party/tdigest \
    "$WORK/check_quantile_sort_tree.cpp"
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
