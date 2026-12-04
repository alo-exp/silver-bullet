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
# Exits 0 (callers decide what to do when the directory is missing); with no env root and an empty
# SB root it prints nothing and returns 1.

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
  [[ -n "$sb_root" ]] || return 1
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

# The one default test-app baseline: the commit the fresh enterprise-grade-test-app fixture
# (2026-12) starts from. Override with SB_E2E_TEST_APP_BASELINE_SHA.
enterprise_e2e_fixture_default_baseline_sha() {
  printf '%s\n' "c1b59ba0a706324cc55642348cfe3e99abbf2d68"
}

# Evidence that already exists at the fixture baseline proves nothing until the row changes it.
#   enterprise_e2e_evidence_changed_since_baseline <work_dir> <evidence_path> [baseline_sha]
# The baseline is the argument, else SB_E2E_TEST_APP_BASELINE_SHA, else the default baseline.
# Returns 0 when the evidence counts: it was added since the baseline (absent from the baseline
# tree, or untracked), or differs between the baseline and HEAD (committed work; uncommitted edits
# do not count). Returns 1 when it exists at the baseline and is unchanged, and also when the
# baseline is not a commit of the repository but the path is tracked (fail closed: an unverifiable
# baseline never lets tracked evidence through). A work dir that is not a git repository cannot be
# judged and counts.
enterprise_e2e_evidence_changed_since_baseline() {
  local work_dir="${1:-}" evidence_path="${2:-}" baseline="${3:-${SB_E2E_TEST_APP_BASELINE_SHA:-}}"
  [[ -n "$work_dir" && -n "$evidence_path" ]] || return 0
  [[ -n "$baseline" ]] || baseline="$(enterprise_e2e_fixture_default_baseline_sha)"
  # Canonical spelling: collapse repeated slashes, drop ./ segments and trailing slashes, so cat-file
  # and diff judge ./a//b and a/b alike.
  evidence_path="$(printf '%s' "$evidence_path" | sed -e 's|//*|/|g' -e 's|^\(\./\)\{1,\}||' -e 's|/\./|/|g' -e 's|/$||')"
  [[ -n "$evidence_path" ]] || return 0
  git -C "$work_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  if ! git -C "$work_dir" rev-parse --verify --quiet "${baseline}^{commit}" >/dev/null 2>&1; then
    # Baseline unresolvable: tracked evidence fails closed, untracked (new) evidence counts.
    if [[ -n "$(git -C "$work_dir" ls-files -- "$evidence_path" 2>/dev/null)" ]]; then
      local hint="the fixture clone is missing it"
      if [[ "$(git -C "$work_dir" rev-parse --is-shallow-repository 2>/dev/null)" == "true" ]]; then
        hint="the fixture clone is shallow (git fetch --unshallow)"
      fi
      printf 'evidence check: baseline %s is not a commit in %s; %s. A full clone containing the baseline is needed, so tracked evidence %s fails closed.\n' \
        "$baseline" "$work_dir" "$hint" "$evidence_path" >&2
      return 1
    fi
    return 0
  fi
  # Absent at the baseline: newly added work.
  git -C "$work_dir" cat-file -e "${baseline}:${evidence_path}" 2>/dev/null || return 0
  git -C "$work_dir" diff --quiet "${baseline}..HEAD" -- "$evidence_path" 2>/dev/null && return 1
  return 0
}
