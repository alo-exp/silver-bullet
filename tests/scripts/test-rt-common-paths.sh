#!/usr/bin/env bash
# scripts/lib/recommended-tools/common.sh: the reconciler's shared helpers (consent,
# host config lookups, authorization, scope, registry commands). Libraries are sourced in-process; all state lives
# in the sandboxed HOME.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
source "$TL_REPO_ROOT/tests/lib/consent-helpers.sh"

RTLIB="$TL_REPO_ROOT/scripts/lib/recommended-tools"
export RT_REPO_ROOT="$TL_REPO_ROOT"
# shellcheck source=/dev/null
source "$RTLIB/common.sh"
rt_init_paths

rc_of() { local rc=0; "$@" >/dev/null 2>&1 || rc=1; printf '%s' "$rc"; }

PROJ="$TL_TMP/proj"
tl_git_repo "$PROJ"
cfg() { printf '%s\n' "$1" >"$PROJ/.silver-bullet.json"; sb_test_consent_reset_mirror "$PROJ/.silver-bullet.json" install,wire,enforce; }

# ------------------------------------------------------------ _rt_repo_root
STAGED="$TL_TMP/staged"
mkdir -p "$STAGED/scripts/lib/recommended-tools"
cp "$RTLIB/common.sh" "$STAGED/scripts/lib/recommended-tools/common.sh"
repo_root_of() { bash -c 'source "$1"; _rt_repo_root' _ "$STAGED/scripts/lib/recommended-tools/common.sh"; }
assert_eq "repo root: no reconciler beside the lib, no recorded root -> computed candidate" "$STAGED" "$(repo_root_of)"
touch "$STAGED/scripts/reconcile-recommended-tools.sh"
assert_eq "repo root: reconciler beside the lib wins over the recorded root" "$STAGED" "$(repo_root_of)"
assert_eq "repo root: real checkout" "$TL_REPO_ROOT" "$(bash -c 'source "$1/common.sh"; _rt_repo_root' _ "$RTLIB")"

# rt_init_paths defaults RT_REPO_ROOT when unset
assert_eq "init paths derives RT_REPO_ROOT" "$TL_REPO_ROOT|$TL_REPO_ROOT/hooks/lib" \
  "$(env -u RT_REPO_ROOT bash -c 'source "$1/common.sh"; rt_init_paths; printf "%s|%s" "$RT_REPO_ROOT" "$RT_HOOKS_LIB"' _ "$RTLIB")"
# a repo root without hook libs sources nothing and still succeeds
EMPTY_ROOT="$TL_TMP/empty-root"; mkdir -p "$EMPTY_ROOT"
assert_eq "init paths tolerates missing hook libs" "$EMPTY_ROOT/hooks/lib" \
  "$(RT_REPO_ROOT="$EMPTY_ROOT" bash -c 'source "$1/common.sh"; rt_init_paths; printf "%s" "$RT_HOOKS_LIB"' _ "$RTLIB")"

# ----------------------------------------------------- project config / consent
unset RT_PROJECT_ROOT
assert_eq "no RT_PROJECT_ROOT -> no config" "1" "$(rc_of rt_project_config)"
export RT_PROJECT_ROOT="$PROJ"
rm -f "$PROJ/.silver-bullet.json"
assert_eq "root without config -> no config" "1" "$(rc_of rt_project_config)"
assert_eq "consent defaults to pending without config" "pending" "$(rt_consent_for alumnium)"
assert_eq "suspension is false without config" "1" "$(rc_of rt_is_suspended alumnium)"
cfg '{"recommended_tools":{"alumnium":{"enabled_by_user":true,"enforcement_suspended":true},"search_cli":{"enabled_by_user":true},"leanctx":{"enabled_by_user":false}}}'
assert_eq "config path resolved" "$PROJ/.silver-bullet.json" "$(rt_project_config)"
assert_eq "consent enabled" "enabled" "$(rt_consent_for search_cli)"
assert_eq "consent disabled" "disabled" "$(rt_consent_for leanctx)"
assert_eq "consent pending when unset" "pending" "$(rt_consent_for context_mode)"
assert_eq "suspended tool" "0" "$(rc_of rt_is_suspended alumnium)"
assert_eq "non-suspended tool" "1" "$(rc_of rt_is_suspended search_cli)"

