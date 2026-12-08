#!/usr/bin/env bash
# reconcile-recommended-tools.sh — consent-aware probe/repair engine for the opt-in tools.
# Only this script is executable; component libs are sourced helpers.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# One backup per run: sb_host_config keeps the user's file as it was before the run's first change.
export SB_INSTALL_RUN_START="${SB_INSTALL_RUN_START:-$(date +%s)}"
if [[ -d "${SCRIPT_DIR}/lib/recommended-tools" ]]; then
  RT_LIB="${SCRIPT_DIR}/lib/recommended-tools"
elif [[ -d "${SCRIPT_DIR}/recommended-tools" ]]; then
  RT_LIB="${SCRIPT_DIR}/recommended-tools"
else
  RT_LIB="${SCRIPT_DIR}/lib/recommended-tools"
fi
RT_REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

RT_PROJECT_ROOT=""
RT_HOST="claude"
RT_MODE="verify"
RT_SCOPE="all"
RT_FORMAT="text"
RT_ENTRY_POINT=""
RT_CONFIG_FILE=""
RT_AUTH_ERROR=""

usage() {
  cat <<'EOF'
Usage: bash scripts/reconcile-recommended-tools.sh [options]

Consent-aware probe/reconcile engine for the opt-in tools Alumnium and search-cli.
(Graphify, agentmemory and LeanCTX belong to Optimax: docs/OPTIMAX.md.)

Options:
  --project-root <path>     Canonical SB project root (required for project scope)
  --host <claude|...>       Target host (default: claude)
  --mode verify|plan|apply  verify/plan are read-only; apply mutates (default: verify)
  --scope project|host|packages|all
  --format text|json
  --entry-point init|update|installer|doctor-fix  Required for --mode apply
  -h, --help

Authorization:
  apply requires exactly one --entry-point.
  entry-point with verify/plan fails closed.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project-root|--host|--mode|--scope|--format|--entry-point)
      # A trailing option has no value; `shift 2` would abort silently under set -e.
      if [[ $# -lt 2 ]]; then echo "ERROR: $1 requires a value" >&2; usage >&2; exit 2; fi
      case "$1" in
        --project-root) RT_PROJECT_ROOT="$2" ;;
        --host) RT_HOST="${2:-claude}" ;;
        --mode) RT_MODE="${2:-verify}" ;;
        --scope) RT_SCOPE="${2:-all}" ;;
        --format) RT_FORMAT="${2:-text}" ;;
        --entry-point) RT_ENTRY_POINT="$2" ;;
      esac
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$RT_PROJECT_ROOT" ]]; then
  RT_PROJECT_ROOT="$(pwd)"
  if git -C "$RT_PROJECT_ROOT" rev-parse --show-toplevel >/dev/null 2>&1; then
    RT_PROJECT_ROOT="$(git -C "$RT_PROJECT_ROOT" rev-parse --show-toplevel)"
  fi
fi
RT_PROJECT_ROOT="$(cd "$RT_PROJECT_ROOT" && pwd -P)"

export RT_PROJECT_ROOT RT_HOST RT_MODE RT_SCOPE RT_FORMAT RT_ENTRY_POINT RT_REPO_ROOT

# shellcheck source=lib/recommended-tools/common.sh
source "${RT_LIB}/common.sh"
rt_init_paths

if ! rt_validate_host "$RT_HOST"; then
  if [[ "$RT_FORMAT" == "json" ]]; then
    jq -n --arg err "unknown host: ${RT_HOST} (allowed: claude|codex|opencode|pi|goose|hermes)" \
      '{schema:"1.0.0",ok:false,error:$err,components:[]}'
  else
    echo "ERROR: unknown host: ${RT_HOST} (allowed: claude|codex|opencode|pi|goose|hermes)" >&2
  fi
  exit 2
fi

RT_CONFIG_FILE="$(rt_project_config || true)"
export RT_CONFIG_FILE

if ! rt_validate_authorization; then
  if [[ "$RT_FORMAT" == "json" ]]; then
    jq -n --arg err "${RT_AUTH_ERROR:-authorization_failed}" \
      '{schema:"1.0.0",ok:false,error:$err,components:[]}'
  else
    echo "ERROR: ${RT_AUTH_ERROR:-authorization_failed}" >&2
  fi
  exit 2
