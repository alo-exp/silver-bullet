#!/usr/bin/env bash
# The Optimax notice (hooks/lib/optimax-notice.sh, wired into hooks/session-start). On claude/codex,
# in an SB project, when Optimax is missing or below the floor, the startup context carries ONE short
# line, at most once per project per day; the host CLI is asked at most once per day (a cached answer
# is used otherwise); nothing blocks and nothing is written outside the runtime state dir.
#
# Part 1 drives the whole hook (wiring: sources, startup/clear only, context format). Part 2 calls the
# library directly (a hook run costs seconds; cache, marker and failure cases do not need one).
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
export SB_CLAUDE_BIN="$TL_BIN/claude" SB_CODEX_BIN="$TL_BIN/codex" FAKE_LOG="$HOSTLOG" FAKE_LIST_FILE="$LISTS/claude-none.json"

mkproj() {  # mkproj <dir>
  mkdir -p "$1"
  printf '{"config_version":"1","sb_initiated":true,"skills":{"required_planning":["silver-quality-gates"]}}\n' >"$1/.silver-bullet.json"
  printf '# SB\n' >"$1/silver-bullet.md"
  git -C "$1" init -q 2>/dev/null
  git -C "$1" -c user.email=t@t -c user.name=T commit -q --allow-empty -m init
}
P1="$TL_TMP/p1"; P2="$TL_TMP/p2"
mkproj "$P1"; mkproj "$P2"

calls() { grep -c '^plugin list' "$HOSTLOG" 2>/dev/null || true; }
reset() { : >"$HOSTLOG"; rm -rf "$SB_RUNTIME_STATE_DIR"/optimax-*; }
age() { # age <file> <seconds>: rewrite the epoch of a cache or marker file as that many seconds ago
  local old=$(( $(date +%s) - $2 ))
  sed -i.bak "s/^[0-9]*/$old/" "$1"; rm -f "$1.bak"
}

# ---- Part 1: the hook -------------------------------------------------------------------------
# session <dir> <source> [VAR=val ...]: run the hook; CTX is its additionalContext
session() {
  local dir="$1" src="$2"; shift 2
  tl_run_stdin "{\"source\":\"$src\"}" bash -c 'cd "$1"; shift; exec env "$@"' _ "$dir" \
    SILVER_BULLET_UPDATE_CHECK_DISABLED=1 SILVER_BULLET_SESSION_SOURCE="$src" "$@" \
    bash "$TL_REPO_ROOT/hooks/session-start"
  CTX="$(jq -r '.hookSpecificOutput.additionalContext // ""' <<<"$TL_OUT" 2>/dev/null || true)"
}
notice_lines() { grep -c '^SB OPTIMAX' <<<"$CTX" || true; }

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
session "$P2" clear
assert_eq "another project is told once, on clear too" 1 "$(notice_lines)"
assert_eq "the cached answer is reused across projects" 1 "$(calls)"

reset
session "$P1" compact
assert_eq "compact never announces" 0 "$(notice_lines)"
session "$P1" resume
assert_eq "resume never announces" 0 "$(notice_lines)"
assert_eq "compact and resume never call the host CLI" 0 "$(calls)"

reset
session "$P1" startup SB_OPTIMAX_NOTICE_DISABLED=1
assert_eq "SB_OPTIMAX_NOTICE_DISABLED=1 silences the notice" 0 "$(notice_lines)"
assert_eq "SB_OPTIMAX_NOTICE_DISABLED=1 asks nothing" 0 "$(calls)"
assert_eq "the core context is still emitted" 1 "$([[ -n "$CTX" ]] && echo 1 || echo 0)"

mkdir -p "$TL_TMP/nonsb" && git -C "$TL_TMP/nonsb" init -q
reset
session "$TL_TMP/nonsb" startup
assert_eq "a non-SB project gets no notice" 0 "$(notice_lines)"
assert_eq "a non-SB project asks nothing" 0 "$(calls)"

reset
FAKE_LIST_FILE="$LISTS/codex-none.json" session "$P1" startup SILVER_BULLET_RUNTIME=codex
assert_eq "codex is told once" 1 "$(notice_lines)"
assert_contains "codex notice names the codex install command" "$CTX" "codex plugin marketplace add alo-labs/agent-plugins && codex plugin add optimax@alo-labs-codex"
assert_contains "codex notice names its stack skill" "$CTX" '$context-stack'
assert_file_exists "codex state stays in the codex state dir" "$HOME/.codex/.silver-bullet/optimax-detect-cache"

