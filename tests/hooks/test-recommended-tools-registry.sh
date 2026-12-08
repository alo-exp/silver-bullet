#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=hooks/lib/recommended-tools-registry.sh
source "$REPO_ROOT/hooks/lib/recommended-tools-registry.sh"

PASS=0
FAIL=0
pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

echo "=== recommended-tools registry ==="

ids="$(sb_recommended_tool_ids | tr '\n' ' ')"
[[ "$ids" == "alumnium search_cli " ]] && pass "registry lists exactly alumnium and search_cli" || fail "registry lists exactly alumnium and search_cli (got: $ids)"
for gone in graphify agentmemory rtk context_mode leanctx; do
  [[ " $ids " != *" $gone "* ]] && pass "registry no longer lists $gone (Optimax owns it, or it was removed)" || fail "registry no longer lists $gone"
done

TEMPLATE="$REPO_ROOT/templates/silver-bullet.config.json.default"
for tool_id in alumnium search_cli; do
  if jq -e --arg id "$tool_id" '.recommended_tools[$id]' "$TEMPLATE" >/dev/null 2>&1; then
    pass "template defines recommended_tools.${tool_id}"
  else
    fail "template defines recommended_tools.${tool_id}"
  fi
done
[[ "$(jq -r '.recommended_tools | keys | join(" ")' "$TEMPLATE")" == "alumnium search_cli" ]] && pass "template defines no other recommended tool" || fail "template defines no other recommended tool"

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1
