#!/usr/bin/env bash
# Behavioural guard for `producer | grep -q` under pipefail.
#
# grep -q exits at the first match; a producer that is still writing gets SIGPIPE (or EPIPE)
# and, under `set -o pipefail`, the pipeline reports "no match" even
# though it matched. The UAT gate below reads a large UAT file; it must read the producer
# through `grep ... < <(producer)` instead.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

# --- uat-gate.sh:74/81 (grep | grep -qv on a large UAT file) ---
uat_case() { # <result> <rows>
  local proj="$TL_TMP/uat-$1"; mkdir -p "$proj/.planning"
  printf '{"sb_initiated": true}\n' >"$proj/.silver-bullet.json"
  printf '# Silver Bullet\n' >"$proj/silver-bullet.md"
  { printf 'spec-version: 1.0\n| ID | Criterion | Result |\n|----|----|----|\n'
    for ((i = 1; i <= 20000; i++)); do printf '| %d | criterion number %d | %s |\n' "$i" "$i" "$1"; done
  } >"$proj/.planning/UAT.md"
  (cd "$proj" && printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Skill","tool_input":{"skill":"silver-release"}}' |
    SILVER_BULLET_TEST_HOOK_ENFORCED=1 bash "$TL_REPO_ROOT/hooks/uat-gate.sh" 2>/dev/null)
}
assert_contains "uat-gate blocks a large UAT with FAIL rows" "$(uat_case FAIL)" "UAT GATE"
assert_contains "uat-gate blocks a large UAT with NOT-RUN rows" "$(uat_case NOT-RUN)" "UAT GATE"

tl_results
