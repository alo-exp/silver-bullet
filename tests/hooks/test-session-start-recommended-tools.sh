#!/usr/bin/env bash
# Tests session-start recommended-tools consent injection
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# Keep the fixture's state/cache roots aligned with the runtime used by
# run_session below. CI seeds Codex runtime variables globally, but this
# test intentionally exercises the Cursor SessionStart path.
export SILVER_BULLET_RUNTIME=claude
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SESSION="$REPO_ROOT/hooks/session-start"
CURRENT_CONFIG_VERSION="$(jq -r '.config_version' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
PASS=0
FAIL=0

if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Prerequisite probe requires plugin cache (see test-session-start.sh)
PLUGIN_CACHE_DIR="${SB_RUNTIME_HOME_ROOT}/plugins/cache"
mkdir -p "${PLUGIN_CACHE_DIR}/alo-labs/silver-bullet/test"
export SB_RUNTIME_PLUGIN_CACHE_ROOT="${PLUGIN_CACHE_DIR}"

TEST_RUN_ID="$$"
STATE_FILE="${SB_RUNTIME_STATE_DIR}/session-rt-test-state-${TEST_RUN_ID}"
TRIVIAL_FILE="${SB_RUNTIME_STATE_DIR}/session-rt-test-trivial-${TEST_RUN_ID}"

cat >"$TMP/silver-bullet.md" <<'EOF'
# SB
EOF

write_consent() {
  local val="$1"
  local suspended="${2:-false}"
  cat >"$TMP/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": {
    "graphify": {
      "enabled_by_user": ${val},
      "enforcement_suspended": ${suspended}
    }
  },
  "skills": { "required_planning": ["silver-quality-gates"] },
  "state": {
    "state_file": "${STATE_FILE}",
    "trivial_file": "${TRIVIAL_FILE}"
  }
}
EOF
}

run_session() {
  # A here-string, not a pipe: session-start only reads stdin when jq is present
  # (hooks/session-start:33), so a piped printf can die of SIGPIPE under pipefail.
  (cd "$TMP" && export SILVER_BULLET_SESSION_SOURCE=startup SILVER_BULLET_RUNTIME=claude SILVER_BULLET_UPDATE_CHECK_DISABLED=1 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    && bash "$SESSION" <<< '{"source":"startup"}' 2>/dev/null)
}

extract_ctx() {
  jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null || true
}

echo "=== session-start recommended-tools tests ==="

write_consent null
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'CONSENT PENDING' >/dev/null && pass "pending consent injects prompt" || fail "pending consent injects prompt"

write_consent false
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'opted out' >/dev/null && pass "disabled consent injects opted-out note" || fail "disabled consent injects opted-out note"

write_consent true
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
# R5-04: a project that merely recommends the tool gets a one-time notice, not an enforced gate
printf '%s' "$ctx" | grep 'CONSENT NEEDED' >/dev/null && pass "a project recommendation without user consent injects the consent notice" || fail "a project recommendation without user consent injects the consent notice"
printf '%s' "$ctx" | grep 'sb-consent.sh' >/dev/null && pass "the notice names the consent CLI" || fail "the notice names the consent CLI"
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'CONSENT NEEDED' >/dev/null && fail "the notice is shown once" || pass "the notice is shown once"


# With the user's own consent the suspension note shows
# shellcheck source=../lib/consent-helpers.sh
source "$REPO_ROOT/tests/lib/consent-helpers.sh"
sb_test_consent_sandbox
sb_test_consent_grant graphify enforce
write_consent true true
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'enforcement suspended' >/dev/null && pass "suspended opt-in injects suspension note" || fail "suspended opt-in injects suspension note"
unset XDG_CONFIG_HOME

# Fresh init template always defaults enabled_by_user to null (pending)
template_null="$(jq -r '.recommended_tools.graphify.enabled_by_user' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
[[ "$template_null" == "null" ]] && pass "fresh init template defaults graphify to null pending" || fail "fresh init template defaults graphify to null pending"

am_template_null="$(jq -r '.recommended_tools.agentmemory.enabled_by_user' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
[[ "$am_template_null" == "null" ]] && pass "fresh init template defaults agentmemory to null pending" || fail "fresh init template defaults agentmemory to null pending"

