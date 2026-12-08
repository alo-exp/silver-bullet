#!/usr/bin/env bash
# scripts/lib/recommended-tools/{probe-alumnium,probe-search_cli}.sh:
# decision tables, per-host wiring readers, vendor doctor selection and repairs.
# node, npm, brew, search and alumnium are stubs; nothing is installed.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
source "$TL_REPO_ROOT/tests/lib/consent-helpers.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/h-recommended-helpers.sh"
cd "$TL_TMP"  # never run with the checkout as cwd: stubs and relative writes stay in the sandbox

hr_stage_repo
# shellcheck source=/dev/null
source "$HR_RTLIB/common.sh"
rt_init_paths
# shellcheck source=/dev/null
source "$HR_RTLIB/probe-alumnium.sh"
# shellcheck source=/dev/null
source "$HR_RTLIB/probe-search_cli.sh"
export RT_HOST=claude RT_SKIP_VENDOR_DOCTOR=1 RT_MODE=verify RT_VENDOR_DOCTOR_TIMEOUT=10
hr_bin sleep 'exit 0'
H() { RT_HOST="$1"; }
vdr() { local rc=0; : >"$HR_LOG"; "$@" >/dev/null 2>&1 || rc=$?; printf '%s' "$rc"; }

CODEX_HOME_DIR="$(sb_runtime_codex_home)"
mkdir -p "$HOME/.claude" "$CODEX_HOME_DIR"

# ==================================================================== alumnium
rm -f "$HOME/.claude.json"
assert_eq "alumnium cli: missing" "1" "$(PATH="$(hr_path_without alumnium)" rc_of rt_probe_alumnium_cli)"
hr_bin alumnium 'exit 0'
assert_eq "alumnium cli: present" "0" "$(rc_of rt_probe_alumnium_cli)"
assert_eq "alumnium mcp (claude): no config" "1" "$(rc_of rt_probe_alumnium_mcp)"
echo '{"mcpServers":{"alumnium":{}}}' >"$HOME/.claude.json"
assert_eq "alumnium mcp (claude): alumnium" "0" "$(rc_of rt_probe_alumnium_mcp)"
echo '{"mcpServers":{}}' >"$HOME/.claude.json"
assert_eq "alumnium mcp (claude): absent" "1" "$(rc_of rt_probe_alumnium_mcp)"
H claude; echo '{"mcpServers":{"alumnium":{}}}' >"$HOME/.claude.json"
assert_eq "alumnium mcp (claude)" "0" "$(rc_of rt_probe_alumnium_mcp)"
H codex; printf '[mcp_servers.alumnium]\n' >"$CODEX_HOME_DIR/config.toml"
assert_eq "alumnium mcp (codex)" "0" "$(rc_of rt_probe_alumnium_mcp)"
H opencode; assert_eq "alumnium mcp: unsupported hosts" "1" "$(rc_of rt_probe_alumnium_mcp)"
H claude

unset RT_SKIP_VENDOR_DOCTOR
hr_bin alumnium 'case "$*" in
  "doctor --help") echo "${AL_HELP:-usage: alumnium doctor}" ;;
  doctor*) echo "alumnium $*" >>"$HR_LOG"; exit "${AL_RC:-0}" ;;
