#!/usr/bin/env bash
# Tests for hooks/record-token-compression-usage.sh
set -euo pipefail
# The opt-in gates act only on the user's own consent, never on .silver-bullet.json alone.
# shellcheck source=../lib/consent-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/consent-helpers.sh"
sb_test_consent_grant_all

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ORIG_HOME="${HOME:-}"
ORIG_RTK_HOME="${RTK_HOME:-}"
ORIG_XDG_STATE_HOME="${XDG_STATE_HOME:-}"
SB_TEST_HOME_ROOT="$(mktemp -d)"
export HOME="$SB_TEST_HOME_ROOT"
export RTK_HOME="$SB_TEST_HOME_ROOT/.rtk"
export XDG_STATE_HOME="$SB_TEST_HOME_ROOT/.local/state"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1

RECORD_HOOK="$REPO_ROOT/hooks/record-token-compression-usage.sh"
CONFIG_TEMPLATE="$REPO_ROOT/plugins/silver-bullet/templates/silver-bullet.config.json.default"
CURRENT_CONFIG_VERSION="$(jq -r '.config_version' "$CONFIG_TEMPLATE")"
PASS=0
FAIL=0

SB_TEST_DIR="${SB_RUNTIME_STATE_DIR}"
mkdir -p "$SB_TEST_DIR"
TEST_RUN_ID="$$"
TMPDIR_TEST=""
RTK_STATE=""

cleanup_all() {
  [[ -n "${TMPDIR_TEST:-}" ]] && rm -rf "$TMPDIR_TEST"
  [[ -n "${TEST_RUN_ID:-}" ]] && rm -rf "${SB_TEST_DIR}/t${TEST_RUN_ID}-rtk-usage"
  rm -rf "$SB_TEST_HOME_ROOT"
  if [[ -n "$ORIG_HOME" ]]; then export HOME="$ORIG_HOME"; else unset HOME; fi
  if [[ -n "$ORIG_RTK_HOME" ]]; then export RTK_HOME="$ORIG_RTK_HOME"; else unset RTK_HOME; fi
  if [[ -n "$ORIG_XDG_STATE_HOME" ]]; then export XDG_STATE_HOME="$ORIG_XDG_STATE_HOME"; else unset XDG_STATE_HOME; fi
}
trap cleanup_all EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

setup() {
  if [[ -n "$TMPDIR_TEST" ]]; then
    rm -rf "$TMPDIR_TEST"
  fi
  TMPDIR_TEST="$(mktemp -d)"
  export HOME="$SB_TEST_HOME_ROOT"
  export RTK_HOME="$SB_TEST_HOME_ROOT/.rtk"
  export XDG_STATE_HOME="$SB_TEST_HOME_ROOT/.local/state"
  RTK_STATE="${SB_TEST_DIR}/t${TEST_RUN_ID}-rtk-usage"
  rm -f "$RTK_STATE"
  cat >"$TMPDIR_TEST/silver-bullet.md" <<'EOF'
# Silver Bullet
EOF
  cat >"$TMPDIR_TEST/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "project": { "active_workflow": "full-dev-cycle" },
  "recommended_tools": {
    "rtk": {
      "enabled_by_user": true,
      "install_status": "installed",
      "usage_state_file": "${RTK_STATE}"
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

echo "=== record-token-compression-usage.sh tests ==="

setup
run_bash_hook 'rtk gain --help' 0
if [[ -f "$RTK_STATE" ]] && grep -qE '^[0-9]+$' "$RTK_STATE"; then
  pass "records epoch on successful rtk CLI usage"
else
  fail "records epoch on successful rtk CLI usage"
fi

setup
run_bash_hook 'rtk gain --help' 1
if [[ ! -f "$RTK_STATE" ]]; then
  pass "does not record on non-zero exit"
else
  fail "does not record on non-zero exit"
fi

setup
run_bash_hook 'git status' 0
if [[ ! -f "$RTK_STATE" ]]; then
  pass "ignores non-rtk commands"
else
  fail "ignores non-rtk commands"
fi

setup
cat >"$TMPDIR_TEST/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": { "rtk": { "enabled_by_user": false } }
}
EOF
run_bash_hook 'rtk gain --help' 0
if [[ ! -f "$RTK_STATE" ]]; then
  pass "enabled_by_user false skips recording"
else
  fail "enabled_by_user false skips recording"
fi

setup
cat >"$TMPDIR_TEST/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": {
    "rtk": {
      "enabled_by_user": true,
      "install_status": "pending",
      "usage_state_file": "${RTK_STATE}"
    }
  }
}
EOF
run_bash_hook 'rtk gain --help' 0
if [[ ! -f "$RTK_STATE" ]]; then
  pass "install_status not installed skips recording"
else
  fail "install_status not installed skips recording"
fi

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1
