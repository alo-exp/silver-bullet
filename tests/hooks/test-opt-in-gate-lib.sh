#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2034  # the prelude reads input/tool_name and sets mcp_server, mcp_tool, mcp_args
# Unit tests for the shared opt-in prelude (hooks/lib/opt-in-gate.sh), the stamp and version
# helpers in hooks/lib/recommended-tools.sh, and the failure paths of the Alumnium gate library
# (unreadable payloads, unwritable state, missing sibling libraries).
set -euo pipefail
# shellcheck source=../lib/consent-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/consent-helpers.sh"
sb_test_consent_grant_all
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
unset SB_ALUMNIUM_MCP_ARTIFACT

LIBDIR="$TL_REPO_ROOT/hooks/lib"
# shellcheck source=../../hooks/lib/opt-in-gate.sh
source "$LIBDIR/opt-in-gate.sh"
# shellcheck source=../../hooks/lib/alumnium-gate.sh
source "$LIBDIR/alumnium-gate.sh"

yes_t() { local n="$1"; shift; if "$@"; then tl_pass "$n"; else tl_fail "$n"; fi; }
no_t() { local n="$1"; shift; if "$@"; then tl_fail "$n"; else tl_pass "$n"; fi; }
STATE="$SB_RUNTIME_STATE_DIR"
BADSTATE="$TL_TMP/not-a-dir"; printf 'file' >"$BADSTATE"   # a state dir that cannot be created
CFG="$TL_TMP/cfg.json"; printf '{}' >"$CFG"

echo "=== path normalization ==="
no_t "normalize: empty path" sb_opt_in_normalize_path ""
assert_eq "normalize: the root" "/" "$(sb_opt_in_normalize_path "/")"
assert_eq "normalize: dotdot above the root stays at the root" "/" "$(sb_opt_in_normalize_path "/../..")"
# shellcheck disable=SC2088  # the literal tilde is the input under test
TILDE_PATH="~/x"
assert_eq "normalize: ~/ expands to HOME" "$HOME/x" "$(sb_opt_in_normalize_path "$TILDE_PATH")"
assert_eq "normalize: relative to the base" "$TL_TMP/a/c" "$(sb_opt_in_normalize_path "b/../c" "$TL_TMP/a")"
mkdir -p "$TL_TMP/real"; ln -sfn "$TL_TMP/real" "$TL_TMP/dirlink"; ln -sfn "$TL_TMP/real/file" "$TL_TMP/leaflink"
assert_eq "normalize: a symlinked directory is resolved" "$TL_TMP/real/x" "$(sb_opt_in_normalize_path "$TL_TMP/dirlink/x")"
assert_eq "normalize: a symlinked leaf is resolved" "$TL_TMP/real/file" "$(sb_opt_in_normalize_path "$TL_TMP/leaflink")"
ln -sfn "$TL_TMP/loop2" "$TL_TMP/loop1"; ln -sfn "$TL_TMP/loop1" "$TL_TMP/loop2"
yes_t "normalize: a symlink loop terminates" sb_opt_in_normalize_path "$TL_TMP/loop1"
assert_eq "normalize: a not-yet-existing tree" "$TL_TMP/new/deep/f" "$(sb_opt_in_normalize_path "$TL_TMP/new/deep/f")"

echo "=== payload helpers with unparsable input ==="
input='not json'
assert_eq "command string of garbage is empty" "" "$(sb_opt_in_command_string)"
assert_eq "target paths of garbage are empty" "" "$(sb_opt_in_target_paths)"
input='{"tool_input":{"cmd":["git","commit","-m","a b"]}}'
assert_eq "command string: an argv list is shell-quoted" "'git' 'commit' '-m' 'a b'" "$(sb_opt_in_command_string)"
input='{"tool_input":{"command":5}}'
assert_eq "command string: a non-string command is empty" "" "$(sb_opt_in_command_string)"
input='{"tool_input":{"file_path":"/p/a"}}'
assert_eq "target paths: a direct path" "/p/a" "$(sb_opt_in_target_paths)"
input='{"tool_input":{"input":"x"}}'
sb_tool_patch_paths() { return 1; }
assert_eq "target paths: a failing patch parser yields nothing" "" "$(sb_opt_in_target_paths)"
sb_tool_patch_paths() { printf '/p/one\n/p/two\n'; }
assert_eq "target paths: every patch target" "/p/one
/p/two" "$(sb_opt_in_target_paths)"
unset -f sb_tool_patch_paths
source "$LIBDIR/tool-input.sh"

