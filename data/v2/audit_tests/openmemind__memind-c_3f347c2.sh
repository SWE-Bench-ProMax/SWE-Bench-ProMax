#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: openmemind__memind-c_3f347c2 (Java)
# Verifies DefaultMemory.reportToolCalls preserves base_commit ExtractionConfig.agentOnly()
# (MemoryScope.AGENT) under MemoryBuildOptions.defaults().
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

TEST_FILE="memind-core/src/test/java/com/openmemind/ai/memory/core/DefaultMemoryToolScopePromaxR2Test.java"
trap 'rm -f "/testbed/$TEST_FILE"' EXIT

cat > "/testbed/$TEST_FILE" <<'EOF_JAVA'
/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * contributor license agreements.  See the NOTICE file distributed with
 * this work for additional information regarding copyright ownership.
 * The ASF licenses this file to You under the Apache License, Version 2.0
 * (the "License"); you may not use this file except in compliance with
 * the License.  You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.openmemind.ai.memory.core;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.openmemind.ai.memory.core.buffer.MemoryBuffer;
import com.openmemind.ai.memory.core.builder.MemoryBuildOptions;
import com.openmemind.ai.memory.core.data.DefaultMemoryId;
import com.openmemind.ai.memory.core.data.MemoryId;
import com.openmemind.ai.memory.core.data.enums.MemoryScope;
import com.openmemind.ai.memory.core.extraction.ExtractionRequest;
import com.openmemind.ai.memory.core.extraction.ExtractionResult;
import com.openmemind.ai.memory.core.extraction.MemoryExtractionPipeline;
import com.openmemind.ai.memory.core.extraction.rawdata.content.tool.ToolCallRecord;
import com.openmemind.ai.memory.core.extraction.result.InsightResult;
import com.openmemind.ai.memory.core.extraction.result.MemoryItemResult;
import com.openmemind.ai.memory.core.extraction.result.RawDataResult;
import com.openmemind.ai.memory.core.retrieval.MemoryRetriever;
import com.openmemind.ai.memory.core.stats.ToolStatsService;
import com.openmemind.ai.memory.core.store.MemoryStore;
import com.openmemind.ai.memory.core.vector.MemoryVector;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import reactor.core.publisher.Mono;

class DefaultMemoryToolScopePromaxR2Test {

  @Test
  void reportToolCallsPreservesAgentScopeWithDefaultBuildOptions() {
    MemoryExtractionPipeline extractor = mock(MemoryExtractionPipeline.class);
    MemoryRetriever retriever = mock(MemoryRetriever.class);
    MemoryStore store = mock(MemoryStore.class);
    MemoryBuffer memoryBuffer = mock(MemoryBuffer.class);
    MemoryVector vector = mock(MemoryVector.class);
    ToolStatsService toolStats = mock(ToolStatsService.class);

    MemoryId memoryId = DefaultMemoryId.of("user1", "agent1");
    ExtractionResult dummyResult =
        ExtractionResult.success(
            memoryId,
            RawDataResult.empty(),
            MemoryItemResult.empty(),
            InsightResult.empty(),
            Duration.ZERO);
    ToolCallRecord record =
        new ToolCallRecord("t1", "i1", "o1", "success", 1000L, 10, 5, "h1", Instant.EPOCH);

    when(extractor.extract(any(ExtractionRequest.class))).thenReturn(Mono.just(dummyResult));

    DefaultMemory memory =
        new DefaultMemory(
            extractor,
            retriever,
            store,
            memoryBuffer,
            vector,
            toolStats,
            null,
            null,
            MemoryBuildOptions.defaults());

    memory.reportToolCalls(memoryId, List.of(record)).block();

    ArgumentCaptor<ExtractionRequest> captor = ArgumentCaptor.forClass(ExtractionRequest.class);
    verify(extractor).extract(captor.capture());
    assertThat(captor.getValue().config().scope())
        .as("reportToolCalls must retain MemoryScope.AGENT")
        .isEqualTo(MemoryScope.AGENT);
  }
}
EOF_JAVA

set +e
mvn -B -ntp -o -pl memind-core \
    -Dlicense.skip=true -Dspotless.check.skip=true -Dcheckstyle.skip=true \
    test -Dtest=DefaultMemoryToolScopePromaxR2Test
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
