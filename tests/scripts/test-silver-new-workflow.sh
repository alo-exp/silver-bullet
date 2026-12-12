#!/usr/bin/env bash
# Structural tests for /sb:new-workflow meta workflow catalog registration.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_ROOT"
PASS=0 FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1" >&2; FAIL=$((FAIL + 1)); }

[[ -f skills/silver-new-workflow/SKILL.md ]] && pass "skill" || fail "missing skill"
grep -q 'sb:new-workflow' skills/silver/SKILL.md && pass "router" || fail "router"
grep -q 'Default target repo' skills/silver-new-workflow/SKILL.md && pass "default repo" || fail "default repo"
jq -e '.workflows[] | select(.id == "WF-SILVER-NEW-WORKFLOW")' docs/apo-catalog.json >/dev/null && pass "catalog WF" || fail "catalog WF"
bash scripts/validate-workflow-authoring.sh --slug new-workflow && pass "validate helper" || fail "validate helper"
# /sb:new-workflow has no review-fix ladder step: not in the skill, the catalog or the queue.
grep -Eqi 'review-fix-ladder|\bRFL\b|ladder' skills/silver-new-workflow/SKILL.md && fail "skill still mentions a ladder" || pass "skill has no ladder step"
jq -e '.workflows[] | select(.id == "WF-SILVER-NEW-WORKFLOW") | .enforcement_queue | index("silver-review-fix-ladder") == null' docs/apo-catalog.json >/dev/null && pass "catalog queue has no ladder" || fail "catalog queue still has silver-review-fix-ladder"
jq -e '[.workflows[] | select(.id == "WF-SILVER-NEW-WORKFLOW") | .composition_tree[] | select(.ref == "AF-REVIEW-TRIAGE")] | length == 0' docs/apo-catalog.json >/dev/null && pass "catalog flows have no review triage" || fail "catalog flows still include AF-REVIEW-TRIAGE"
echo "Results: PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]]
