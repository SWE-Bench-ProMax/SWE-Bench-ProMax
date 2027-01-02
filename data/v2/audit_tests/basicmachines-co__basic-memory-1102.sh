#!/bin/bash
set -euo pipefail
cd /testbed

# ---------------------------------------------------------------------------
# PATH / toolchain setup (copied from eval_script.sh)
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Additive black-box test file (never touches existing tests)
# ---------------------------------------------------------------------------
TEST_DIR=/testbed/tests_promax_v21
TEST_FILE="${TEST_DIR}/test_accepted_note_vector_cleanup_promax_v21.py"
mkdir -p "${TEST_DIR}"
trap 'rm -rf "${TEST_DIR}"' EXIT

cat > "${TEST_FILE}" <<'PROMAX_V21_TEST_EOF'
"""ProMax V2.1 additive black-box checks.

Adopted enhancement: `vector_loader_legacy_override`.

problem.md requires accepted-note vector-row deletion to live in
`basic_memory/repository/accepted_note_vector_cleanup.py` and to
"resolve `_load_sqlite_vec_on_session` through that module's own globals".

A legacy loader alias retained by the old indexing module
(`basic_memory.indexing.project_index_maintenance`) must therefore have no
influence on the repository-owned cleanup path.
"""

from __future__ import annotations

from unittest.mock import AsyncMock

import pytest
from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession, create_async_engine
from sqlalchemy.pool import StaticPool

import basic_memory.indexing.project_index_maintenance as project_index_maintenance_module
import basic_memory.repository.accepted_note_vector_cleanup as accepted_note_vector_cleanup_module


LOADER_NAME = "_load_sqlite_vec_on_session"

# Public, candidate-neutral names for the project-index vector deletion
# operation. Resolution order does not matter: both refer to the same
# repository-owned operation.
VECTOR_DELETE_NAMES = (
    "delete_project_index_vector_rows",
    "delete_accepted_note_vector_rows",
)


def _resolve_vector_delete_operation():
    """Return the repository-owned accepted-note vector-row deletion entry point.

    Resolve directly from `basic_memory.repository.accepted_note_vector_cleanup`
    so that any legacy wrapper retained in `project_index_maintenance` for frozen
    compatibility tests is not confused with the repository-owned cleanup module.
    """
    for name in VECTOR_DELETE_NAMES:
        operation = getattr(accepted_note_vector_cleanup_module, name, None)
        if operation is not None:
            return operation
    raise AssertionError(
        "No accepted-note vector-row deletion operation found in "
        f"basic_memory.repository.accepted_note_vector_cleanup under {VECTOR_DELETE_NAMES!r}"
    )


async def _create_vector_tables(session: AsyncSession) -> None:
    await session.execute(
        text(
            "CREATE TABLE search_vector_chunks ("
            " id INTEGER PRIMARY KEY,"
            " project_id INTEGER NOT NULL,"
            " entity_id INTEGER NOT NULL)"
        )
    )
    # `id` is an INTEGER PRIMARY KEY, so it aliases sqlite's rowid, matching
    # both the sqlite (rowid) and postgres (chunk_id) delete shapes.
    await session.execute(
        text(
            "CREATE TABLE search_vector_embeddings ("
            " id INTEGER PRIMARY KEY,"
            " chunk_id INTEGER NOT NULL)"
        )
    )
    rows = [
        # (chunk id, project_id, entity_id)
        (1, 1, 10),
        (2, 1, 10),
        (3, 1, 11),
        (4, 2, 10),
    ]
    for chunk_id, project_id, entity_id in rows:
        await session.execute(
            text(
                "INSERT INTO search_vector_chunks (id, project_id, entity_id)"
                " VALUES (:id, :project_id, :entity_id)"
            ),
            {"id": chunk_id, "project_id": project_id, "entity_id": entity_id},
        )
        await session.execute(
            text(
                "INSERT INTO search_vector_embeddings (id, chunk_id)"
                " VALUES (:id, :chunk_id)"
            ),
            {"id": chunk_id, "chunk_id": chunk_id},
        )


@pytest.mark.asyncio
async def test_vector_cleanup_ignores_legacy_indexing_loader_alias(monkeypatch) -> None:
    engine = create_async_engine(
        "sqlite+aiosqlite:///:memory:",
        poolclass=StaticPool,
        connect_args={"check_same_thread": False},
    )
    try:
        session = AsyncSession(engine)
        try:
            await _create_vector_tables(session)

            # The repository cleanup module owns the loader lookup.
            loader = AsyncMock(return_value=True)
            monkeypatch.setattr(
                accepted_note_vector_cleanup_module,
                LOADER_NAME,
                loader,
            )

            # Any loader alias left behind on the old indexing module must be
            # inert: if cleanup resolves through it, this sentinel fires.
            sentinel_calls: list[object] = []

            async def legacy_loader_sentinel(*args, **kwargs):  # pragma: no cover
                sentinel_calls.append((args, kwargs))
                raise AssertionError(
                    "accepted-note vector cleanup resolved "
                    f"{LOADER_NAME} through "
                    "basic_memory.indexing.project_index_maintenance instead of "
                    "its own module globals"
                )

            monkeypatch.setattr(
                project_index_maintenance_module,
                LOADER_NAME,
                legacy_loader_sentinel,
                raising=False,
            )

            delete_vector_rows = _resolve_vector_delete_operation()
            await delete_vector_rows(
                session,
                project_id=1,
                entity_ids=[10],
            )

            assert sentinel_calls == [], (
                "legacy indexing-module loader alias was invoked by the "
                "repository-owned vector cleanup"
            )

            # The repository-owned loader is the one that ran, against the
            # caller's active session.
            assert loader.await_count >= 1, (
                "repository cleanup module global "
                f"{LOADER_NAME} was never awaited"
            )
            observed = list(loader.await_args.args) + list(loader.await_args.kwargs.values())
            assert any(arg is session for arg in observed), (
                f"{LOADER_NAME} was not awaited with the active session"
            )

            remaining_chunks = sorted(
                tuple(row)
                for row in (
                    await session.execute(
                        text(
                            "SELECT id, project_id, entity_id FROM search_vector_chunks"
                        )
                    )
                ).all()
            )
            assert remaining_chunks == [(3, 1, 11), (4, 2, 10)], (
                f"unexpected surviving vector chunk rows: {remaining_chunks}"
            )

            remaining_embeddings = sorted(
                row[0]
                for row in (
                    await session.execute(
                        text("SELECT id FROM search_vector_embeddings")
                    )
                ).all()
            )
            assert remaining_embeddings == [3, 4], (
                f"unexpected surviving vector embedding rows: {remaining_embeddings}"
            )
        finally:
            await session.close()
    finally:
        await engine.dispose()
PROMAX_V21_TEST_EOF

# ---------------------------------------------------------------------------
# Run (offline; uses the same cached toolchain/commands as eval_script.sh)
# ---------------------------------------------------------------------------
set +e
BASIC_MEMORY_ENV=test uv run "$PYTHON" -m pytest -p pytest_mock -v --no-cov \
    --import-mode=importlib "${TEST_FILE}" \
    -x --tb=short -p no:randomly -m "not postgres and not semantic and not live"
exit_code=$?
set -e

echo "PROMAX_V21_EXIT_CODE=${exit_code}"
exit $exit_code
