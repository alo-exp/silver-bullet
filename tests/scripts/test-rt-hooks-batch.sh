#!/usr/bin/env bash
# receipts.sh rt_apply_host_hooks_batch (pi hook patcher) and
# rt_apply_host_mcp_batch (MCP patcher). Patchers are logging stubs in a
# staged repo; host config files live in the sandboxed HOME.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
source "$TL_REPO_ROOT/tests/lib/consent-helpers.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/h-recommended-helpers.sh"
cd "$TL_TMP"  # never run with the checkout as cwd: stubs and relative writes stay in the sandbox

hr_stage_repo
# shellcheck source=/dev/null
source "$HR_RTLIB/probe-cross-tool.sh"
rt_init_paths
export RT_HOST=claude RT_SKIP_VENDOR_DOCTOR=1 SILVER_BULLET_SESSION_ID=sess-x
hr_bin sleep 'exit 0'
mkdir -p "$HOME/.claude"
ALL_ENABLED=(graphify=enabled agentmemory=enabled rtk=enabled context_mode=enabled leanctx=enabled)

apply_env() { export RT_MODE=apply RT_ENTRY_POINT=init RT_SCOPE=all; }
apply_env
j() { jq -c .; }
log() { cat "$HR_LOG"; }
# a patcher that "changes" the file it manages: appends to it from the stub
CHANGE_MCP='echo x >> "$HOME/.claude.json"'
echo '{}' >"$HOME/.claude.json"

# ============================================================== hooks batch
hr_consent "${ALL_ENABLED[@]}"
: >"$HR_LOG"
RT_HOST=claude; assert_eq "hooks (claude): not patched" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_hooks_batch | j)"
RT_HOST=pi
hr_consent "${ALL_ENABLED[@]}"
: >"$HR_LOG"
assert_eq "hooks (pi): adapter installed" '{"actions":["pi_host_adapter"],"failures":[],"changed":true}' "$(rt_apply_host_hooks_batch | j)"
assert_contains "hooks (pi): tools enabled" "$(log)" "--repo-root $HR_STAGE --enable-tool rtk --enable-tool context_mode"
assert_eq "hooks (pi): adapter failure" '{"actions":[],"failures":["pi_host_adapter_failed"],"changed":false}' "$(HR_PY_RC_install_pi=1 rt_apply_host_hooks_batch | j)"
hr_consent graphify=enabled
assert_eq "hooks (pi): neither rtk nor context-mode consented" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_hooks_batch | j)"
hr_consent rtk=enabled
mv "$HR_STAGE/scripts/lib/global-toolstack/install-pi.py" "$HR_STAGE/scripts/lib/global-toolstack/install-pi.off"
assert_eq "hooks (pi): installer missing" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_hooks_batch | j)"
mv "$HR_STAGE/scripts/lib/global-toolstack/install-pi.off" "$HR_STAGE/scripts/lib/global-toolstack/install-pi.py"
RT_HOST=claude


