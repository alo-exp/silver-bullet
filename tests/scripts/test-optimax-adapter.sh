#!/usr/bin/env bash
# scripts/lib/optimax.sh: detect, install, stack verify and the "ensure" step, against fake
# claude/codex CLIs and a fake stack.py in a sandboxed HOME. Nothing here installs anything.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
source "$(dirname "${BASH_SOURCE[0]}")/../lib/pty-helpers.sh"

LIB="$TL_REPO_ROOT/scripts/lib/optimax.sh"
LISTS="$TL_TMP/lists"
FAKE_LOG="$TL_TMP/host.log"
PLUG="$TL_TMP/plugin/optimax/0.7.5"
STACK_LOG="$TL_TMP/stack.log"
mkdir -p "$LISTS" "$PLUG/skills/context-stack/scripts"
: >"$FAKE_LOG"
: >"$STACK_LOG"

# One fake host CLI under both names: logs argv, answers `plugin list --json` from a file.
fake_host_body='
printf "%s\n" "$*" >>"$FAKE_LOG"
if [[ "$1" == plugin && "$2" == list ]]; then
  [[ -z "${FAKE_LIST_SLEEP:-}" ]] || sleep "$FAKE_LIST_SLEEP"
  [[ -z "${FAKE_LIST_FILE:-}" ]] || cat "$FAKE_LIST_FILE"
  exit "${FAKE_LIST_RC:-0}"
fi
if [[ "$2" == marketplace ]]; then exit "${FAKE_RC_MARKET:-0}"; fi
exit "${FAKE_RC_INSTALL:-0}"'
tl_stub claude "$fake_host_body"
tl_stub codex "$fake_host_body"

# Fake stack.py: records argv, then behaves as mode.json says.
cat >"$PLUG/skills/context-stack/scripts/stack.py" <<'PY'
import json, os, sys, time
here = os.path.dirname(os.path.abspath(__file__))
with open(os.environ["STACK_LOG"], "a") as fh:
    fh.write(" ".join(sys.argv[1:]) + "\n")
mode = json.load(open(os.path.join(here, "mode.json")))
time.sleep(mode.get("sleep", 0))
print(mode.get("stdout", ""))
sys.exit(mode.get("rc", 0))
PY
stack_mode() { printf '%s\n' "$1" >"$PLUG/skills/context-stack/scripts/mode.json"; }

printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.5","scope":"user","enabled":true,"installPath":"'"$PLUG"'","extra":{"x":1}},
 {"id":"optimax@synced","version":"unknown","scope":"synced","enabled":true,"installPath":""}]' >"$LISTS/claude-installed.json"
printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.10","enabled":true,"installPath":"/p"}]' >"$LISTS/claude-newer.json"
printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.4","enabled":true,"installPath":"/p"}]' >"$LISTS/claude-old.json"
printf '%s\n' '[{"id":"silver-bullet@alo-labs","version":"1.0.0","enabled":true,"installPath":"/p"}]' >"$LISTS/claude-none.json"
printf '%s\n' '{"installed":[{"pluginId":"optimax@alo-labs-codex","name":"optimax","marketplaceName":"alo-labs-codex","version":"0.7.5","installed":true,"enabled":true,"source":{"source":"git"}}]}' >"$LISTS/codex-installed.json"
printf '%s\n' '{"installed":[]}' >"$LISTS/codex-none.json"
printf '%s\n' '{"installed":[{"pluginId":"optimax@alo-labs-codex","name":"optimax","marketplaceName":"alo-labs-codex","version":"0.7.4","installed":true,"enabled":true}]}' >"$LISTS/codex-old.json"
printf 'not json at all\n' >"$LISTS/garbage.json"