# ------------------------------------------------------------------ hosts
for h in claude codex opencode pi goose hermes; do
  assert_eq "valid host $h" "0" "$(rc_of rt_validate_host "$h")"
done
assert_eq "invalid host" "1" "$(rc_of rt_validate_host emacs)"
assert_eq "empty host invalid" "1" "$(rc_of rt_validate_host "")"
for h in claude codex opencode pi; do
  assert_eq "host supported $h" "0" "$(rc_of rt_host_supported "$h")"
done
for h in goose hermes ""; do
  assert_eq "host unsupported '$h'" "1" "$(rc_of rt_host_supported "$h")"
done

# MCP config paths
assert_eq "claude mcp path" "$HOME/.claude.json" "$(rt_host_mcp_config_path claude)"
assert_eq "codex mcp path via runtime helper" "$(sb_runtime_codex_home)/config.toml" "$(rt_host_mcp_config_path codex)"
assert_eq "codex mcp path fallback without the runtime helper" "$HOME/.codex/config.toml" \
  "$(unset -f sb_runtime_codex_home; rt_host_mcp_config_path codex)"
for h in opencode pi goose; do
  assert_eq "host $h has no MCP config path (Alumnium is wired on Claude and Codex only)" "1" "$(rc_of rt_host_mcp_config_path "$h")"
done
assert_eq "host defaults to RT_HOST" "$HOME/.codex/config.toml" "$(RT_HOST=codex rt_host_mcp_config_path)"
assert_eq "host defaults to claude" "$HOME/.claude.json" "$(env -u RT_HOST bash -c 'source "$1/common.sh"; rt_host_mcp_config_path' _ "$RTLIB")"

# server configured?
mkdir -p "$HOME/.claude"
CODEX_CFG="$(rt_host_mcp_config_path codex)"; mkdir -p "$(dirname "$CODEX_CFG")"
printf '{"mcpServers":{"alumnium":{"command":"g"},"search-cli":{}}}\n' >"$HOME/.claude.json"
printf '[mcp_servers.alumnium]\ncommand = "g"\n[mcp_servers."a.b"]\n[mcp_servers.x.y]\n' >"$CODEX_CFG"
assert_eq "claude server configured" "0" "$(rc_of rt_host_mcp_server_configured claude alumnium)"
assert_eq "claude second server configured" "0" "$(rc_of rt_host_mcp_server_configured claude search-cli)"
assert_eq "claude server absent" "1" "$(rc_of rt_host_mcp_server_configured claude leanctx)"
assert_eq "opencode has no reader" "1" "$(rc_of rt_host_mcp_server_configured opencode alumnium)"
assert_eq "pi has no reader" "1" "$(rc_of rt_host_mcp_server_configured pi alumnium)"
assert_eq "codex table configured" "0" "$(rc_of rt_host_mcp_server_configured codex alumnium)"
assert_eq "codex dotted table does not match a prefix" "1" "$(rc_of rt_host_mcp_server_configured codex x)"
assert_eq "codex absent table" "1" "$(rc_of rt_host_mcp_server_configured codex leanctx)"
assert_eq "empty server name" "1" "$(rc_of rt_host_mcp_server_configured claude "")"
assert_eq "host without a config path" "1" "$(rc_of rt_host_mcp_server_configured goose alumnium)"
assert_eq "host without a matching reader" "1" "$(rt_host_mcp_config_path() { echo "$HOME/.goose.json"; }; touch "$HOME/.goose.json"; rc_of rt_host_mcp_server_configured goose alumnium)"
rm -f "$HOME/.claude.json"
printf '{"mcpServers":{"alumnium":{}}}\n' >"$HOME/.claude-real.json"
ln -s "$HOME/.claude-real.json" "$HOME/.claude.json"
assert_eq "symlinked config is refused" "1" "$(rc_of rt_host_mcp_server_configured claude alumnium)"
rm -f "$HOME/.claude.json"
assert_eq "missing config" "1" "$(rc_of rt_host_mcp_server_configured claude alumnium)"

