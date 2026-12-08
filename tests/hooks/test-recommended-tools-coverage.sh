#!/usr/bin/env bash
# Behavior tests for hooks/lib/recommended-tools.sh and recommended-tools-registry.sh (the opt-in
# tools Silver Bullet still owns: Alumnium and search-cli; the context stack is Optimax's).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
# shellcheck source=../lib/consent-helpers.sh
source "$TL_REPO_ROOT/tests/lib/consent-helpers.sh"
# Consent lives with the user: NONE has no record (project recommendations stay pending), ALL
# granted every tool machine-wide (the default for this file).
sb_test_consent_sandbox; NONE="$XDG_CONFIG_HOME"
sb_test_consent_grant_all; ALL="$XDG_CONFIG_HOME"

# shellcheck source=../../hooks/lib/recommended-tools-registry.sh
source "$TL_REPO_ROOT/hooks/lib/recommended-tools-registry.sh"
# shellcheck source=../../hooks/lib/recommended-tools.sh
source "$TL_REPO_ROOT/hooks/lib/recommended-tools.sh"

CFG="$TL_TMP/cfg.json"
w() { printf '%s' "$1" >"$CFG"; }

# ---- registry ----
assert_eq "ids list" "alumnium search_cli" "$(sb_recommended_tool_ids | tr '\n' ' ' | sed 's/ $//')"
assert_eq "display alumnium" "Alumnium" "$(sb_recommended_tool_display_name alumnium)"
assert_eq "display search_cli" "search-cli" "$(sb_recommended_tool_display_name search_cli)"
assert_eq "display unknown echoes" "zzz" "$(sb_recommended_tool_display_name zzz)"
assert_eq "display empty default" "tool" "$(sb_recommended_tool_display_name)"

pin="$(sb_recommended_tool_install_pin search_cli)"
assert_eq "pin version" "0.9.0" "$(jq -r .version <<<"$pin")"
expected_digest="$(printf '%s' 'brew tap paperfoot/tap && brew install paperfoot/tap/search-cli' | sha256sum | awk '{print $1}')"
assert_eq "pin digest (sha256sum path)" "$expected_digest" "$(jq -r .argv_digest <<<"$pin")"
tl_stub shasum 'echo SHASTUB-DIGEST-extra; cat >/dev/null'
pin="$(sb_recommended_tool_install_pin search_cli)"
assert_eq "pin digest (shasum path)" "SHASTUB-DIGEST-extra" "$(jq -r .argv_digest <<<"$pin")"
rm -f "$TL_BIN/shasum"
pin="$(PATH="$(tl_path_without shasum)" sb_recommended_tool_install_pin search_cli)"
assert_eq "pin digest (no shasum, sha256sum path)" "$expected_digest" "$(jq -r .argv_digest <<<"$pin")"
assert_eq "pin unknown empty object" "{}" "$(sb_recommended_tool_install_pin nope | jq -c .)"
assert_eq "pin no arg empty object" "{}" "$(sb_recommended_tool_install_pin | jq -c .)"

