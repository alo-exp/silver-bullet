#!/usr/bin/env bash
# hooks/session-start: the Optimax notice. On claude/codex, in an SB project, when Optimax is missing
# or below the floor, the startup context carries ONE short line, at most once per project per day;
# the host CLI is asked at most once per day (a cached answer is used otherwise); nothing blocks.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

HOSTLOG="$TL_TMP/host.log"
LISTS="$TL_TMP/lists"
mkdir -p "$LISTS"
printf '%s\n' '[]' >"$LISTS/claude-none.json"
printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.5","enabled":true,"installPath":"/p"}]' >"$LISTS/claude-ok.json"
printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.4","enabled":true,"installPath":"/p"}]' >"$LISTS/claude-old.json"
printf '%s\n' '{"installed":[]}' >"$LISTS/codex-none.json"
host_body='
printf "%s\n" "$*" >>"$FAKE_LOG"
[[ -z "${FAKE_SLEEP:-}" ]] || sleep "$FAKE_SLEEP"
[[ "${FAKE_RC:-0}" == 0 ]] || exit "$FAKE_RC"
cat "$FAKE_LIST_FILE"'
tl_stub claude "$host_body"
tl_stub codex "$host_body"
CACHE="$SB_RUNTIME_STATE_DIR/optimax-detect-cache"
# the hook's prerequisite probe wants an installed Silver Bullet in the runtime's plugin cache
mkdir -p "$HOME/.claude/plugins/cache/alo-labs/silver-bullet/test" "$HOME/.codex/plugins/cache/alo-labs/silver-bullet/test"

mkproj() {  # mkproj <dir>
  mkdir -p "$1"
  printf '{"config_version":"1","sb_initiated":true,"skills":{"required_planning":["silver-quality-gates"]}}\n' >"$1/.silver-bullet.json"
  printf '# SB\n' >"$1/silver-bullet.md"
  git -C "$1" init -q 2>/dev/null
  git -C "$1" -c user.email=t@t -c user.name=T commit -q --allow-empty -m init
}
P1="$TL_TMP/p1"; P2="$TL_TMP/p2"
mkproj "$P1"; mkproj "$P2"

# session <dir> <source> [VAR=val ...]: run the hook; TL_OUT is its stdout, CTX the additionalContext
session() {
  local dir="$1" src="$2"; shift 2
  tl_run_stdin "{\"source\":\"$src\"}" bash -c 'cd "$1"; shift; exec env "$@"' _ "$dir" \
    SILVER_BULLET_UPDATE_CHECK_DISABLED=1 SILVER_BULLET_SESSION_SOURCE="$src" \
    SB_CLAUDE_BIN="$TL_BIN/claude" SB_CODEX_BIN="$TL_BIN/codex" FAKE_LOG="$HOSTLOG" FAKE_LIST_FILE="${LIST:-$LISTS/claude-none.json}" "$@" \
    bash "$TL_REPO_ROOT/hooks/session-start"
  CTX="$(jq -r '.hookSpecificOutput.additionalContext // ""' <<<"$TL_OUT" 2>/dev/null || true)"
}
calls() { grep -c '^plugin list' "$HOSTLOG" 2>/dev/null || true; }
notice_lines() { grep -c '^SB OPTIMAX' <<<"$CTX" || true; }
reset() { : >"$HOSTLOG"; rm -f "$SB_RUNTIME_STATE_DIR"/optimax-*; }
age() { # age <file> <seconds>: rewrite the epoch of a cache or marker file as that many seconds ago
  local now old; now="$(date +%s)"; old=$((now - $2))
  if [[ "$1" == "$CACHE" ]]; then sed -i.bak "s/^[0-9]*/$old/" "$1"; rm -f "$1.bak"; else printf '%s\n' "$old" >"$1"; fi
}