# call [VAR=val ...] -- function args...: run an adapter function in a strict-mode shell, no tty.
call() {
  local envs=()
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done
  shift
  : >"$FAKE_LOG"
  tl_run env FAKE_LOG="$FAKE_LOG" STACK_LOG="$STACK_LOG" "${envs[@]}" \
    bash -c 'set -euo pipefail; source "$1"; shift; "$@"' _ "$LIB" "$@"
}
# call_pty <reply> [VAR=val ...] -- function args...: same with a pseudo-terminal on stdin
call_pty() {
  local reply="$1"; shift
  local envs=()
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done
  shift
  : >"$FAKE_LOG"
  tl_run_pty "$reply" env FAKE_LOG="$FAKE_LOG" STACK_LOG="$STACK_LOG" "${envs[@]}" \
    bash -c 'set -euo pipefail; source "$1"; shift; "$@"' _ "$LIB" "$@"
}
field() { jq -r ".$2" <<<"$1"; }
log_has() { grep -qF -- "$1" "$FAKE_LOG"; }
CB="SB_CLAUDE_BIN=$TL_BIN/claude"
XB="SB_CODEX_BIN=$TL_BIN/codex"
unset CI SB_OPTIMAX_SKIP_INSTALL SB_OPTIMAX_TIMEOUT SB_OPTIMAX_VERIFY_TIMEOUT CODEX_HOME 2>/dev/null || true

# ---------- constants ----------
call -- sb_optimax_floor
assert_eq "floor is a single constant" "0.7.5" "$TL_OUT"
call -- eval 'printf %s "$SB_OPTIMAX_MIN_VERSION"'
assert_eq "the constant is defined by the library" "0.7.5" "$TL_OUT"

# ---------- command text (what warnings print) ----------
call -- sb_optimax_command_text claude
assert_eq "claude install text" "claude plugin marketplace add alo-labs/agent-plugins && claude plugin install optimax@alo-labs" "$TL_OUT"
call -- sb_optimax_command_text claude update
assert_eq "claude update text" "claude plugin marketplace update alo-labs && claude plugin update optimax@alo-labs" "$TL_OUT"
call -- sb_optimax_command_text codex
assert_eq "codex install text" "codex plugin marketplace add alo-labs/agent-plugins && codex plugin add optimax@alo-labs-codex" "$TL_OUT"
call -- sb_optimax_command_text codex update
assert_eq "codex update text" "codex plugin marketplace upgrade alo-labs-codex && codex plugin add optimax@alo-labs-codex" "$TL_OUT"
call -- sb_optimax_stack_command claude
assert_eq "claude stack command" "/optimax:context-stack" "$TL_OUT"
call -- sb_optimax_stack_command codex
assert_eq "codex stack command" '$context-stack' "$TL_OUT"

# ---------- detect: claude ----------
call "$CB" FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_detect claude
assert_eq "claude detect exit" 0 "$TL_STATUS"
assert_eq "claude installed state" installed "$(field "$TL_OUT" state)"
assert_eq "claude installed version" 0.7.5 "$(field "$TL_OUT" version)"
assert_eq "claude install path" "$PLUG" "$(field "$TL_OUT" install_path)"
assert_eq "claude plugin id" optimax@alo-labs "$(field "$TL_OUT" plugin_id)"
assert_eq "claude host echoed" claude "$(field "$TL_OUT" host)"
assert_eq "detect asked the host CLI for its plugin list as JSON" "plugin list --json" "$(cat "$FAKE_LOG")"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-newer.json" -- sb_optimax_detect claude
assert_eq "0.7.10 is above the 0.7.5 floor" installed "$(field "$TL_OUT" state)"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-old.json" -- sb_optimax_detect claude
assert_eq "0.7.4 is below the floor" below_floor "$(field "$TL_OUT" state)"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_detect claude
assert_eq "no optimax entry is missing" missing "$(field "$TL_OUT" state)"

# ---------- detect: unknown ----------
call SB_CLAUDE_BIN="$TL_TMP/no-such-claude" -- sb_optimax_detect claude
assert_eq "absent host CLI is unknown" unknown "$(field "$TL_OUT" state)"
assert_eq "detect still exits 0 when the CLI is absent" 0 "$TL_STATUS"
call "$CB" FAKE_LIST_FILE="$LISTS/garbage.json" -- sb_optimax_detect claude
assert_eq "unparseable output is unknown" unknown "$(field "$TL_OUT" state)"
call "$CB" -- sb_optimax_detect claude
assert_eq "empty output is unknown" unknown "$(field "$TL_OUT" state)"
call "$CB" FAKE_LIST_RC=1 -- sb_optimax_detect claude
assert_eq "a failing host CLI is unknown" unknown "$(field "$TL_OUT" state)"
call "$CB" FAKE_LIST_SLEEP=8 SB_OPTIMAX_TIMEOUT=1 FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_detect claude
assert_eq "a hung host CLI times out as unknown" unknown "$(field "$TL_OUT" state)"
assert_eq "the timeout is not echoed into the JSON stream" "" "$TL_ERR"

