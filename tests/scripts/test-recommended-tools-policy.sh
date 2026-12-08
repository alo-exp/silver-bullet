#!/usr/bin/env bash
# Policy contract tests for recommended-tools opt-in decisions
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PASS=0
FAIL=0

pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

assert_grep() {
  local label="$1" file="$2" pattern="$3"
  if grep -qF -- "$pattern" "$file" 2>/dev/null; then
    pass "$label"
  else
    fail "$label — expected [$pattern] in $file"
  fi
}

echo "=== recommended-tools policy contract tests ==="
TEMPLATE="$REPO_ROOT/templates/silver-bullet.config.json.default"
INIT="$REPO_ROOT/skills/silver-init/SKILL.md"
UPDATE="$REPO_ROOT/skills/silver-update/SKILL.md"

assert_absent() {
  local label="$1" path="$2"
  [[ ! -e "$path" ]] && pass "$label" || fail "$label — $path still exists"
}

# The template ships the opt-in tools Silver Bullet still owns, pending (consent is the user's)
[[ "$(jq -r '.recommended_tools | keys | join(" ")' "$TEMPLATE")" == "alumnium search_cli" ]] \
  && pass "template lists only alumnium and search_cli" || fail "template lists only alumnium and search_cli"
for t in alumnium search_cli; do
  [[ "$(jq -r --arg t "$t" '.recommended_tools[$t].enabled_by_user' "$TEMPLATE")" == "null" ]] \
    && pass "template $t enabled_by_user is null" || fail "template $t enabled_by_user is null"
  [[ "$(jq -r --arg t "$t" '.recommended_tools[$t].enforcement_suspended' "$TEMPLATE")" == "false" ]] \
    && pass "template $t enforcement_suspended defaults false" || fail "template $t enforcement_suspended defaults false"
done
jq -e '.recommended_tools.alumnium.platform_install_commands | has("cursor") | not' "$TEMPLATE" >/dev/null \
  && pass "template has no Cursor platform install" || fail "template has no Cursor platform install"
jq -e 'has("optimization_profiles") | not' "$TEMPLATE" >/dev/null \
  && pass "template has no five-tool optimization profile" || fail "template has no five-tool optimization profile"

# /sb:init and /sb:update reconcile only Alumnium and search-cli, through the user's consent
assert_grep "silver-init names the tools SB still manages" "$INIT" "The opt-in tools Silver Bullet still manages are Alumnium and search-cli"
assert_grep "silver-init records consent with the user" "$INIT" "scripts/sb-consent.sh"
assert_grep "silver-init delegates to the reconciler" "$INIT" "scripts/reconcile-recommended-tools.sh"
assert_grep "silver-init host detection" "$INIT" "hooks/lib/runtime-paths.sh"
assert_grep "silver-init leaves enabled_by_user null" "$INIT" 'Leave `recommended_tools.<tool>.enabled_by_user` as the template has it (`null`)'
assert_grep "silver-update reconciles Alumnium and search-cli" "$UPDATE" "Alumnium and search-cli; consented tools only"
assert_grep "silver-update points at the RTK and Context Mode cleanup" "$UPDATE" "scripts/cleanup-legacy-stack.sh"
assert_grep "silver-update names Optimax's retire command" "$UPDATE" "stack.py retire"
for f in "$INIT" "$UPDATE"; do
  if grep -qE 'sb-optimize-stack|install-leanctx-sb|enable-rtk-context-mode|### 1\.1b agentmemory|### 1\.1e RTK|### 1\.1f Context Mode|### 1\.1g LeanCTX' "$f"; then
    fail "${f#"$REPO_ROOT"/} no longer runs the removed stack setup"
  else
    pass "${f#"$REPO_ROOT"/} no longer runs the removed stack setup"
  fi
done

# Docs: Alumnium stays, the removed tools' guides are gone
assert_grep "ALUMNIUM.md exists" "$REPO_ROOT/docs/ALUMNIUM.md" "alumnium.ai"
for d in RTK CONTEXT-MODE LEANCTX GRAPHIFY AGENTMEMORY FIVE-TOOL-STACK; do
  assert_absent "docs/$d.md removed" "$REPO_ROOT/docs/$d.md"
done
for f in "$REPO_ROOT/templates/silver-bullet.md.base" "$REPO_ROOT/silver-bullet.md"; do
  if grep -qE '### 2g-ii\. Token Compression|Five-Tool Parallel Routing' "$f"; then
    fail "${f#"$REPO_ROOT"/} has no token-compression or five-tool routing section"
  else
    pass "${f#"$REPO_ROOT"/} has no token-compression or five-tool routing section"
  fi
done

# The built-in tables: one Alumnium platform line per host, from the plugin, never the project file
# shellcheck source=../../hooks/lib/recommended-tools.sh
# shellcheck disable=SC1091
source "$REPO_ROOT/hooks/lib/recommended-tools.sh"
for h in claude codex; do
  n="$(sb_recommended_tool_platform_install_commands "$TEMPLATE" alumnium "$h" | sed '/^$/d' | wc -l | tr -d ' ')"
  [[ "$n" -eq 1 ]] && pass "alumnium emits one $h platform install line" || fail "alumnium emits one $h platform install line (got $n)"
done

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1