# ------------------------------------------------------- JSON result helpers
assert_eq "evidence array: empty" "[]" "$(rt_evidence_json_array | jq -c .)"
assert_eq "evidence array: values (blanks dropped)" '["a b","c"]' "$(rt_evidence_json_array "a b" "" "c" | jq -c .)"
probe="$(rt_emit_probe_result alumnium enabled ready full 1 ev1 ev2)"
assert_eq "probe result shape" '{"component":"alumnium","consent":"enabled","canonical_state":"ready","activation_status":"full","evidence":["ev1","ev2"],"repairable":true,"actions":[],"failures":[]}' "$(jq -c . <<<"$probe")"
probe="$(rt_emit_probe_result search_cli pending pending none 0)"
assert_eq "probe result: not repairable, no evidence" "false|[]" "$(jq -r '"\(.repairable)|\(.evidence)"' <<<"$probe" | tr -d ' \n')"
probe="$(RT_PROBE_EXTRA_JSON='{"extra":1,"repairable":true}' rt_emit_probe_result search_cli enabled ready full 0 e)"
assert_eq "probe result: extra merged and overrides" "1|true" "$(jq -r '"\(.extra)|\(.repairable)"' <<<"$probe")"
probe="$(rt_emit_probe_result alumnium enabled ready full)"
# shift 5 fails with <5 arguments, so nothing is consumed and every argument lands in the evidence
assert_eq "probe result: missing trailing arguments tolerated" 'alumnium|false|["alumnium","enabled","ready","full"]' "$(jq -r '"\(.component)|\(.repairable)|\(.evidence)"' <<<"$probe" | tr -d ' \n')"
assert_eq "derive: unsupported wins" "unsupported" "$(rt_derive_canonical_state 1 1 1 1 1 1 1 1)"
assert_eq "derive: disabled" "disabled" "$(rt_derive_canonical_state 0 1 1 1 1 1 1 1)"
assert_eq "derive: pending" "pending" "$(rt_derive_canonical_state 0 0 1 1 1 1 1 1)"
assert_eq "derive: suspended" "suspended" "$(rt_derive_canonical_state 0 0 0 1 1 1 1 1)"
assert_eq "derive: failed" "failed" "$(rt_derive_canonical_state 0 0 0 0 1 1 1 1)"
assert_eq "derive: reload_required" "reload_required" "$(rt_derive_canonical_state 0 0 0 0 0 1 1 1)"
assert_eq "derive: repairable" "repairable" "$(rt_derive_canonical_state 0 0 0 0 0 0 1 1)"
assert_eq "derive: ready" "ready" "$(rt_derive_canonical_state 0 0 0 0 0 0 0 1)"
assert_eq "derive: nothing set defaults to ready" "ready" "$(rt_derive_canonical_state)"

# ----------------------------------------------------------- authorization
NOGIT="$TL_TMP/nogit"; mkdir -p "$NOGIT"
auth() { # <mode> <entry> <scope> [project_root]
  local out rc=0
  out="$(RT_MODE="$1" RT_ENTRY_POINT="$2" RT_SCOPE="$3" RT_PROJECT_ROOT="${4-$PROJ}" bash -c 'source "$1/common.sh"; rt_validate_authorization; rc=$?; printf "%s|%s" "$rc" "$RT_AUTH_ERROR"' _ "$RTLIB")" || rc=$?
  printf '%s' "$out"
}
assert_eq "verify without entry point is fine" "0|" "$(auth verify "" all)"
assert_eq "verify with entry point fails closed" "1|entry-point supplied with mode=verify; fail closed" "$(auth verify init all)"
assert_eq "apply requires an entry point" "1|apply requires exactly one --entry-point" "$(auth apply "" all)"
assert_eq "apply rejects unknown entry points" "1|unknown entry-point: bogus" "$(auth apply bogus all)"
for e in init update doctor-fix; do
  assert_eq "$e accepts a valid scope" "0|" "$(auth apply "$e" host)"
  assert_eq "$e rejects an invalid scope" "1|$e scope must be project|host|packages|all" "$(auth apply "$e" weird)"