esac'
assert_eq "alumnium doctor: skip flag" "2" "$(RT_SKIP_VENDOR_DOCTOR=1 vdr rt_probe_alumnium_vendor_doctor)"
assert_eq "alumnium doctor: explicit command" "0" "$(RT_ALUMNIUM_DOCTOR_CMD="true" vdr rt_probe_alumnium_vendor_doctor)"
assert_eq "alumnium doctor: explicit command fails" "1" "$(RT_ALUMNIUM_DOCTOR_CMD="false" vdr rt_probe_alumnium_vendor_doctor)"
assert_eq "alumnium doctor: plain" "0" "$(vdr rt_probe_alumnium_vendor_doctor)"
assert_contains "alumnium doctor: plain argv" "$(cat "$HR_LOG")" "alumnium doctor"
AL_HELP="--non-interactive" vdr rt_probe_alumnium_vendor_doctor >/dev/null
assert_contains "alumnium doctor: --non-interactive" "$(cat "$HR_LOG")" "alumnium doctor --non-interactive"
AL_HELP="--yes" vdr rt_probe_alumnium_vendor_doctor >/dev/null
assert_contains "alumnium doctor: --yes" "$(cat "$HR_LOG")" "alumnium doctor --yes"
assert_eq "alumnium doctor: failing" "1" "$(AL_RC=1 vdr rt_probe_alumnium_vendor_doctor)"
assert_eq "alumnium doctor: no binary" "2" "$(PATH="$(hr_path_without alumnium)" vdr rt_probe_alumnium_vendor_doctor)"
hr_bin alumnium 'case "$*" in "doctor --help") echo "unknown command"; exit 1;; esac'
assert_eq "alumnium doctor: subcommand not usable" "2" "$(vdr rt_probe_alumnium_vendor_doctor)"
export RT_SKIP_VENDOR_DOCTOR=1

hr_bin alumnium 'exit 0'
pal() { hr_state "$(rt_probe_alumnium)"; }
H goose; assert_eq "alumnium: unsupported host" "unsupported|none||false" "$(pal)"; H claude
hr_consent alumnium=disabled; assert_eq "alumnium: disabled" "disabled|none||false" "$(pal)"
hr_consent; assert_eq "alumnium: pending" "pending|none||false" "$(pal)"
hr_consent alumnium=suspended; assert_eq "alumnium: suspended" "suspended|none||false" "$(pal)"
hr_consent alumnium=enabled
assert_eq "alumnium: cli missing" "failed|none|cli_missing|true" "$(PATH="$(hr_path_without alumnium)" pal)"
echo '{"mcpServers":{}}' >"$HOME/.claude.json"
assert_eq "alumnium: mcp not configured" "repairable|partial|mcp_not_configured|true" "$(pal)"
echo '{"mcpServers":{"alumnium":{}}}' >"$HOME/.claude.json"
assert_eq "alumnium: ready (doctor skipped)" "ready|full|vendor_skip|false" "$(pal)"
unset RT_SKIP_VENDOR_DOCTOR
hr_bin alumnium 'case "$*" in "doctor --help") echo usage;; doctor*) exit "${AL_RC:-0}";; esac'
assert_eq "alumnium: ready (doctor passes)" "ready|full||false" "$(pal)"
assert_eq "alumnium: doctor failing" "repairable|none|vendor_doctor_failed|true" "$(AL_RC=1 pal)"
export RT_SKIP_VENDOR_DOCTOR=1
assert_eq "alumnium repair is never automatic" '{"actions":[],"failures":["mutation_not_authorized"],"restart_required":false}' "$(rt_repair_alumnium)"

# ================================================================== search-cli
assert_eq "search pin version" "0.9.0" "$(rt_search_cli_pin_version)"
assert_eq "search pin argv" "brew tap paperfoot/tap && brew install paperfoot/tap/search-cli" "$(rt_search_cli_pin_argv)"
assert_eq "search pin version falls back without the registry" "0.9.0" "$( (unset -f sb_recommended_tool_install_pin; rt_search_cli_pin_version) )"
assert_eq "search pin argv empty without the registry" "" "$( (unset -f sb_recommended_tool_install_pin; rt_search_cli_pin_argv) )"
assert_eq "parse version" "1.2.3" "$(rt_search_cli_parse_version "search v1.2.3 (abc)")"
assert_eq "parse version (two parts)" "0.9" "$(rt_search_cli_parse_version "search 0.9")"
assert_eq "parse version: none" "" "$(rt_search_cli_parse_version "garbage")"
assert_eq "parse version: empty" "" "$(rt_search_cli_parse_version)"
assert_eq "version int" "1002003" "$(rt_search_cli_version_int 1.2.3)"
assert_eq "version int (suffix)" "1002000" "$(rt_search_cli_version_int 1.2-rc1)"
assert_eq "version int (major only)" "5000000" "$(rt_search_cli_version_int 5)"

