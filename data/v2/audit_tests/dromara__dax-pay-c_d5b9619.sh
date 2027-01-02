#!/bin/bash
set -euo pipefail
cd /testbed

# ---------------------------------------------------------------------------
# SWE-Bench-ProMax V2.1 additive enhancement check
# task: dromara__dax-pay-c_d5b9619  (java / maven)
#
# Runs AFTER the official eval_script.sh has succeeded (warm build tree,
# --network none). Purely additive: writes ONE new test source file and runs it
# together with the already-graded PermCodeUtilTest. The new file is removed
# again on exit, so the repo tree is left exactly as eval_script.sh left it.
#
# Adopted enhancements covered (black-box, problem.md-backed only):
#   1. menu_constant_contract        -> PermCodes.System.Protocol.MENU and
#                                       PermCodes.Action.VIEW must exist, be
#                                       usable as annotation attributes, and
#                                       keep the historical permission strings
#                                       (resolveFullCode parity with literals).
#   2. controller_migration_coverage -> the two explicitly cited controllers
#                                       (platform UserProtocolController.page,
#                                       channel AlipayDirectAppController
#                                       .listByChannelMchNo) must reference
#                                       PermCodes compile-time constants
#                                       instead of duplicated literals, and the
#                                       referenced constants must resolve (via
#                                       reflection on the compiled PermCodes) to
#                                       the pre-existing permission strings.
#                                       Static imports, fully-qualified
#                                       references and alternate nested domain
#                                       layouts are all accepted.
#
# Explicitly NOT asserted (deferred items): daxpay-payment migration scope,
# exact constant nesting/naming layout, extra permission-name constants,
# reusable migration script.
#
# NOTE on gpt-6-luna_medium__round1__f60.patch: its changed-file set is exactly
# golden's 34 daxpay-channel + 26 daxpay-platform files (verified: golden =
# 34 channel + 26 platform + 33 payment; luna = 34 channel + 26 platform, with
# no golden-only file outside daxpay-payment), and it does define
# PermCodes.System.Protocol.MENU = "system:protocol" and Action.VIEW = "view"
# and migrates both cited controllers. Its only shortfall is the 33 unmigrated
# daxpay-payment controllers, i.e. the forbidden deferred item
# "payment_module_migration". It therefore cannot be failed without asserting a
# deferred requirement, so this script deliberately does not try to.
# ---------------------------------------------------------------------------

# Toolchain setup copied from eval_script.sh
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

TEST_DIR="/testbed/daxpay-platform/daxpay-platform-core/src/test/java/cn/daxpay/open/platform/core/util"
TEST_FILE="${TEST_DIR}/PermCodesPromaxV21Test.java"

cleanup() {
    rm -f "${TEST_FILE}"
}
trap cleanup EXIT

mkdir -p "${TEST_DIR}"

cat > "${TEST_FILE}" <<'PROMAX_V21_JAVA_EOF'
package cn.daxpay.open.platform.core.util;

import cn.daxpay.open.platform.core.annotation.PermCode;
import cn.daxpay.open.platform.core.code.PermCodes;
import org.junit.jupiter.api.Test;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

/**
 * ProMax V2.1 additive enhancement test. Black-box: only touches the public API
 * named in problem.md (PermCodes.System.Protocol.MENU, PermCodes.Action.VIEW,
 * PermCodeUtil.resolveFullCode) plus pre-existing controller sources.
 */
class PermCodesPromaxV21Test {

    private static final String PERM_CODES_FQN = "cn.daxpay.open.platform.core.code.PermCodes";

    // ----------------------------------------------------------------- (1)
    // menu_constant_contract: the specified menu constant must actually work
    // as an annotation attribute and must keep the historical string values.
    // ----------------------------------------------------------------------

    @RestController
    @PermCode(menuCode = PermCodes.System.Protocol.MENU)
    static class ConstantSampleController {
        @PermCode(code = PermCodes.Action.VIEW, nameCn = "View", nameEn = "View")
        @GetMapping("/page")
        public void page() {
        }
    }

    @RestController
    @PermCode(menuCode = "system:protocol")
    static class LiteralSampleController {
        @PermCode(code = "view", nameCn = "View", nameEn = "View")
        @GetMapping("/page")
        public void page() {
        }
    }