# ---------- detect: codex and other hosts ----------
mkdir -p "$HOME/.codex/plugins/cache/alo-labs-codex/optimax/0.7.5"
call "$XB" FAKE_LIST_FILE="$LISTS/codex-installed.json" -- sb_optimax_detect codex
assert_eq "codex installed" installed "$(field "$TL_OUT" state)"
assert_eq "codex plugin id" optimax@alo-labs-codex "$(field "$TL_OUT" plugin_id)"
assert_eq "codex install path is the plugin cache directory" "$HOME/.codex/plugins/cache/alo-labs-codex/optimax/0.7.5" "$(field "$TL_OUT" install_path)"
call "$XB" CODEX_HOME="$TL_TMP/elsewhere" FAKE_LIST_FILE="$LISTS/codex-installed.json" -- sb_optimax_detect codex
assert_eq "CODEX_HOME moves the derived install path" "" "$(field "$TL_OUT" install_path)"
call "$XB" FAKE_LIST_FILE="$LISTS/codex-none.json" -- sb_optimax_detect codex
assert_eq "codex missing" missing "$(field "$TL_OUT" state)"
call "$XB" FAKE_LIST_FILE="$LISTS/codex-old.json" -- sb_optimax_detect codex
assert_eq "codex below floor" below_floor "$(field "$TL_OUT" state)"
for h in opencode pi goose hermes kay; do
  call "$CB" "$XB" -- sb_optimax_detect "$h"
  assert_eq "$h is unsupported" unsupported "$(field "$TL_OUT" state)"
  assert_eq "$h detect exits 0" 0 "$TL_STATUS"
  assert_eq "$h detect never calls a host CLI" "" "$(cat "$FAKE_LOG")"
done

# ---------- install: refusals ----------
call "$CB" -- sb_optimax_install claude
assert_eq "no tty and no --yes refuses" 2 "$TL_STATUS"
assert_contains "refusal explains itself" "$TL_ERR" "not interactive"
assert_eq "a refused install ran nothing" "" "$(cat "$FAKE_LOG")"
call "$CB" CI=true -- sb_optimax_install claude
assert_eq "CI=true refuses" 2 "$TL_STATUS"
assert_contains "CI refusal names CI" "$TL_ERR" "CI"
call "$CB" CI=1 -- sb_optimax_install claude
assert_eq "CI=1 refuses" 2 "$TL_STATUS"
call_pty '' "$CB" CI=true -- sb_optimax_install claude
assert_eq "CI=true refuses even on a tty" 2 "$TL_STATUS"
call "$CB" SB_OPTIMAX_SKIP_INSTALL=1 -- sb_optimax_install claude --yes
assert_eq "SB_OPTIMAX_SKIP_INSTALL=1 refuses even with --yes" 2 "$TL_STATUS"
assert_contains "skip refusal names the variable" "$TL_ERR" "SB_OPTIMAX_SKIP_INSTALL"
assert_eq "a skipped install ran nothing" "" "$(cat "$FAKE_LOG")"
call_pty '' "$CB" -- sb_optimax_install claude
assert_eq "a tty without --yes and no CI installs" 0 "$TL_STATUS"
call "$CB" -- sb_optimax_install pi --yes
assert_eq "unsupported host refuses" 2 "$TL_STATUS"
assert_contains "unsupported host message" "$TL_ERR" "Claude Code and Codex"
call "$CB" -- sb_optimax_install
assert_eq "install without a host is refused" 2 "$TL_STATUS"
call "$CB" -- sb_optimax_install claude --bogus
assert_eq "unknown option is a usage error" 2 "$TL_STATUS"
call SB_CLAUDE_BIN="$TL_TMP/no-such-claude" -- sb_optimax_install claude --yes
assert_eq "absent host CLI fails the install" 1 "$TL_STATUS"
assert_contains "absent CLI message" "$TL_ERR" "claude CLI not found"