# ================================================================= mcp batch
hr_consent "${ALL_ENABLED[@]}"
: >"$HR_LOG"
assert_eq "mcp: changed" '{"actions":["patch_mcp"],"failures":[],"changed":true}' "$(HR_PY_OUT_patch_mcp=patched HR_PY_HOOK_patch_mcp="$CHANGE_MCP" rt_apply_host_mcp_batch | j)"
assert_contains "mcp: all consented servers patched" "$(log)" "RT_PATCH_AGENTMEMORY=1 RT_PATCH_CONTEXT_MODE=1 RT_PATCH_GRAPHIFY=1 RT_PATCH_LEANCTX=1"
assert_contains "mcp: host passed to the patcher" "$(log)" "RT_HOST=claude"
assert_eq "mcp: unchanged output" '{"actions":[],"failures":[],"changed":false}' "$(HR_PY_OUT_patch_mcp="mcp.json unchanged" HR_PY_HOOK_patch_mcp="$CHANGE_MCP" rt_apply_host_mcp_batch | j)"
assert_eq "mcp: failure" '{"actions":[],"failures":["patch_mcp_failed"],"changed":false}' "$(HR_PY_RC_patch_mcp=2 rt_apply_host_mcp_batch | j)"
assert_eq "mcp: silent patcher" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_mcp_batch | j)"
hr_consent rtk=enabled
: >"$HR_LOG"
assert_eq "mcp: nothing mcp-related consented -> not run" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_mcp_batch | j)"
assert_eq "mcp: patcher not invoked" "" "$(log)"
hr_consent context_mode=enabled
assert_eq "mcp: context-mode alone triggers the patcher" '{"actions":["patch_mcp"],"failures":[],"changed":true}' "$(HR_PY_OUT_patch_mcp=patched HR_PY_HOOK_patch_mcp="$CHANGE_MCP" rt_apply_host_mcp_batch | j)"
RT_HOST=claude; hr_consent graphify=enabled
: >"$HR_LOG"
assert_eq "mcp (claude): hash of the claude config is watched" '{"actions":["patch_mcp"],"failures":[],"changed":true}' "$(HR_PY_OUT_patch_mcp=patched HR_PY_HOOK_patch_mcp='echo x >> "$HOME/.claude.json"' rt_apply_host_mcp_batch | j)"
RT_HOST=claude
mv "$HR_STAGE/scripts/lib/global-toolstack/patch-mcp.py" "$HR_STAGE/scripts/lib/global-toolstack/patch-mcp.off"
assert_eq "mcp: patch-mcp.py missing" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_mcp_batch | j)"
mv "$HR_STAGE/scripts/lib/global-toolstack/patch-mcp.off" "$HR_STAGE/scripts/lib/global-toolstack/patch-mcp.py"

# ======================================== capabilities: install is not wire (R6-03)
hr_consent "${ALL_ENABLED[@]}"
sb_test_consent_reset_mirror "$HR_PROJ/.silver-bullet.json" install
: >"$HR_LOG"
RT_HOST=pi
assert_eq "install-only grant: pi hooks batch writes no host config" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_hooks_batch | j)"
RT_HOST=claude
assert_eq "install-only grant: mcp batch writes no host config" '{"actions":[],"failures":[],"changed":false}' "$(rt_apply_host_mcp_batch | j)"
assert_eq "install-only grant: no patcher or merger ran" "" "$(log)"
assert_eq "install-only grant: the batch as a whole changes nothing" '{"actions":[],"failures":[],"restart_required":false,"changed":false,"affected_servers":[]}' "$(rt_apply_host_convergence_batches false 2>/dev/null | j)"
sb_test_consent_reset_mirror "$HR_PROJ/.silver-bullet.json" wire
assert_eq "wire-only grant: mcp batch patches" '{"actions":["patch_mcp"],"failures":[],"changed":true}' "$(HR_PY_OUT_patch_mcp=patched HR_PY_HOOK_patch_mcp="$CHANGE_MCP" rt_apply_host_mcp_batch | j)"
sb_test_consent_reset_mirror "$HR_PROJ/.silver-bullet.json" install,wire,enforce

# convergence caller: the pi hooks batch reports through rt_apply_host_convergence_batches
hr_consent "${ALL_ENABLED[@]}"
RT_HOST=pi
assert_eq "convergence (pi): adapter failure surfaces in failures" '{"actions":[],"failures":["pi_host_adapter_failed"],"restart_required":false,"changed":false,"affected_servers":[]}' "$(HR_PY_RC_install_pi=1 rt_apply_host_convergence_batches false 2>/dev/null | j)"
assert_eq "convergence (pi): adapter success marks context-mode affected and restart" '{"actions":["pi_host_adapter"],"failures":[],"restart_required":true,"changed":true,"affected_servers":["context-mode"]}' "$(rt_apply_host_convergence_batches false 2>/dev/null | j)"
RT_HOST=claude


tl_results