hr_bin brew 'exit 0'
hr_bin uname 'echo "${FAKE_UNAME:-Darwin}"'
assert_eq "package manager: forced unsupported" "1" "$(RT_SEARCH_CLI_FORCE_UNSUPPORTED=1 rc_of rt_search_cli_package_manager_supported)"
assert_eq "package manager: macOS with brew" "0" "$(rc_of rt_search_cli_package_manager_supported)"
assert_eq "package manager: not macOS" "1" "$(FAKE_UNAME=Linux rc_of rt_search_cli_package_manager_supported)"
assert_eq "package manager: no brew" "1" "$(PATH="$(hr_path_without brew)" rc_of rt_search_cli_package_manager_supported)"
hr_nobin uname

hr_bin search 'case "$*" in
  --version) echo "search ${SEARCH_VER:-0.9.0}" ;;
  "config check") echo "${SEARCH_PROVIDERS:-exa: set}" ;;
esac'
assert_eq "search cli: present" "0" "$(rc_of rt_probe_search_cli_cli)"
assert_eq "search cli: missing" "1" "$(PATH="$(hr_path_without search)" rc_of rt_probe_search_cli_cli)"
assert_eq "search version" "0.9.0" "$(rt_probe_search_cli_version)"
assert_eq "search providers: set" "0" "$(rc_of rt_probe_search_cli_providers)"
assert_eq "search providers: ok marker" "0" "$(SEARCH_PROVIDERS="brave ok" rc_of rt_probe_search_cli_providers)"
assert_eq "search providers: configured marker" "0" "$(SEARCH_PROVIDERS="2 providers configured" rc_of rt_probe_search_cli_providers)"
assert_eq "search providers: none" "1" "$(SEARCH_PROVIDERS="exa: missing" rc_of rt_probe_search_cli_providers)"
hr_bin search 'exit 3'
assert_eq "search version: failing --version yields nothing" "" "$(rt_probe_search_cli_version)"
assert_eq "search providers: failing config check" "1" "$(rc_of rt_probe_search_cli_providers)"
hr_bin search 'case "$*" in --version) echo "search ${SEARCH_VER:-0.9.0}" ;; "config check") echo "${SEARCH_PROVIDERS:-exa: set}" ;; esac'

hr_project '{"sb_initiated":true,"recommended_tools":{"search_cli":{"enabled_by_user":true,"install_commands":["brew tap x","brew install y"]}}}'
assert_eq "search project install commands" "brew tap x && brew install y" "$(rt_search_cli_project_install_commands)"
assert_eq "search project install commands: none configured" "" "$(hr_consent search_cli=enabled; rt_search_cli_project_install_commands)"
assert_eq "search project install commands: no project" "" "$(RT_PROJECT_ROOT="$TL_TMP/nocfg" rt_search_cli_project_install_commands)"

hr_bin uname 'echo "${FAKE_UNAME:-Darwin}"'
psc() { hr_state "$(rt_probe_search_cli)"; }
hr_consent search_cli=disabled; assert_eq "search: disabled" "disabled|none||false" "$(psc)"
hr_consent; assert_eq "search: pending" "pending|none||false" "$(psc)"
hr_consent search_cli=suspended; assert_eq "search: suspended" "suspended|none||false" "$(psc)"
hr_consent search_cli=enabled
assert_eq "search: missing cli, brew available" "repairable|none|missing_cli|true" "$(PATH="$(hr_path_without search)" psc)"
assert_eq "search: missing cli, no brew" "failed|none|missing_cli,unsupported_package_manager|false" "$(FAKE_UNAME=Linux PATH="$(hr_path_without search)" psc)"
assert_eq "search: version unproved" "failed|none|version_unproved|false" "$(hr_bin search 'exit 0'; psc)"
hr_bin search 'case "$*" in --version) echo "search ${SEARCH_VER:-0.9.0}" ;; "config check") echo "${SEARCH_PROVIDERS:-exa: set}" ;; esac'
assert_eq "search: ready at the pinned version" "ready|full||false" "$(psc)"
assert_eq "search: older than the pin (repairable with brew)" "ready|full|version_drift|true" "$(SEARCH_VER=0.8.0 psc)"
assert_eq "search: older than the pin (no brew)" "ready|full|version_drift,unsupported_package_manager|false" "$(FAKE_UNAME=Linux SEARCH_VER=0.8.0 psc)"
assert_eq "search: newer than the pin" "ready|full|version_drift|false" "$(SEARCH_VER=1.0.0 psc)"
assert_eq "search: provider missing" "ready|full|provider_missing|false" "$(SEARCH_PROVIDERS="exa: missing" psc)"
assert_eq "search: no package manager noted once" "ready|full|unsupported_package_manager|false" "$(FAKE_UNAME=Linux psc)"