# ---------- install: the two host commands ----------
call "$CB" -- sb_optimax_install claude --yes
assert_eq "claude install with --yes exits 0" 0 "$TL_STATUS"
assert_eq "claude install runs the two commands in order" "plugin marketplace add alo-labs/agent-plugins
plugin install optimax@alo-labs" "$(cat "$FAKE_LOG")"
assert_not_contains "claude install prints no codex hook-trust text" "$TL_OUT$TL_ERR" "/hooks"
call "$CB" CI=true -- sb_optimax_install claude --yes
assert_eq "an explicit --yes installs even in CI" 0 "$TL_STATUS"
call "$XB" -- sb_optimax_install codex --yes
assert_eq "codex install with --yes exits 0" 0 "$TL_STATUS"
assert_eq "codex install runs the two commands in order" "plugin marketplace add alo-labs/agent-plugins
plugin add optimax@alo-labs-codex" "$(cat "$FAKE_LOG")"
assert_contains "codex prints the session_start trust entry" "$TL_OUT$TL_ERR" "optimax@alo-labs-codex:hooks/hooks.json:session_start:0:0"
assert_contains "codex prints the pre_tool_use trust entry" "$TL_OUT$TL_ERR" "optimax@alo-labs-codex:hooks/hooks.json:pre_tool_use:0:0"
assert_contains "codex tells the user to open /hooks" "$TL_OUT$TL_ERR" "/hooks"
call "$CB" -- sb_optimax_install claude --yes
assert_contains "install points at the context-stack skill" "$TL_OUT$TL_ERR" "/optimax:context-stack"
call "$XB" -- sb_optimax_install codex --yes
assert_contains "codex install points at its context-stack skill" "$TL_OUT$TL_ERR" '$context-stack'
call "$CB" FAKE_RC_MARKET=1 -- sb_optimax_install claude --yes
assert_eq "a failing marketplace add is only a warning" 0 "$TL_STATUS"
assert_contains "the marketplace warning is shown" "$TL_ERR" "marketplace"
assert_contains "the plugin install still ran" "$(cat "$FAKE_LOG")" "plugin install optimax@alo-labs"
call "$CB" FAKE_RC_INSTALL=1 -- sb_optimax_install claude --yes
assert_eq "a failing plugin install fails" 1 "$TL_STATUS"
assert_contains "the failure is reported" "$TL_ERR" "failed"
call "$CB" -- sb_optimax_install claude --yes --update
assert_eq "update runs the claude update commands" "plugin marketplace update alo-labs
plugin update optimax@alo-labs" "$(cat "$FAKE_LOG")"
call "$XB" -- sb_optimax_install codex --yes --update
assert_eq "update runs the codex upgrade commands" "plugin marketplace upgrade alo-labs-codex
plugin add optimax@alo-labs-codex" "$(cat "$FAKE_LOG")"

# ---------- install never touches the Optimax plugin directory ----------
stack_mode '{"rc":0,"stdout":"{\"ok\":true}"}'
before="$(cd "$TL_TMP/plugin" && find . -type f -exec cksum {} + | sort)"
call "$CB" -- sb_optimax_install claude --yes
call "$XB" -- sb_optimax_install codex --yes
call "$CB" FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_stack_verify claude
after="$(cd "$TL_TMP/plugin" && find . -type f -exec cksum {} + | sort)"
assert_eq "install, detect and verify leave the plugin directory unchanged" "$before" "$after"

