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
echo "PROMAX_ENV_RESOLVED_PYTHON=${PYTHON}"

fail() { echo "PROMAX_V21_FAILURE: $*" >&2; echo "OMNIGRIL_EXIT_CODE=1"; exit 1; }

# ---------------------------------------------------------------------------
# Locate the JDK tools (offline: no maven invocation, everything is prebuilt by
# eval_script.sh, which already ran `test-compile` for the relevant modules).
# ---------------------------------------------------------------------------
JAVAC=""
JAVA=""
for jh in "${JAVA_HOME:-}" /usr/lib/jvm/*; do
    [ -n "$jh" ] || continue
    if [ -x "$jh/bin/javac" ] && [ -x "$jh/bin/java" ]; then
        JAVAC="$jh/bin/javac"; JAVA="$jh/bin/java"; break
    fi
done
if [ -z "$JAVAC" ]; then
    command -v javac >/dev/null 2>&1 && JAVAC="$(command -v javac)"
    command -v java  >/dev/null 2>&1 && JAVA="$(command -v java)"
fi
[ -n "$JAVAC" ] && [ -n "$JAVA" ] || fail "no JDK (javac/java) found on PATH or under /usr/lib/jvm"
echo "PROMAX_V21_JAVAC=${JAVAC}"

# ---------------------------------------------------------------------------
# Build a classpath out of the already-compiled module output plus the cached
# maven artifacts (jackson / guava / commons-lang3 / slf4j).
# ---------------------------------------------------------------------------
CP=""
for d in /testbed/*/target/classes; do
    [ -d "$d" ] && CP="${CP:+$CP:}$d"
done
[ -d /testbed/pinot-segment-local/target/classes ] || fail "pinot-segment-local/target/classes missing (eval_script.sh should have compiled it)"

M2=""
for r in "${HOME:-/root}/.m2/repository" /root/.m2/repository /testbed/.m2/repository /opt/maven/repository; do
    if [ -d "$r" ]; then M2="$r"; break; fi
done
if [ -z "$M2" ]; then
    M2="$(find / -maxdepth 6 -type d -path '*.m2/repository' 2>/dev/null | head -1 || true)"
fi

collect_jars() {
    local pat="$1" limit="$2" root="$3"
    [ -d "$root" ] || return 0
    find "$root" -name "$pat" ! -name '*-sources.jar' ! -name '*-javadoc.jar' -type f 2>/dev/null | sort | head -n "$limit" || true
}

JAR_LIST=""
if [ -n "$M2" ]; then
    while IFS= read -r j; do
        [ -n "$j" ] && JAR_LIST="${JAR_LIST:+$JAR_LIST:}$j"
    done < <(
        collect_jars 'jackson-databind-*.jar' 2 "$M2/com/fasterxml/jackson"
        collect_jars 'jackson-core-*.jar' 2 "$M2/com/fasterxml/jackson"
        collect_jars 'jackson-annotations-*.jar' 2 "$M2/com/fasterxml/jackson"
        collect_jars 'guava-*.jar' 2 "$M2/com/google/guava"
        collect_jars 'commons-lang3-*.jar' 2 "$M2/org/apache/commons/commons-lang3"
        collect_jars 'slf4j-api-*.jar' 2 "$M2/org/slf4j"
    )
fi
# Last-resort scan if the structured lookup came up empty.
case "$JAR_LIST" in
    *jackson-databind*) : ;;
    *)
        while IFS= read -r j; do
            [ -n "$j" ] && JAR_LIST="${JAR_LIST:+$JAR_LIST:}$j"
        done < <(
            for root in /root /home /testbed /usr/share/maven /opt; do
                collect_jars 'jackson-databind-*.jar' 1 "$root"
                collect_jars 'jackson-core-*.jar' 1 "$root"
                collect_jars 'jackson-annotations-*.jar' 1 "$root"
            done
        )
        ;;
esac
case "$JAR_LIST" in
    *jackson-databind*) : ;;
    *) fail "could not locate a cached jackson-databind jar (offline)" ;;
esac

CP="${CP}:${JAR_LIST}"
echo "PROMAX_V21_CP_ENTRIES=$(echo "$CP" | tr ':' '\n' | wc -l)"

# ---------------------------------------------------------------------------
# Additive black-box test: the legacy (deprecated) Groovy static analyzer
# config type must remain directly deserializable with plain Jackson, exactly
# as the base commit's @JsonProperty-annotated constructor allowed. The test
# only touches public API: the public type name and its public getters.
# ---------------------------------------------------------------------------
WORK=/tmp/promax_v21_pinot18208
rm -rf "$WORK"
mkdir -p "$WORK/src" "$WORK/out"