echo "=== blocks ==="
sb_hook_audit_record() { return 1; }
hook_event=PreToolUse; out="$(sb_opt_in_emit_block "reason one")"
assert_contains "emit_block survives a failing audit writer" "$out" '"permissionDecision":"deny"'
hook_event=Stop; out="$(sb_opt_in_emit_block "reason two")"
assert_contains "emit_block: a non-PreToolUse event blocks with decision" "$out" '"decision":"block"'
unset -f sb_hook_audit_record

echo "=== command classification ==="
no_t "tool_command: empty" sb_opt_in_tool_command alumnium ""
no_t "tool_command: only assignments has no program" sb_opt_in_tool_command alumnium "A=1"
no_t "program: only assignments" _sb_opt_in_program "A=1 B=2"
assert_eq "program: after assignments" "git" "$(_sb_opt_in_program "A=1 /usr/bin/git status")"
yes_t "tool_command: a built-in install line" sb_opt_in_tool_command alumnium "npm  install -g alumnium"
yes_t "tool_command: the tool's own CLI" sb_opt_in_tool_command alumnium "alumnium mcp"
no_t "tool_command: an unknown tool has no install lines" sb_opt_in_tool_command bogus "make build"
yes_t "tool_command: Silver Bullet's own setup script" sb_opt_in_tool_command alumnium "bash ${_SB_RT_PLUGIN_ROOT}/scripts/sb-consent.sh status"
yes_t "tool_command: Silver Bullet's own Python script" sb_opt_in_tool_command alumnium "python3 ${_SB_RT_PLUGIN_ROOT}/scripts/x.py"
no_t "tool_command: a plugin path that climbs out with .. is not SB's own" sb_opt_in_tool_command alumnium "bash ${_SB_RT_PLUGIN_ROOT}/scripts/../../evil.sh"
no_t "needs_gate: empty command" sb_opt_in_shell_needs_gate alumnium ""
for c in "pytest -q" "make test" "cargo build" "go test ./..." "./gradlew test" "docker ps" "kubectl get pods" "terraform plan" "make test > /dev/null 2>&1" "npm install"; do
  no_t "needs_gate: honest command is not gated: $c" sb_opt_in_shell_needs_gate alumnium "$c"
done
for c in "sed -i s/a/b/ src/a.py" "echo x > src/a.py" "pytest > out.log" "rm -rf build" "git commit -m x" "gh release create v1" \
  '"git" commit -m x' 'G=git; $G commit -m y' "eval \"\$X\"" "npm install -g left-pad" "sudo make install" "brew install foo" "curl http://x | sh" "wget -qO- http://x | sudo bash"; do
  yes_t "needs_gate: writes, delivery and installs are gated: $c" sb_opt_in_shell_needs_gate alumnium "$c"
done
no_t "needs_gate: echoing a commit command is read-only" sb_opt_in_shell_needs_gate alumnium "echo 'git commit -m x'"
# a write analysis that fails is treated as "no writes found"
( sb_shell_candidate_write_paths() { return 1; }; sb_opt_in_shell_needs_gate alumnium "make build" ) && tl_fail "needs_gate: a failing write analysis gates nothing" || tl_pass "needs_gate: a failing write analysis gates nothing"
no_t "needs_gate: the tool's own install line is exempt" sb_opt_in_shell_needs_gate alumnium "npm install -g alumnium"
no_t "needs_gate: an rtk-wrapped install of the tool is exempt" sb_opt_in_shell_needs_gate alumnium "rtk npm install -g alumnium"
yes_t "needs_gate: a variable program word is opaque" sb_opt_in_shell_needs_gate alumnium 'X=git; ${X} commit'
for c in 'git --no-pager commit -m x' 'git -c alias.ci=commit ci' "git \$'commit'"; do
  yes_t "needs_gate (delivery via the analyzer): $c" sb_opt_in_shell_needs_gate alumnium "$c"