reset
session "$P1" startup
assert_eq "startup exits 0" 0 "$TL_STATUS"
assert_eq "a missing Optimax is announced once" 1 "$(notice_lines)"
assert_contains "the notice names the install command" "$CTX" "claude plugin marketplace add alo-labs/agent-plugins && claude plugin install optimax@alo-labs"
assert_contains "the notice names the stack skill" "$CTX" "/optimax:context-stack"
assert_contains "the notice leaves the decision to the user" "$CTX" "ask the user"
assert_contains "core rules are still injected" "$CTX" "Silver Bullet"
assert_eq "the host CLI was asked once" 1 "$(calls)"
assert_file_exists "the detect result is cached" "$CACHE"
assert_match "the cache holds epoch and state" '^[0-9]+ missing' "$(cat "$CACHE")"
line="$(grep '^SB OPTIMAX' <<<"$CTX")"
assert_eq "the notice is a single short line" 1 "$(wc -l <<<"$line" | tr -d ' ')"
assert_eq "the notice is short" 1 "$([[ ${#line} -lt 400 ]] && echo 1 || echo 0)"

session "$P1" startup
assert_eq "the same project is not told again the same day" 0 "$(notice_lines)"
assert_eq "no second host CLI call within the day" 1 "$(calls)"
session "$P1" clear
assert_eq "clear within the day is silent too" 0 "$(notice_lines)"
session "$P2" startup
assert_eq "another project is told once" 1 "$(notice_lines)"
assert_eq "the cached answer is reused across projects" 1 "$(calls)"

# a day later: told again, and the host CLI is asked again
age "$CACHE" 90000
for f in "$SB_RUNTIME_STATE_DIR"/optimax-notice-*; do age "$f" 90000; done
session "$P1" startup
assert_eq "a day later the notice returns" 1 "$(notice_lines)"
assert_eq "a day later the host CLI is asked again" 2 "$(calls)"

# only fresh sessions announce it
reset
session "$P1" compact
assert_eq "compact never announces" 0 "$(notice_lines)"
session "$P1" resume
assert_eq "resume never announces" 0 "$(notice_lines)"
assert_eq "compact and resume never call the host CLI" 0 "$(calls)"

# installed, below the floor
reset
LIST="$LISTS/claude-ok.json" session "$P1" startup
assert_eq "an installed Optimax is silent" 0 "$(notice_lines)"
assert_match "installed is cached" '^[0-9]+ installed' "$(cat "$CACHE")"
reset
LIST="$LISTS/claude-old.json" session "$P1" startup
assert_eq "an Optimax below the floor is announced" 1 "$(notice_lines)"
assert_contains "the notice says it is older than the minimum" "$CTX" "older than the minimum 0.7.5"
assert_contains "the notice names the update command" "$CTX" "claude plugin marketplace update alo-labs && claude plugin update optimax@alo-labs"

# unknown: silent, and re-checked after an hour rather than a day
reset
session "$P1" startup FAKE_RC=1
assert_eq "an unknown state is silent" 0 "$(notice_lines)"
assert_match "unknown is cached" '^[0-9]+ unknown' "$(cat "$CACHE")"
session "$P1" startup FAKE_RC=1
assert_eq "an unknown answer is cached for a while" 1 "$(calls)"
age "$CACHE" 4000
session "$P1" startup FAKE_RC=1
assert_eq "an unknown answer is retried after an hour" 2 "$(calls)"
reset
session "$P1" startup SB_CLAUDE_BIN="$TL_TMP/no-such-claude"
assert_eq "an absent host CLI is silent" 0 "$(notice_lines)"
assert_eq "the hook still emits its context" 1 "$([[ -n "$CTX" ]] && echo 1 || echo 0)"

