#!/usr/bin/env bash
# Tests session-start recommended-tools consent injection (session start asks only for Alumnium)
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
    "alumnium": {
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
  (cd "$TMP" && export SILVER_BULLET_SESSION_SOURCE=startup SILVER_BULLET_RUNTIME=claude SILVER_BULLET_UPDATE_CHECK_DISABLED=1 CLAUDE_PLUGIN_ROOT="$REPO_ROOT" \
    && printf '{"source":"startup"}' | bash "$SESSION" 2>/dev/null)
}

extract_ctx() {
  jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null || true
}

echo "=== session-start recommended-tools tests ==="

write_consent null
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'CONSENT PENDING — alumnium' >/dev/null && pass "pending consent injects prompt" || fail "pending consent injects prompt"

write_consent false
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'alumnium opted out' >/dev/null && pass "disabled consent injects opted-out note" || fail "disabled consent injects opted-out note"

write_consent true
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
# R5-04: a project that merely recommends the tool gets a one-time notice, not an enforced gate
printf '%s' "$ctx" | grep 'CONSENT NEEDED' >/dev/null && pass "a project recommendation without user consent injects the consent notice" || fail "a project recommendation without user consent injects the consent notice"
printf '%s' "$ctx" | grep 'sb-consent.sh' >/dev/null && pass "the notice names the consent CLI" || fail "the notice names the consent CLI"
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'CONSENT NEEDED' >/dev/null && fail "the notice is shown once" || pass "the notice is shown once"

# With the user's own consent the suspension note shows, and an installed opt-in asks nothing
# shellcheck source=../lib/consent-helpers.sh
source "$REPO_ROOT/tests/lib/consent-helpers.sh"
sb_test_consent_sandbox
sb_test_consent_grant alumnium enforce
write_consent true true
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep 'enforcement suspended' >/dev/null && pass "suspended opt-in injects suspension note" || fail "suspended opt-in injects suspension note"
write_consent true false
out="$(run_session)"
ctx="$(printf '%s' "$out" | extract_ctx)"
printf '%s' "$ctx" | grep -E 'CONSENT (PENDING|NEEDED)|enforcement suspended' >/dev/null && fail "granted, installed opt-in asks nothing" || pass "granted, installed opt-in asks nothing"
unset XDG_CONFIG_HOME

# Fresh init template always defaults enabled_by_user to null (pending), and lists only SB's own tools
for tool in alumnium search_cli; do
  template_null="$(jq -r --arg t "$tool" '.recommended_tools[$t].enabled_by_user' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
  [[ "$template_null" == "null" ]] && pass "fresh init template defaults $tool to null pending" || fail "fresh init template defaults $tool to null pending"
done
for tool in graphify agentmemory rtk context_mode leanctx; do
  [[ "$(jq -r --arg t "$tool" '.recommended_tools | has($t)' "$REPO_ROOT/templates/silver-bullet.config.json.default")" == false ]] &&
    pass "the template has no $tool entry" || fail "the template has no $tool entry"
done

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1
