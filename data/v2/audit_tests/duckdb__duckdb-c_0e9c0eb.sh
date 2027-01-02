#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: duckdb__duckdb-c_0e9c0eb (C++17)
# 1) tokens.hpp forward-declares duckdb::InsertQueryNode
# 2) in-tree extension/autocomplete/transformer/transform_insert.cpp compiles cleanly
# 3) Binder::BindNode(QueryNode &) handles INSERT_QUERY_NODE
# 4) Reassigning InsertStatement::node to a deserialized InsertQueryNode binds via public
#    Binder::Bind(SQLStatement &) without dangling-reference UAF
set -euo pipefail
cd /testbed

WORK="$(mktemp -d /tmp/promax_r2_duck0e9_XXXXXX)"
ORIG_TEST="/testbed/test/api/test_insert_query_node.cpp"
BACKUP_TEST="$WORK/test_insert_query_node.cpp.bak"
cp "$ORIG_TEST" "$BACKUP_TEST"

cleanup() {
    if [ -f "$BACKUP_TEST" ]; then
        cp "$BACKUP_TEST" "$ORIG_TEST" && rm -rf "$WORK"
    else
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

CXX_BIN="${CXX:-g++}"
INC_FLAGS=(
    -I/testbed/src/include
    -I/testbed/extension/autocomplete/include
    -I/testbed/extension/core_functions/include
    -I/testbed/third_party/fmt/include
    -I/testbed/third_party/utf8proc/include
    -I/testbed/third_party/re2
    -I/testbed/third_party/yyjson/include
    -I/testbed/third_party/concurrentqueue
    -I/testbed/third_party/pcg
    -I/testbed/third_party/fast_float
    -I/testbed/third_party/fsst
    -I/testbed/third_party/hyperloglog
    -I/testbed/third_party/miniz
    -I/testbed/third_party/skiplist
    -I/testbed/third_party/tdigest
    -I/testbed/third_party/libpg_query/include
)

FAILED=0

cat > "$WORK/check_tokens.cpp" <<'EOF_CPP'
#include "duckdb/parser/tokens.hpp"
static_assert(sizeof(duckdb::InsertQueryNode *) > 0, "InsertQueryNode must be forward-declared in tokens.hpp");
EOF_CPP

set +e
"$CXX_BIN" -std=c++17 -fsyntax-only "${INC_FLAGS[@]}" "$WORK/check_tokens.cpp"
rc1=$?
set -e
if [ "$rc1" -ne 0 ]; then
    echo "PROMAX_R2_FAIL: duckdb/parser/tokens.hpp missing InsertQueryNode forward declaration"
    FAILED=1
else
    echo "PROMAX_R2_PASS: tokens.hpp forward declaration OK"
fi

set +e
"$CXX_BIN" -std=c++17 -fsyntax-only "${INC_FLAGS[@]}" /testbed/extension/autocomplete/transformer/transform_insert.cpp
rc2=$?
set -e
if [ "$rc2" -ne 0 ]; then
    echo "PROMAX_R2_FAIL: extension/autocomplete/transformer/transform_insert.cpp failed to compile"
    FAILED=1
else
    echo "PROMAX_R2_PASS: autocomplete transform_insert.cpp compile OK"
fi

cat >> "$ORIG_TEST" <<'EOF_CATCH'

#include "duckdb.hpp"
#include "duckdb/planner/binder.hpp"
#include "duckdb/main/client_context.hpp"
#include "duckdb/transaction/transaction_context.hpp"

TEST_CASE("PromaxR2 - Binder::BindNode(QueryNode&) handles INSERT_QUERY_NODE", "[promax_r2_insert_node]") {
	DuckDB db(nullptr);
	Connection con(db);
	auto create_res = con.Query("CREATE TABLE promax_t(a INT)");
	REQUIRE(!create_res->HasError());

	auto stmt = ParseInsert("INSERT INTO promax_t VALUES (42)");
	REQUIRE(stmt->node != nullptr);
	QueryNode &qn = *stmt->node;

	con.BeginTransaction();
	auto binder = Binder::CreateBinder(*con.context);
	auto bound = binder->Bind(qn);
	REQUIRE(bound.plan != nullptr);
	con.Commit();
}

TEST_CASE("PromaxR2 - Reassigning InsertStatement::node binds without dangling refs", "[promax_r2_insert_node]") {
	DuckDB db(nullptr);
	Connection con(db);
	auto create_res = con.Query("CREATE TABLE promax_rebind(a INT)");
	REQUIRE(!create_res->HasError());

	auto parsed = ParseInsert("INSERT INTO promax_rebind VALUES (7)");
	MemoryStream stream;
	BinarySerializer::Serialize(static_cast<QueryNode &>(*parsed->node), stream);
	stream.Rewind();
	auto deserialized = BinaryDeserializer::Deserialize<QueryNode>(stream);
	REQUIRE(deserialized != nullptr);

	InsertStatement fresh;
	fresh.node = unique_ptr_cast<QueryNode, InsertQueryNode>(std::move(deserialized));

	con.BeginTransaction();
	auto binder = Binder::CreateBinder(*con.context);
	auto bound = binder->Bind(static_cast<SQLStatement &>(fresh));
	REQUIRE(bound.plan != nullptr);
	con.Commit();
}
EOF_CATCH

set +e
ninja -C build/release test/unittest
rc3=$?
if [ "$rc3" -eq 0 ]; then
    build/release/test/unittest "[promax_r2_insert_node]"
    rc4=$?
else
    rc4=1
fi
set -e

if [ "$rc3" -ne 0 ] || [ "$rc4" -ne 0 ]; then
    echo "PROMAX_R2_FAIL: InsertQueryNode Binder::BindNode or node reassignment test failed (build=$rc3 run=$rc4)"
    FAILED=1
else
    echo "PROMAX_R2_PASS: Binder::BindNode and node reassignment OK"
fi

echo "PROMAX_R2_EXIT_CODE=$FAILED"
[ "$FAILED" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$FAILED"