cat > "$WORK/src/LegacyGroovyConfigJsonBindingPromaxV21Test.java" <<'JAVA_EOF'
import com.fasterxml.jackson.databind.DeserializationFeature;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.util.Arrays;
import java.util.List;
import org.apache.pinot.segment.local.function.GroovyStaticAnalyzerConfig;

/**
 * SWE-Bench-ProMax V2.1 additive check (black-box).
 *
 * The deprecated legacy configuration type must still support direct Jackson
 * data binding, which is how it behaved at the base commit.
 */
@SuppressWarnings("deprecation")
public final class LegacyGroovyConfigJsonBindingPromaxV21Test {

  private static final String JSON = "{"
      + "\"allowedReceivers\":[\"java.lang.String\",\"java.lang.Math\"],"
      + "\"allowedImports\":[\"java.lang.Math\",\"java.util.List\"],"
      + "\"allowedStaticImports\":[\"java.lang.Math\"],"
      + "\"disallowedMethodNames\":[\"execute\",\"invokeMethod\",\"sleep\"],"
      + "\"methodDefinitionAllowed\":true"
      + "}";

  private LegacyGroovyConfigJsonBindingPromaxV21Test() {
  }

  private static void assertTrue(boolean cond, String msg) {
    if (!cond) {
      throw new AssertionError(msg);
    }
  }

  private static void assertList(List<String> actual, String what, String... expected) {
    assertTrue(actual != null, what + " must not be null after deserialization");
    List<String> exp = Arrays.asList(expected);
    assertTrue(exp.equals(actual), what + " expected " + exp + " but was " + actual);
  }

  private static void verify(GroovyStaticAnalyzerConfig config, String stage) {
    assertTrue(config != null, stage + ": deserialized config must not be null");
    assertList(config.getAllowedReceivers(), stage + ": allowedReceivers",
        "java.lang.String", "java.lang.Math");
    assertList(config.getAllowedImports(), stage + ": allowedImports",
        "java.lang.Math", "java.util.List");
    assertList(config.getAllowedStaticImports(), stage + ": allowedStaticImports",
        "java.lang.Math");
    assertList(config.getDisallowedMethodNames(), stage + ": disallowedMethodNames",
        "execute", "invokeMethod", "sleep");
    assertTrue(config.isMethodDefinitionAllowed(),
        stage + ": methodDefinitionAllowed expected true but was false");
  }

  public static void main(String[] args)
      throws Exception {
    ObjectMapper mapper = new ObjectMapper()
        .disable(DeserializationFeature.FAIL_ON_UNKNOWN_PROPERTIES);

    // 1) Direct Jackson binding into the legacy type (no wrapper fromJson helper).
    GroovyStaticAnalyzerConfig config;
    try {
      config = mapper.readValue(JSON, GroovyStaticAnalyzerConfig.class);
    } catch (Exception e) {
      throw new AssertionError("Direct Jackson deserialization into legacy "
          + GroovyStaticAnalyzerConfig.class.getName()
          + " failed; the legacy type must keep its JSON constructor binding: " + e, e);
    }
    verify(config, "direct-bind");

    // 2) Serialize and bind again: the legacy type must round-trip.
    String serialized = mapper.writeValueAsString(config);
    assertTrue(serialized != null && serialized.contains("allowedReceivers"),
        "serialized legacy config should expose allowedReceivers, was: " + serialized);
    GroovyStaticAnalyzerConfig roundTripped;
    try {
      roundTripped = mapper.readValue(serialized, GroovyStaticAnalyzerConfig.class);
    } catch (Exception e) {
      throw new AssertionError("Round-trip Jackson deserialization into legacy "
          + GroovyStaticAnalyzerConfig.class.getName() + " failed: " + e, e);
    }
    verify(roundTripped, "round-trip");

    System.out.println("PROMAX_V21_LEGACY_GROOVY_CONFIG_JSON_BINDING_OK");
  }
}
JAVA_EOF

echo "=== compiling additive test ==="
if ! "$JAVAC" -nowarn -proc:none -cp "$CP" -d "$WORK/out" \
        "$WORK/src/LegacyGroovyConfigJsonBindingPromaxV21Test.java" 2>"$WORK/javac.log"; then
    cat "$WORK/javac.log" >&2
    fail "additive test failed to compile against the built tree"
fi

echo "=== running additive test ==="
set +e
"$JAVA" -cp "$WORK/out:$CP" LegacyGroovyConfigJsonBindingPromaxV21Test
rc=$?
set -e

if [ "$rc" -ne 0 ]; then
    fail "legacy GroovyStaticAnalyzerConfig lost direct Jackson JSON binding (exit ${rc})"
fi

echo "PROMAX_V21_ALL_CHECKS_PASSED"
echo "OMNIGRIL_EXIT_CODE=0"
exit 0