fi

# shellcheck source=lib/recommended-tools/probe-alumnium.sh
source "${RT_LIB}/probe-alumnium.sh"
# shellcheck source=lib/recommended-tools/probe-search_cli.sh
source "${RT_LIB}/probe-search_cli.sh"

declare -a RT_COMPONENT_RESULTS=()
declare -a RT_ALL_FAILURES=()

rt_run_component() {
  local component="$1" probe_fn repair_fn probe_json repair_json merged
  rt_scope_includes_component "$component" || return 0
  probe_fn="rt_probe_${component}"
  repair_fn="rt_repair_${component}"
  probe_json=""
  if declare -f "$probe_fn" >/dev/null 2>&1; then
    probe_json="$("$probe_fn")"
  fi
  if [[ "$RT_MODE" == "apply" && -n "$probe_json" ]]; then
    local repairable
    repairable="$(printf '%s' "$probe_json" | jq -r '.repairable // false')"
    if [[ "$repairable" == "true" ]] && declare -f "$repair_fn" >/dev/null 2>&1; then
      repair_json="$("$repair_fn")"
      if declare -f "$probe_fn" >/dev/null 2>&1; then
        probe_json="$("$probe_fn")"
      fi
      merged="$(jq -n --argjson probe "$probe_json" --argjson repair "$repair_json" \
        '$probe + {actions:$repair.actions, failures:$repair.failures}')"
      probe_json="$merged"
      while IFS= read -r f; do
        [[ -n "$f" ]] && RT_ALL_FAILURES+=("$f")
      done < <(printf '%s' "$repair_json" | jq -r '.failures[]? // empty')
    fi
  fi
  [[ -n "$probe_json" ]] && RT_COMPONENT_RESULTS+=("$probe_json")
}

rt_run_component alumnium
rt_run_component search_cli

unknown_keys_json='[]'
_rt_cfg="${RT_PROJECT_ROOT}/.silver-bullet.json"
if [[ -f "$_rt_cfg" ]]; then
  unknown_keys_json="$(jq -c --argjson allow "$(printf '%s\n' "${RT_COMPONENT_IDS[@]}" "${RT_LEGACY_COMPONENT_IDS[@]}" | jq -R -s 'split("\n")|map(select(length>0))')" '
    (.recommended_tools // {}) | keys | map(select(. as $k | ($allow | index($k) | not)))
  ' "$_rt_cfg" 2>/dev/null || echo '[]')"
fi

components_json="$(printf '%s\n' ${RT_COMPONENT_RESULTS[@]+"${RT_COMPONENT_RESULTS[@]}"} | jq -s '.')"
ok=true
if printf '%s' "$components_json" | jq -e '[.[] | select(.canonical_state == "failed" or .canonical_state == "repairable")] | length > 0' >/dev/null; then
  ok=false
fi

result_json="$(jq -n \
  --arg schema "$RT_RESULT_SCHEMA_VERSION" \
  --arg mode "$RT_MODE" \
  --arg scope "$RT_SCOPE" \
  --arg host "$RT_HOST" \
  --arg project_root "$RT_PROJECT_ROOT" \
  --arg entry_point "${RT_ENTRY_POINT:-}" \
  --argjson ok "$ok" \
  --argjson components "$components_json" \
  --argjson failures "$(printf '%s\n' "${RT_ALL_FAILURES[@]:-}" | jq -R -s 'split("\n")|map(select(length>0))')" \
  --argjson unknown_keys "$unknown_keys_json" \
  '{
    schema: $schema,
    ok: $ok,
    mode: $mode,
    scope: $scope,
    host: $host,
    project_root: $project_root,
    entry_point: (if $entry_point == "" then null else $entry_point end),
    components: $components,
    failures: $failures,
    unknown_keys: $unknown_keys
  }')"

if [[ "$RT_FORMAT" == "json" ]]; then
  printf '%s\n' "$result_json"
else
  echo "=== reconcile-recommended-tools (${RT_MODE}/${RT_SCOPE} host=${RT_HOST}) ==="
  printf '%s\n' "$result_json" | jq -r '.components[] | "\(.component): \(.canonical_state) (activation=\(.activation_status))"'
  [[ "$ok" == true ]] || exit 1
fi

[[ "$ok" == true ]] || exit 1
