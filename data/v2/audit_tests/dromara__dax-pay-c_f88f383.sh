#!/bin/bash
# SWE-Bench-ProMax V2.1 — additive black-box enhancement check
# Task: dromara__dax-pay-c_f88f383 (java)
#
# Adopted enhancement under test:
#   [CODEX] nonplatform_source_dispatch — a session whose `source` is non-blank but is NOT one
#   of the registered platform source codes must still fall through to the merchant-level
#   payment-product authentication strategy (ProductAuthService), exactly as the base
#   ChannelAuthService.doAuth did, instead of failing with "unsupported ability".
#   Backed by problem.md: "the dispatch of other scenes to the payment-product authentication
#   strategy must all behave as before."
#
# Runs AFTER the official eval_script.sh has succeeded (warm build tree, offline network).
set -euo pipefail

cd /testbed

# ---- toolchain setup (copied from eval_script.sh) ----------------------------------------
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
export PYTHON

MODULE="daxpay-payment/daxpay-payment-core"
TEST_DIR="${MODULE}/src/test/java/cn/daxpay/open/payment/auth/merchant"
TEST_FILE="${TEST_DIR}/ChannelAuthServiceDispatchPromaxV21Test.java"

cleanup() {
    rm -f "/testbed/${TEST_FILE}"
}
trap cleanup EXIT

mkdir -p "/testbed/${TEST_DIR}"

# ---- additive test source -----------------------------------------------------------------
cat > "/testbed/${TEST_FILE}" <<'PROMAX_V21_TEST_EOF'
package cn.daxpay.open.payment.auth.merchant;

import cn.daxpay.open.payment.auth.core.AuthScene;
import cn.daxpay.open.payment.auth.core.AuthSession;
import cn.daxpay.open.payment.auth.core.AuthSessionStore;
import cn.daxpay.open.payment.auth.platform.PlatformAuthProvider;
import cn.daxpay.open.payment.unipay.param.assist.AuthCodeParam;
import cn.daxpay.open.payment.unipay.result.assist.AuthResult;
import cn.daxpay.open.platform.core.enums.unipay.ChannelAuthTypeEnum;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.ArgumentCaptor;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.mockito.junit.jupiter.MockitoSettings;
import org.mockito.quality.Strictness;

import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/// # 非平台级 source 分发回归测试 (ProMax V2.1 additive)
///
/// 锁定 problem.md 的约束:「其余场景分发到支付产品认证策略的行为必须与此前一致」。
/// 会话 source 非空但不属于任何已注册平台级 Provider 的 sourceCode 时,
/// [ChannelAuthService] 必须回落到 [ProductAuthService], 而不是因为「未注册」而报错。
@ExtendWith(MockitoExtension.class)
@MockitoSettings(strictness = Strictness.LENIENT)
class ChannelAuthServiceDispatchPromaxV21Test {

    @Mock private AuthSessionStore authSessionStore;
    @Mock private ProductAuthService productAuthService;
    @Mock private PlatformAuthProvider alipayProvider;
    @Mock private PlatformAuthProvider wechatMpProvider;
    @Mock private PlatformAuthProvider douyinProvider;

    private ChannelAuthService channelAuthService;

    @BeforeEach
    void setUp() {
        when(alipayProvider.sourceCode()).thenReturn(AuthSession.SOURCE_PLATFORM_ALIPAY);
        when(wechatMpProvider.sourceCode()).thenReturn(AuthSession.SOURCE_PLATFORM_MP);
        when(douyinProvider.sourceCode()).thenReturn(AuthSession.SOURCE_PLATFORM_DOUYIN);
        channelAuthService = new ChannelAuthService(authSessionStore, productAuthService,
                List.of(alipayProvider, wechatMpProvider, douyinProvider));
    }

    @Test
    @DisplayName("auth: source 非空且非平台级来源(商户自定义)时仍走支付产品策略")
    void auth_nonPlatformSource_shouldFallThroughToProductService() {
        AuthCodeParam param = newAuthCodeParam("tok-np-1", ChannelAuthTypeEnum.WECHAT.getCode());
        AuthSession session = new AuthSession()
                .setSource("merchant_wechat_jsapi")
                .setScene(AuthScene.PAYMENT.getCode())
                .setProduct("WECHAT_PAY");
        AuthResult expected = new AuthResult().setOpenId("openid-np-1");
        when(authSessionStore.loadSession("tok-np-1")).thenReturn(session);
        when(productAuthService.auth(param, session)).thenReturn(expected);

        AuthResult result = channelAuthService.auth(param);

        assertNotNull(result, "非平台级 source 必须由支付产品策略处理并返回结果");
        assertEquals("openid-np-1", result.getOpenId(), "非平台级 source 必须返回支付产品策略的认证结果");

        // 支付产品策略收到该会话的关键字段
        ArgumentCaptor<AuthSession> sessionCaptor = ArgumentCaptor.forClass(AuthSession.class);
        verify(productAuthService).auth(any(AuthCodeParam.class), sessionCaptor.capture());
        assertEquals("merchant_wechat_jsapi", sessionCaptor.getValue().getSource());
        assertEquals(AuthScene.PAYMENT.getCode(), sessionCaptor.getValue().getScene());

        // 不得命中任何平台级 Provider
        verify(alipayProvider, never()).auth(any(), any());
        verify(wechatMpProvider, never()).auth(any(), any());
        verify(douyinProvider, never()).auth(any(), any());

        // 成功后一次性失效 authToken, 且不写回 FAIL 状态
        verify(authSessionStore).deleteSession("tok-np-1");
        verify(authSessionStore, never()).writeResultByQueryCode(anyString(), any(), any());
    }

    @Test
    @DisplayName("auth: 另一种非平台级 source 同样走支付产品策略并回填 returnPath")
    void auth_anotherNonPlatformSource_shouldFallThroughAndFillReturnPath() {
        AuthCodeParam param = newAuthCodeParam("tok-np-2", ChannelAuthTypeEnum.DOUYIN.getCode());
        AuthSession session = new AuthSession()
                .setSource("mch_custom_source")
                .setScene(AuthScene.PAYMENT.getCode())
                .setReturnPath("/cashier/ORD/mch");
        AuthResult expected = new AuthResult().setOpenId("openid-np-2");
        when(authSessionStore.loadSession("tok-np-2")).thenReturn(session);
        when(productAuthService.auth(param, session)).thenReturn(expected);

        AuthResult result = channelAuthService.auth(param);

        assertNotNull(result);
        assertEquals("openid-np-2", result.getOpenId());
        assertEquals("/cashier/ORD/mch", result.getReturnPath());
        verify(productAuthService).auth(any(AuthCodeParam.class), any(AuthSession.class));
        verify(douyinProvider, never()).auth(any(), any());
        verify(authSessionStore).deleteSession("tok-np-2");
    }

    private AuthCodeParam newAuthCodeParam(String authToken, String authType) {
        AuthCodeParam param = new AuthCodeParam();
        param.setAuthToken(authToken);
        param.setAuthType(authType);
        param.setAuthCode("code-np");
        param.setQueryCode("qc-np");
        return param;
    }
}
PROMAX_V21_TEST_EOF

echo "=== [ProMax V2.1] running additive dispatch regression test ==="

set +e
mvn -pl "${MODULE}" -Dtest=ChannelAuthServiceDispatchPromaxV21Test -DfailIfNoTests=true test
exit_code=$?
set -e

if [ "${exit_code}" -ne 0 ]; then
    echo "ENHANCED_CHECK_RESULT=FAIL"
else
    echo "ENHANCED_CHECK_RESULT=PASS"
fi

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit ${exit_code}