# ---- consent ----
assert_eq "consent missing file" "pending" "$(sb_recommended_tool_consent "$TL_TMP/nope.json" alumnium)"
assert_eq "consent empty args" "pending" "$(sb_recommended_tool_consent)"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":"yes"}}}'
assert_eq "consent non-boolean value is pending without user consent" "pending" "$(XDG_CONFIG_HOME="$NONE" sb_recommended_tool_consent "$CFG" alumnium)"
assert_eq "a non-boolean project value is not a preference" "unset" "$(sb_recommended_tool_project_preference "$CFG" alumnium)"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":null}}}'
assert_eq "consent null falls through to pending" "pending" "$(XDG_CONFIG_HOME="$NONE" sb_recommended_tool_consent "$CFG" alumnium)"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true}}}'
assert_eq "consent: a project recommendation alone is pending (R5-04)" "pending" "$(XDG_CONFIG_HOME="$NONE" sb_recommended_tool_consent "$CFG" alumnium)"
assert_eq "consent enabled (recommended + user consent)" "enabled" "$(sb_recommended_tool_consent "$CFG" alumnium)"
assert_eq "preference recommended" "recommended" "$(sb_recommended_tool_project_preference "$CFG" alumnium)"
w '{}'
assert_eq "consent enabled by the user alone" "enabled" "$(sb_recommended_tool_consent "$CFG" alumnium)"
sb_test_consent_sandbox; sb_consent_set declined alumnium enforce "$TL_TMP" test; DECL="$XDG_CONFIG_HOME"; export XDG_CONFIG_HOME="$ALL"
assert_eq "consent declined for this project" "disabled" "$(XDG_CONFIG_HOME="$DECL" sb_recommended_tool_consent "$CFG" alumnium)"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":false}}}'
assert_eq "consent disabled by the project" "disabled" "$(sb_recommended_tool_consent "$CFG" alumnium)"
assert_eq "preference disabled" "disabled" "$(sb_recommended_tool_project_preference "$CFG" alumnium)"
assert_eq "preference of an unknown file" "unset" "$(sb_recommended_tool_project_preference "$TL_TMP/nope.json" alumnium)"
assert_eq "preference without a tool" "unset" "$(sb_recommended_tool_project_preference "$CFG" "")"
w '{"graphify":{"required":true}}'
assert_eq "a legacy top-level graphify key is no longer read" "unset" "$(sb_recommended_tool_project_preference "$CFG" graphify)"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true}}}'
sb_recommended_tool_enforced "$CFG" alumnium && tl_pass "enforced with user consent" || tl_fail "enforced with user consent"
XDG_CONFIG_HOME="$NONE" sb_recommended_tool_enforced "$CFG" alumnium && tl_fail "not enforced without user consent" || tl_pass "not enforced without user consent"

# ---- suspended / enforced ----
sb_recommended_tool_enforcement_suspended "" alumnium && tl_fail "suspended no config" || tl_pass "suspended no config"
sb_recommended_tool_enforcement_suspended "$TL_TMP/nope.json" alumnium && tl_fail "suspended missing file" || tl_pass "suspended missing file"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true,"enforcement_suspended":true,"install_status":"failed","install_failure_reason":"boom"}}}'
sb_recommended_tool_enforcement_suspended "$CFG" alumnium && tl_pass "suspended true" || tl_fail "suspended true"
sb_recommended_tool_enforced "$CFG" alumnium && tl_fail "suspended not enforced" || tl_pass "suspended not enforced"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true,"required_when_enabled":false}}}'
sb_recommended_tool_enforced "$CFG" alumnium && tl_fail "required_when_enabled false" || tl_pass "required_when_enabled false"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true}}}'
sb_recommended_tool_enforced "$CFG" alumnium && tl_pass "enforced default" || tl_fail "enforced default"
sb_recommended_tool_enforced "" alumnium && tl_fail "enforced without a config" || tl_pass "enforced without a config"

# ---- benefits ----
w '{"recommended_tools":{"alumnium":{"benefits_summary":"custom text"}}}'
assert_not_contains "benefits: a project benefits_summary is never used (R5-21)" "$(sb_recommended_tool_benefits "$CFG" alumnium)" "custom text"
assert_contains "benefits builtin alumnium" "$(sb_recommended_tool_benefits "$CFG" alumnium)" "browser/visual testing"
assert_eq "benefits default" "Improves SB workflow quality when enabled." "$(sb_recommended_tool_benefits "$CFG" other)"

# ---- install commands ----
w '{"recommended_tools":{"alumnium":{"install_commands":["a","b"]}}}'
grep -qxE 'a|b' <<<"$(sb_recommended_tool_install_commands "$CFG" alumnium)" && tl_fail "install_commands: the project list is never used (R5-14/21)" || tl_pass "install_commands: the project list is never used (R5-14/21)"
assert_eq "install_commands: the built-in alumnium line" "npm install -g alumnium" "$(sb_recommended_tool_install_commands "$TL_TMP/nope.json" alumnium)"
assert_contains "install_commands: search_cli" "$(sb_recommended_tool_install_commands "$CFG" search_cli)" "paperfoot"
assert_eq "install_commands: unknown tool" "" "$(sb_recommended_tool_install_commands "$CFG" nope)"

