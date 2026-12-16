#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/ci-status-check.sh"
PASS=0
FAIL=0

if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

SB_TEST_DIR="${SB_RUNTIME_STATE_DIR}"
mkdir -p "$SB_TEST_DIR"
TEST_RUN_ID="$$"

# The hook hardcodes trivial_file to ${SB_RUNTIME_HOME_ROOT}/.silver-bullet/trivial
TRIVIAL_FILE="${SB_TEST_DIR}/trivial"
CI_OVERRIDE_FILE="${SB_TEST_DIR}/ci-red-override"

cleanup_all() { rm -f "${SB_TEST_DIR}/trivial-test-${TEST_RUN_ID}" "$TRIVIAL_FILE" "$CI_OVERRIDE_FILE"; }
trap cleanup_all EXIT

setup() {
  TMPDIR_TEST=$(mktemp -d)
  rm -f "$TRIVIAL_FILE" "$CI_OVERRIDE_FILE"
  # Create a minimal .silver-bullet.json so the hook recognises this as a SB project
  cat > "${TMPDIR_TEST}/silver-bullet.md" <<'EOF'
# Silver Bullet
EOF
  cat > "${TMPDIR_TEST}/.silver-bullet.json" << EOF
{
  "project": {},
  "state": { "trivial_file": "${SB_TEST_DIR}/trivial-test-${TEST_RUN_ID}" }
}
EOF
}

teardown() {
  rm -rf "$TMPDIR_TEST"
  rm -f "${SB_TEST_DIR}/trivial-test-${TEST_RUN_ID}" "$TRIVIAL_FILE" "$CI_OVERRIDE_FILE"
}

# GH_STATUS_OVERRIDE now carries an API `workflow_runs` array for the SHA the branch-first read
# names; the evaluator decides over it exactly as it would over the fetched pages.
run_hook() {
  local cmd="$1"
  local gh_output="$2"
  local input
  input=$(printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd")
  ( cd "$TMPDIR_TEST" && printf '%s' "$input" | GH_STATUS_OVERRIDE="$gh_output" SB_CI_TEST_SHA="testsha123" bash "$HOOK" 2>/dev/null )
}

# api_run ID STATUS CONCLUSION EVENT BRANCH [created] [extra] — one API run object for testsha123
api_run() {
  jq -cn --argjson id "$1" --arg st "$2" --arg cc "$3" --arg ev "$4" --arg br "$5" \
    --arg ca "${6:-2026-05-07T00:00:01Z}" --argjson x "${7:-{}}" \
    '{id:$id, name:"CI", path:".github/workflows/ci.yml", event:$ev, status:$st, conclusion:(if $cc=="" then null else $cc end),
      head_branch:$br, head_sha:"testsha123", created_at:$ca, run_attempt:1,
      repository:{full_name:"alo-exp/silver-bullet"}} + $x'
}
arr() { printf '[%s]' "$*"; }