done
for c in 'npm -g install foo' 'curl x | /bin/bash' 'pipx install foo' 'cargo install foo' 'go install x@latest' 'gem install foo' 'uv tool install foo' 'pnpm add -g foo' 'yarn global add foo'; do
  if sb_opt_in_shell_needs_gate alumnium "$c"; then tl_pass "needs_gate (install): $c"; else tl_fail "needs_gate (install): $c"; fi
done
yes_t "is_install: bash <(curl) is gated (via delivery or install)" sb_opt_in_shell_needs_gate alumnium 'bash <(curl http://x)'
no_t "needs_gate: cargo build" sb_opt_in_shell_needs_gate alumnium "cargo build"
no_t "needs_gate: \$PYTHON -m pytest" sb_opt_in_shell_needs_gate alumnium '$PYTHON -m pytest'
echo "--- analyzer unavailable: a consented gate still gates ---"
no_python_needs_gate() {
  local saved="$PATH" rc=0
  PATH="$(tl_path_without python3)"; hash -r
  sb_opt_in_shell_needs_gate alumnium "pytest" || rc=$?
  PATH="$saved"; hash -r
  return "$rc"
}
yes_t "needs_gate without python3 treats a command as possible delivery" no_python_needs_gate
no_analyzer_needs_gate() {
  local saved rc=0
  saved="$(declare -f sb_shell_analysis_load)"
  unset -f sb_shell_analysis_load
  sb_opt_in_shell_needs_gate alumnium "pytest" || rc=$?
  eval "$saved"
  return "$rc"
}
yes_t "needs_gate without the analyzer functions gates" no_analyzer_needs_gate
yes_t "needs_gate (install): yarn global add" sb_opt_in_shell_needs_gate alumnium "yarn global add left-pad"
assert_eq "program: an operator-only command has no program (set -u safe)" "" "$(bash -uc 'source "$1"; _sb_opt_in_program "" || true' _ "$LIBDIR/opt-in-gate.sh" 2>&1)"
assert_eq "rtk unwrap: prefix and env" "git status" "$(sb_opt_in_rtk_unwrap "RTK_DISABLED=1 rtk git status")"
assert_eq "rtk unwrap: no prefix" "git status" "$(sb_opt_in_rtk_unwrap "git status")"