# ---------- stack verify ----------
installed_json="$(jq -cn --arg p "$PLUG" '{host:"claude",state:"installed",version:"0.7.5",install_path:$p,plugin_id:"optimax@alo-labs"}')"
: >"$STACK_LOG"
stack_mode '{"rc":0,"stdout":"{\"command\":\"verify\",\"ok\":true,\"summary\":{\"fail\":0},\"future\":[1]}"}'
call "$CB" -- sb_optimax_stack_verify claude "$installed_json"
assert_eq "verify ok exit" 0 "$TL_STATUS"
assert_eq "verify ok status" ok "$(field "$TL_OUT" status)"
assert_eq "verify ran read-only, isolated, platform-scoped" "--platform claude verify --json" "$(cat "$STACK_LOG")"
assert_not_contains "verify never passes --yes" "$(cat "$STACK_LOG")" "--yes"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_stack_verify claude
assert_eq "verify detects Optimax itself when no detect JSON is given" ok "$(field "$TL_OUT" status)"
stack_mode '{"rc":1,"stdout":"{\"ok\":false,\"checks\":[{\"name\":\"mcp-leanctx\",\"status\":\"fail\"}]}"}'
call "$CB" -- sb_optimax_stack_verify claude "$installed_json"
assert_eq "verify failed status" failed "$(field "$TL_OUT" status)"
assert_eq "verify failing checks" mcp-leanctx "$(field "$TL_OUT" 'failing[0]')"
assert_contains "verify failed hint" "$(field "$TL_OUT" hint)" "/optimax:context-stack"
stack_mode '{"rc":2,"stdout":""}'
call "$CB" -- sb_optimax_stack_verify claude "$installed_json"
assert_eq "a refused verify is unverified" unverified "$(field "$TL_OUT" status)"
stack_mode '{"rc":0,"sleep":8,"stdout":"{}"}'
call "$CB" SB_OPTIMAX_VERIFY_TIMEOUT=1 -- sb_optimax_stack_verify claude "$installed_json"
assert_eq "a hung verify is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "the timeout is named" "$(field "$TL_OUT" hint)" "timed out"
call "$CB" -- sb_optimax_stack_verify claude '{"host":"claude","state":"missing","version":"","install_path":"","plugin_id":""}'
assert_eq "verify of a missing Optimax is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "missing hint" "$(field "$TL_OUT" hint)" "not installed"
call "$CB" -- sb_optimax_stack_verify claude '{"host":"claude","state":"installed","version":"0.7.5","install_path":"","plugin_id":"optimax@alo-labs"}'
assert_eq "verify without an install path is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "no-path hint" "$(field "$TL_OUT" hint)" "install path"
call "$CB" -- sb_optimax_stack_verify claude '{"host":"claude","state":"installed","version":"0.7.5","install_path":"'"$TL_TMP"'/nowhere","plugin_id":"optimax@alo-labs"}'
assert_eq "verify without stack.py is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "no-stack hint" "$(field "$TL_OUT" hint)" "stack.py"
call "$CB" -- sb_optimax_stack_verify pi
assert_eq "verify on an unsupported host is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "unsupported hint" "$(field "$TL_OUT" hint)" "Claude Code and Codex"
call "$CB" -- sb_optimax_stack_verify claude 'not json'
assert_eq "unreadable detect JSON exits 0" 0 "$TL_STATUS"
assert_eq "unreadable detect JSON is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "unreadable detect JSON reads as an unknown state" "$(field "$TL_OUT" hint)" "state: unknown"
stack_mode '{"rc":0,"stdout":"{}"}'