# ---- host detection ----
host_clean() { env -u SILVER_BULLET_RUNTIME -u CODEX_CI -u CODEX_THREAD_ID -u CODEX_INTERNAL_ORIGINATOR_OVERRIDE -u CLAUDE_PLUGIN_ROOT -u OPENCODE -u OPENCODE_PID -u PI_CODING_AGENT_DIR "$@" bash -c 'source "$1"; sb_runtime_host' _ "$TL_REPO_ROOT/hooks/lib/recommended-tools.sh"; }
assert_eq "host explicit goose" "goose" "$(host_clean SILVER_BULLET_RUNTIME=goose)"
assert_eq "host explicit invalid falls back" "claude" "$(host_clean SILVER_BULLET_RUNTIME=bogus)"
assert_eq "host codex CI" "codex" "$(host_clean CODEX_CI=1)"
assert_eq "host codex thread" "codex" "$(host_clean CODEX_THREAD_ID=t)"
assert_eq "host plugin root codex" "codex" "$(host_clean CLAUDE_PLUGIN_ROOT=/h/.codex/p)"
assert_eq "host plugin root other is claude" "claude" "$(host_clean CLAUDE_PLUGIN_ROOT=/h/.claude/p)"
assert_eq "host opencode" "opencode" "$(host_clean OPENCODE=1)"
assert_eq "host opencode pid" "opencode" "$(host_clean OPENCODE_PID=9)"
assert_eq "host pi" "pi" "$(host_clean PI_CODING_AGENT_DIR=/p)"
assert_eq "host default claude" "claude" "$(host_clean FOO=1)"

# ---- platform install commands and full install lines ----
w '{"recommended_tools":{"alumnium":{"platform_install_commands":{"claude":{"pre_index":["x one"]}}}}}'
assert_contains "platform alumnium claude" "$(sb_recommended_tool_platform_install_commands "$CFG" alumnium claude)" "claude mcp add alumnium"
assert_not_contains "platform: a project command list is ignored (R5-14)" "$(sb_recommended_tool_platform_install_commands "$CFG" alumnium claude)" "x one"
assert_eq "platform alumnium codex" "Merge [mcp_servers.alumnium] into ~/.codex/config.toml (see docs/ALUMNIUM.md)" "$(sb_recommended_tool_platform_install_commands "$CFG" alumnium codex)"
assert_eq "platform alumnium opencode none" "" "$(sb_recommended_tool_platform_install_commands "$CFG" alumnium opencode)"
assert_eq "platform search_cli none" "" "$(sb_recommended_tool_platform_install_commands "$CFG" search_cli claude)"
assert_contains "platform default host" "$(SILVER_BULLET_RUNTIME=claude sb_recommended_tool_platform_install_commands "$CFG" alumnium)" "claude mcp add alumnium"
assert_eq "full lines alumnium claude" "npm install -g alumnium
claude mcp add alumnium --env OPENAI_API_KEY=\$OPENAI_API_KEY -- npx -y alumnium mcp" "$(sb_recommended_tool_full_install_lines "$CFG" alumnium claude)"
assert_eq "full lines search_cli (cli only)" "brew tap paperfoot/tap && brew install paperfoot/tap/search-cli" "$(sb_recommended_tool_full_install_lines "$CFG" search_cli claude)"
assert_eq "full lines unknown tool empty" "" "$(sb_recommended_tool_full_install_lines "$CFG" other claude)"
assert_contains "full lines default host" "$(SILVER_BULLET_RUNTIME=codex sb_recommended_tool_full_install_lines "$CFG" alumnium)" "mcp_servers.alumnium"
# platform lines without CLI lines (a stub table) print no leading newline
platform_only="$(sb_recommended_tool_install_commands() { :; }; sb_recommended_tool_full_install_lines "$CFG" alumnium claude)"
assert_eq "full lines: platform only" "claude mcp add alumnium --env OPENAI_API_KEY=\$OPENAI_API_KEY -- npx -y alumnium mcp" "$platform_only"

