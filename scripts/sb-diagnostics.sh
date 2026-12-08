#!/usr/bin/env bash
# sb-diagnostics.sh — Silver Bullet install/runtime diagnostics
# Verifies jq, hooks, Graphify, package version, and runtime capability tier.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORMAT="${SB_DIAG_FORMAT:-text}"

# REPO_ROOT is the plugin (libraries, version). Every project-scoped check reads the
# user's project: the first argument, else SB_DIAG_PROJECT_ROOT, else the working
# directory, walking up to the nearest .silver-bullet.json (R8-21).
PROJECT_ROOT="${1:-${SB_DIAG_PROJECT_ROOT:-$PWD}}"
PROJECT_ROOT="$(cd "$PROJECT_ROOT" 2>/dev/null && pwd -P || printf '%s' "$PROJECT_ROOT")"
# A relative path that does not exist stays relative above; anchor it so the walk below
# ends at "/" (dirname of "." is "." and would loop forever).
[[ "$PROJECT_ROOT" == /* ]] || PROJECT_ROOT="${PWD}/${PROJECT_ROOT}"
_sb_diag_dir="$PROJECT_ROOT"
# The walk stops at the enclosing repository (.git), like the hooks: a repository
# nested inside an opted-in project is its own project.
while [[ "$_sb_diag_dir" != "/" && ! -f "${_sb_diag_dir}/.silver-bullet.json" && ! -e "${_sb_diag_dir}/.git" ]]; do
  _sb_diag_dir="$(dirname "$_sb_diag_dir")"
done
[[ -f "${_sb_diag_dir}/.silver-bullet.json" ]] && PROJECT_ROOT="$_sb_diag_dir"
unset _sb_diag_dir
PASS=0
FAIL=0
WARN=0

record() {
  local level="$1" check="$2" detail="$3"
  case "$level" in
    pass)
      [[ "$FORMAT" == "json" ]] || echo "PASS: $check — $detail"
      (( PASS++ )) || true
      ;;
    warn)
      [[ "$FORMAT" == "json" ]] || echo "WARN: $check — $detail"
      (( WARN++ )) || true
      ;;
    fail)
      [[ "$FORMAT" == "json" ]] || echo "FAIL: $check — $detail"
      (( FAIL++ )) || true
      ;;
  esac
}

detect_runtime_home() {
  if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
    # shellcheck source=../hooks/lib/runtime-paths.sh
    source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
    printf '%s' "${SB_RUNTIME_HOME_ROOT}"
    return
  fi
  printf '%s' "${HOME}/.codex"
}

runtime_tier() {
  local hooks_present="$1" state_dir="$2"
  if [[ "$hooks_present" == "yes" && -d "$state_dir" ]]; then
    printf 'hook-enforced'
    return
  fi
  if [[ -d "$state_dir" ]]; then
    printf 'state-tracked'
    return
  fi
  printf 'guidance-only'
}

main() {
  local runtime_home hooks_present="no" jq_ok="no"
  local sb_version="unknown" capability_tier="guidance-only"
  local state_dir=""

  if command -v jq >/dev/null 2>&1; then
    jq_ok="yes"
    record pass "jq" "installed ($(jq --version 2>/dev/null | head -1))"
  else
    record fail "jq" "missing — SB hooks fail-open without jq"
  fi

  runtime_home="$(detect_runtime_home)"
  # detect_runtime_home sources runtime-paths in a subshell when invoked via $();
  # re-source here so SB_RUNTIME_NAME/SB_RUNTIME_STATE_DIR persist for reporting.
  if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
    # shellcheck source=../hooks/lib/runtime-paths.sh
    source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
    runtime_home="${SB_RUNTIME_HOME_ROOT}"
  fi
  state_dir="${SB_RUNTIME_STATE_DIR:-${runtime_home}/.silver-bullet}"

  local active_runtime="${SB_RUNTIME_NAME:-${SILVER_BULLET_RUNTIME:-claude}}"
  case "$active_runtime" in
    codex)
      if [[ -f "${runtime_home}/config.toml" ]] && grep -q 'silver-bullet' "${runtime_home}/config.toml" 2>/dev/null; then
        hooks_present="yes"
        record pass "hooks" "Silver Bullet hooks referenced in ${runtime_home}/config.toml"
      else
        record warn "hooks" "no SB hook config in Codex config.toml — enforcement may not fire"
      fi
      ;;
    *)
      if [[ -f "${runtime_home}/settings.json" ]] && grep -q 'silver-bullet' "${runtime_home}/settings.json" 2>/dev/null; then
        hooks_present="yes"
        record pass "hooks" "Silver Bullet hooks referenced in ${runtime_home}/settings.json"
      else
        record warn "hooks" "no SB hook config in Claude settings.json — enforcement may not fire"
      fi
      ;;
  esac

  if [[ -f "${REPO_ROOT}/.codex-plugin/plugin.json" ]]; then
    sb_version="$(jq -r '.version // "unknown"' "${REPO_ROOT}/.codex-plugin/plugin.json" 2>/dev/null || echo unknown)"
  elif [[ -f "${REPO_ROOT}/plugins/silver-bullet/.codex-plugin/plugin.json" ]]; then
    sb_version="$(jq -r '.version // "unknown"' "${REPO_ROOT}/plugins/silver-bullet/.codex-plugin/plugin.json" 2>/dev/null || echo unknown)"
  fi
  record pass "package-version" "$sb_version"

  capability_tier="$(runtime_tier "$hooks_present" "$state_dir")"
  runtime_name="${SB_RUNTIME_NAME:-${SILVER_BULLET_RUNTIME:-unknown}}"
  record pass "runtime-capability-tier" "$capability_tier (${runtime_name}; see docs/RUNTIME-COMPATIBILITY.md)"

  if [[ -d "$state_dir" ]]; then
    record pass "state-root" "$state_dir"
  else
    record warn "state-root" "$state_dir not found yet"
  fi

  if [[ "$FORMAT" == "json" && "$jq_ok" == "yes" ]]; then
    jq -n \
      --arg jq_ok "$jq_ok" \
      --arg hooks "$hooks_present" \
      --arg version "$sb_version" \
      --arg tier "$capability_tier" \
      --arg runtime_home "$runtime_home" \
      --arg state_dir "$state_dir" \
      --argjson fail "$FAIL" \
      --argjson warn "$WARN" \
      --argjson pass "$PASS" \
      '{jq:$jq_ok, hooks:$hooks, package_version:$version, capability_tier:$tier, runtime_home:$runtime_home, state_dir:$state_dir, passed:$pass, failures:$fail, warnings:$warn}'
    exit "$([[ "$FAIL" -gt 0 ]] && echo 1 || echo 0)"
  fi

  echo "Results: ${PASS} passed, ${FAIL} failed, ${WARN} warnings"
  if [[ "$FAIL" -gt 0 ]]; then
    exit 1
  fi
}

main "$@"