reset
plugin="$(tl_fake_plugin_root)"
tl_run_stdin '{"source":"startup"}' bash -c 'cd "$1"; shift; exec env "$@"' _ "$P1" \
  SILVER_BULLET_UPDATE_CHECK_DISABLED=1 bash "$plugin/hooks/session-start"
assert_eq "without the adapter the hook is silent about Optimax" 0 "$(grep -c 'SB OPTIMAX' <<<"$TL_OUT" || true)"
assert_eq "without the adapter nothing is asked of the host" 0 "$(calls)"

# a notice library that fails never costs the session its context
# shellcheck source=../lib/e-core-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/e-core-helpers.sh"
ec_stage_hooks "$TL_TMP/failing-notice" optimax-notice.sh
printf '%s\n' 'sb_optimax_notice_block() { return 1; }' 'sb_optimax_notice_delegates() { return 1; }' \
  >"$TL_TMP/failing-notice/hooks/lib/optimax-notice.sh"
reset
tl_run_stdin '{"source":"startup"}' bash -c 'cd "$1"; shift; exec env "$@"' _ "$P1" \
  SILVER_BULLET_UPDATE_CHECK_DISABLED=1 SILVER_BULLET_SESSION_SOURCE=startup bash "$TL_TMP/failing-notice/hooks/session-start"
CTX="$(jq -r '.hookSpecificOutput.additionalContext // ""' <<<"$TL_OUT" 2>/dev/null || true)"
assert_eq "a failing notice library still exits 0" 0 "$TL_STATUS"
assert_eq "a failing notice library adds no notice" 0 "$(notice_lines)"
assert_contains "a failing notice library keeps the core context" "$CTX" "Silver Bullet"

# with Optimax installed (fresh cache), session start stops asking for the tools Optimax owns
consent_for() { grep -c "^RECOMMENDED TOOL CONSENT PENDING — $1\$" <<<"$CTX" || true; }
reset
session "$P1" resume
assert_eq "without Optimax the graphify consent is still asked" 1 "$(consent_for graphify)"
printf '%s installed 0.7.5\n' "$(date +%s)" >"$CACHE"
for src in startup resume; do
  rm -f "$SB_RUNTIME_STATE_DIR"/optimax-notice-*
  session "$P1" "$src"
  for t in graphify agentmemory leanctx; do
    assert_eq "$src: Optimax installed: no $t consent question" 0 "$(consent_for "$t")"
  done
  assert_eq "$src: RTK is not Optimax's: its consent is still asked" 1 "$(consent_for rtk)"
  assert_eq "$src: Context Mode is not Optimax's: its consent is still asked" 1 "$(consent_for context_mode)"
done
age "$CACHE" 90000
session "$P1" resume
assert_eq "a stale Optimax cache does not suppress the graphify consent" 1 "$(consent_for graphify)"
printf '%s missing\n' "$(date +%s)" >"$CACHE"
session "$P1" resume
assert_eq "a missing Optimax does not suppress the graphify consent" 1 "$(consent_for graphify)"

# ---- Part 2: the library ----------------------------------------------------------------------
# shellcheck source=../../hooks/lib/optimax-notice.sh
source "$TL_REPO_ROOT/hooks/lib/optimax-notice.sh"
PLUGIN="$TL_REPO_ROOT"
# block [VAR=val ...]: the notice for P1 (stdout), the host CLI log in HOSTLOG
block() { env "$@" bash -c 'source "$1"; sb_optimax_notice_block "$2" "$3"' _ "$TL_REPO_ROOT/hooks/lib/optimax-notice.sh" "${BLOCK_PROJECT-$P1}" "${BLOCK_PLUGIN-$PLUGIN}"; }
n() { grep -c '^SB OPTIMAX' <<<"$1" || true; }
# lib <list-file> [VAR=val ...]: run block on one list
lib() { local list="$1"; shift; block FAKE_LIST_FILE="$list" "$@"; }

reset
out="$(lib "$LISTS/claude-ok.json")"
assert_eq "lib: an installed Optimax is silent" 0 "$(n "$out")"
assert_match "lib: installed is cached with its version" '^[0-9]+ installed 0\.7\.5$' "$(cat "$CACHE")"
assert_eq "lib: an installed Optimax writes no notice marker" 0 "$(ls "$SB_RUNTIME_STATE_DIR"/optimax-notice-* 2>/dev/null | wc -l | tr -d ' ')"