# ---------- ensure ----------
inst_ctx() { cat "$FAKE_LOG"; }
call "$CB" -- sb_optimax_ensure pi ask
assert_eq "ensure on an unsupported host exits 0" 0 "$TL_STATUS"
assert_contains "unsupported hosts get one informational line" "$TL_ERR" "supports only Claude Code and Codex"
assert_eq "unsupported hosts call no CLI" "" "$(cat "$FAKE_LOG")"
call "$CB" -- sb_optimax_ensure claude no
assert_eq "--no-optimax exits 0" 0 "$TL_STATUS"
assert_contains "--no-optimax says it skipped" "$TL_ERR" "skipped"
assert_eq "--no-optimax calls no CLI" "" "$(cat "$FAKE_LOG")"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_ensure claude ask
assert_eq "ensure with Optimax installed exits 0" 0 "$TL_STATUS"
assert_contains "installed Optimax is reported with its version" "$TL_ERR" "0.7.5"
assert_eq "an installed Optimax needs no install" "plugin list --json" "$(inst_ctx)"
call "$CB" SB_CLAUDE_BIN="$TL_TMP/no-such-claude" -- sb_optimax_ensure claude ask
assert_eq "ensure with an unknown state exits 0" 0 "$TL_STATUS"
assert_contains "unknown state is reported" "$TL_ERR" "could not determine"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_eq "missing + ask without a tty exits 0" 0 "$TL_STATUS"
assert_contains "the exact claude marketplace command is printed" "$TL_ERR" "claude plugin marketplace add alo-labs/agent-plugins"
assert_contains "the exact claude install command is printed" "$TL_ERR" "claude plugin install optimax@alo-labs"
assert_not_contains "nothing was installed without consent" "$(inst_ctx)" "plugin install"
call "$CB" CI=true FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_eq "missing + ask in CI exits 0" 0 "$TL_STATUS"
assert_contains "CI prints the commands" "$TL_ERR" "claude plugin install optimax@alo-labs"
assert_not_contains "CI never installs without --with-optimax" "$(inst_ctx)" "plugin install"
call "$XB" FAKE_LIST_FILE="$LISTS/codex-none.json" -- sb_optimax_ensure codex ask
assert_contains "the exact codex install command is printed" "$TL_ERR" "codex plugin add optimax@alo-labs-codex"
assert_contains "codex notes the hook trust step" "$TL_ERR" "/hooks"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude yes
assert_eq "missing + yes exits 0" 0 "$TL_STATUS"
assert_contains "missing + yes ran the install" "$(inst_ctx)" "plugin install optimax@alo-labs"
assert_contains "after install the agent is told to run context-stack" "$TL_ERR" "/optimax:context-stack"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-old.json" -- sb_optimax_ensure claude yes
assert_contains "below floor + yes ran the update, not the install" "$(inst_ctx)" "plugin update optimax@alo-labs"
assert_not_contains "below floor does not reinstall" "$(inst_ctx)" "plugin install"
call "$XB" FAKE_LIST_FILE="$LISTS/codex-old.json" -- sb_optimax_ensure codex yes
assert_contains "codex below floor + yes upgrades the marketplace" "$(inst_ctx)" "plugin marketplace upgrade alo-labs-codex"
call "$CB" FAKE_RC_INSTALL=1 FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude yes
assert_eq "a failed install never fails ensure" 0 "$TL_STATUS"
assert_contains "a failed install falls back to the manual commands" "$TL_ERR" "claude plugin install optimax@alo-labs"
call "$CB" SB_OPTIMAX_SKIP_INSTALL=1 FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude yes
assert_eq "SB_OPTIMAX_SKIP_INSTALL=1 never fails ensure" 0 "$TL_STATUS"
assert_not_contains "SB_OPTIMAX_SKIP_INSTALL=1 blocks even --with-optimax" "$(inst_ctx)" "plugin install"
assert_contains "the manual commands are still printed" "$TL_ERR" "claude plugin install optimax@alo-labs"
call "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude bogus
assert_eq "an unknown mode asks, which without a tty only prints" 0 "$TL_STATUS"
assert_not_contains "unknown mode never installs" "$(inst_ctx)" "plugin install"

# interactive prompt (a pty on stdin; the user's answer decides)
call_pty 'y\n' "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_eq "answering y exits 0" 0 "$TL_STATUS"
assert_contains "the prompt asks" "$TL_ERR" "[y/N]"
assert_contains "the prompt shows the commands first" "$TL_ERR" "claude plugin marketplace add alo-labs/agent-plugins"
assert_contains "answering y installs" "$(inst_ctx)" "plugin install optimax@alo-labs"
call_pty 'n\n' "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_eq "answering n exits 0" 0 "$TL_STATUS"
assert_not_contains "answering n installs nothing" "$(inst_ctx)" "plugin install"
assert_contains "answering n points back at the commands" "$TL_ERR" "run the commands above"
call_pty '\n' "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_not_contains "the default answer is no" "$(inst_ctx)" "plugin install"
call_pty '\x04' "$CB" FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_eq "end of input at the prompt exits 0" 0 "$TL_STATUS"
assert_not_contains "end of input installs nothing" "$(inst_ctx)" "plugin install"
call_pty 'y\n' "$CB" CI=true FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_not_contains "CI suppresses the prompt even on a tty" "$TL_ERR" "[y/N]"
call_pty 'y\n' "$CB" SB_OPTIMAX_SKIP_INSTALL=1 FAKE_LIST_FILE="$LISTS/claude-none.json" -- sb_optimax_ensure claude ask
assert_not_contains "SB_OPTIMAX_SKIP_INSTALL=1 suppresses the prompt" "$TL_ERR" "[y/N]"

# ---------- detection that fails or answers garbage never escapes ensure ----------
call "$CB" -- eval 'sb_optimax_detect() { echo "not json"; }; sb_optimax_ensure claude ask'
assert_eq "ensure: unreadable detection exits 0" 0 "$TL_STATUS"
assert_contains "ensure: unreadable detection is reported as unknown" "$TL_ERR" "could not determine"
assert_eq "ensure: unreadable detection installs nothing" "" "$(cat "$FAKE_LOG")"
call "$CB" -- eval 'sb_optimax_detect() { return 1; }; sb_optimax_ensure claude ask'
assert_eq "ensure: failing detection exits 0" 0 "$TL_STATUS"
assert_contains "ensure: failing detection is reported as unknown" "$TL_ERR" "could not determine"
assert_eq "ensure: failing detection installs nothing" "" "$(cat "$FAKE_LOG")"