run_hook_no_project() {
  local cmd="$1"
  local gh_output="$2"
  # Run from a temp dir with NO .silver-bullet.json (non-GSD project)
  local bare_dir
  bare_dir=$(mktemp -d)
  local out
  out=$( cd "$bare_dir" && printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd" \
    | GH_STATUS_OVERRIDE="$gh_output" SB_CI_TEST_SHA="testsha123" bash "$HOOK" 2>/dev/null) || true
  rm -rf "$bare_dir"
  printf '%s' "$out"
}

run_hook_pretooluse() {
  local cmd="$1"
  local gh_output="$2"
  local input
  input=$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd")
  ( cd "$TMPDIR_TEST" && printf '%s' "$input" | GH_STATUS_OVERRIDE="$gh_output" SB_CI_TEST_SHA="testsha123" bash "$HOOK" 2>/dev/null )
}

assert_passes() {
  local label="$1"
  local output="$2"
  if ! grep -qE '"decision"\s*:\s*"block"|"permissionDecision"\s*:\s*"deny"' <<<"$output"; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected pass, got: $output"
    FAIL=$((FAIL + 1))
  fi
}

assert_contains() {
  local label="$1"
  local output="$2"
  local needle="$3"
  if grep -q "$needle" <<<"$output"; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected '$needle' in: $output"
    FAIL=$((FAIL + 1))
  fi
}

echo "=== ci-status-check.sh tests ==="

# Test 1: git commit + failed CI — must emit warning (within SB project)
echo "--- Group 1: CI status checks ---"
setup
out=$(run_hook "git commit -m test" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_contains "failed CI emits CI warning" "$out" "CI FAILURE DETECTED"
assert_contains "the block names the failing workflow path" "$out" ".github/workflows/ci.yml"
teardown

# Test 2: git commit + passing CI — must be silent
setup
out=$(run_hook "git commit -m test" "$(arr "$(api_run 1 completed success push feature/test)")")
assert_passes "passing CI is silent" "$out"
teardown

# Test 3: unrelated command + failed CI — must be silent (no command match)
setup
out=$(run_hook "npm install" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_passes "unrelated command ignored even with failed CI" "$out"
teardown

# Test 4: non-GSD project — must exit silently even with failed CI
echo "--- Group 2: Non-GSD project guard ---"
out=$(run_hook_no_project "git commit -m test" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_passes "non-GSD project: hook exits silently despite failed CI" "$out"

# Test 5: trivial bypass — must exit silently
echo "--- Group 3: Trivial bypass ---"
setup
touch "$TRIVIAL_FILE"
out=$(run_hook "git commit -m test" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_passes "trivial bypass suppresses CI check" "$out"
teardown

# Test 6: CI failure message includes ci-red-override escape instruction (HOOK-03)
echo "--- Group 4: Escape instruction in CI failure message ---"
setup
out=$(run_hook "git commit -m test" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_contains "HOOK-03: CI failure message includes ci-red-override escape instruction" "$out" "touch ${SB_RUNTIME_HOME_ROOT}/.silver-bullet/ci-red-override"
teardown

# Test 7: CI cancelled message also includes ci-red-override escape instruction
setup
out=$(run_hook "git commit -m test" "$(arr "$(api_run 1 completed cancelled push feature/test)")")
assert_contains "HOOK-03: CI cancelled message includes ci-red-override escape instruction" "$out" "touch ${SB_RUNTIME_HOME_ROOT}/.silver-bullet/ci-red-override"
teardown

# Test 8: trivial file as CI-red override emits deprecation warning (backward compat)
echo "--- Group 5: Backward-compat trivial CI-red override deprecation ---"
setup
touch "$TRIVIAL_FILE"
out=$(run_hook "git commit -m test" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_contains "trivial-as-CI-override emits deprecation notice" "$out" "deprecation"
teardown

# Bug 1 regression: git commit at PreToolUse must NOT be blocked when CI is red.
# Blocking PreToolUse/commit creates a deadlock — Claude can't commit the fix that
# would make CI green again. Only PostToolUse warns after commit; push is still blocked.
echo "--- Group 6: Bug 1 regression — PreToolUse commit not blocked by CI red ---"
setup
out=$(run_hook_pretooluse "git commit -m fix" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_passes "Bug1: git commit at PreToolUse not blocked when CI red (deadlock prevention)" "$out"
teardown

# Guard: git push at PreToolUse must STILL be blocked when CI is red
setup
out=$(run_hook_pretooluse "git push" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_contains "Bug1 guard: git push at PreToolUse still blocked when CI red" "$out" "CI"
teardown

# Bug 2 regression (#32): git commit at PostToolUse must NOT emit decision:block.
# The commit already happened; blocking PostToolUse confuses the model about whether
# the commit succeeded and can create a deadlock when trying to commit a CI fix.
echo "--- Group 7: Bug 2 regression (#32) — PostToolUse commit is warn-not-block ---"
setup
out=$(run_hook "git commit -m fix" "$(arr "$(api_run 1 completed failure push feature/test)")")
assert_passes "Bug2: git commit at PostToolUse not decision:blocked when CI red" "$out"
assert_contains "Bug2: git commit at PostToolUse still emits CI warning" "$out" "CI"
teardown

# Guard: git push at PostToolUse must STILL emit decision:block when CI is red
setup
out=$(run_hook "git push" "$(arr "$(api_run 1 completed failure push feature/test)")")
if grep -qE '"decision"\s*:\s*"block"' <<<"$out"; then
  echo "  ✅ Bug2 guard: git push at PostToolUse still decision:blocked when CI red"
  PASS=$((PASS + 1))
else
  echo "  ❌ Bug2 guard: git push at PostToolUse should be blocked but got: $out"
  FAIL=$((FAIL + 1))
fi
teardown

# Guard: compound 'git commit && git push' at PostToolUse must emit decision:block.
# The negative grep for git push in the warn-not-block condition detects the push
# component and routes to emit_block — protecting against compound commands slipping
# through as if they were commit-only.
setup
out=$(run_hook "git commit -m fix && git push" "$(arr "$(api_run 1 completed failure push feature/test)")")
if grep -qE '"decision"\s*:\s*"block"' <<<"$out"; then
  echo "  ✅ Bug2 guard: compound 'git commit && git push' at PostToolUse still decision:blocked when CI red"
  PASS=$((PASS + 1))
else
  echo "  ❌ Bug2 guard: compound 'git commit && git push' at PostToolUse should be blocked but got: $out"
  FAIL=$((FAIL + 1))
fi
teardown

# ── Issue #95: CI-fix bypass tests (git commit message convention) ────────────
echo "--- Group 8: CI-fix bypass — commit message convention (issue #95) ---"

setup_git() {
  TMPDIR_TEST=$(mktemp -d)
  rm -f "$TRIVIAL_FILE" "$CI_OVERRIDE_FILE"
  cat > "${TMPDIR_TEST}/silver-bullet.md" <<'EOF'
# Silver Bullet
EOF
  cat > "${TMPDIR_TEST}/.silver-bullet.json" << EOF
{
  "project": {},
  "state": { "trivial_file": "${SB_TEST_DIR}/trivial-test-${TEST_RUN_ID}" }
}
EOF
  ( cd "$TMPDIR_TEST" && git init -q && git config user.email "test@test" && git config user.name "Test" )
}

run_hook_git() {
  local cmd="$1"
  local gh_output="$2"
  local commit_msg="${3:-}"
  if [[ -n "$commit_msg" ]]; then
    ( cd "$TMPDIR_TEST" && touch dummy.txt && git add dummy.txt && git commit -q -m "$commit_msg" ) 2>/dev/null || true
  fi
  local input
  input=$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd")
  ( cd "$TMPDIR_TEST" && printf '%s' "$input" | GH_STATUS_OVERRIDE="$gh_output" SB_CI_TEST_SHA="testsha123" bash "$HOOK" 2>/dev/null )
}

# The commit-message convention is agent-controlled text: it no longer waives a red CI (R1-21a)
for msg in "fix(ci): fix broken matrix test" "ci: bump node version to 22" "fix tests [ci-fix]"; do
  setup_git
  out=$(run_hook_git "git push" "$(arr "$(api_run 1 completed failure push feature/test)")" "$msg")
  assert_contains "R1-21a: commit message '$msg' does not allow git push when CI red" "$out" "CI FAILURE DETECTED"
  teardown
done

# Guard: unrelated commit message still blocked when CI is red
setup_git
out=$(run_hook_git "git push" "$(arr "$(api_run 1 completed failure push feature/test)")" "fix: some unrelated bug")
assert_contains "#95 guard: non-ci-fix commit message still blocked when CI red" "$out" "CI"
teardown

# CI-fix bypass only applies to git push (not other commands)
setup_git
out=$(run_hook_git "gh release create v1.0" "$(arr "$(api_run 1 completed failure push feature/test)")" "fix(ci): something")
assert_contains "#95 guard: ci-fix bypass does not apply to gh release create" "$out" "CI"
teardown

# ── classified fetch failures: informational, never a block (today's behaviour) ──
echo "--- Group 9: classified fetch failures ---"
setup
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git push"}}' | ( cd "$TMPDIR_TEST" && GH_STATUS_OVERRIDE='' SB_CI_TEST_SHA="testsha123" SB_CI_TEST_CLASS="denied" bash "$HOOK" 2>/dev/null ))
assert_passes "a denied fetch does not block" "$out"
assert_contains "a denied fetch is reported with its class" "$out" "could not be determined"
assert_contains "the denied reason is named" "$out" "denied"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git push"}}' | ( cd "$TMPDIR_TEST" && GH_STATUS_OVERRIDE='' SB_CI_TEST_CLASS="transient" bash "$HOOK" 2>/dev/null ))
assert_passes "a transient fetch does not block" "$out"
assert_contains "gh kept timing out is classified transient" "$out" "transient"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git push"}}' | ( cd "$TMPDIR_TEST" && GH_STATUS_OVERRIDE='not json' SB_CI_TEST_SHA="testsha123" bash "$HOOK" 2>/dev/null ))
assert_passes "an invalid payload does not block" "$out"
assert_contains "an invalid payload is reported as such" "$out" "invalid"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git push"}}' | ( cd "$TMPDIR_TEST" && GH_STATUS_OVERRIDE='[]' SB_CI_TEST_SHA="testsha123" bash "$HOOK" 2>/dev/null ))
assert_passes "no runs for the commit stays silent" "$out"
teardown

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
