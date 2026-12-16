#!/usr/bin/env bash
# Mandatory pre-release host smoke — Claude and Codex skill surface + routing.
#
# Isolation policy: each host uses a dedicated temp root (SB_PRE_RELEASE_SMOKE_ROOT);
# never reads or writes ~/.claude or ~/.codex.
#
# Stage 1 (structural): validate-host-skill-surface.sh — both hosts.
# Stage 2 (route): per-host invoke-skill / install / CLI smoke without full E2E matrix.
#
# Usage:
#   RTK_DISABLED=1 bash scripts/run-pre-release-host-smoke.sh
#   RTK_DISABLED=1 bash scripts/run-pre-release-host-smoke.sh --host codex
#
# An absent host CLI fails the run in release scope. Only the explicit
# diagnostics-only scope (SB_DIAGNOSTICS_ONLY=1) may report it as unavailable,
# and a diagnostics-only run never writes the persistent marker, so it can
# never satisfy release acceptance.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
export SB_PRE_RELEASE_REPO_ROOT="$REPO_ROOT"
INVOKE_ADAPTER="${REPO_ROOT}/scripts/silver-bullet"
SMOKE_SKILL="sb:verify"
SMOKE_SKILL_CANONICAL="silver-verify"

# shellcheck source=scripts/lib/pre-release-host-isolation.sh
source "${SCRIPT_DIR}/lib/pre-release-host-isolation.sh"
# shellcheck source=scripts/lib/agent-bundle-paths.sh
source "${SCRIPT_DIR}/lib/agent-bundle-paths.sh"

# Pin smoke root once for the whole run (subscripts must not create sibling roots).
sb_smoke_init_root

# The operator's runtime state dir, resolved before any host isolation replaces
# HOME: the success marker is the one thing this run writes there, at the end.
OPERATOR_STATE_DIR=""
if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
  if [[ -n "${SB_RUNTIME_STATE_DIR:-}" ]]; then
    OPERATOR_STATE_DIR="$SB_RUNTIME_STATE_DIR"
  else
    OPERATOR_STATE_DIR="$(
      # shellcheck source=hooks/lib/runtime-paths.sh
      source "${REPO_ROOT}/hooks/lib/runtime-paths.sh" >/dev/null 2>&1
      printf '%s' "${SB_RUNTIME_STATE_DIR:-}"
    )"
  fi
fi
DIAGNOSTICS_ONLY="${SB_DIAGNOSTICS_ONLY:-0}"

HOST_FILTER="${1:-all}"
if [[ "$HOST_FILTER" == --host ]]; then
  HOST_FILTER="${2:-all}"
fi

PASS=0
FAIL=0
SKIP=0

smoke_pass() { printf 'PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
smoke_fail() { printf 'FAIL: %s\n' "$1"; FAIL=$((FAIL + 1)); }
smoke_skip() { printf 'SKIP: %s\n' "$1"; SKIP=$((SKIP + 1)); }

trap sb_smoke_cleanup EXIT

assert_invoke_route() {
  local host="$1"
  local agent_root="$2"
  local out=""

  if [[ ! -d "$agent_root" ]]; then
    smoke_fail "${host}: missing agent bundle at ${agent_root}"
    return
  fi

  out="$(
    cd "$REPO_ROOT" && \
      SILVER_BULLET_SKILL_ROOTS="${agent_root}" \
      SB_PLUGIN_ROOT="${REPO_ROOT}/plugins/silver-bullet" \
      bash "$INVOKE_ADAPTER" invoke-skill "$SMOKE_SKILL" 2>&1
  )" || true

  if grep -qiE "BEGIN SKILL ${SMOKE_SKILL_CANONICAL}|Skill: ${SMOKE_SKILL_CANONICAL}" <<<"$out"; then
    smoke_pass "${host}: invoke-skill routes ${SMOKE_SKILL}"
  else
    smoke_fail "${host}: invoke-skill routes ${SMOKE_SKILL}"
    printf '  snippet: %s\n' "$(printf '%s' "$out" | head -c 300)"
  fi
}

smoke_codex() {
  printf '\n=== Codex host smoke (isolated) ===\n'
  sb_smoke_begin_codex
  assert_invoke_route "codex" "$(sb_agent_bundle_root "$REPO_ROOT" codex)"

  local codex_bin="${CODEX_BIN:-$(command -v codex 2>/dev/null || true)}"
  if [[ -z "$codex_bin" || ! -x "$codex_bin" ]]; then
    if [[ "$DIAGNOSTICS_ONLY" == "1" ]]; then
      smoke_skip "codex: CLI not available — install codex CLI or set CODEX_BIN"
    else
      smoke_fail "codex: CLI not available — install codex CLI or set CODEX_BIN"
    fi
    return
  fi

  local root
  root="$(sb_smoke_host_root codex)"
  printf '  isolated root: %s\n' "$root"

  if bash "${REPO_ROOT}/scripts/install-codex.sh" >/dev/null 2>&1; then
    smoke_pass "codex: install-codex.sh"
  else
    smoke_fail "codex: install-codex.sh"
    return
  fi
  if SB_DIAG_SMOKE=1 SILVER_BULLET_RUNTIME=codex bash "${REPO_ROOT}/scripts/sb-diagnostics.sh" >/dev/null 2>&1; then
    smoke_pass "codex: sb-diagnostics.sh"
  else
    smoke_fail "codex: sb-diagnostics.sh"
  fi
}

