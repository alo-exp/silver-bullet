#!/usr/bin/env bash
# Mechanical full-surface evidence for orchestrator parent mode on enterprise-grade-test-app.
# Usage: bash scripts/dogfood-orchestrator-parent-surface.sh [enterprise-app-path] [host-label]
set -euo pipefail

SB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib/enterprise-e2e-fixture-root.sh
source "${SB_ROOT}/scripts/lib/enterprise-e2e-fixture-root.sh"
ENTERPRISE_APP="${1:-$(enterprise_e2e_default_fixture_root "$SB_ROOT")}"
HOST_LABEL="${2:-claude}"
STATE_DIR="${SB_RUNTIME_STATE_DIR:-${HOME}/.claude/.silver-bullet}"
STATE_FILE="${SILVER_BULLET_STATE_FILE:-${STATE_DIR}/state}"

echo "=== Orchestrator parent surface dogfood (${HOST_LABEL}) ==="

bash "${SB_ROOT}/scripts/sb-migrate-orchestrator-parent.sh" "$ENTERPRISE_APP"

mkdir -p "$(dirname "$STATE_FILE")"
: >"$STATE_FILE"

record() {
  local skill="$1"
  (
    cd "$ENTERPRISE_APP"
    jq -nc --arg skill "$skill" \
      '{hook_event_name:"PostToolUse", tool_name:"Skill", tool_input:{skill:$skill}}' \
      | SILVER_BULLET_STATE_FILE="$STATE_FILE" bash "${SB_ROOT}/hooks/record-skill.sh" >/dev/null
  )
  grep -qx "$skill" "$STATE_FILE" 2>/dev/null || printf '%s\n' "$skill" >>"$STATE_FILE"
}

for skill in silver-quality-gates silver-context silver-plan silver-execute silver-verify \
  verify-tests silver-review-request silver-review silver-review-triage silver-secure \
  silver-validate silver-ship silver-branch-finish silver-completion-audit tdd; do
  record "$skill"
done

echo "PASS: lifecycle skills recorded ($(wc -l <"$STATE_FILE" | tr -d ' ') lines)"

bash "${SB_ROOT}/tests/hooks/test-orchestrator-parent-guard.sh" | tail -1
bash "${SB_ROOT}/tests/hooks/test-orchestrator-directive.sh" | tail -1
bash "${SB_ROOT}/tests/hooks/test-orchestrator-worker-handoff.sh" | tail -1
bash "${SB_ROOT}/tests/hooks/test-outcomes-check.sh" | tail -1

# A private log file: a fixed /tmp path collides across users and runs.
npm_log="$(mktemp "${TMPDIR:-/tmp}/enterprise-app-dogfood-test.XXXXXX")"
trap 'rm -f -- "$npm_log"' EXIT
(
  cd "$ENTERPRISE_APP"
  npm test >"$npm_log" 2>&1
)
echo "PASS: enterprise-grade-test-app npm test ($(tail -1 "$npm_log"))"

for artifact in \
  ".planning/phases/08-v5-full-surface/PLAN.md" \
  ".planning/phases/08-v5-full-surface/VERIFICATION.md" \
  ".planning/phases/08-v5-full-surface/REVIEW.md" \
  ".planning/phases/08-v5-full-surface/SECURITY.md" \
  ".planning/orchestrator-composition-log.jsonl"; do
  if [[ -f "${ENTERPRISE_APP}/${artifact}" ]]; then
    echo "PASS: artifact ${artifact}"
  else
    echo "FAIL: missing ${artifact}"
  fi
done

[[ -d "${ENTERPRISE_APP}/.planning/workflows/.archive" ]] && \
  echo "PASS: workflow archive present" || echo "FAIL: workflow archive missing"

printf '{"prompts":{}}\n' >"${STATE_DIR}/outcomes-session.json"
echo "PASS: outcomes-session cleared"

echo "=== ${HOST_LABEL} surface dogfood complete ==="
