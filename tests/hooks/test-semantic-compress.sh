#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1
PASS=0; FAIL=0

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if grep -q "$needle" <<<"$haystack"; then echo "PASS: $desc"; (( PASS++ )) || true
  else echo "FAIL: $desc — looking for: [$needle]"; (( FAIL++ )) || true; fi
}

assert_json_key() {
  local desc="$1" key="$2" output="$3"
  if printf '%s' "$output" | jq -e "$key" > /dev/null 2>&1; then echo "PASS: $desc"; (( PASS++ )) || true
  else echo "FAIL: $desc — key $key not found"; (( FAIL++ )) || true; fi
}

assert_neq() {
  local desc="$1" a="$2" b="$3"
  if [[ "$a" != "$b" ]]; then echo "PASS: $desc"; (( PASS++ )) || true
  else echo "FAIL: $desc — values are identical when they should differ"; (( FAIL++ )) || true; fi
}

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then echo "PASS: $desc"; (( PASS++ )) || true
  else echo "FAIL: $desc"; echo "  expected: [$expected]"; echo "  actual:   [$actual]"; (( FAIL++ )) || true; fi
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$SCRIPT_DIR/hooks/semantic-compress.sh"
TMP=$(mktemp -d)
_saved_project_root_cache=""
if [[ -n "${SB_RUNTIME_STATE_DIR:-}" && -f "${SB_RUNTIME_STATE_DIR}/project-root" ]]; then
  _saved_project_root_cache="$(cat "${SB_RUNTIME_STATE_DIR}/project-root" 2>/dev/null || true)"
  rm -f "${SB_RUNTIME_STATE_DIR}/project-root"
fi
cleanup() {
  rm -rf "$TMP"
  if [[ -n "${_saved_project_root_cache:-}" && -n "${SB_RUNTIME_STATE_DIR:-}" ]]; then
    printf '%s\n' "$_saved_project_root_cache" > "${SB_RUNTIME_STATE_DIR}/project-root" 2>/dev/null || true
  fi
}
trap cleanup EXIT
export SILVER_BULLET_PROJECT_ROOT="$TMP"

# Setup fake project
mkdir -p "$TMP/src" "$TMP/docs" "$TMP/.planning"

cat > "$TMP/.silver-bullet.json" << 'JSON'
{
  "project": { "name": "testproject", "src_pattern": "/src/", "src_exclude_pattern": "__tests__|\\.test\\." },
  "semantic_compression": { "enabled": true, "context_budget_kb": 50, "min_file_size_bytes": 50, "chunk_size_bytes": 50, "top_chunks_per_file": 3, "debug": false }
}
JSON

printf '# test project boundary\n' > "$TMP/silver-bullet.md"

echo "# Implement authentication middleware" > "$TMP/.planning/phase1-CONTEXT.md"
printf 'auth_validate() {\n  check_token "$1"\n}\n' > "$TMP/src/auth.sh"
printf '# Auth Docs\nDescribes authentication flow.\n' > "$TMP/docs/auth.md"

# A here-string, not a pipe: the hook exits on its jq gate before reading stdin
# (hooks/semantic-compress.sh:10), so a piped printf can die of SIGPIPE under pipefail.
# Test 1: produces valid JSON with additionalContext
output=$(cd "$TMP" && REPO_ROOT="$TMP" bash "$HOOK" <<<'{"tool_input":{"skill":"sb:execute"}}')
assert_json_key "output is valid JSON" '.hookSpecificOutput.additionalContext' "$output"

# Test 2: context contains src file and phase goal
context=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
assert_contains "context contains src/auth.sh" "src/auth.sh" "$context"
assert_contains "context contains phase goal" "authentication middleware" "$context"

# Test 3: non-phase skill produces no output
output2=$(cd "$TMP" && REPO_ROOT="$TMP" bash "$HOOK" <<<'{"tool_input":{"skill":"superpowers:brainstorming"}}')
assert_eq "non-phase skill: no output" "" "$output2"

# Test 4: cache hit — same input returns identical output
output3=$(cd "$TMP" && REPO_ROOT="$TMP" bash "$HOOK" <<<'{"tool_input":{"skill":"sb:execute"}}')
assert_eq "cache hit: identical output on second call" "$output" "$output3"

# Test 5: cache invalidation — modify file, output changes
printf 'new_function_completely_different() { true; }\n' >> "$TMP/src/auth.sh"
# Advance mtime by +2 s via python3 (portable: works on macOS BSD and Linux).
# touch -d '+N seconds' is GNU-only; sleep 1 after a write doesn't change mtime.
python3 -c "import os,time; p='$TMP/src/auth.sh'; t=time.time()+2; os.utime(p,(t,t))"
output4=$(cd "$TMP" && REPO_ROOT="$TMP" bash "$HOOK" <<<'{"tool_input":{"skill":"sb:execute"}}')
context4=$(printf '%s' "$output4" | jq -r '.hookSpecificOutput.additionalContext')
context1=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.additionalContext')
assert_neq "cache invalidated after file change" "$context1" "$context4"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