done
assert_eq "installer accepts host scope" "0|" "$(auth apply installer host)"
assert_eq "installer accepts packages scope" "0|" "$(auth apply installer packages)"
cfg '{}'
assert_eq "installer project scope with a canonical root" "0|" "$(auth apply installer project)"
assert_eq "installer all scope with a canonical root" "0|" "$(auth apply installer all)"
assert_eq "installer project scope needs a root" "1|installer scope project requires canonical project root" "$(auth apply installer project "")"
assert_eq "installer all scope needs a config in the root" "1|installer scope all requires canonical project root" "$(auth apply installer all "$NOGIT")"
assert_eq "installer rejects unknown scope" "1|installer scope must be host|packages|project|all" "$(auth apply installer weird)"

# scope -> component membership
scope_has() { RT_SCOPE="$1" rc_of rt_scope_includes_component "$2"; }
for c in alumnium search_cli; do
  assert_eq "scope all includes $c" "0" "$(scope_has all "$c")"
  assert_eq "packages scope includes $c" "0" "$(scope_has packages "$c")"
  assert_eq "project scope excludes $c" "1" "$(scope_has project "$c")"
done
assert_eq "default scope is all" "0" "$(env -u RT_SCOPE bash -c 'source "$1/common.sh"; rt_scope_includes_component search_cli && echo 0' _ "$RTLIB")"
assert_eq "host scope includes alumnium" "0" "$(scope_has host alumnium)"
assert_eq "host scope excludes search_cli" "1" "$(scope_has host search_cli)"
for c in graphify agentmemory rtk context_mode leanctx cross_tool; do
  assert_eq "scope all excludes the removed component $c" "1" "$(scope_has all "$c")"
done
assert_eq "unknown scope includes nothing" "1" "$(scope_has weird search_cli)"

# ------------------------------------------------------------ mutation gate
cfg '{"recommended_tools":{"alumnium":{"enabled_by_user":true},"search_cli":{"enabled_by_user":true,"enforcement_suspended":true},"leanctx":{"enabled_by_user":false}}}'
mut() { RT_MODE="$1" RT_ENTRY_POINT="${2:-}" RT_SCOPE=all rc_of rt_mutation_allowed "$3"; }
assert_eq "mutation: verify mode never mutates" "1" "$(mut verify "" alumnium)"
assert_eq "mutation: apply without entry point denied" "1" "$(mut apply "" alumnium)"
assert_eq "mutation: apply with consent allowed" "0" "$(mut apply init alumnium)"
assert_eq "mutation: apply without consent denied" "1" "$(mut apply init leanctx)"
assert_eq "mutation: apply with pending consent denied" "1" "$(mut apply init context_mode)"
assert_eq "mutation: suspended tool denied" "1" "$(mut apply init search_cli)"

# ------------------------------------------------ consent (R5-04 consumers, R6-03)
unset RT_MODE RT_ENTRY_POINT RT_SCOPE
export RT_PROJECT_ROOT="$PROJ"
cfg '{"sb_initiated":true,"recommended_tools":{"search_cli":{"enabled_by_user":true},"alumnium":{"enabled_by_user":true}}}'
sb_test_consent_revoke_all
assert_eq "a project recommendation alone is pending" "pending" "$(rt_consent_for search_cli)"
export RT_MODE=apply RT_ENTRY_POINT=update RT_SCOPE=all
assert_eq "a project recommendation alone never allows a mutation" "1" "$(rc_of rt_mutation_allowed search_cli)"
sb_test_consent_grant search_cli install
assert_eq "an install grant makes the tool enabled" "enabled" "$(rt_consent_for search_cli)"
assert_eq "install consent allows the default mutation" "0" "$(rc_of rt_mutation_allowed search_cli)"
assert_eq "install consent allows an install" "0" "$(rc_of rt_mutation_allowed search_cli install)"
assert_eq "install consent does not allow a host-config write" "1" "$(rc_of rt_mutation_allowed search_cli wire)"
sb_test_consent_grant search_cli wire
assert_eq "wire consent allows a host-config write" "0" "$(rc_of rt_mutation_allowed search_cli wire)"
sb_test_consent_revoke_all
sb_test_consent_grant search_cli enforce
assert_eq "an enforce-only grant makes the tool enabled" "enabled" "$(rt_consent_for search_cli)"
assert_eq "but enforcing is not permission to install or wire" "1" "$(rc_of rt_mutation_allowed search_cli)"
sb_consent_set declined search_cli install,wire,enforce machine test >/dev/null
assert_eq "a user decline is disabled" "disabled" "$(rt_consent_for search_cli)"
assert_eq "a user decline blocks every mutation" "1" "$(rc_of rt_mutation_allowed search_cli)"
sb_test_consent_revoke_all
sb_test_consent_grant alumnium install,wire
cfg '{"sb_initiated":true,"recommended_tools":{"alumnium":{"enabled_by_user":false}}}'
sb_test_consent_grant alumnium install,wire
assert_eq "the project can still turn a consented tool off" "disabled" "$(rt_consent_for alumnium)"
rm -f "$PROJ/.silver-bullet.json"
assert_eq "machine consent works without a project file" "enabled" "$(rt_consent_for alumnium)"
unset RT_MODE RT_ENTRY_POINT RT_SCOPE