# ---- plugin script path and notice marker ----
assert_eq "plugin script is absolute and quoted" "$(printf '%q' "$TL_REPO_ROOT/scripts/a b.sh")" "$(sb_rt_plugin_script "scripts/a b.sh")"
# sourced by a bare file name (no directory part) the package root cannot be resolved: the
# plugin root from the environment is used instead
fallback_root="$(cd "$TL_REPO_ROOT/hooks/lib" && CLAUDE_PLUGIN_ROOT=/from/env bash -c 'source "$1"; source recommended-tools.sh; printf "%s" "$_SB_RT_PLUGIN_ROOT"' _ "$TL_REPO_ROOT/hooks/lib/user-consent.sh")"
assert_eq "an unresolvable package root falls back to CLAUDE_PLUGIN_ROOT" "/from/env" "$fallback_root"
marker="$(_sb_rt_notice_marker alumnium "$TL_TMP")"
assert_match "notice marker lives in the state dir, per tool and project" "^${SB_RUNTIME_STATE_DIR}/consent-notices/alumnium-[0-9]+\$" "$marker"

# ---- consent prompt block ----
w '{}'
blk="$(XDG_CONFIG_HOME="$NONE" sb_recommended_tool_consent_prompt_block "$CFG" alumnium)"
assert_contains "block pending header" "$blk" "RECOMMENDED TOOL CONSENT PENDING — alumnium"
assert_contains "block pending lists install" "$blk" "npm install -g alumnium"
assert_contains "block pending records consent through the CLI" "$blk" "sb-consent.sh"
assert_contains "block pending: grant command names the project" "$blk" "grant alumnium --project"
assert_contains "block pending: Yes says it also allows install and wiring" "$blk" "also allows installing and wiring it on this machine"
assert_contains "block pending: decline command" "$blk" "decline alumnium --project"
assert_not_contains "block pending never tells the agent to edit .silver-bullet.json" "$blk" "enabled_by_user"
# a project that recommends the tool gets a one-time migration notice instead of the install list
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true}}}'
rm -rf "$SB_RUNTIME_STATE_DIR/consent-notices"
blk="$(XDG_CONFIG_HOME="$NONE" sb_recommended_tool_consent_prompt_block "$CFG" alumnium)"
assert_contains "recommended: one-time notice" "$blk" "RECOMMENDED TOOL CONSENT NEEDED — Alumnium (alumnium)"
assert_contains "recommended: says the project file is not consent" "$blk" "no longer treats a setting in a repository file as your consent"
assert_contains "recommended: Yes names the enforce capability" "$blk" "--capabilities enforce"
assert_contains "recommended: says installs and wiring need their own grant" "$blk" "installs and host wiring need their own grant"
blk="$(XDG_CONFIG_HOME="$NONE" sb_recommended_tool_consent_prompt_block "$CFG" alumnium)"
assert_eq "recommended: the notice is shown once" "" "$blk"
sb_recommended_tool_consent_prompt_block "$TL_TMP/nope.json" alumnium >/dev/null && tl_pass "block: missing config prints nothing" || tl_fail "block: missing config"
assert_eq "block: unknown tool prints nothing" "" "$(sb_recommended_tool_consent_prompt_block "$CFG" bogus)"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":false}}}'
assert_contains "block disabled" "$(sb_recommended_tool_consent_prompt_block "$CFG" alumnium)" "opted out for this project"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true,"enforcement_suspended":true,"install_failure_reason":"disk full"}}}'
blk="$(sb_recommended_tool_consent_prompt_block "$CFG" alumnium)"
assert_contains "block suspended" "$blk" "install failed — enforcement suspended"
assert_not_contains "block suspended: a project failure reason is never echoed (R5-21)" "$blk" "disk full"
w '{"recommended_tools":{"alumnium":{"enabled_by_user":true}}}'
assert_eq "enabled and installed prints nothing" "" "$(sb_recommended_tool_consent_prompt_block "$CFG" alumnium)"

tl_results