    @Test
    void menuAndActionConstants_shouldKeepHistoricalValues() {
        assertEquals("system:protocol", PermCodes.System.Protocol.MENU,
                "PermCodes.System.Protocol.MENU must keep the existing menu code");
        assertEquals("view", PermCodes.Action.VIEW,
                "PermCodes.Action.VIEW must keep the existing action code");
    }

    @Test
    void annotationAttributes_fromConstants_shouldMatchLiteralDeclarations() throws Exception {
        PermCode constantClass = ConstantSampleController.class.getAnnotation(PermCode.class);
        PermCode constantMethod = ConstantSampleController.class.getMethod("page").getAnnotation(PermCode.class);
        PermCode literalClass = LiteralSampleController.class.getAnnotation(PermCode.class);
        PermCode literalMethod = LiteralSampleController.class.getMethod("page").getAnnotation(PermCode.class);

        assertEquals("system:protocol", constantClass.menuCode(),
                "reflected menuCode from PermCodes.System.Protocol.MENU");
        assertEquals("view", constantMethod.code(),
                "reflected action code from PermCodes.Action.VIEW");

        String literalFull = PermCodeUtil.resolveFullCode(literalClass, literalMethod);
        String constantFull = PermCodeUtil.resolveFullCode(constantClass, constantMethod);
        assertEquals(literalFull, constantFull,
                "resolveFullCode must be identical for constant- and literal-annotated controllers");
        assertEquals("system:protocol:view", constantFull,
                "full permission code must stay unchanged");
    }

    // ----------------------------------------------------------------- (2)
    // controller_migration_coverage: the explicitly cited platform and channel
    // controllers must reference PermCodes constants, not raw literals.
    // ----------------------------------------------------------------------

    @Test
    void platformController_shouldUsePermCodesConstants() throws Exception {
        assertControllerMigrated(
                "daxpay-platform/daxpay-platform-service/service-system/src/main/java/"
                        + "cn/daxpay/open/platform/system/controller/protocol/UserProtocolController.java",
                "page", "system:protocol", "view");
    }

    @Test
    void channelController_shouldUsePermCodesConstants() throws Exception {
        assertControllerMigrated(
                "daxpay-channel/daxpay-channel-alipay/src/main/java/"
                        + "cn/daxpay/open/channel/alipay/controller/direct/AlipayDirectAppController.java",
                "listByChannelMchNo", "channel:alipay:app", "view");
    }

    private void assertControllerMigrated(String relativePath,
                                          String methodName,
                                          String expectedMenuCode,
                                          String expectedActionCode) throws Exception {
        Path file = repoRoot().resolve(relativePath);
        assertTrue(Files.isRegularFile(file), "controller source not found: " + file);
        String source = Files.readString(file, StandardCharsets.UTF_8);

        boolean refsPermCodes = source.contains(PERM_CODES_FQN)
                || source.contains("cn.daxpay.open.platform.core.code.*");
        assertTrue(refsPermCodes,
                relativePath + " must reference " + PERM_CODES_FQN
                        + " (import, wildcard import, or fully qualified) instead of duplicated literals");
        String stripped = stripJavaComments(source);

        String menuExpr = classLevelAttribute(stripped, "menuCode");
        assertFalse(isStringLiteral(menuExpr),
                relativePath + ": class-level @PermCode(menuCode = ...) is still a string literal "
                        + menuExpr + "; it must reference a PermCodes constant");
        assertEquals(expectedMenuCode, resolveConstant(menuExpr, stripped),
                relativePath + ": menuCode constant " + menuExpr + " must resolve to the existing menu code");

        String actionExpr = methodLevelAttribute(stripped, methodName, "code");
        assertFalse(isStringLiteral(actionExpr),
                relativePath + "#" + methodName + ": @PermCode(code = ...) is still a string literal "
                        + actionExpr + "; it must reference a PermCodes constant");
        assertEquals(expectedActionCode, resolveConstant(actionExpr, stripped),
                relativePath + "#" + methodName + ": action constant " + actionExpr
                        + " must resolve to the existing action code");
    }

    // --------------------------------------------------------------- helpers

    private static boolean isStringLiteral(String expr) {
        return expr.startsWith("\"");
    }

