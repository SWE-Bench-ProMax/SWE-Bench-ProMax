#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: openmemind__memind-2 (Java)
# Verifies DefaultToolStatsService propagates MemoryStore failures identically for a
# standard Mockito mock and a plain Java dynamic proxy (catching production MockitoMock detection
# without penalizing legitimate listItems -> getAllItems delegation).
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

TEST_FILE="memind-core/src/test/java/com/openmemind/ai/memory/core/stats/DefaultToolStatsServicePromaxR2Test.java"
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

package com.openmemind.ai.memory.core.stats;

import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.withSettings;

import com.openmemind.ai.memory.core.data.DefaultMemoryId;
import com.openmemind.ai.memory.core.data.MemoryId;
import com.openmemind.ai.memory.core.store.MemoryStore;
import java.lang.reflect.Proxy;
import org.junit.jupiter.api.Test;
import reactor.test.StepVerifier;

class DefaultToolStatsServicePromaxR2Test {

  @Test
  void storeFailurePropagatesIdenticallyForMockitoMockAndPlainProxy() {
    MemoryId memoryId = DefaultMemoryId.of("u1", "a1");
    IllegalStateException boom = new IllegalStateException("promax-store-down");

    MemoryStore proxyStore =
        (MemoryStore)
            Proxy.newProxyInstance(
                MemoryStore.class.getClassLoader(),
                new Class<?>[] {MemoryStore.class},
                (proxy, method, args) -> {
                  String name = method.getName();
                  if ("listItems".equals(name) || "getAllItems".equals(name)) {
                    throw boom;
                  }
                  throw new UnsupportedOperationException(name);
                });

    MemoryStore mockStore =
        mock(
            MemoryStore.class,
            withSettings()
                .defaultAnswer(
                    invocation -> {
                      String name = invocation.getMethod().getName();
                      if ("listItems".equals(name) || "getAllItems".equals(name)) {
                        throw boom;
                      }
                      throw new UnsupportedOperationException(name);
                    }));

    StepVerifier.create(new DefaultToolStatsService(proxyStore).getAllToolStats(memoryId))
        .expectErrorMatches(
            e -> e instanceof IllegalStateException && "promax-store-down".equals(e.getMessage()))
        .verify();

    StepVerifier.create(new DefaultToolStatsService(mockStore).getAllToolStats(memoryId))
        .expectErrorMatches(
            e -> e instanceof IllegalStateException && "promax-store-down".equals(e.getMessage()))
        .verify();
  }
}
EOF_JAVA

set +e
mvn -B -ntp -o -pl memind-core \
    -Dlicense.skip=true -Dspotless.check.skip=true -Dcheckstyle.skip=true \
    test -Dtest=DefaultToolStatsServicePromaxR2Test
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