reset
out="$(lib "$LISTS/claude-old.json")"
assert_eq "lib: below the floor is announced" 1 "$(n "$out")"
assert_contains "lib: it names the installed version" "$out" "installed Optimax 0.7.4 is older than the minimum 0.7.5"
assert_contains "lib: it names the update command" "$out" "claude plugin marketplace update alo-labs && claude plugin update optimax@alo-labs"
assert_contains "lib: it names the stack skill" "$out" "/optimax:context-stack"
assert_contains "lib: it leaves the decision to the user" "$out" "ask the user"
out="$(lib "$LISTS/claude-old.json")"
assert_eq "lib: below the floor is announced once a day" 0 "$(n "$out")"
assert_eq "lib: the cached answer avoids a second host call" 1 "$(calls)"

# a day later: told again, and the host CLI is asked again
age "$CACHE" 90000
for f in "$SB_RUNTIME_STATE_DIR"/optimax-notice-*; do age "$f" 90000; done
out="$(lib "$LISTS/claude-old.json")"
assert_eq "lib: a day later the notice returns" 1 "$(n "$out")"
assert_eq "lib: a day later the host CLI is asked again" 2 "$(calls)"

# another project has its own marker but shares the cached answer
out="$(BLOCK_PROJECT="$P2" lib "$LISTS/claude-old.json")"
assert_eq "lib: another project is told once" 1 "$(n "$out")"
assert_eq "lib: the cached answer is shared by projects" 2 "$(calls)"
assert_eq "lib: one marker per project" 2 "$(ls "$SB_RUNTIME_STATE_DIR"/optimax-notice-* | wc -l | tr -d ' ')"

# a cached "installed" answer is trusted for a day, a cached "missing" answer too
reset
printf '%s installed 0.7.9\n' "$(date +%s)" >"$CACHE"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: a fresh cached installed answer wins over the host" 0 "$(n "$out")"
assert_eq "lib: and asks nothing" 0 "$(calls)"
printf '%s missing\n' "$(date +%s)" >"$CACHE"
out="$(lib "$LISTS/claude-ok.json")"
assert_eq "lib: a fresh cached missing answer is announced" 1 "$(n "$out")"
assert_eq "lib: without asking the host" 0 "$(calls)"
reset
printf '%s missing' "$(date +%s)" >"$CACHE"
out="$(lib "$LISTS/claude-ok.json")"
assert_eq "lib: a cache without a trailing newline is read" 1 "$(n "$out")"
assert_eq "lib: and still not refreshed" 0 "$(calls)"

# unknown: silent, re-checked after an hour rather than a day
reset
out="$(lib "$LISTS/claude-none.json" FAKE_RC=1)"
assert_eq "lib: an unknown state is silent" 0 "$(n "$out")"
assert_match "lib: unknown is cached" '^[0-9]+ unknown' "$(cat "$CACHE")"
out="$(lib "$LISTS/claude-none.json" FAKE_RC=1)"
assert_eq "lib: an unknown answer is cached for a while" 1 "$(calls)"
age "$CACHE" 4000
out="$(lib "$LISTS/claude-none.json" FAKE_RC=1)"
assert_eq "lib: an unknown answer is retried after an hour" 2 "$(calls)"
reset
out="$(lib "$LISTS/claude-none.json" SB_CLAUDE_BIN="$TL_TMP/no-such-claude")"
assert_eq "lib: an absent host CLI is silent" 0 "$(n "$out")"

# a hung host CLI cannot hold the session up
reset
start="$(date +%s)"
out="$(lib "$LISTS/claude-none.json" FAKE_SLEEP=20 SB_OPTIMAX_NOTICE_TIMEOUT=1)"
elapsed=$(( $(date +%s) - start ))
assert_eq "lib: a hung host CLI is cut off" 1 "$([[ "$elapsed" -lt 10 ]] && echo 1 || echo 0)"
assert_eq "lib: a hung host CLI gives no notice" 0 "$(n "$out")"
reset
out="$(lib "$LISTS/claude-none.json" SB_OPTIMAX_NOTICE_TIMEOUT=abc)"
assert_eq "lib: a non-numeric timeout falls back to the default" 1 "$(n "$out")"