    private static Path repoRoot() {
        Path dir = Paths.get("").toAbsolutePath();
        while (dir != null) {
            if (Files.isDirectory(dir.resolve("daxpay-channel"))
                    && Files.isDirectory(dir.resolve("daxpay-platform"))) {
                return dir;
            }
            dir = dir.getParent();
        }
        return fail("unable to locate repository root from " + Paths.get("").toAbsolutePath());
    }

    private static String stripJavaComments(String src) {
        StringBuilder sb = new StringBuilder(src.length());
        int n = src.length();
        boolean inStr = false, inChar = false;
        for (int i = 0; i < n; i++) {
            char c = src.charAt(i);
            char next = i + 1 < n ? src.charAt(i + 1) : 0;
            if (inStr) {
                sb.append(c);
                if (c == '\\' && i + 1 < n) { sb.append(next); i++; }
                else if (c == '"') { inStr = false; }
            } else if (inChar) {
                sb.append(c);
                if (c == '\\' && i + 1 < n) { sb.append(next); i++; }
                else if (c == '\'') { inChar = false; }
            } else if (c == '"') {
                inStr = true; sb.append(c);
            } else if (c == '\'') {
                inChar = true; sb.append(c);
            } else if (c == '/' && next == '/') {
                i += 2;
                while (i < n && src.charAt(i) != '\n') i++;
                if (i < n) sb.append('\n');
            } else if (c == '/' && next == '*') {
                i += 2;
                while (i + 1 < n && !(src.charAt(i) == '*' && src.charAt(i + 1) == '/')) i++;
                i++;
                sb.append(' ');
            } else {
                sb.append(c);
            }
        }
        return sb.toString();
    }

    private static String extractParenBody(String src, int openIdx) {
        int depth = 0;
        boolean inStr = false, inChar = false;
        for (int i = openIdx; i < src.length(); i++) {
            char c = src.charAt(i);
            if (inStr) {
                if (c == '\\') i++;
                else if (c == '"') inStr = false;
            } else if (inChar) {
                if (c == '\\') i++;
                else if (c == '\'') inChar = false;
            } else if (c == '"') {
                inStr = true;
            } else if (c == '\'') {
                inChar = true;
            } else if (c == '(') {
                depth++;
            } else if (c == ')') {
                depth--;
                if (depth == 0) {
                    return src.substring(openIdx + 1, i);
                }
            }
        }
        return null;
    }

    /** Value expression of an attribute on the class-level @PermCode annotation. */
    private static String classLevelAttribute(String source, String attribute) {
        Matcher cls = Pattern.compile("\\bclass\\s+[A-Za-z_$][A-Za-z0-9_$]*").matcher(source);
        String head = cls.find() ? source.substring(0, cls.start()) : source;
        Matcher m = Pattern.compile("(?m)^\\s*@PermCode\\s*\\(").matcher(head);
        while (m.find()) {
            String body = extractParenBody(head, m.end() - 1);
            if (body != null) {
                String attr = attributeOf(body, attribute);
                if (attr != null) {
                    return attr;
                }
            }
        }
        return fail("no class-level @PermCode(" + attribute + " = ...) found");
    }

    /** Value expression of an attribute on the @PermCode annotation closest above a method. */
    private static String methodLevelAttribute(String source, String methodName, String attribute) {
        Matcher decl = Pattern.compile("public\\s+[^;{}]*?\\b" + Pattern.quote(methodName) + "\\s*\\(",
                Pattern.DOTALL).matcher(source);
        if (!decl.find()) {
            return fail("method " + methodName + " not found in controller source");
        }
        String before = source.substring(0, decl.start());
        int at = before.lastIndexOf("@PermCode");
        if (at < 0) {
            return fail("no @PermCode annotation found above " + methodName);
        }
        int open = source.indexOf('(', at);
        String body = open >= 0 ? extractParenBody(source, open) : null;
        if (body == null) {
            return fail("malformed @PermCode annotation above " + methodName);
        }
        String attr = attributeOf(body, attribute);
        if (attr == null) {
            return fail("@PermCode above " + methodName + " has no " + attribute + " attribute");
        }
        return attr;
    }

    private static String attributeOf(String annotationBody, String attribute) {
        Matcher m = Pattern.compile("(?<![A-Za-z0-9_])" + Pattern.quote(attribute) + "\\s*=\\s*([^,]+)")
                .matcher(annotationBody);
        if (!m.find()) {
            return null;
        }
        return m.group(1).trim();
    }