write_consent_agentmemory() {
  local val="$1"
  cat >"$TMP/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": {
    "graphify": { "enabled_by_user": false },
    "agentmemory": { "enabled_by_user": ${val} }
  },
  "skills": { "required_planning": ["silver-quality-gates"] },
  "state": {
    "state_file": "${STATE_FILE}",
    "trivial_file": "${TRIVIAL_FILE}"
  }
}
EOF
}

write_consent_agentmemory null
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'agentmemory' >/dev/null && pass "agentmemory pending consent injects prompt" || fail "agentmemory pending consent injects prompt"

rtk_template_null="$(jq -r '.recommended_tools.rtk.enabled_by_user' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
[[ "$rtk_template_null" == "null" ]] && pass "template rtk defaults null pending" || fail "template rtk defaults null pending"

cm_template_null="$(jq -r '.recommended_tools.context_mode.enabled_by_user' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
[[ "$cm_template_null" == "null" ]] && pass "template context_mode defaults null pending" || fail "template context_mode defaults null pending"

write_consent_rtk() {
  cat >"$TMP/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": {
    "graphify": { "enabled_by_user": false },
    "rtk": { "enabled_by_user": ${1} }
  },
  "skills": { "required_planning": ["silver-quality-gates"] },
  "state": {
    "state_file": "${STATE_FILE}",
    "trivial_file": "${TRIVIAL_FILE}"
  }
}
EOF
}

write_consent_rtk null
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep -i 'rtk' >/dev/null && pass "rtk pending consent injects prompt" || fail "rtk pending consent injects prompt"

# Phase B: verification-only drift block (no repair)
write_consent true
cat >"$TMP/.silver-bullet.json" <<EOF
{
  "config_version": "${CURRENT_CONFIG_VERSION}",
  "sb_initiated": true,
  "recommended_tools": {
    "graphify": { "enabled_by_user": true, "enforcement_suspended": false },
    "agentmemory": { "enabled_by_user": false },
    "rtk": { "enabled_by_user": false },
    "context_mode": { "enabled_by_user": false },
    "leanctx": { "enabled_by_user": false }
  },
  "skills": { "required_planning": ["silver-quality-gates"] },
  "state": {
    "state_file": "${STATE_FILE}",
    "trivial_file": "${TRIVIAL_FILE}"
  }
}
EOF
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'verification only' >/dev/null && pass "session-start injects verification-only header" || fail "session-start injects verification-only header"

# Section 3: heartbeat writes on compact/resume (60s cadence enforced in rt_heartbeat_write)
write_consent true
git -C "$TMP" init -q 2>/dev/null || true
export SB_RUNTIME_STATE_DIR="${TMP}/.silver-bullet"
export SB_RUNTIME_PRESERVE_STATE_DIR=1
mkdir -p "$SB_RUNTIME_STATE_DIR"
out="$(cd "$TMP" && export SB_RUNTIME_STATE_DIR SB_RUNTIME_PRESERVE_STATE_DIR \
  SILVER_BULLET_SESSION_SOURCE=compact SILVER_BULLET_RUNTIME=claude CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
  && bash "$SESSION" <<< '{"source":"compact"}' 2>/dev/null)"
hb_file=""
hb_file="$(find "$SB_RUNTIME_STATE_DIR/recommended-tools/heartbeats" -name '*.json' -type f 2>/dev/null | head -1 || true)"
if [[ -n "$hb_file" ]]; then
  pass "session-start compact writes heartbeat"
else
  fail "session-start compact writes heartbeat"
fi

# Heartbeat session_id must match sb-<session-start-time> (written before rt_heartbeat_write)
session_epoch="$(cat "${SB_RUNTIME_STATE_DIR}/session-start-time" 2>/dev/null || true)"
expected_sid="sb-${session_epoch}"
if [[ -n "$hb_file" && -n "$session_epoch" ]]; then
  actual_sid="$(jq -r '.session_id // ""' "$hb_file" 2>/dev/null || true)"
  if [[ "$actual_sid" == "$expected_sid" ]]; then
    pass "heartbeat session_id matches session-start-time id"
  else
    fail "heartbeat session_id matches session-start-time id (got ${actual_sid:-<empty>}, want ${expected_sid})"
  fi
else
  fail "heartbeat session_id matches session-start-time id (missing heartbeat or session-start-time)"
fi
unset SB_RUNTIME_PRESERVE_STATE_DIR

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1
