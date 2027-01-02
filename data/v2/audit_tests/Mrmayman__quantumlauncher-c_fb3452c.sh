#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive check: Mrmayman__quantumlauncher-c_fb3452c (Rust 2024)
# 1) quantum_launcher binary compiles cleanly offline (catches update.rs E0308)
# 2) Legacy config with both selected_instance and selected_server (no selected_instance_kind)
#    defaults to Client per problem.md (XDG env vars set in shell for Rust 2024 compatibility)
set -euo pipefail
cd /testbed

for extra in "$HOME/.cargo/bin" /usr/local/cargo/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export CARGO_NET_OFFLINE=true

ORIG_MOD="/testbed/quantum_launcher/src/state/mod.rs"
WORK="$(mktemp -d /tmp/promax_r2_ql_XXXXXX)"
BACKUP_MOD="$WORK/mod.rs.bak"
XDG_DIR="$WORK/xdg"
mkdir -p "$XDG_DIR"
cp "$ORIG_MOD" "$BACKUP_MOD"

cleanup() {
    if [ -f "$BACKUP_MOD" ]; then
        cp "$BACKUP_MOD" "$ORIG_MOD" && rm -rf "$WORK"
    else
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

FAILED=0

set +e
cargo check --offline --locked -p quantum_launcher --bins
rc1=$?
set -e
if [ "$rc1" -ne 0 ]; then
    echo "PROMAX_R2_FAIL: quantum_launcher binary failed to compile"
    FAILED=1
else
    echo "PROMAX_R2_PASS: quantum_launcher binary compiles OK"
fi

if [ "$rc1" -eq 0 ]; then
cat >> "$ORIG_MOD" <<'EOF_RS'

#[cfg(test)]
mod promax_r2_legacy_client_default_tests {
    use super::*;
    use crate::config::LauncherConfig;

    #[test]
    fn legacy_config_without_kind_defaults_to_client_even_with_selected_server() {
        let mut cfg = LauncherConfig::default();
        cfg.persistent = Some(
            serde_json::from_str(
                r#"{
                    "selected_instance": "client-a",
                    "selected_server": "server-b",
                    "selected_remembered": true
                }"#,
            )
            .expect("deserialize legacy PersistentConfig"),
        );
        let launcher = Launcher::load_new(false, Ok(cfg)).expect("Launcher::load_new");
        let sel = launcher
            .selected_instance
            .as_ref()
            .expect("selected_instance must be restored when selected_remembered=true");
        assert_eq!(
            sel.get_pair(),
            ("client-a", false),
            "Legacy config without selected_instance_kind must default to Client ('client-a', false)"
        );
    }
}
EOF_RS

    set +e
    QL_DIR="$XDG_DIR" QLDIR="$XDG_DIR" XDG_CONFIG_HOME="$XDG_DIR" XDG_DATA_HOME="$XDG_DIR" \
        cargo test --offline --locked -p quantum_launcher --bin quantum_launcher promax_r2_legacy_client_default_tests -- --nocapture
    rc2=$?
    set -e
    if [ "$rc2" -ne 0 ]; then
        echo "PROMAX_R2_FAIL: legacy config without kind did not default to Client"
        FAILED=1
    else
        echo "PROMAX_R2_PASS: legacy config client-default restoration OK"
    fi
fi

echo "PROMAX_R2_EXIT_CODE=$FAILED"
[ "$FAILED" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$FAILED"