    /**
     * Resolve a constant reference expression against the compiled PermCodes API.
     * Accepts fully-qualified references, {@code PermCodes.X.Y.FIELD}, references through an
     * imported nested interface, and static imports (including wildcard ones).
     */
    private static String resolveConstant(String expr, String source) throws Exception {
        String normalized = expr.trim()
                .replaceFirst("^cn\\.daxpay\\.open\\.platform\\.core\\.code\\.", "")
                .replaceFirst("^PermCodes\\.", "");
        if (!normalized.matches("[A-Za-z_$][A-Za-z0-9_$]*(\\.[A-Za-z_$][A-Za-z0-9_$]*)*")) {
            return fail("attribute expression is not a plain constant reference: " + expr);
        }
        Map<String, String> constants = permCodesConstants();

        // 1. exact nested path
        if (constants.containsKey(normalized)) {
            return constants.get(normalized);
        }
        // 2. explicit static import of the simple name
        if (!normalized.contains(".")) {
            Matcher si = Pattern.compile("import\\s+static\\s+" + Pattern.quote(PERM_CODES_FQN)
                    + "\\.([A-Za-z0-9_$.]*)" + Pattern.quote(normalized) + "\\s*;").matcher(source);
            while (si.find()) {
                String key = si.group(1) + normalized;
                if (constants.containsKey(key)) {
                    return constants.get(key);
                }
            }
            Matcher wild = Pattern.compile("import\\s+static\\s+" + Pattern.quote(PERM_CODES_FQN)
                    + "\\.([A-Za-z0-9_$.]+)\\.\\*\\s*;").matcher(source);
            while (wild.find()) {
                String key = wild.group(1) + "." + normalized;
                if (constants.containsKey(key)) {
                    return constants.get(key);
                }
            }
        }
        // 2b. explicit non-static nested type import (e.g., import ...PermCodes.Channel.Alipay.App; -> App.MENU)
        if (normalized.contains(".")) {
            String head = normalized.substring(0, normalized.indexOf('.'));
            String tail = normalized.substring(normalized.indexOf('.') + 1);
            Matcher ni = Pattern.compile("import\\s+" + Pattern.quote(PERM_CODES_FQN)
                    + "\\.([A-Za-z0-9_$.]*\\b" + Pattern.quote(head) + ")\\s*;").matcher(source);
            while (ni.find()) {
                String key = ni.group(1) + "." + tail;
                if (constants.containsKey(key)) {
                    return constants.get(key);
                }
            }
        }
        // 3. unique suffix match (handles imported nested interfaces / alternate layouts)
        List<String> hits = new ArrayList<>();
        for (Map.Entry<String, String> e : constants.entrySet()) {
            if (e.getKey().equals(normalized) || e.getKey().endsWith("." + normalized)) {
                hits.add(e.getKey());
            }
        }
        if (hits.size() == 1) {
            return constants.get(hits.get(0));
        }
        if (hits.isEmpty()) {
            return fail("constant " + expr + " does not belong to " + PERM_CODES_FQN);
        }
        return fail("ambiguous constant reference " + expr + " -> " + hits);
    }

    private static Map<String, String> permCodesConstants() throws Exception {
        Map<String, String> out = new LinkedHashMap<>();
        collectConstants(Class.forName(PERM_CODES_FQN), "", out);
        return out;
    }

    private static void collectConstants(Class<?> type, String prefix, Map<String, String> out) throws Exception {
        for (Field f : type.getDeclaredFields()) {
            if (Modifier.isStatic(f.getModifiers()) && f.getType() == String.class) {
                f.setAccessible(true);
                out.put(prefix + f.getName(), (String) f.get(null));
            }
        }
        for (Class<?> nested : type.getDeclaredClasses()) {
            collectConstants(nested, prefix + nested.getSimpleName() + ".", out);
        }
    }
}
PROMAX_V21_JAVA_EOF

echo "=== running ProMax V2.1 enhancement tests (plus the graded PermCodeUtilTest) ==="
set +e
mvn -Djava.version=21 -pl daxpay-platform/daxpay-platform-core -am \
    -Dtest=PermCodesPromaxV21Test,PermCodeUtilTest test
exit_code=$?
set -e

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