# repair
RT_MODE=verify
assert_eq "search repair: not authorized" '{"actions":[],"failures":["mutation_not_authorized"],"restart_required":false}' "$(rt_repair_search_cli)"
export RT_MODE=apply RT_ENTRY_POINT=init RT_SCOPE=all
# the pinned install runs as plain `brew` commands (no shell, no login profile): stub brew
hr_bin brew 'echo "brew $*" >>"$HR_LOG"; exit "${BREW_RC:-0}"'
hr_project '{"sb_initiated":true,"recommended_tools":{"search_cli":{"enabled_by_user":true,"install_commands":["rm -rf /"]}}}'
assert_eq "search repair: project install commands that differ from the pin are refused" '{"actions":[],"failures":["install_pin_mismatch"],"restart_required":false}' "$(rt_repair_search_cli | jq -c .)"
hr_consent search_cli=enabled
hr_bin search 'case "$*" in --version) echo "search 1.0.0";; esac'
assert_eq "search repair: newer than the pin -> nothing to do" '{"actions":[],"failures":[],"restart_required":false}' "$(rt_repair_search_cli | jq -c .)"
hr_bin search 'case "$*" in --version) echo "search 0.8.0";; esac'
assert_eq "search repair: unsupported package manager" '{"actions":[],"failures":["unsupported_package_manager"],"restart_required":false}' "$(FAKE_UNAME=Linux rt_repair_search_cli | jq -c .)"
assert_eq "search repair: missing pin argv" '{"actions":[],"failures":["install_pin_missing"],"restart_required":false}' "$( (rt_search_cli_pin_argv() { :; }; rt_repair_search_cli) | jq -c .)"
: >"$HR_LOG"
assert_eq "search repair: pinned install" '{"actions":["brew_install_search_cli_pin"],"failures":[],"restart_required":false}' "$(rt_repair_search_cli 2>/dev/null | jq -c .)"
assert_eq "search repair: pin run as two plain brew commands, no shell" "brew tap paperfoot/tap|brew install paperfoot/tap/search-cli" "$(paste -sd'|' "$HR_LOG")"
# R6-03: a package install needs "install" consent; "wire" (host config) does not cover it
sb_test_consent_reset_mirror "$HR_PROJ/.silver-bullet.json" wire
: >"$HR_LOG"
assert_eq "search repair: wire-only grant cannot install a package" '{"actions":[],"failures":["mutation_not_authorized"],"restart_required":false}' "$(rt_repair_search_cli 2>/dev/null | jq -c .)"
assert_eq "search repair: wire-only grant ran no brew" "" "$(cat "$HR_LOG")"
sb_test_consent_reset_mirror "$HR_PROJ/.silver-bullet.json" install,wire,enforce
assert_eq "search repair: install failure" '{"actions":[],"failures":["brew_install_failed"],"restart_required":false}' "$(BREW_RC=1 rt_repair_search_cli 2>/dev/null | jq -c .)"
: >"$HR_LOG"
BREW_RC=1 rt_repair_search_cli >/dev/null 2>&1 || true
assert_eq "search repair: a failing tap stops the chain" "brew tap paperfoot/tap" "$(cat "$HR_LOG")"
hr_project '{"sb_initiated":true,"recommended_tools":{"search_cli":{"enabled_by_user":true,"install_commands":["brew tap paperfoot/tap","brew install paperfoot/tap/search-cli"]}}}'
assert_eq "search repair: project commands equal to the pin (split over several entries) are accepted" '{"actions":["brew_install_search_cli_pin"],"failures":[],"restart_required":false}' "$(rt_repair_search_cli 2>/dev/null | jq -c .)"

tl_results
