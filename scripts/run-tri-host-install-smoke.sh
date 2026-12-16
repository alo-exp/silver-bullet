#!/usr/bin/env bash
# Tri-host install smoke — install SB per host in isolated HOME + verify SB invocations.
#
# Pre-release gate for hero-tri-host / help-tri-host claims. NOT validation overlay.
#
# Per host:
#   1. install-{claude,codex}.sh in isolated HOME
#   2. sb-diagnostics.sh (SB_DIAG_SMOKE=1)
#   3. claims-audit.sh + check-apo-invariants.py site-doc-freshness (repo SB scripts)
#
# Timeouts (macOS-safe via scripts/lib/command-timeout.sh):
#   SB_TRIHOST_OVERALL_TIMEOUT  wall-clock for entire runner (default 900s)
#   SB_TRIHOST_CMD_TIMEOUT      per install/claims command (default 180s)
#   SB_TRIHOST_DIAG_TIMEOUT     per diagnostics command (default 90s)
#
# Usage:
#   RTK_DISABLED=1 bash scripts/run-tri-host-install-smoke.sh
#   RTK_DISABLED=1 bash scripts/run-tri-host-install-smoke.sh --host codex
#   SB_TRIHOST_CMD_TIMEOUT=5 RTK_DISABLED=1 bash scripts/run-tri-host-install-smoke.sh --host codex
#
# Claude host is skipped only when claude CLI is unavailable (first-class when present).
# By default the installers run --public-release (the real marketplace path);
# SB_TRIHOST_SOURCE=local selects the fat checkout path instead.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=scripts/lib/command-timeout.sh
source "${REPO_ROOT}/scripts/lib/command-timeout.sh"

if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
fi

SB_TRIHOST_OVERALL_TIMEOUT="${SB_TRIHOST_OVERALL_TIMEOUT:-900}"
SB_TRIHOST_CMD_TIMEOUT="${SB_TRIHOST_CMD_TIMEOUT:-180}"
SB_TRIHOST_DIAG_TIMEOUT="${SB_TRIHOST_DIAG_TIMEOUT:-90}"
export RT_SKIP_POST_INSTALL="${RT_SKIP_POST_INSTALL:-1}"
# The smoke exercises the PUBLIC install path by default (marketplace ref+sha,
# empty/stale homes, no checkout fallback). SB_TRIHOST_SOURCE=local opts back
# into the fat checkout path for offline development smoke runs.
SB_TRIHOST_SOURCE="${SB_TRIHOST_SOURCE:-public}"
if [[ "$SB_TRIHOST_SOURCE" != "public" && "$SB_TRIHOST_SOURCE" != "local" ]]; then
  echo "Unknown SB_TRIHOST_SOURCE: $SB_TRIHOST_SOURCE (use public|local)" >&2
  exit 2
fi
sb_trihost_install_args() {
  if [[ "$SB_TRIHOST_SOURCE" == "public" ]]; then printf '%s\n' --public-release; fi
}

# sb_trihost_snapshot <pid> [exclude-pid]: "pid|start time" for <pid> and every descendant, from a
# single ps call (timeout wrappers move their child into a group of its own, so process groups
# cannot be used). The start time identifies the process: a recycled pid never matches it.
sb_trihost_snapshot() {
  ps -A -o pid= -o ppid= -o lstart= | awk -v root="$1" -v skip="${2:-}" '
    {
      start = ""
      for (i = 3; i <= NF; i++) start = start (i > 3 ? " " : "") $i
      began[$1] = start
      kids[$2] = kids[$2] " " $1
    }
    END {
      queue[0] = root
      count = 1
      for (k = 0; k < count; k++) {
        pid = queue[k]
        if (pid in began && pid != skip) print pid "|" began[pid]
        n = split(kids[pid], child, " ")
        for (j = 1; j <= n; j++) queue[count++] = child[j]
      }
    }'
}

# sb_trihost_survivors <snapshot>: the pids of <snapshot> that are still the same, running process.
sb_trihost_survivors() {
  # Feed the snapshot as input: BSD awk rejects literal newlines in -v values.
  printf '%s\n' "$1" | awk '
    NR == FNR { split($0, f, "|"); want[f[1]] = f[2]; next }
    {
      start = ""
      for (i = 3; i <= NF; i++) start = start (i > 3 ? " " : "") $i
      if (($1 in want) && $2 !~ /^Z/ && want[$1] == start) print $1
    }' - <(ps -A -o pid= -o stat= -o lstart=)
}

