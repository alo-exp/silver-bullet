#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CODEX_ISOLATION_HELPER="${SCRIPT_DIR}/../live/lib/codex-cli-isolation.sh"
KAY_ISOLATION_HELPER="${SCRIPT_DIR}/../live/lib/kay-codex-isolation.sh"
EVIDENCE_GUARD_HELPER="${SCRIPT_DIR}/../live/lib/evidence-guard.sh"
CODEX_HOOK_TRANSPLANT_HELPER="${SCRIPT_DIR}/../live/lib/codex-hook-transplant.sh"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
fi
if [[ -f "$CODEX_HOOK_TRANSPLANT_HELPER" ]]; then
  # shellcheck source=tests/live/lib/codex-hook-transplant.sh
  source "$CODEX_HOOK_TRANSPLANT_HELPER"
fi
SCENARIO_DIR="${SCRIPT_DIR}/scenarios"
DEPENDENCY_PREFLIGHT_SCRIPT="${SCRIPT_DIR}/dependency-access-preflight.sh"
HOOK_PREFLIGHT_SCRIPT="${SCRIPT_DIR}/hook-delivery-preflight.sh"
RECOMMENDED_TOOLS_PREFLIGHT_SCRIPT="${SCRIPT_DIR}/recommended-tools-preflight.sh"
HOST_E2E_LIVE_MATRIX_FILE="${SB_RUNTIME_STATE_DIR}/e2e-live-matrix"
HOST_INLINE_E2E_MATRIX_FILE="${SB_RUNTIME_STATE_DIR}/inline-e2e-matrix"
# shellcheck source=tests/live/lib/evidence-guard.sh
source "$EVIDENCE_GUARD_HELPER"
SCENARIOS=(
  "${SCENARIO_DIR}/test-e2e-live-hook-failures.sh"
)
# Kay inline full-surface journey (todo-app) retired — primary live gate is Claude
# supervised matrix per enterprise-grade-test-app/docs/WORKFLOW_E2E_MATRIX.md.
# Legacy journey retained at scenarios/test-e2e-live-full-surface-journey.sh for reference.
LEGACY_SCENARIOS=(
  "${SCENARIO_DIR}/test-e2e-live-full-surface-journey.sh"
)
if [[ "${SB_E2E_LIVE_INCLUDE_LEGACY_JOURNEY:-0}" == "1" ]]; then
  SCENARIOS+=("${LEGACY_SCENARIOS[@]}")
fi
RUNTIMES=()
full_matrix_requested=false
# matrix=inline-full-surface is release evidence for the inline full-surface journey: it is
# written only when that journey ran (and, as every scenario, passed) in this run.
inline_journey_ran=false
export CODEX_INTERACTIVE_TIMEOUT="${CODEX_INTERACTIVE_TIMEOUT:-300}"

if [[ -n "${SB_E2E_LIVE_RUNTIMES:-}" ]]; then
  # shellcheck disable=SC2206
  RUNTIMES=(${SB_E2E_LIVE_RUNTIMES})
else
  RUNTIMES=(claude)
fi

runtime_model_provider() {
  local runtime="$1"
  if [[ -n "${SB_LIVE_CODEX_MODEL_PROVIDER:-}" ]]; then
    printf '%s\n' "$SB_LIVE_CODEX_MODEL_PROVIDER"
  elif [[ "$runtime" == "kay" ]]; then
    printf 'minimax\n'
  fi
}

runtime_model() {
  local runtime="$1"
  if [[ -n "${SB_LIVE_CODEX_MODEL:-}" ]]; then
    printf '%s\n' "$SB_LIVE_CODEX_MODEL"
  elif [[ "$runtime" == "kay" ]]; then
    printf 'MiniMax-M3\n'
  fi
}

runtime_reasoning_effort() {
  if [[ -n "${SB_LIVE_CODEX_REASONING_EFFORT:-}" ]]; then
    printf '%s\n' "$SB_LIVE_CODEX_REASONING_EFFORT"
  else
    printf 'low\n'
  fi
}