# ------------------------------------------ rt_run_registry_command: no shell, no eval (R6-01)
PWNED="$TL_TMP/pwned"
tl_stub alumnium 'echo "alumnium $*" >>"'"$TL_TMP"'/alumnium.calls"'
tl_stub notallowed 'echo ran >>"'"$TL_TMP"'/notallowed.calls"'
rm -f "$TL_TMP/alumnium.calls"
rt_run_registry_command "alumnium claude install --project" alumnium
assert_eq "a registry command runs with its arguments" "alumnium claude install --project" "$(cat "$TL_TMP/alumnium.calls")"
assert_eq "shell syntax is refused" "2" "$(rt_run_registry_command "alumnium x; touch $PWNED" alumnium || echo $?)"
assert_eq "command substitution is refused" "2" "$(rt_run_registry_command 'alumnium $(touch '"$PWNED"')' alumnium || echo $?)"
assert_eq "backticks are refused" "2" "$(rt_run_registry_command 'alumnium `touch '"$PWNED"'`' alumnium || echo $?)"
assert_eq "prose lines are refused" "2" "$(rt_run_registry_command "Merge the agentmemory MCP server into ~/.config/opencode/opencode.json (manual)" alumnium || echo $?)"
assert_eq "another program is refused" "2" "$(rt_run_registry_command "notallowed now" alumnium || echo $?)"
assert_eq "an empty line is refused" "2" "$(rt_run_registry_command "" alumnium || echo $?)"
assert_eq "a missing program is reported" "3" "$(rt_run_registry_command "alumnium-missing-xyz a" alumnium-missing-xyz || echo $?)"
assert_file_absent "nothing was evaluated" "$PWNED"
assert_file_absent "a refused program never ran" "$TL_TMP/notallowed.calls"
rm -f "$TL_BIN/alumnium" "$TL_BIN/notallowed"
tl_stub brew 'echo "brew $*" >>"'"$TL_TMP"'/brew.calls"; [[ "$1" != fail ]]'
rt_run_registry_chain "brew tap a/b && brew install a/b/c" brew
assert_eq "a chain runs each part in order" "brew tap a/b|brew install a/b/c" "$(paste -sd'|' "$TL_TMP/brew.calls")"
assert_eq "a chain stops at the first failure" "1" "$(rt_run_registry_chain "brew fail x && brew install y" brew || echo $?)"
assert_eq "an empty chain is refused" "2" "$(rt_run_registry_chain "" brew || echo $?)"
assert_eq "a chain with a foreign program is refused" "2" "$(rt_run_registry_chain "brew tap a && rm -rf x" brew || echo $?)"
rm -f "$TL_BIN/brew"

# ------------------------------------------------ codex TOML detection (R6-06)
CT="$TL_TMP/codex-detect.toml"
printf '[ mcp_servers . alumnium ]  # c\nx=1\n[mcp_servers."a-b"]\n[mcp_servers.lean\\x]\n' >"$CT"
assert_eq "spaced header with a comment" "0" "$(rc_of rt_codex_toml_has_server "$CT" alumnium)"
assert_eq "quoted header" "0" "$(rc_of rt_codex_toml_has_server "$CT" a-b)"
assert_eq "a different server" "1" "$(rc_of rt_codex_toml_has_server "$CT" other)"

tl_results
