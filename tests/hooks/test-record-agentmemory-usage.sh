#!/usr/bin/env bash
# Tests for hooks/record-agentmemory-usage.sh
set -euo pipefail
# The opt-in gates act only on the user's own consent, never on .silver-bullet.json alone.
# shellcheck source=../lib/consent-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/consent-helpers.sh"
sb_test_consent_grant_all

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RECORD_HOOK="$REPO_ROOT/hooks/record-agentmemory-usage.sh"
CURRENT_CONFIG_VERSION="$(jq -r '.config_version' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
PASS=0
FAIL=0

if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

SB_TEST_DIR="${SB_RUNTIME_STATE_DIR}"
mkdir -p "$SB_TEST_DIR"
TEST_RUN_ID="$$"

cleanup_all() {
  rm -rf "$TMPDIR_TEST" "${SB_TEST_DIR}/t${TEST_RUN_ID}-agentmemory-usage"
}
trap cleanup_all EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

setup() {
  TMPDIR_TEST="$(mktemp -d)"
  AM_STATE="${SB_TEST_DIR}/t${TEST_RUN_ID}-agentmemory-usage"
  rm -f "$AM_STATE"
  cat >"$TMPDIR_TEST/silver-bullet.md" <<'EOF'
# Silver Bullet
EOF
  cat >"$TMPDIR_TEST/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "project": { "active_workflow": "full-dev-cycle" },
  "recommended_tools": {
    "agentmemory": {
      "enabled_by_user": true,
      "usage_state_file": "${AM_STATE}"
    }
  },
  "state": { "state_file": "${SB_TEST_DIR}/state-${TEST_RUN_ID}" }
}
EOF
  git -C "$TMPDIR_TEST" init -q
  export SILVER_BULLET_PROJECT_ROOT="$TMPDIR_TEST"
  rm -f "${SB_RUNTIME_STATE_DIR}/project-root" 2>/dev/null || true
}

run_bash_hook() {
  local cmd="$1" exit_code="${2:-0}"
  local input
  input=$(jq -n --arg c "$cmd" --argjson ec "$exit_code" \
    '{hook_event_name:"PostToolUse", tool_name:"Bash", tool_input:{command:$c}, tool_response:{exit_code:$ec}}')
  # A file, not a pipe: a hook that exits on a pre-read guard (missing prelude/jq,
  # not an SB project, cert/trivial bypass) never reads stdin, so a piped printf
  # can die of SIGPIPE and pipefail would report 141.
  (cd "$TMPDIR_TEST" && printf '%s' "$input" > .hook-input.json && bash "$RECORD_HOOK" < .hook-input.json 2>/dev/null)
}

echo "=== record-agentmemory-usage.sh tests ==="

setup
run_bash_hook 'curl -s -X POST http://localhost:3111/agentmemory/smart-search -H "Content-Type: application/json" -d "{\"query\":\"test\"}"' 0
if [[ -f "$AM_STATE" ]] && grep -qE '^[0-9]+$' "$AM_STATE"; then
  pass "records epoch on successful smart-search"
else
  fail "records epoch on successful smart-search"
fi

setup
run_bash_hook 'curl -s -X POST http://localhost:3111/agentmemory/smart-search -d "{}"' 1
if [[ ! -f "$AM_STATE" ]]; then
  pass "does not record on non-zero exit"
else
  fail "does not record on non-zero exit"
fi

setup
run_bash_hook 'git status' 0
if [[ ! -f "$AM_STATE" ]]; then
  pass "ignores non-agentmemory commands"
else
  fail "ignores non-agentmemory commands"
fi

setup
cat >"$TMPDIR_TEST/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": { "agentmemory": { "enabled_by_user": false } }
}
EOF
run_bash_hook 'curl -s http://localhost:3111/agentmemory/smart-search' 0
if [[ ! -f "$AM_STATE" ]]; then
  pass "enabled_by_user false skips recording"
else
  fail "enabled_by_user false skips recording"
fi

# #276: an MCP retrieval clears the gate (recorded by record-recommended-mcp.sh)
RECORD_HOOK="$REPO_ROOT/hooks/record-recommended-mcp.sh"
setup
run_mcp_hook() {
  local input
  input=$(jq -n \
    '{hook_event_name:"PostToolUse", tool_name:"MCP", tool_input:{server:"user-agentmemory", toolName:"memory_smart_search", arguments:{query:"test"}}}')
  (cd "$TMPDIR_TEST" && printf '%s' "$input" > .hook-input.json && bash "$RECORD_HOOK" < .hook-input.json 2>/dev/null)
}
run_mcp_hook
if [[ -f "$AM_STATE" ]] && grep -qE '^[0-9]+$' "$AM_STATE"; then
  pass "records epoch on MCP memory_smart_search (#276)"
else
  fail "records epoch on MCP memory_smart_search (#276)"
fi

setup
input=$(jq -n '{hook_event_name:"PostToolUse", tool_name:"mcp__agentmemory__memory_recall", tool_input:{}}')
(cd "$TMPDIR_TEST" && printf '%s' "$input" > .hook-input.json && bash "$RECORD_HOOK" < .hook-input.json 2>/dev/null) || true
if [[ -f "$AM_STATE" ]] && grep -qE '^[0-9]+$' "$AM_STATE"; then
  pass "records epoch on mcp__agentmemory__memory_recall (#276)"
else
  fail "records epoch on mcp__agentmemory__memory_recall (#276)"
fi

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1