# sb_trihost_kill_tree <pid> [exclude-pid]: TERM the process and all of its descendants, then KILL
# what is still the same process shortly after. Cheap on purpose: two ps calls and one short wait.
sb_trihost_kill_tree() {
  local snapshot p line
  snapshot="$(sb_trihost_snapshot "$@")"
  while IFS= read -r line; do
    p=${line%%|*}
    [[ -n "$p" ]] || continue
    # A process that already exited is not an error.
    if kill -TERM "$p" 2>/dev/null; then :; fi
  done <<<"$snapshot"
  command -p sleep 0.3
  for p in $(sb_trihost_survivors "$snapshot"); do
    if kill -KILL "$p" 2>/dev/null; then :; fi
  done
}

# Three levels: the launcher applies the overall wall-clock, the supervisor (a child of the
# timeout wrapper) runs the smoke in a process group of its own and, when the wrapper
# signals it, takes down the smoke together with every descendant, so a hung host cannot
# stall run-all-tests nor outlive the run.
if [[ "${SB_TRIHOST_INNER:-0}" != "1" && "${SB_TRIHOST_SUPERVISOR:-0}" != "1" ]]; then
  overall_rc=0
  sb_run_with_timeout "$SB_TRIHOST_OVERALL_TIMEOUT" "tri-host-install-smoke overall" -- \
    env SB_TRIHOST_SUPERVISOR=1 \
      SB_TRIHOST_OVERALL_TIMEOUT="$SB_TRIHOST_OVERALL_TIMEOUT" \
      SB_TRIHOST_CMD_TIMEOUT="$SB_TRIHOST_CMD_TIMEOUT" \
      SB_TRIHOST_DIAG_TIMEOUT="$SB_TRIHOST_DIAG_TIMEOUT" \
      bash "$0" "$@" || overall_rc=$?
  if [[ $overall_rc -eq 124 ]]; then
    echo "ERROR: tri-host install smoke hung — overall timeout ${SB_TRIHOST_OVERALL_TIMEOUT}s" >&2
    echo "ERROR: set SB_TRIHOST_CMD_TIMEOUT / SB_TRIHOST_DIAG_TIMEOUT / SB_TRIHOST_OVERALL_TIMEOUT to tune" >&2
    exit 124
  fi
  exit "$overall_rc"
fi
if [[ "${SB_TRIHOST_INNER:-0}" != "1" ]]; then
  set -m
  smoke_pid=""
  # The trap exists before the smoke does, so a signal in between cannot orphan it.
  trap 'if [[ -n "$smoke_pid" ]]; then sb_trihost_kill_tree "$smoke_pid"; fi; exit 143' TERM INT
  env SB_TRIHOST_INNER=1 bash "$0" "$@" &
  smoke_pid=$!
  smoke_rc=0
  wait "$smoke_pid" || smoke_rc=$?
  exit "$smoke_rc"
fi

# Parent-death watchdog: a supervisor that is SIGKILLed cannot clean up, so the smoke itself
# notices that its parent is gone and takes its own tree down (the watchdog excepted).
sb_trihost_watchdog() {
  local parent="$1" smoke="$2"
  # shellcheck disable=SC2046
  trap 'kill $(jobs -p) 2>/dev/null; exit 0' TERM
  while kill -0 "$parent" 2>/dev/null && kill -0 "$smoke" 2>/dev/null; do
    command -p sleep 1 &
    wait $!
  done
  if kill -0 "$smoke" 2>/dev/null; then sb_trihost_kill_tree "$smoke" "$BASHPID"; fi
}
sb_trihost_watchdog "$PPID" "$$" &
watchdog_pid=$!
trap 'if kill "$watchdog_pid" 2>/dev/null; then :; fi' EXIT

HOST_FILTER="${1:-all}"
if [[ "$HOST_FILTER" == --host ]]; then
  HOST_FILTER="${2:-all}"
fi

PASS=0
FAIL=0
SKIP=0

smoke_pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
smoke_fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
smoke_skip() { echo "SKIP: $1"; SKIP=$((SKIP + 1)); }