# ---------- a crashing probe never escapes the adapter ----------
BROKEN="$TL_TMP/broken/lib"  # ".../lib/<file>" lets coverage map the copy to scripts/lib
mkdir -p "$BROKEN"
cp "$TL_REPO_ROOT/scripts/lib/optimax.sh" "$TL_REPO_ROOT/scripts/lib/command-timeout.sh" "$BROKEN/"
printf 'raise SystemExit("probe crashed")\n' >"$BROKEN/optimax_probe.py"
# call_broken [VAR=val ...] -- function args...: like call, with the crashing-probe copy of the adapter
call_broken() {
  local envs=()
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done
  shift
  : >"$FAKE_LOG"
  tl_run env FAKE_LOG="$FAKE_LOG" STACK_LOG="$STACK_LOG" "${envs[@]}" \
    bash -c 'set -euo pipefail; source "$1"; shift; "$@"' _ "$BROKEN/optimax.sh" "$@"
}
call_broken "$CB" FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_detect claude
assert_eq "a crashing probe still exits 0" 0 "$TL_STATUS"
assert_eq "a crashing probe reads as unknown" unknown "$(field "$TL_OUT" state)"
assert_eq "the fallback names the host" claude "$(field "$TL_OUT" host)"
call_broken "$CB" FAKE_LIST_FILE="$LISTS/claude-installed.json" -- sb_optimax_ensure claude ask
assert_eq "ensure survives a crashing probe under strict mode" 0 "$TL_STATUS"
assert_contains "ensure reports the unknown state" "$TL_ERR" "could not determine"
stack_mode '{"rc":0,"stdout":"{\"ok\":true}"}'
call_broken "$CB" -- sb_optimax_stack_verify claude "$installed_json"
assert_eq "verify survives a crashing probe" 0 "$TL_STATUS"
assert_eq "a crashing verify probe reads as unverified" unverified "$(field "$TL_OUT" status)"
printf '%s' "$(printf '[%.0s' $(seq 1 20000))" >"$LISTS/deep.json"
call "$CB" FAKE_LIST_FILE="$LISTS/deep.json" -- sb_optimax_ensure claude ask
assert_eq "deeply nested host output never fails ensure" 0 "$TL_STATUS"
assert_contains "deeply nested host output is unknown" "$TL_ERR" "could not determine"

# ---------- below the floor is not verified ----------
below_json="$(jq -cn --arg p "$PLUG" '{host:"claude",state:"below_floor",version:"0.7.4",install_path:$p,plugin_id:"optimax@alo-labs"}')"
: >"$STACK_LOG"
call "$CB" -- sb_optimax_stack_verify claude "$below_json"
assert_eq "verify of an Optimax below the floor is unverified" unverified "$(field "$TL_OUT" status)"
assert_contains "below-floor hint names the state" "$(field "$TL_OUT" hint)" "below_floor"
assert_eq "below the floor, stack.py is not run" "" "$(cat "$STACK_LOG")"

# ---------- Kay (the Codex runtime with KAY_HOME) ----------
mkdir -p "$TL_TMP/kay/.codex/plugins/cache/alo-labs-codex/optimax/0.7.5"
call "$XB" KAY_HOME="$TL_TMP/kay" FAKE_LIST_FILE="$LISTS/codex-installed.json" -- sb_optimax_detect codex
assert_eq "KAY_HOME moves the codex plugin cache" "$TL_TMP/kay/.codex/plugins/cache/alo-labs-codex/optimax/0.7.5" "$(field "$TL_OUT" install_path)"
call "$XB" KAY_HOME="$TL_TMP/kay" CODEX_HOME="$TL_TMP/elsewhere" FAKE_LIST_FILE="$LISTS/codex-installed.json" -- sb_optimax_detect codex
assert_eq "CODEX_HOME still wins over KAY_HOME" "" "$(field "$TL_OUT" install_path)"

# ---------- the library is safe to source twice and under strict mode ----------
call -- bash -c 'source "$0"; source "$0"; sb_optimax_floor' "$LIB"
assert_eq "sourcing twice is harmless" "0.7.5" "$TL_OUT"

tl_results