if [[ ${#RUNTIMES[@]} -eq 2 ]]; then
  has_claude=false
  has_codex=false
  for runtime in "${RUNTIMES[@]}"; do
    [[ "$runtime" == "claude" ]] && has_claude=true
    [[ "$runtime" == "codex" || "$runtime" == "kay" ]] && has_codex=true
  done
  if [[ "$has_claude" == true && "$has_codex" == true ]]; then
    full_matrix_requested=true
  fi
fi

# --sha/--results (P10, workflow shape): bind to the exact commit and record a
# sanitised results file before cleanup. Unknown args other than --list fail via the
# scenarios path; these two flags are consumed here and never reach scenarios.
SB_E2E_EXPECTED_SHA=""
SB_E2E_REQUIRE_LIVE="${SB_E2E_REQUIRE_LIVE:-0}"
SB_E2E_RESULTS_FILE="${SB_RC_MATRIX_RESULTS:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sha) SB_E2E_EXPECTED_SHA="$2"; shift 2 ;;
    --results) SB_E2E_RESULTS_FILE="$2"; shift 2 ;;
    --require-live) SB_E2E_REQUIRE_LIVE=1; shift ;;
    --list) printf '%s\n' "${SCENARIOS[@]}"; exit 0 ;;
    *) break ;;
  esac
done
# Require-live with no requested host CLI available is "unavailable", never a
  # silent pass: record it before any scenario work.
if [[ "$SB_E2E_REQUIRE_LIVE" == "1" ]]; then
  _sb_e2e_any_cli=false
  for _sb_e2e_rt in "${RUNTIMES[@]}"; do
    case "$_sb_e2e_rt" in
      claude) _sb_e2e_bin="${CLAUDE_BIN:-claude}" ;;
      *) _sb_e2e_bin="${CODEX_BIN:-$_sb_e2e_rt}" ;;
    esac
    command -v "$_sb_e2e_bin" >/dev/null 2>&1 && _sb_e2e_any_cli=true
  done
  if [[ "$_sb_e2e_any_cli" != true ]]; then
    echo "ERROR: e2e-live require-live: unavailable (no host CLI for: ${RUNTIMES[*]})" >&2
    if [[ -n "$SB_E2E_RESULTS_FILE" ]]; then
      mkdir -p "$(dirname "$SB_E2E_RESULTS_FILE")"
      printf '{"commit":"%s","expected_sha":"%s","status":"unavailable","cells":[]}\n' \
        "$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)" "$SB_E2E_EXPECTED_SHA" >"$SB_E2E_RESULTS_FILE" || true
    fi
    exit 1
  fi
fi
if [[ -n "$SB_E2E_EXPECTED_SHA" ]]; then
  _sb_e2e_head="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
  if [[ -n "$_sb_e2e_head" && "$SB_E2E_EXPECTED_SHA" != "$_sb_e2e_head" ]]; then
    echo "ERROR: e2e-live sha mismatch: expected $SB_E2E_EXPECTED_SHA, HEAD is $_sb_e2e_head" >&2
    if [[ -n "$SB_E2E_RESULTS_FILE" ]]; then
      mkdir -p "$(dirname "$SB_E2E_RESULTS_FILE")"
      printf '{"commit":"%s","expected_sha":"%s","status":"sha-mismatch","cells":[]}\n' "$_sb_e2e_head" "$SB_E2E_EXPECTED_SHA" >"$SB_E2E_RESULTS_FILE" || true
    fi
    exit 1
  fi
fi

echo "========================================"
echo "  Silver Bullet Enterprise Live E2E Suite"
echo "========================================"
echo ""
echo "WARNING: These tests default to Claude CLI against the enterprise-grade-test-app fixture."
echo "Default provider/model: runtime-aware (Claude: native config; Codex/Kay: isolated Codex-compatible)."
echo ""

# Every release-evidence file in the operator's state dir is snapshotted now. The EXIT trap
# restores the ones this runner does not own (release-live-matrix, quality-gate-state,
# verify-tests-state), tears down any isolated Codex/Kay home, and writes the two matrix markers
# this runner owns only after a complete pass (R14-03, R14-06, R14-15). A scenario never writes
# release evidence.
PENDING_E2E_MARKER=""
PENDING_INLINE_MARKER=false
sb_evidence_snapshot "$SB_RUNTIME_STATE_DIR" "$REPO_ROOT"
sb_evidence_restore e2e-live-matrix inline-e2e-matrix

