#!/bin/bash
set -euo pipefail
cd /testbed

# --- toolchain setup (mirrors eval_script.sh) ---------------------------------
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

TEST_FILE="apps/server/test/public/queued-message-surface.promax-v21.test.ts"

cleanup() {
  rm -f "/testbed/${TEST_FILE}"
}
trap cleanup EXIT

cat > "/testbed/${TEST_FILE}" <<'PROMAX_V21_TEST_EOF'
import { describe, expect, it } from "vitest";
import * as contract from "@bb/server-contract";
import { createTestAppHarness } from "../helpers/test-app.js";

/**
 * ProMax V2.1 additive enhancement.
 *
 * The task requires that the public API / contract surface no longer calls
 * queued messages "drafts". The graded suite only asserts the new
 * queued-message names exist; nothing asserts the old draft-named contract
 * exports and HTTP routes are actually gone. These assertions close that gap
 * using only names that appear verbatim in the task statement.
 */

const LEGACY_DRAFT_CONTRACT_EXPORTS = [
  "createDraftRequestSchema",
  "sendDraftRequestSchema",
  "sendDraftModeSchema",
  "sendDraftResponseSchema",
  "threadDraftListResponseSchema",
] as const;

const REQUIRED_QUEUED_MESSAGE_CONTRACT_EXPORTS = [
  "createQueuedMessageRequestSchema",
  "sendQueuedMessageRequestSchema",
  "sendQueuedMessageResponseSchema",
] as const;

describe("queued-message public surface no longer uses draft terminology", () => {
  it("drops the draft-named schemas from the public contract barrel", () => {
    const bag = contract as unknown as Record<string, unknown>;

    // Positive control: the barrel really is loaded and renamed.
    for (const name of REQUIRED_QUEUED_MESSAGE_CONTRACT_EXPORTS) {
      expect(bag[name], `${name} should be exported`).toBeDefined();
    }

    for (const name of LEGACY_DRAFT_CONTRACT_EXPORTS) {
      expect(bag[name], `${name} should no longer be exported`).toBeUndefined();
    }
  });

  it("no longer routes the legacy /threads/:id/drafts endpoints", async () => {
    const harness = await createTestAppHarness();
    try {
      const threadId = "thr_promax_v21_absent";

      // Control: the renamed collection route IS registered, so the app answers
      // it with its own payload (whatever status it chooses for an unknown
      // thread). An unregistered path instead falls through to the framework's
      // generic not-found response.
      const controlResponse = await harness.app.request(
        `/api/v1/threads/${threadId}/queued-messages`,
      );
      const controlBody = await controlResponse.text();

      const legacyList = await harness.app.request(
        `/api/v1/threads/${threadId}/drafts`,
      );
      expect(legacyList.status).toBe(404);
      expect(await legacyList.text()).not.toEqual(controlBody);

      const legacySend = await harness.app.request(
        `/api/v1/threads/${threadId}/drafts/qmsg_promax_v21/send`,
        {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ mode: "auto" }),
        },
      );
      expect(legacySend.status).toBe(404);

      const legacyDelete = await harness.app.request(
        `/api/v1/threads/${threadId}/drafts/qmsg_promax_v21`,
        { method: "DELETE" },
      );
      expect(legacyDelete.status).toBe(404);
      expect(await legacySend.text()).not.toEqual(controlBody);
      expect(await legacyDelete.text()).not.toEqual(controlBody);
    } finally {
      await harness.cleanup();
    }
  });
});
PROMAX_V21_TEST_EOF

set +e
pnpm exec vitest-real run --config vitest.config.ts "${TEST_FILE}"
exit_code=$?
set -e

echo "ENHANCED_CHECK_EXIT_CODE=${exit_code}"
exit "${exit_code}"
