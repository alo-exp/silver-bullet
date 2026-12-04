#!/usr/bin/env bash
# Default enterprise-grade-test-app fixture root for enterprise E2E scripts and tests.
#
#   source scripts/lib/enterprise-e2e-fixture-root.sh
#   fixture="$(enterprise_e2e_default_fixture_root "$SB_ROOT")"
#
# Resolution order (first match wins):
#   1. SB_TEST_ENTERPRISE_APP_ROOT
#   2. SB_TEST_TODO_APP_ROOT (legacy name)
#   3. the first existing of <SB_ROOT>/../enterprise-grade-test-app (current layout: <projects>/sb)
#      and <SB_ROOT>/../../enterprise-grade-test-app (legacy layout: <projects>/silver-bullet/repo)
#   4. the first candidate, so error messages name a sensible path
# Always exits 0; callers decide what to do when the directory is missing.

enterprise_e2e_default_fixture_root() {
  local sb_root="${1:-${SB_ROOT:-}}"
  if [[ -n "${SB_TEST_ENTERPRISE_APP_ROOT:-}" ]]; then
    printf '%s\n' "$SB_TEST_ENTERPRISE_APP_ROOT"
    return 0
  fi
  if [[ -n "${SB_TEST_TODO_APP_ROOT:-}" ]]; then
    printf '%s\n' "$SB_TEST_TODO_APP_ROOT"
    return 0
  fi
  local one two
  one="$(cd "${sb_root}/.." 2>/dev/null && pwd)/enterprise-grade-test-app"
  two="$(cd "${sb_root}/../.." 2>/dev/null && pwd)/enterprise-grade-test-app"
  if [[ -d "$one" ]]; then
    printf '%s\n' "$one"
  elif [[ -d "$two" ]]; then
    printf '%s\n' "$two"
  else
    printf '%s\n' "$one"
  fi
  return 0
}

# Evidence that already exists at the fixture baseline proves nothing until the row changes it.
#   enterprise_e2e_evidence_changed_since_baseline <work_dir> <evidence_path> [baseline_sha]
# Returns 0 when the evidence counts: it was added since the baseline, or differs between the
# baseline and HEAD (committed work; uncommitted edits do not count). Returns 1 when it exists at
# the baseline and is unchanged. When no judgement is possible (no baseline given or configured
# through SB_E2E_TEST_APP_BASELINE_SHA, baseline not resolvable, work dir not a git repo) it
# returns 0, so behaviour without a baseline is unchanged.
enterprise_e2e_evidence_changed_since_baseline() {
  local work_dir="${1:-}" evidence_path="${2:-}" baseline="${3:-${SB_E2E_TEST_APP_BASELINE_SHA:-}}"
  [[ -n "$work_dir" && -n "$evidence_path" && -n "$baseline" ]] || return 0
  git -C "$work_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  git -C "$work_dir" rev-parse --verify --quiet "${baseline}^{commit}" >/dev/null 2>&1 || return 0
  # Absent at the baseline: newly added work.
  git -C "$work_dir" cat-file -e "${baseline}:${evidence_path}" 2>/dev/null || return 0
  git -C "$work_dir" diff --quiet "${baseline}..HEAD" -- "$evidence_path" 2>/dev/null && return 1
  return 0
}