runner_exit() {
  local rc=$?
  trap - EXIT INT TERM
  if declare -F teardown_codex_cli_isolation >/dev/null 2>&1; then
    teardown_codex_cli_isolation || true
  fi
  if declare -F teardown_kay_codex_isolation >/dev/null 2>&1; then
    teardown_kay_codex_isolation || true
  fi
  sb_evidence_restore e2e-live-matrix inline-e2e-matrix
  if [[ "$rc" -eq 0 && -n "$PENDING_E2E_MARKER" ]]; then
    sb_evidence_write_marker "$HOST_E2E_LIVE_MATRIX_FILE" "$PENDING_E2E_MARKER" "$REPO_ROOT"
    if [[ "$PENDING_INLINE_MARKER" == true ]]; then
      sb_evidence_write_marker "$HOST_INLINE_E2E_MATRIX_FILE" "inline-full-surface" "$REPO_ROOT"
    fi
  fi
  # Results JSON survives cleanup: written before discard finishes, from the
  # markers this run earned (status mirrors the marker outcome, no secrets).
  if [[ -n "${SB_E2E_RESULTS_FILE:-}" ]]; then
    mkdir -p "$(dirname "$SB_E2E_RESULTS_FILE")" 2>/dev/null || true
    _sb_e2e_cells="[]"
    if [[ "$rc" -eq 0 && -n "$PENDING_E2E_MARKER" ]]; then
      _sb_e2e_cells="[\"e2e-live\"]"
    fi
    printf '{"commit":"%s","expected_sha":"%s","status":"%s","marker":"%s","cells":%s}\n' \
      "$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)" "${SB_E2E_EXPECTED_SHA:-}" \
      "$([[ "$rc" -eq 0 ]] && printf 'pass' || printf 'fail')" "${PENDING_E2E_MARKER:-}" "$_sb_e2e_cells" >"$SB_E2E_RESULTS_FILE" 2>/dev/null || true
    python3 - "$SB_E2E_RESULTS_FILE" "$SB_E2E_REQUIRE_LIVE" "$rc" >/dev/null 2>&1 <<'PYEOF2' || true
import json, sys
path, require_live, rc = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path, encoding="utf-8") as fh:
        doc = json.load(fh)
except Exception:
    doc = {}
doc["require_live"] = require_live == "1"
doc["acceptance"] = rc == "0"
with open(path, "w", encoding="utf-8") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
PYEOF2
  fi
  sb_evidence_discard
  exit "$rc"
}
trap runner_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

TOTAL_FAIL=0
TOTAL_PASS=0

run_scenario() {
  local runtime="$1"
  local scenario="$2"
  local provider
  local model
  local reasoning
  provider="$(runtime_model_provider "$runtime")"
  model="$(runtime_model "$runtime")"
  reasoning="$(runtime_reasoning_effort)"
  echo ""
  echo "--- [$runtime] Running: $(basename "$scenario") ---"
  if SB_E2E_LIVE_RUNTIME="$runtime" \
    SB_ORCHESTRATOR_PARENT=0 \
    SB_LIVE_CODEX_MODEL_PROVIDER="$provider" \
    SB_LIVE_CODEX_MODEL="$model" \
    SB_LIVE_CODEX_REASONING_EFFORT="$reasoning" \
    bash "$scenario"; then
    echo "SCENARIO PASSED: [$runtime] $(basename "$scenario")"
    TOTAL_PASS=$((TOTAL_PASS + 1))
    return 0
  fi
  echo "SCENARIO FAILED: [$runtime] $(basename "$scenario")"
  TOTAL_FAIL=$((TOTAL_FAIL + 1))
  return 1
}