# Run command with timeout; stdout/stderr → log. Loud FAIL on hang (rc 124).
# Returns 0 on success, 124 on timeout, else command rc.
run_timed() {
  local label="$1"
  local seconds="$2"
  shift 2
  local log_file rc=0
  # macOS mktemp requires the template to end in XXXXXX (no suffix after).
  log_file="$(mktemp "${TMPDIR:-/tmp}/sb-trihost.XXXXXX")"
  sb_run_with_timeout "$seconds" "$label" -- "$@" >"$log_file" 2>&1 || rc=$?
  if [[ $rc -eq 124 ]]; then
    smoke_fail "${label} (TIMED OUT after ${seconds}s — log ${log_file})"
    echo "ERROR: hang detected for ${label}; refusing to wait forever. Log: ${log_file}" >&2
    return 124
  fi
  if [[ $rc -ne 0 ]]; then
    echo "ERROR: ${label} failed (rc=${rc}). Log: ${log_file}" >&2
    # The log lives in a temp dir that CI discards: show its tail here.
    echo "----- last 40 lines of ${label} log -----" >&2
    tail -n 40 "$log_file" >&2 || true
    echo "----- end of ${label} log -----" >&2
    return "$rc"
  fi
  rm -f "$log_file"
  return 0
}

run_sb_invocations() {
  local label="$1"
  if run_timed "${label}: claims-audit.sh" "$SB_TRIHOST_CMD_TIMEOUT" \
    env RTK_DISABLED=1 bash "${REPO_ROOT}/scripts/claims-audit.sh"; then
    smoke_pass "${label}: claims-audit.sh"
  else
    smoke_fail "${label}: claims-audit.sh"
  fi
  if run_timed "${label}: check-apo-invariants site-doc-freshness" "$SB_TRIHOST_CMD_TIMEOUT" \
    python3 "${REPO_ROOT}/scripts/check-apo-invariants.py" site-doc-freshness; then
    smoke_pass "${label}: check-apo-invariants site-doc-freshness"
  else
    smoke_fail "${label}: check-apo-invariants site-doc-freshness"
  fi
}

# isolate_host_env: HOME alone does not isolate a host install. Drop the
# variables that redirect a host CLI, installer or SB state to real config.
isolate_host_env() {
  unset KAY_HOME CLAUDE_CONFIG_DIR CODEX_HOME \
    SILVER_BULLET_STATE_FILE SILVER_BULLET_BRANCH_FILE \
    SB_RUNTIME_HOME_ROOT SB_RUNTIME_PLUGIN_CACHE_ROOT SB_RUNTIME_STATE_DIR SB_RUNTIME_PRESERVE_STATE_DIR \
    XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
}