smoke_claude() {
  printf '\n=== Claude host smoke (isolated) ===\n'
  sb_smoke_begin_claude
  assert_invoke_route "claude" "${REPO_ROOT}/agents/claude"

  local claude_bin="${CLAUDE_BIN:-$(command -v claude 2>/dev/null || true)}"
  if [[ -z "$claude_bin" || ! -x "$claude_bin" ]]; then
    if [[ "$DIAGNOSTICS_ONLY" == "1" ]]; then
      smoke_skip "claude: CLI not available — install claude CLI or set CLAUDE_BIN"
    else
      smoke_fail "claude: CLI not available — install claude CLI or set CLAUDE_BIN"
    fi
    return
  fi

  local root
  root="$(sb_smoke_host_root claude)"
  export CLAUDE_BIN="$claude_bin"
  printf '  isolated root: %s\n' "$root"

  if CLAUDE_BIN="$claude_bin" bash "${REPO_ROOT}/scripts/install-claude.sh" >/dev/null 2>&1; then
    smoke_pass "claude: install-claude.sh"
  else
    smoke_fail "claude: install-claude.sh"
    return
  fi
  if SB_DIAG_SMOKE=1 SILVER_BULLET_RUNTIME=claude bash "${REPO_ROOT}/scripts/sb-diagnostics.sh" >/dev/null 2>&1; then
    smoke_pass "claude: sb-diagnostics.sh"
  else
    smoke_fail "claude: sb-diagnostics.sh"
  fi
}

printf '=== Pre-release host smoke ===\n'
printf 'REPO_ROOT=%s\n' "$REPO_ROOT"
printf 'SB_PRE_RELEASE_SMOKE_ROOT=%s\n' "$SB_PRE_RELEASE_SMOKE_ROOT"

printf '\n=== Host-agnostic core (SB contract) ===\n'
if bash "${REPO_ROOT}/scripts/validate-host-agnostic-core.sh" --repo-root "$REPO_ROOT"; then
  smoke_pass "structural: validate-host-agnostic-core.sh"
else
  smoke_fail "structural: validate-host-agnostic-core.sh"
fi

printf '\n=== Structural install surface (all hosts) ===\n'
if bash "${REPO_ROOT}/scripts/validate-host-install-surface.sh" --repo-root "$REPO_ROOT"; then
  smoke_pass "structural: validate-host-install-surface.sh"
else
  smoke_fail "structural: validate-host-install-surface.sh"
fi

printf '\n=== Structural skill surface (all hosts) ===\n'
if bash "${REPO_ROOT}/scripts/validate-host-skill-surface.sh" --repo-root "$REPO_ROOT"; then
  smoke_pass "structural: validate-host-skill-surface.sh"
else
  smoke_fail "structural: validate-host-skill-surface.sh"
fi

case "$HOST_FILTER" in
  all)
    smoke_codex
    smoke_claude
    ;;
  codex) smoke_codex ;;
  claude) smoke_claude ;;
  *)
    printf 'Unknown host: %s (use all|codex|claude)\n' "$HOST_FILTER" >&2
    exit 2
    ;;
esac

total=$((PASS + FAIL + SKIP))
printf '\nPre-release host smoke: %s passed, %s failed, %s skipped (%s checks)\n' \
  "$PASS" "$FAIL" "$SKIP" "$total"

if [[ "$FAIL" -eq 0 && "$SKIP" -eq 0 ]]; then
  # The marker is evidence for the release (docs/internal/pre-release-quality-gate.md):
  # it must outlive the smoke root, so it goes to the operator's state dir resolved
  # at startup. A run with no resolvable state dir keeps it in the (removed) root.
  marker_root="$(sb_smoke_host_root codex)"
  marker_file="${marker_root}/.silver-bullet/pre-release-host-smoke"
  mkdir -p "$(dirname "$marker_file")"
  printf 'hosts=codex,claude\nstructural=validate-host-skill-surface\n' >"$marker_file"
  printf 'Wrote isolated marker %s\n' "$marker_file"

  if [[ "$DIAGNOSTICS_ONLY" == "1" ]]; then
    printf 'diagnostics-only: persistent marker not written (never satisfies release acceptance)\n'
  elif [[ -n "$OPERATOR_STATE_DIR" ]]; then
    mkdir -p "$OPERATOR_STATE_DIR"
    cp "$marker_file" "${OPERATOR_STATE_DIR}/pre-release-host-smoke"
    printf 'Copied marker to %s\n' "${OPERATOR_STATE_DIR}/pre-release-host-smoke"
  fi
elif [[ "$FAIL" -eq 0 && "$SKIP" -gt 0 ]]; then
  printf 'No marker written: %s stage(s) unavailable (diagnostics-only reporting never satisfies release acceptance)\n' "$SKIP"
fi

[[ "$FAIL" -eq 0 ]]