run_dependency_preflight() {
  local runtime="$1"
  local marker_file
  local provider
  local model
  local reasoning
  provider="$(runtime_model_provider "$runtime")"
  model="$(runtime_model "$runtime")"
  reasoning="$(runtime_reasoning_effort)"

  marker_file="$(mktemp "${TMPDIR:-/tmp}/sb-e2e-live-dependency-preflight-${runtime}.XXXXXX")"
  export E2E_LIVE_DEPENDENCY_PREFLIGHT_FILE="$marker_file"

  if ! SB_E2E_LIVE_RUNTIME="$runtime" \
    SB_LIVE_CODEX_MODEL_PROVIDER="$provider" \
    SB_LIVE_CODEX_MODEL="$model" \
    SB_LIVE_CODEX_REASONING_EFFORT="$reasoning" \
    bash "$DEPENDENCY_PREFLIGHT_SCRIPT"; then
    rm -f "$marker_file"
    unset E2E_LIVE_DEPENDENCY_PREFLIGHT_FILE
    return 1
  fi
}

run_hook_preflight() {
  local runtime="$1"
  local marker_file
  local provider
  local model
  local reasoning
  provider="$(runtime_model_provider "$runtime")"
  model="$(runtime_model "$runtime")"
  reasoning="$(runtime_reasoning_effort)"

  marker_file="$(mktemp "${TMPDIR:-/tmp}/sb-e2e-live-hook-preflight-${runtime}.XXXXXX")"
  export E2E_LIVE_HOOK_PREFLIGHT_FILE="$marker_file"

  if ! SB_E2E_LIVE_RUNTIME="$runtime" \
    SB_LIVE_CODEX_MODEL_PROVIDER="$provider" \
    SB_LIVE_CODEX_MODEL="$model" \
    SB_LIVE_CODEX_REASONING_EFFORT="$reasoning" \
    bash "$HOOK_PREFLIGHT_SCRIPT"; then
    rm -f "$marker_file"
    unset E2E_LIVE_HOOK_PREFLIGHT_FILE
    return 1
  fi
}

run_recommended_tools_preflight() {
  local runtime="$1"
  local provider
  local model
  local reasoning
  provider="$(runtime_model_provider "$runtime")"
  model="$(runtime_model "$runtime")"
  reasoning="$(runtime_reasoning_effort)"

  if ! SB_E2E_LIVE_RUNTIME="$runtime" \
    SB_LIVE_CODEX_MODEL_PROVIDER="$provider" \
    SB_LIVE_CODEX_MODEL="$model" \
    SB_LIVE_CODEX_REASONING_EFFORT="$reasoning" \
    bash "$RECOMMENDED_TOOLS_PREFLIGHT_SCRIPT"; then
    return 1
  fi
}