# damaged state
reset
printf 'garbage\n' >"$CACHE"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: a damaged cache is re-detected" 1 "$(n "$out")"
reset
printf '%s bogus\n' "$(date +%s)" >"$CACHE"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: an unknown state word in the cache is re-detected" 1 "$(calls)"
reset
printf '%s missing\n' "$(( $(date +%s) + 99999 ))" >"$CACHE"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: a cache dated in the future is re-detected" 1 "$(calls)"
reset
mkdir "$CACHE"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: an unwritable cache is tolerated" 1 "$(n "$out")"
reset
tl_stub claude 'echo "{not json"'
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: an unreadable host answer is silent" 0 "$(n "$out")"
assert_match "lib: and cached as unknown" '^[0-9]+ unknown' "$(cat "$CACHE")"
tl_stub claude "$host_body"

# broken adapters in the plugin root
BAD="$TL_TMP/badplugin"
mkdir -p "$BAD/scripts/lib"
reset
printf 'this is ( not bash\n' >"$BAD/scripts/lib/optimax.sh"
out="$(BLOCK_PLUGIN="$BAD" lib "$LISTS/claude-none.json")"
assert_eq "lib: an adapter that cannot be sourced gives no notice" 0 "$(n "$out")"
reset
printf 'sb_optimax_detect() { echo garbage; return 3; }\n' >"$BAD/scripts/lib/optimax.sh"
out="$(BLOCK_PLUGIN="$BAD" lib "$LISTS/claude-none.json")"
assert_eq "lib: an adapter that fails gives no notice" 0 "$(n "$out")"
assert_match "lib: and is cached as unknown" '^[0-9]+ unknown' "$(cat "$CACHE")"
reset
printf 'sb_optimax_detect() { echo "not json at all"; }\n' >"$BAD/scripts/lib/optimax.sh"
out="$(BLOCK_PLUGIN="$BAD" lib "$LISTS/claude-none.json")"
assert_eq "lib: an adapter that prints no JSON gives no notice" 0 "$(n "$out")"
assert_match "lib: and is cached as unknown" '^[0-9]+ unknown' "$(cat "$CACHE")"
reset
printf 'sb_optimax_detect() { echo "{\\"state\\":\\"weird\\",\\"version\\":\\"\\$(touch %s/pwned)\\"}"; }\n' "$TL_TMP" >"$BAD/scripts/lib/optimax.sh"
out="$(BLOCK_PLUGIN="$BAD" lib "$LISTS/claude-none.json")"
assert_eq "lib: an unknown state word from the adapter is unknown" 0 "$(n "$out")"
assert_file_absent "lib: a hostile version string is never executed" "$TL_TMP/pwned"

# switches and scope
reset
out="$(lib "$LISTS/claude-none.json" SB_OPTIMAX_NOTICE_DISABLED=1)"
assert_eq "lib: SB_OPTIMAX_NOTICE_DISABLED=1 silences the notice" 0 "$(n "$out")"
reset
out="$(lib "$LISTS/claude-none.json" SB_RUNTIME_NAME=opencode SILVER_BULLET_RUNTIME=opencode)"
assert_eq "lib: other runtimes get no notice" 0 "$(n "$out")"
assert_eq "lib: other runtimes never call a host CLI" 0 "$(calls)"
assert_eq "lib: other runtimes stop before any detect (no cache is written)" 0 "$([[ -e "$CACHE" ]] && echo 1 || echo 0)"
out="$(lib "$LISTS/claude-none.json" SB_RUNTIME_STATE_DIR="$TL_TMP/no-such-dir")"
assert_eq "lib: without a state dir there is no notice" 0 "$(n "$out")"
out="$(BLOCK_PROJECT="" lib "$LISTS/claude-none.json")"
assert_eq "lib: without a project there is no notice" 0 "$(n "$out")"
out="$(PATH="$(tl_path_without jq)" lib "$LISTS/claude-none.json")"
assert_eq "lib: without jq there is no notice" 0 "$(n "$out")"
assert_eq "lib: without jq the host is not asked" 0 "$(calls)"

# state files are never written through symlinks (SEC-02)
reset
printf 'precious\n' >"$TL_TMP/target"
ln -s "$TL_TMP/target" "$CACHE"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: a symlinked cache is not written through" "precious" "$(cat "$TL_TMP/target")"
assert_eq "lib: a symlinked cache is detected afresh" 1 "$(n "$out")"
reset
out="$(lib "$LISTS/claude-none.json")"
marker="$(ls "$SB_RUNTIME_STATE_DIR"/optimax-notice-* | head -1)"
rm -f "$marker"; ln -s "$TL_TMP/target" "$marker"
out="$(lib "$LISTS/claude-none.json")"
assert_eq "lib: a symlinked marker is not written through" "precious" "$(cat "$TL_TMP/target")"

tl_results
