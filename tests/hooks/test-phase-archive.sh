#!/usr/bin/env bash
# Tests for hooks/phase-archive.sh
# Tests archiving of phase directories before any `phases clear` command

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1

HOOK_HELPERS="$(cd "$(dirname "$0")" && pwd)/helpers/common.sh"
if [[ -f "$HOOK_HELPERS" ]]; then
  # shellcheck source=helpers/common.sh
  source "$HOOK_HELPERS"
fi

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/phase-archive.sh"
PASS=0
FAIL=0

if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

# ── Test infrastructure ───────────────────────────────────────────────────────
SB_TEST_DIR="${SB_RUNTIME_STATE_DIR}"
mkdir -p "$SB_TEST_DIR"

cleanup_all() { true; }
trap cleanup_all EXIT

setup() {
  TMPDIR_TEST=$(mktemp -d)
  hook_test_stamp_sb_scaffold "$TMPDIR_TEST"
  git -C "$TMPDIR_TEST" init -q
  git -C "$TMPDIR_TEST" config user.email "test@test.com"
  git -C "$TMPDIR_TEST" config user.name "Test"
}

teardown() {
  rm -rf "$TMPDIR_TEST"
}

run_hook() {
  local cmd="$1"
  local input
  input=$(jq -n --arg c "$cmd" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}')
  # A file, not a pipe: a hook that exits on a pre-read guard (missing prelude/jq,
  # not an SB project, cert/trivial bypass) never reads stdin, so a piped printf
  # can die of SIGPIPE and pipefail would report 141.
  ( cd "$TMPDIR_TEST" && printf '%s' "$input" > .hook-input.json && bash "$HOOK" < .hook-input.json 2>/dev/null )
}

is_blocked() {
  local output="$1"
  [[ -z "$output" ]] && return 1
  grep -qE '"decision"\s*:\s*"block"|"permissionDecision"\s*:\s*"deny"' <<<"$output"
}

assert_blocks() {
  local label="$1"
  local output="$2"
  if is_blocked "$output"; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected block, got: $output"
    FAIL=$((FAIL + 1))
  fi
}

assert_passes() {
  local label="$1"
  local output="$2"
  if ! is_blocked "$output"; then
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

# ── Tests ─────────────────────────────────────────────────────────────────────
echo "=== phase-archive.sh tests ==="

# Test 1: Unrelated command passes silently
echo "--- Group 1: Command filtering ---"
setup
out=$(run_hook "ls -la")
assert_passes "unrelated command passes silently" "$out"
teardown

# Test 2: Non-phases command passes silently
setup
out=$(run_hook "npm run build")
assert_passes "non-phases command passes silently" "$out"
teardown

# Test 3: phases clear with no PROJECT.md exits silently
echo "--- Group 2: PROJECT.md handling ---"
setup
mkdir -p "$TMPDIR_TEST/.planning"
mkdir -p "$TMPDIR_TEST/.planning/phases/01-test"
echo "dummy" > "$TMPDIR_TEST/.planning/phases/01-test/plan.md"
out=$(run_hook "silver-bullet phases clear")
assert_passes "phases clear without PROJECT.md passes" "$out"
if [[ -f "$TMPDIR_TEST/.planning/archive/unnamed-milestone/01-test/plan.md" ]]; then
  echo "  ✅ no PROJECT.md: phases are archived under unnamed-milestone, not left unprotected"
  PASS=$((PASS + 1))
else
  echo "  ❌ no PROJECT.md: phases were not archived"
  FAIL=$((FAIL + 1))
fi
teardown

# Test 4: phases clear with PROJECT.md and phases dir — archives
setup
mkdir -p "$TMPDIR_TEST/.planning/phases/01-test"
echo "dummy file" > "$TMPDIR_TEST/.planning/phases/01-test/plan.md"
cat > "$TMPDIR_TEST/.planning/PROJECT.md" << 'EOF'
# Project
Current Milestone: v1.0
EOF
out=$(run_hook "silver-bullet phases clear")
assert_passes "phases clear with valid setup passes" "$out"
assert_contains "archive message contains 'archive'" "$out" "archive"
# Verify the archive directory was actually created
if [[ -d "$TMPDIR_TEST/.planning/archive/v1.0/01-test" ]]; then
  echo "  ✅ archive directory created correctly"
  PASS=$((PASS + 1))
else
  echo "  ❌ archive directory not created — expected .planning/archive/v1.0/01-test"
  FAIL=$((FAIL + 1))
fi
teardown

# Test 5: phases clear when the milestone archive already holds everything — nothing to copy
echo "--- Group 3: Idempotency ---"
setup
mkdir -p "$TMPDIR_TEST/.planning/phases/01-test"
echo "dummy" > "$TMPDIR_TEST/.planning/phases/01-test/plan.md"
cat > "$TMPDIR_TEST/.planning/PROJECT.MD" << 'EOF'
# Project
Current Milestone: v1.0
EOF
cat > "$TMPDIR_TEST/.planning/PROJECT.md" << 'EOF'
# Project
Current Milestone: v1.0
EOF
# An earlier archive of the same milestone that already holds every phase
mkdir -p "$TMPDIR_TEST/.planning/archive/v1.0"
cp -r "$TMPDIR_TEST/.planning/phases/01-test" "$TMPDIR_TEST/.planning/archive/v1.0/01-test"
out=$(run_hook "silver-bullet phases clear")
assert_passes "phases clear with an identical archive passes" "$out"
assert_contains "output says the phases are already preserved" "$out" "already preserved"
teardown

# R2-21: an earlier archive of the same milestone must not make the clear skip a NEW phase
setup
mkdir -p "$TMPDIR_TEST/.planning/phases/01-test" "$TMPDIR_TEST/.planning/phases/05-new"
echo "dummy" > "$TMPDIR_TEST/.planning/phases/01-test/plan.md"
echo "newer" > "$TMPDIR_TEST/.planning/phases/05-new/plan.md"
printf '# Project\nCurrent Milestone: v1.0\n' > "$TMPDIR_TEST/.planning/PROJECT.md"
mkdir -p "$TMPDIR_TEST/.planning/archive/v1.0/01-test"
echo "dummy" > "$TMPDIR_TEST/.planning/archive/v1.0/01-test/plan.md"
out=$(run_hook "silver-bullet phases clear")
assert_passes "a stale archive does not block the clear" "$out"
snap=$(find "$TMPDIR_TEST/.planning/archive/v1.0" -path '*/05-new/plan.md' | head -1)
if [[ -n "$snap" && "$(cat "$snap")" == "newer" ]]; then
  echo "  ✅ the new phase is archived into a fresh snapshot"
  PASS=$((PASS + 1))
else
  echo "  ❌ the new phase was not archived"
  FAIL=$((FAIL + 1))
fi
assert_contains "the stale archive is untouched" "$(cat "$TMPDIR_TEST/.planning/archive/v1.0/01-test/plan.md")" "dummy"
teardown

# Test 6: phases clear with no phases directory — passes silently
echo "--- Group 4: Empty phases ---"
setup
mkdir -p "$TMPDIR_TEST/.planning"
cat > "$TMPDIR_TEST/.planning/PROJECT.md" << 'EOF'
# Project
Current Milestone: v2.0
EOF
out=$(run_hook "silver-bullet phases clear")
assert_passes "phases clear with no phases dir passes silently" "$out"
teardown

# ── Results ───────────────────────────────────────────────────────────────────
echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