smoke_codex() {
  local tmp_home
  tmp_home="$(mktemp -d "${TMPDIR:-/tmp}/sb-trihost-codex.XXXXXX")"
  isolate_host_env
  export HOME="$tmp_home"
  export SILVER_BULLET_RUNTIME=codex
  trap 'rm -rf "$tmp_home"' RETURN

  smoke_pass "codex: isolated HOME ${tmp_home}"
  local attempt=0 install_ok=0 last_rc=0
  while [[ $attempt -lt 3 ]]; do
    last_rc=0
    smoke_args=()
    while IFS= read -r _a; do [[ -n "$_a" ]] && smoke_args+=("$_a"); done < <(sb_trihost_install_args)
    if run_timed "codex: install-codex.sh (attempt $((attempt + 1)))" "$SB_TRIHOST_CMD_TIMEOUT" \
      bash "${REPO_ROOT}/scripts/install-codex.sh" "${smoke_args[@]}"; then
      install_ok=1
      break
    else
      last_rc=$?
    fi
    # Do not retry after a hard timeout — network/git hang will recur.
    if [[ $last_rc -eq 124 ]]; then
      break
    fi
    attempt=$((attempt + 1))
    sleep 2
  done
  if [[ $install_ok -eq 1 ]]; then
    smoke_pass "codex: install-codex.sh"
  else
    smoke_fail "codex: install-codex.sh"
    return
  fi
  # Validate the versioned cache the installer rewrote (and the `current`
  # alias's target), not the alias path itself: the alias resolves into the
  # version dir, whose hooks carry the installer-rewritten absolute paths.
  codex_cache_root="$tmp_home/.codex/plugins/cache/alo-labs-codex/silver-bullet"
  codex_version_dir=""
  shopt -s nullglob
  for _d in "${codex_cache_root}"/*; do
    [[ -d "$_d" && "$(basename "$_d")" != "current" ]] || continue
    if [[ -z "$codex_version_dir" || "$_d" > "$codex_version_dir" ]]; then codex_version_dir="$_d"; fi
  done
  shopt -u nullglob
  if [[ -z "$codex_version_dir" ]]; then codex_version_dir="${codex_cache_root}/current"; fi
  if run_timed "codex: validate-host-install-surface.sh" "$SB_TRIHOST_DIAG_TIMEOUT" \
    bash "${REPO_ROOT}/scripts/validate-host-install-surface.sh" --cache-root "$codex_version_dir" --host codex; then
    smoke_pass "codex: validate-host-install-surface.sh"
  else
    smoke_fail "codex: validate-host-install-surface.sh"
  fi
  if run_timed "codex: sb-diagnostics.sh" "$SB_TRIHOST_DIAG_TIMEOUT" \
    env SB_DIAG_SMOKE=1 SILVER_BULLET_RUNTIME=codex bash "${REPO_ROOT}/scripts/sb-diagnostics.sh"; then
    smoke_pass "codex: sb-diagnostics.sh"
  else
    smoke_fail "codex: sb-diagnostics.sh"
  fi
  run_sb_invocations "codex"
}

smoke_claude() {
  local claude_bin="${CLAUDE_BIN:-$(command -v claude 2>/dev/null || true)}"
  if [[ -z "$claude_bin" || ! -x "$claude_bin" ]]; then
    smoke_skip "claude: CLI not available — install claude CLI or set CLAUDE_BIN"
    return
  fi

  local tmp_home
  tmp_home="$(mktemp -d "${TMPDIR:-/tmp}/sb-trihost-claude.XXXXXX")"
  isolate_host_env
  export HOME="$tmp_home"
  export CLAUDE_BIN="$claude_bin"
  export SILVER_BULLET_RUNTIME=claude
  trap 'rm -rf "$tmp_home"' RETURN

  smoke_pass "claude: isolated HOME ${tmp_home}"
  smoke_args=()
  while IFS= read -r _a; do [[ -n "$_a" ]] && smoke_args+=("$_a"); done < <(sb_trihost_install_args)
  if run_timed "claude: install-claude.sh" "$SB_TRIHOST_CMD_TIMEOUT" \
    env HOME="$tmp_home" CLAUDE_BIN="$claude_bin" bash "${REPO_ROOT}/scripts/install-claude.sh" "${smoke_args[@]}"; then
    smoke_pass "claude: install-claude.sh"
  else
    smoke_fail "claude: install-claude.sh"
    return
  fi
  # Derive the Claude home the way install-claude.sh does, so a relocated
  # CLAUDE_CONFIG_DIR is honoured and this script carries no host-home
  # literal into the Codex package surface (test-install-codex.sh audits it).
  claude_home="${CLAUDE_HOME:-${CLAUDE_CONFIG_DIR:-${tmp_home}/.claude}}"
  claude_cache_root="${claude_home}/plugins/cache/alo-labs/silver-bullet/current"
  if [[ -d "$claude_cache_root" ]]; then
    if run_timed "claude: validate-host-install-surface.sh" "$SB_TRIHOST_DIAG_TIMEOUT" \
      bash "${REPO_ROOT}/scripts/validate-host-install-surface.sh" --cache-root "$claude_cache_root" --host claude; then
      smoke_pass "claude: validate-host-install-surface.sh"
    else
      smoke_fail "claude: validate-host-install-surface.sh"
    fi
  else
    smoke_skip "claude: validate-host-install-surface.sh (no installed cache)"
  fi
  if run_timed "claude: sb-diagnostics.sh" "$SB_TRIHOST_DIAG_TIMEOUT" \
    env SB_DIAG_SMOKE=1 SILVER_BULLET_RUNTIME=claude HOME="$tmp_home" \
    bash "${REPO_ROOT}/scripts/sb-diagnostics.sh"; then
    smoke_pass "claude: sb-diagnostics.sh"
  else
    smoke_fail "claude: sb-diagnostics.sh"
  fi
  run_sb_invocations "claude"
}

echo "=== Tri-host install smoke ==="
echo "REPO_ROOT=${REPO_ROOT}"
echo "timeouts: overall=${SB_TRIHOST_OVERALL_TIMEOUT}s cmd=${SB_TRIHOST_CMD_TIMEOUT}s diag=${SB_TRIHOST_DIAG_TIMEOUT}s (via $(sb_timeout_bin))"
echo "install source: ${SB_TRIHOST_SOURCE} (SB_TRIHOST_SOURCE=local for the fat checkout path)"
echo ""

case "$HOST_FILTER" in
  all)
    smoke_codex
    smoke_claude
    ;;
  codex) smoke_codex ;;
  claude) smoke_claude ;;
  *)
    echo "Unknown host: $HOST_FILTER (use all|codex|claude)" >&2
    exit 2
    ;;
esac

total=$((PASS + FAIL + SKIP))
echo ""
echo "Tri-host smoke: ${PASS} passed, ${FAIL} failed, ${SKIP} skipped (${total} checks)"

[[ "$FAIL" -eq 0 ]]