# a hung host CLI cannot hold the session up (the cost is measured against a session that asks nothing)
reset
start="$(date +%s)"; session "$P2" startup SB_OPTIMAX_NOTICE_DISABLED=1; base=$(( $(date +%s) - start ))
reset
start="$(date +%s)"
session "$P1" startup FAKE_SLEEP=20 SB_OPTIMAX_NOTICE_TIMEOUT=1
elapsed=$(( $(date +%s) - start ))
assert_eq "a hung host CLI is cut off" 1 "$([[ $((elapsed - base)) -lt 10 ]] && echo 1 || echo 0)"
assert_eq "a hung host CLI gives no notice" 0 "$(notice_lines)"
assert_eq "a hung host CLI still gives the core context" 1 "$([[ -n "$CTX" ]] && echo 1 || echo 0)"

# a damaged cache is ignored
reset
printf 'garbage\n' >"$CACHE"
session "$P1" startup
assert_eq "a damaged cache is re-detected" 1 "$(notice_lines)"
reset
printf '%s bogus\n' "$(date +%s)" >"$CACHE"
session "$P1" startup
assert_eq "an unknown state word in the cache is re-detected" 1 "$(calls)"

# switches and scope
reset
session "$P1" startup SB_OPTIMAX_NOTICE_DISABLED=1
assert_eq "SB_OPTIMAX_NOTICE_DISABLED=1 silences the notice" 0 "$(notice_lines)"
assert_eq "SB_OPTIMAX_NOTICE_DISABLED=1 asks nothing" 0 "$(calls)"
reset
session "$P1" startup SILVER_BULLET_RUNTIME=opencode
assert_eq "other runtimes get no notice" 0 "$(notice_lines)"
assert_eq "other runtimes never call a host CLI" 0 "$(calls)"
mkdir -p "$TL_TMP/nonsb" && git -C "$TL_TMP/nonsb" init -q
reset
session "$TL_TMP/nonsb" startup
assert_eq "a non-SB project gets no notice" 0 "$(notice_lines)"
assert_eq "a non-SB project asks nothing" 0 "$(calls)"

# codex
reset
mkdir -p "$HOME/.codex/.silver-bullet"
CODEX_STATE="$HOME/.codex/.silver-bullet"
LIST="$LISTS/codex-none.json" session "$P1" startup SILVER_BULLET_RUNTIME=codex
assert_eq "codex is told once" 1 "$(notice_lines)"
assert_contains "codex notice names the codex install command" "$CTX" "codex plugin marketplace add alo-labs/agent-plugins && codex plugin add optimax@alo-labs-codex"
assert_contains "codex notice names its stack skill" "$CTX" '$context-stack'
assert_file_exists "codex state stays in the codex state dir" "$CODEX_STATE/optimax-detect-cache"

# state files are never written through symlinks (SEC-02)
reset
printf 'precious\n' >"$TL_TMP/target"
ln -s "$TL_TMP/target" "$CACHE"
session "$P1" startup
assert_eq "a symlinked cache is not written through" "precious" "$(cat "$TL_TMP/target")"
assert_eq "a symlinked cache is still detected afresh" 1 "$(notice_lines)"
reset
session "$P1" startup
marker="$(ls "$SB_RUNTIME_STATE_DIR"/optimax-notice-* | head -1)"
rm -f "$marker"; ln -s "$TL_TMP/target" "$marker"
session "$P1" startup
assert_eq "a symlinked marker is not written through" "precious" "$(cat "$TL_TMP/target")"

# no adapter in the plugin root: silent
reset
plugin="$(tl_fake_plugin_root)"
tl_run_stdin '{"source":"startup"}' bash -c 'cd "$1"; shift; exec env "$@"' _ "$P1" \
  SILVER_BULLET_UPDATE_CHECK_DISABLED=1 SB_CLAUDE_BIN="$TL_BIN/claude" FAKE_LOG="$HOSTLOG" FAKE_LIST_FILE="$LISTS/claude-none.json" \
  bash "$plugin/hooks/session-start"
assert_eq "without the adapter the hook is silent about Optimax" 0 "$(grep -c 'SB OPTIMAX' <<<"$TL_OUT" || true)"
assert_eq "without the adapter nothing is asked of the host" 0 "$(calls)"

tl_results