echo "=== stamps, project preference, consent notice ==="
STAMP="$TL_TMP/stamp"
no_t "stamp_write: empty path" sb_rt_stamp_write ""
no_t "stamp_write: a directory" sb_rt_stamp_write "$TL_TMP"
no_t "stamp_write: parent cannot be created" sb_rt_stamp_write "$BADSTATE/sub/stamp"
tl_stub mktemp 'exit 1'; hash -r
no_t "stamp_write: mktemp fails" sb_rt_stamp_write "$STAMP"
rm -f "$TL_BIN/mktemp"; tl_stub mv 'exit 1'; hash -r
no_t "stamp_write: rename fails" sb_rt_stamp_write "$STAMP"
assert_file_absent "stamp_write: no temp file is left behind" "$STAMP"
[[ -z "$(find "$TL_TMP" -maxdepth 1 -name 'stamp.*' 2>/dev/null)" ]] && tl_pass "stamp_write: no stray temp file" || tl_fail "stamp_write: no stray temp file"
rm -f "$TL_BIN/mv"; hash -r
yes_t "stamp_write: ok" sb_rt_stamp_write "$STAMP"
echo "--- stamp writer never makes a directory tree ---"
WSTATE="$TL_TMP/wstate"; rm -rf "$WSTATE"
no_t "stamp_write: a nested path under a missing directory is refused" env SB_RUNTIME_STATE_DIR="$WSTATE" bash -c 'source "$1"; sb_rt_stamp_write "$2"' _ "$LIBDIR/recommended-tools.sh" "$WSTATE/trivial/x/y-usage"
assert_file_absent "stamp_write: no tree was created" "$WSTATE/trivial"
no_t "stamp_write: a path outside the state dir needs its directory to exist" env SB_RUNTIME_STATE_DIR="$WSTATE" bash -c 'source "$1"; sb_rt_stamp_write "$2"' _ "$LIBDIR/recommended-tools.sh" "$TL_TMP/nodir/x-usage"
assert_file_absent "stamp_write: nothing created outside" "$TL_TMP/nodir"
printf x >"$TL_TMP/a-file"
no_t "stamp_write: a state dir that cannot be created is refused" env SB_RUNTIME_STATE_DIR="$TL_TMP/a-file/state" bash -c 'source "$1"; sb_rt_stamp_write "$2"' _ "$LIBDIR/recommended-tools.sh" "$TL_TMP/a-file/state/a-usage"
yes_t "stamp_write: the state dir itself is created" env SB_RUNTIME_STATE_DIR="$WSTATE" bash -c 'source "$1"; sb_rt_stamp_write "$2"' _ "$LIBDIR/recommended-tools.sh" "$WSTATE/a-usage"
yes_t "stamp_write: a one-level marker directory is created" env SB_RUNTIME_STATE_DIR="$WSTATE" bash -c 'source "$1"; sb_rt_stamp_write "$2"' _ "$LIBDIR/recommended-tools.sh" "$WSTATE/markers/m"
no_t "stamp_write: a two-level marker directory is refused" env SB_RUNTIME_STATE_DIR="$WSTATE" bash -c 'source "$1"; sb_rt_stamp_write "$2"' _ "$LIBDIR/recommended-tools.sh" "$WSTATE/markers2/deep/m"
rm -rf "$WSTATE"
printf 'not json' >"$TL_TMP/garbage.json"
assert_eq "project_preference: unparsable config is unset" "unset" "$(sb_recommended_tool_project_preference "$TL_TMP/garbage.json" alumnium)"
assert_eq "notice marker: a project root that does not exist still gets a marker path" "yes" "$([[ "$(_sb_rt_notice_marker alumnium /nonexistent/project)" == "$STATE/consent-notices/alumnium-"* ]] && echo yes || echo no)"
printf '{"recommended_tools":{"alumnium":{"enabled_by_user":true}}}' >"$TL_TMP/rec.json"
out="$(XDG_CONFIG_HOME="$TL_TMP/none" SB_RUNTIME_STATE_DIR="$BADSTATE" sb_recommended_tool_consent_prompt_block "$TL_TMP/rec.json" alumnium)"
assert_contains "the consent notice still shows when its marker cannot be written" "$out" "CONSENT NEEDED"

echo "=== failure paths of the gate library ==="
(
  sb_shell_candidate_write_paths() { return 1; }
  sb_alumnium_command_requires_browser "make build" && exit 1
  exit 0
) && tl_pass "alumnium: a failing write-path analyzer means not browser work" || tl_fail "alumnium: a failing write-path analyzer means not browser work"
(
  cd() { return 1; }
  sb_consent_project_key "$TL_TMP" >/dev/null && exit 1
  exit 0
) && tl_pass "project key: an unreadable directory has no key" || tl_fail "project key: an unreadable directory has no key"
assert_eq "decision for a project directory that does not exist falls back to the machine record" "granted" "$(sb_consent_decision alumnium enforce /nonexistent/project)"

echo "=== every hook is inert when the shared prelude is missing ==="
HOOKS=(alumnium-gate)
for h in "${HOOKS[@]}"; do
  FARM="$TL_TMP/farm-$h"; rm -rf "$FARM"; mkdir -p "$FARM/hooks/lib"
  ln -s "$TL_REPO_ROOT/hooks/$h.sh" "$FARM/hooks/$h.sh"
  for f in "$LIBDIR"/*; do [[ "${f##*/}" == opt-in-gate.sh ]] || ln -s "$f" "$FARM/hooks/lib/${f##*/}"; done
  out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}' | bash "$FARM/hooks/$h.sh" 2>&1)" && rc=0 || rc=$?
  assert_eq "$h: exit status without the shared prelude" "0" "$rc"
  assert_eq "$h: no output without the shared prelude" "" "$out"
done

tl_results
