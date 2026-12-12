#!/usr/bin/env bash
# Tests for the path validation logic in hooks/session-start
# Tests that sp_file is cleared when the resolved path is outside ${SB_RUNTIME_HOME_ROOT}/plugins/cache/
#
# NOTE: These tests reproduce the validation snippet inline rather than invoking
# hooks/session-start directly (which requires live plugin cache paths and a full
# session environment). If the hook's validation logic changes, update both the
# hook and the snippet below.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1

PASS=0
FAIL=0

echo "=== session-start path validation tests ==="

# The validation snippet from hooks/session-start (lines 88-91):
#   if [[ -n "${sp_file:-}" ]]; then
#     _sp_resolved="$(cd "$(dirname "$sp_file")" 2>/dev/null && pwd)/$(basename "$sp_file")" || sp_file=""
#     [[ "${_sp_resolved:-}" == "${SB_RUNTIME_HOME_ROOT}/plugins/cache/"* ]] || sp_file=""
#   fi

validate_sp_file() {
  local sp_file="$1"
  local _sp_resolved=""
  if [[ -n "${sp_file:-}" ]]; then
    _sp_resolved="$(cd "$(dirname "$sp_file")" 2>/dev/null && pwd)/$(basename "$sp_file")" || sp_file=""
    [[ "${_sp_resolved:-}" == "${SB_RUNTIME_HOME_ROOT}/plugins/cache/"* ]] || sp_file=""
  fi
  printf '%s' "${sp_file:-}"
}

# ── Test 1: Valid path inside ${SB_RUNTIME_HOME_ROOT}/plugins/cache/ is accepted ────────────
echo "--- Test 1: Valid path inside plugins/cache/ accepted ---"

# Use the physical sandbox spelling used by pwd in the validation snippet.
SB_RUNTIME_HOME_ROOT="$(mkdir -p "$SB_RUNTIME_HOME_ROOT" && cd "$SB_RUNTIME_HOME_ROOT" && pwd -P)"
CACHE_DIR="${SB_RUNTIME_HOME_ROOT}/plugins/cache"
# Create a temp SKILL.md inside the cache dir for this test
TEST_PLUGIN_DIR="${CACHE_DIR}/test-validation-$$"
mkdir -p "$TEST_PLUGIN_DIR"
TEST_SKILL="${TEST_PLUGIN_DIR}/SKILL.md"
printf '# Test SKILL\n' > "$TEST_SKILL"

result=$(validate_sp_file "$TEST_SKILL")
if [[ -n "$result" ]]; then
  echo "  ✅ valid cache path accepted (sp_file not cleared)"
  PASS=$((PASS + 1))
else
  echo "  ❌ valid cache path incorrectly rejected"
  FAIL=$((FAIL + 1))
fi

rm -rf "$TEST_PLUGIN_DIR"

# ── Test 2: Path outside cache (e.g. /tmp/evil-skill.md) is rejected ─────────
echo "--- Test 2: Path outside plugins/cache/ rejected ---"

# Create a real file outside the cache so cd succeeds (tests the actual
# validation); a private temp dir, not a shared /tmp name.
OUTSIDE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sb-path-validation.XXXXXX")"
trap 'rm -rf "$OUTSIDE_DIR"' EXIT
EVIL_FILE="${OUTSIDE_DIR}/evil-skill.md"
printf '# Evil\n' > "$EVIL_FILE"

result=$(validate_sp_file "$EVIL_FILE")
if [[ -z "$result" ]]; then
  echo "  ✅ /tmp path rejected (sp_file cleared)"
  PASS=$((PASS + 1))
else
  echo "  ❌ /tmp path incorrectly accepted: $result"
  FAIL=$((FAIL + 1))
fi

rm -f "$EVIL_FILE"

# ── Test 3: Path traversal attempt is rejected ────────────────────────────────
echo "--- Test 3: Path traversal attempt rejected ---"

# Construct a traversal path that starts inside cache but escapes via ../
CACHE_DIR="${SB_RUNTIME_HOME_ROOT}/plugins/cache"
mkdir -p "$CACHE_DIR"
# Create a file outside the cache to traverse to
TRAVERSAL_TARGET="${OUTSIDE_DIR}/traversal-target.md"
printf '# Traversal target\n' > "$TRAVERSAL_TARGET"

# The traversal path: starts inside the cache and climbs out with ../ to the
# real target, so only the prefix check can reject it. (A fixed
# ../../../tmp/... climbed to $HOME/tmp, which does not exist, so the path was
# rejected for being missing instead.)
TRAVERSAL_PATH="${CACHE_DIR}/$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$TRAVERSAL_TARGET" "$CACHE_DIR")"
[[ "$TRAVERSAL_PATH" == "${CACHE_DIR}/../"* && -f "$TRAVERSAL_PATH" ]] || {
  echo "  ❌ traversal fixture does not resolve to the target: $TRAVERSAL_PATH"
  FAIL=$((FAIL + 1))
}

result=$(validate_sp_file "$TRAVERSAL_PATH")
if [[ -z "$result" ]]; then
  echo "  ✅ path traversal attempt rejected (sp_file cleared)"
  PASS=$((PASS + 1))
else
  echo "  ❌ path traversal incorrectly accepted: $result"
  FAIL=$((FAIL + 1))
fi

rm -f "$TRAVERSAL_TARGET"

# ── Test 4: Empty sp_file is a no-op ─────────────────────────────────────────
echo "--- Test 4: Empty sp_file is unchanged (no-op) ---"

result=$(validate_sp_file "")
if [[ -z "$result" ]]; then
  echo "  ✅ empty sp_file remains empty"
  PASS=$((PASS + 1))
else
  echo "  ❌ empty sp_file changed to: $result"
  FAIL=$((FAIL + 1))
fi

# ── Test 5: Nonexistent file whose parent dir is outside cache is rejected ────
echo "--- Test 5: Nonexistent file outside cache rejected ---"

# /nonexistent/path/SKILL.md — cd will fail, sp_file should be cleared
result=$(validate_sp_file "/nonexistent/path/to/SKILL.md")
if [[ -z "$result" ]]; then
  echo "  ✅ nonexistent-outside-cache path rejected"
  PASS=$((PASS + 1))
else
  echo "  ❌ nonexistent path incorrectly accepted: $result"
  FAIL=$((FAIL + 1))
fi

# ── Results ───────────────────────────────────────────────────────────────────
echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
