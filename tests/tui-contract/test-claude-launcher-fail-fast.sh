#!/usr/bin/env bash
# PTY test of the real Claude launcher (scripts/claude-interactive-invoke.expect) against a fake
# claude: a session that rejects /sb, and one that never shows a prompt, both end with a clear
# harness ERROR and exit 1 (no Tcl error, no wait for the quiet timeout).
set -euo pipefail
# shellcheck source=tests/lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

LAUNCHER="${TL_REPO_ROOT}/scripts/claude-interactive-invoke.expect"
if ! command -v expect >/dev/null 2>&1; then
  tl_fail "expect not installed (required for tui-contract)"
  tl_results
  exit 1
fi

W="$TL_TMP/work"; mkdir -p "$W"
printf '/sb add order validation' >"$TL_TMP/prompt"

# launch BODY READY_TIMEOUT: run the launcher against a fake claude whose script body is BODY.
launch() {
  printf '#!/usr/bin/env bash\n%s\n' "$1" >"$TL_TMP/claude"
  chmod +x "$TL_TMP/claude"
  local start=$SECONDS
  tl_run timeout 60 env RTK_DISABLED=1 CLAUDE_BIN="$TL_TMP/claude" CLAUDE_WORK_DIR="$W" \
    CLAUDE_PROMPT_FILE="$TL_TMP/prompt" CLAUDE_INTERACTIVE_TIMEOUT=30 CLAUDE_INTERACTIVE_READY_TIMEOUT="$2" \
    CLAUDE_INTERACTIVE_QUIET_TIMEOUT=30 bash -c 'cd "$1" && expect "$2"' _ "$W" "$LAUNCHER"
  ELAPSED=$((SECONDS - start))
}

launch 'echo "Unknown command: /sb"; sleep 25' 20
assert_eq "unknown /sb: exit 1" "1" "$TL_STATUS"
assert_contains "unknown /sb: names the missing plugin" "$TL_ERR$TL_OUT" "Silver Bullet is not installed or not enabled in this Claude config dir"
assert_eq "unknown /sb: fails well before the ready timeout" "yes" "$([[ $ELAPSED -lt 12 ]] && echo yes || echo "no (${ELAPSED}s)")"

launch 'echo "Unknown slash command: /sb:init"; sleep 25' 20
assert_contains "unknown slash /sb:init: same fail-fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed or not enabled"

# Before the submit nothing is model output: the words are Claude's answer whatever a status bar shows.
launch 'echo "status 0 tokens"; echo "Unknown command: /sb"; sleep 25' 20
assert_contains "0-token status bar, same read: fails fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"
launch 'echo "status 0 tokens"; sleep 1; echo "Unknown command: /sb"; sleep 25' 20
assert_contains "0-token status bar, earlier read: fails fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"
launch 'echo "resumed 10 tokens"; echo "Unknown command: /sb"; sleep 25' 20
assert_contains "non-zero status bar, same read: fails fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"
launch 'echo "Context 1.2k tokens"; sleep 1; echo "Unknown command: /sb"; sleep 25' 20
assert_contains "non-zero status bar, earlier read: fails fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"

# After the submit (the fake shows the input line and reads up to the prompt): Claude's answer still fails fast,
# also behind a count the status bar showed before the submit; model output quoting the words does not.
SUBMIT='echo "❯ "; while read -r x; do [[ $x == *order* ]] && break; done; sleep 1'
launch "echo \"resumed 10 tokens\"; $SUBMIT; echo \"Unknown command: /sb\"; sleep 25" 20
assert_contains "after the submit, Claude's answer fails fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"
launch "$SUBMIT; echo \"Thinking 42 tokens\"; sleep 2; echo \"the doc says Unknown command: /sb is shown\"; sleep 1" 20
assert_not_contains "after the submit, model output quoting the words (earlier read): no fail-fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"
launch "$SUBMIT; echo \"Thinking 42 tokens\"; echo \"the doc says Unknown command: /sb is shown\"; sleep 1" 20
assert_not_contains "after the submit, model output quoting the words (same read): no fail-fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"
launch 'echo "Unknown command: /sbx"; sleep 25' 3
assert_not_contains "a longer command name: no fail-fast" "$TL_ERR$TL_OUT" "Silver Bullet is not installed"

launch 'sleep 25' 3
assert_eq "silent session: exit 1" "1" "$TL_STATUS"
assert_contains "silent session: harness ready-timeout message" "$TL_ERR$TL_OUT" "timed out waiting for Claude prompt to become ready"
assert_not_contains "silent session: no Tcl error" "$TL_ERR$TL_OUT" "no such variable"

tl_results