for runtime in "${RUNTIMES[@]}"; do
  case "$runtime" in
    claude|codex|kay)
      ;;
    *)
      echo "ERROR: unsupported agent: $runtime"
      exit 1
      ;;
  esac

  if [[ "$runtime" == "claude" ]]; then
    if ! "${CLAUDE_BIN:-claude}" --version >/dev/null 2>&1; then
      echo "ERROR: claude CLI not found or not working at ${CLAUDE_BIN:-claude} (set CLAUDE_BIN or put claude on PATH)"
      exit 1
    fi
  elif [[ "$runtime" == "codex" ]]; then
    # shellcheck source=tests/live/lib/codex-cli-isolation.sh
    source "$CODEX_ISOLATION_HELPER"
    setup_codex_cli_isolation
    if [[ -z "${CODEX_BIN:-}" ]] || ! "$CODEX_BIN" --version >/dev/null 2>&1; then
      echo "ERROR: native Codex CLI not found or not working"
      exit 1
    fi
    if ! sync_install_generated_codex_user_hooks "$HOME" "codex"; then
      echo "ERROR: codex hook-surface refresh failed"
      exit 1
    fi
  else
    # shellcheck source=tests/live/lib/kay-codex-isolation.sh
    source "$KAY_ISOLATION_HELPER"
    setup_kay_codex_isolation
    if [[ -z "${CODEX_BIN:-}" ]] || ! "$CODEX_BIN" --version >/dev/null 2>&1; then
      echo "ERROR: Kay CLI not found or not working"
      exit 1
    fi
    if ! sync_install_generated_codex_user_hooks "$KAY_HOME" "kay"; then
      echo "ERROR: kay hook-surface refresh failed"
      exit 1
    fi
  fi

  if ! run_dependency_preflight "$runtime"; then
    if [[ "$runtime" != "claude" ]]; then
      if ! run_dependency_preflight "$runtime"; then
        echo "ERROR: dependency-access preflight failed for runtime: $runtime after hook-surface refresh"
        exit 1
      fi
    else
      echo "ERROR: dependency-access preflight failed for runtime: $runtime"
      exit 1
    fi
  fi

  if ! run_hook_preflight "$runtime"; then
    echo "ERROR: hook-delivery preflight failed for runtime: $runtime"
    echo "ERROR: live E2E cannot establish Silver Bullet hook enforcement for this runtime."
    exit 1
  fi

  if ! run_recommended_tools_preflight "$runtime"; then
    echo "ERROR: recommended-tools preflight failed for runtime: $runtime"
    echo "ERROR: live E2E requires all recommended tools opted in and host CLIs/MCP wired."
    exit 1
  fi

  for scenario in "${SCENARIOS[@]}"; do
    if [[ ! -f "$scenario" ]]; then
      # A missing scenario is a failure, never a silent skip (R14-12).
      echo "SCENARIO MISSING: [$runtime] $(basename "$scenario")"
      TOTAL_FAIL=$((TOTAL_FAIL + 1))
      continue
    fi
    if run_scenario "$runtime" "$scenario" && [[ "$scenario" == "${LEGACY_SCENARIOS[0]}" ]]; then
      inline_journey_ran=true
    fi
  done

  if [[ -n "${E2E_LIVE_DEPENDENCY_PREFLIGHT_FILE:-}" ]]; then
    rm -f "$E2E_LIVE_DEPENDENCY_PREFLIGHT_FILE"
    unset E2E_LIVE_DEPENDENCY_PREFLIGHT_FILE
  fi
  if [[ -n "${E2E_LIVE_HOOK_PREFLIGHT_FILE:-}" ]]; then
    rm -f "$E2E_LIVE_HOOK_PREFLIGHT_FILE"
    unset E2E_LIVE_HOOK_PREFLIGHT_FILE
  fi

  if [[ "$runtime" == "codex" ]]; then
    teardown_codex_cli_isolation
  elif [[ "$runtime" == "kay" ]]; then
    teardown_kay_codex_isolation
  fi
done

expected_passes=$(( ${#SCENARIOS[@]} * ${#RUNTIMES[@]} ))

echo ""
echo "========================================"
if [[ $TOTAL_FAIL -gt 0 ]]; then
  echo "  OVERALL: ${TOTAL_FAIL} scenario(s) FAILED"
  exit 1
fi
if [[ $expected_passes -eq 0 || $TOTAL_PASS -ne $expected_passes ]]; then
  echo "  OVERALL: NOT-RUN: ${TOTAL_PASS} of ${expected_passes} expected scenario runs passed; no release marker is written"
  exit 1
fi

if [[ "$full_matrix_requested" == true ]]; then
  PENDING_E2E_MARKER="full-claude-codex"
elif [[ ${#RUNTIMES[@]} -eq 1 && "${RUNTIMES[0]}" == "claude" ]]; then
  PENDING_E2E_MARKER="claude-only"
elif [[ ${#RUNTIMES[@]} -eq 1 && ( "${RUNTIMES[0]}" == "codex" || "${RUNTIMES[0]}" == "kay" ) ]]; then
  PENDING_E2E_MARKER="codex-only"
fi

if [[ -n "$PENDING_E2E_MARKER" ]]; then
  if [[ "$inline_journey_ran" == true ]]; then
    PENDING_INLINE_MARKER=true
  else
    echo "  NOTE: inline-e2e-matrix not written: the inline full-surface journey did not run (SB_E2E_LIVE_INCLUDE_LEGACY_JOURNEY=1 runs it)."
  fi
else
  echo "  NOTE: E2E release marker not written because the full Claude/Codex matrix was not run."
fi
echo "  OVERALL: ALL SCENARIOS PASSED"
exit 0
