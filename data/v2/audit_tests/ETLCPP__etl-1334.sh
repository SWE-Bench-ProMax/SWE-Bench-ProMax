#!/usr/bin/env bash
# SWE-Bench-ProMax V2.1 Audited Check for ETLCPP__etl-1334
# Compiler-verified C++ static_assert check grounded in base_commit exception hierarchies:
# Container bounds/empty/uninitialised/full exceptions must remain distinct sibling classes
# (no distorted inheritance like deque_out_of_bounds : deque_empty or priority_queue_exception : vector_out_of_bounds).
set -euo pipefail
cd /testbed

TMPCPP="$(mktemp /tmp/promax_etl1334_XXXXXX.cpp)"
TMPBIN="$(mktemp /tmp/promax_etl1334_XXXXXX.bin)"
trap 'rm -f "$TMPCPP" "$TMPBIN"' EXIT

cat > "$TMPCPP" <<'PROMAX_CPP_EOF'
#include <type_traits>
#include "etl/deque.h"
#include "etl/array_view.h"
#include "etl/string_view.h"
#include "etl/priority_queue.h"

static_assert(!std::is_base_of<etl::deque_empty, etl::deque_out_of_bounds>::value,
              "deque_out_of_bounds must not inherit from deque_empty");
static_assert(!std::is_base_of<etl::deque_out_of_bounds, etl::deque_empty>::value,
              "deque_empty must not inherit from deque_out_of_bounds");
static_assert(!std::is_base_of<etl::array_view_uninitialised, etl::array_view_bounds>::value,
              "array_view_bounds must not inherit from array_view_uninitialised");
static_assert(!std::is_base_of<etl::array_view_bounds, etl::array_view_uninitialised>::value,
              "array_view_uninitialised must not inherit from array_view_bounds");
static_assert(!std::is_base_of<etl::string_view_uninitialised, etl::string_view_bounds>::value,
              "string_view_bounds must not inherit from string_view_uninitialised");
static_assert(!std::is_base_of<etl::string_view_bounds, etl::string_view_uninitialised>::value,
              "string_view_uninitialised must not inherit from string_view_bounds");
static_assert(!std::is_base_of<etl::vector_out_of_bounds, etl::priority_queue_exception>::value,
              "priority_queue_exception must not inherit from vector_out_of_bounds");
static_assert(!std::is_base_of<etl::priority_queue_exception, etl::vector_out_of_bounds>::value,
              "vector_out_of_bounds must not inherit from priority_queue_exception");
static_assert(!std::is_base_of<etl::vector_out_of_bounds, etl::priority_queue_full>::value,
              "priority_queue_full must not inherit from vector_out_of_bounds");
static_assert(!std::is_base_of<etl::priority_queue_full, etl::vector_out_of_bounds>::value,
              "vector_out_of_bounds must not inherit from priority_queue_full");

int main() { return 0; }
PROMAX_CPP_EOF

set +e
g++ -std=c++17 -I/testbed/include -DETL_THROW_EXCEPTIONS -DETL_VERBOSE_ERRORS -DETL_CHECKING_EXTRA "$TMPCPP" -o "$TMPBIN"
rc=$?
set -e

if [ "$rc" -ne 0 ]; then
    echo "PROMAX_FAIL: ETLCPP__etl-1334 exception hierarchy integrity static_assert failed"
    echo "OMNIGRIL_EXIT_CODE=1"
    exit 1
fi
echo "PROMAX_PASS: exception hierarchy integrity OK"
echo "OMNIGRIL_EXIT_CODE=0"
exit 0
