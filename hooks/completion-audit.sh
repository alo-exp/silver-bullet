#!/usr/bin/env bash
set -euo pipefail
trap 'exit 0' ERR

# Read-only MCP tools (Gmail, Context7, file reads, searches...) cannot deliver: leave before sourcing the
# libraries, which dominate the cost of a call. The tool name is the top-level JSON field (never a text search of the
# payload: a nested "tool_name" key in tool_input must not decide), and only a read-style suffix skips the gate.
input=$(cat)
_ca_prefilter_tool=""
if command -v jq >/dev/null 2>&1; then
  _ca_prefilter_tool="$(printf '%s' "$input" | jq -r '.tool_name // "" | if type == "string" then . else "" end' 2>/dev/null || true)"
fi
case "$_ca_prefilter_tool" in
  mcp__*)
    case "${_ca_prefilter_tool##*__}" in
      get_* | list_* | search_* | read_* | query* | resolve* | fetch* | find* | describe* | whoami) exit 0 ;;
    esac
    ;;
esac

_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/lib" && pwd)"
# jq-gate.sh is a required file too (it holds the missing-module and missing-jq gates), and it must be
# checked before hook-bootstrap.sh sources it: an unreadable file would trip the ERR trap and exit 0.
# Without it the hook cannot judge the payload with its libraries, so it decides on the raw text with
# plain Bash: an SB project (a directory holding .silver-bullet.json and silver-bullet.md, found the way
# the project gate walks: up from the cwd to the first .git, or SILVER_BULLET_PROJECT_ROOT), a shell tool
# and a delivery verb anywhere in the payload (the pattern of jq-gate.sh's _SB_JQ_DELIVERY_RE; a JSON
# "\n" counts as a line break) get a static deny, for the event the payload names.
if [[ ! -r "${_lib_dir}/jq-gate.sh" ]]; then
  # A directory is a project when it holds both contract files.
  _ca_contract_files=(.silver-bullet.json silver-bullet.md)
  _ca_has_contract() {
    local f
    for f in "${_ca_contract_files[@]}"; do [[ -f "${1}/${f}" ]] || return 1; done
  }
  _ca_dir="${PWD}"
  _ca_in_project=false
  _ca_root="${SILVER_BULLET_PROJECT_ROOT:-}"
  [[ -n "$_ca_root" ]] && _ca_has_contract "${_ca_root%/}" && _ca_in_project=true
  while [[ "$_ca_in_project" == false && -n "$_ca_dir" ]]; do
    _ca_has_contract "$_ca_dir" && _ca_in_project=true
    [[ -d "${_ca_dir}/.git" ]] && break
    _ca_dir="${_ca_dir%/*}"
  done
  if [[ "$_ca_in_project" == true ]] &&
    [[ "$input" =~ \"tool_name\"[[:space:]]*:[[:space:]]*\"(Bash|Shell|shell|exec_command)\" ]] &&
    [[ "$input" =~ (^|[^[:alnum:]_-]|\\n)(git[[:space:]]+(commit|push|write-tree|commit-tree|update-ref|hash-object)|gh[[:space:]]+(pr[[:space:]]+(create|merge)|release[[:space:]]+create)|deploy)([^[:alnum:]_-]|$) ]]; then
    _ca_reason='🛑 ENFORCEMENT BLOCKED — a required Silver Bullet module is missing (jq-gate.sh), so this delivery command cannot be verified.\n\nReinstall Silver Bullet (which restores jq-gate.sh), then retry. Read-only commands are not affected.'
    if [[ "$input" =~ \"hook_event_name\"[[:space:]]*:[[:space:]]*\"PostToolUse\" ]]; then
      printf '{"decision":"block","reason":"%s"}' "$_ca_reason"
    else
      printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}' "$_ca_reason"
    fi
  fi
  exit 0
fi
# shellcheck source=lib/hook-bootstrap.sh
source "${_lib_dir}/hook-bootstrap.sh"
# shellcheck source=lib/trivial-bypass.sh
source "${_lib_dir}/trivial-bypass.sh"
# A missing module (a partial plugin copy, a staged install, a bad upgrade) must
# fail closed, like a missing jq: sourcing it would fail, trip the ERR trap, and
# exit 0 — letting every delivery command through. Check every module first; on
# a gap, source what is present (so classify.sh can still classify), then block
# delivery in an initiated project with a reinstall message, naming the file.
_ca_missing_mod=""
for _ca_mod in classify gates state-helpers planning-tier change-class release-decision deploy-tier; do
  if [[ -r "${_lib_dir}/completion-audit/${_ca_mod}.sh" ]]; then
    # shellcheck source=/dev/null
    source "${_lib_dir}/completion-audit/${_ca_mod}.sh" || _ca_missing_mod="${_ca_missing_mod:+${_ca_missing_mod} }completion-audit/${_ca_mod}.sh"
  else
    _ca_missing_mod="${_ca_missing_mod:+${_ca_missing_mod} }completion-audit/${_ca_mod}.sh"
  fi
done
if [[ -n "$_ca_missing_mod" ]]; then
  sb_missing_module_delivery_gate "completion-audit" "$_ca_missing_mod" "$input" ca_classify_command
  exit 0
fi

if declare -f sb_hook_exit_on_cert_run >/dev/null 2>&1; then
  sb_hook_exit_on_cert_run
elif declare -f sb_cert_run_bypass_active >/dev/null 2>&1 && sb_cert_run_bypass_active; then
  exit 0
fi

# Detect hook event type (PreToolUse vs PostToolUse) — best-effort without jq
hook_event="PostToolUse"
if command -v jq >/dev/null 2>&1; then
  hook_event=$(printf '%s' "$input" | jq -r '.hook_event_name // "PostToolUse"')
fi

# Emit a block in the correct format for the hook event type
emit_block() {
  local reason="$1"
  local json_reason
  # Only reached with jq present: without jq the hook exits through jq-gate.sh below.
  json_reason=$(printf '%s' "$reason" | jq -Rs '.')
  sb_hook_audit_record "completion-audit" "$hook_event" "deny" "$reason" "${cmd:-}"
  if [[ "$hook_event" == "PreToolUse" ]]; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}' "$json_reason"
  else
    printf '{"decision":"block","reason":%s,"hookSpecificOutput":{"message":%s}}' "$json_reason" "$json_reason"
  fi
}

if ! command -v jq >/dev/null 2>&1; then
  # jq-gate.sh (R1-29): in an SB project, block only commands this hook's own classifier
  # calls delivery (it emits the deny for the payload's event and exits); jq installs,
  # other commands, other tools and non-SB repositories pass.
  sb_jq_missing_delivery_gate "completion-audit" "" "$input" ca_classify_command
  exit 0
fi

capture_evidence_warn() {
  # shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
  EVIDENCE_SCHEMA_WARN="$1"
}

# Extract the command being run
if declare -f sb_tool_name >/dev/null 2>&1; then
  tool_name="$(sb_tool_name "$input")"
else
  tool_name=$(printf '%s' "$input" | jq -r '.tool_name // ""')
fi
mcp_payload=""
case "$tool_name" in
  mcp__* | MCP)
    # MCP tools (the GitHub server's create/merge/push tools) are judged by the analyser from the payload
    mcp_payload="$input"
    cmd="$tool_name"
    ;;
  *)
    if declare -f sb_tool_is_shell_like >/dev/null 2>&1; then
      sb_tool_is_shell_like "$tool_name" || exit 0
    fi
    if declare -f sb_tool_command_string >/dev/null 2>&1; then
      cmd="$(sb_tool_command_string "$input")"
    else
      cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""')
    fi
    ;;
esac
[[ -z "$cmd" ]] && exit 0

# the directory the command runs in: the payload cwd (Claude) or workdir (Codex), not this hook's own $PWD; a
# payload naming a directory that does not exist makes a push final delivery (ca_base_bad)
ca_base_bad=0
# shellcheck disable=SC2034  # ca_base_bad is read by ca_push_targets_default_branch (lib/completion-audit/classify.sh)
ca_base_dir="$(ca_payload_base_dir "$input")" || ca_base_bad=1
# the cwd as the host spelled it (a symbolic link is not resolved): the push scope refuses a `cd ..` through one
SB_PUSH_LOGICAL_CWD="$(printf '%s' "$input" | jq -r '(.cwd // "") | if type == "string" then . else "" end')"
export SB_PUSH_LOGICAL_CWD
ca_classify_command "$cmd" "$mcp_payload" "$ca_base_dir" || exit 0

# ── Error handler: warn and exit 0 on unexpected failure ─────────────────────
# A delivery command that reaches this point is gated: an unexpected failure must not let it through
# (R1-09). On PreToolUse the error becomes a deny that says how to proceed; PostToolUse only warns.
_ca_internal_error() {
  if [[ "$hook_event" == "PreToolUse" ]]; then
    emit_block "🛑 COMPLETION AUDIT ERROR — an internal check failed before the delivery gate could finish (completion-audit line ${1:-?}). Silver Bullet cannot verify this delivery command, so it is blocked. Check that the project's .silver-bullet.json is valid JSON and that ${SB_RUNTIME_STATE_DIR:-the runtime state directory} is a real directory you own (not a file or a symlink), then retry."
  else
    printf '{"hookSpecificOutput":{"message":"⚠️  completion-audit.sh: unexpected error — check skipped"}}'
  fi
  exit 0
}
trap '_ca_internal_error "$LINENO"' ERR

# ── The project: the nearest root with a record, else the nearest directory holding both contract files ──
# Everything below reads the VERIFIED record (hooks/lib/integrity.sh): a root with a record is a project
# even when its contract files were moved away, and no gate value is read from the live files.
source "$_lib_dir/integrity.sh"
[[ -n "$(sb_integrity_root "$PWD")" ]] || exit 0
SB_STATE_DIR="${SB_RUNTIME_STATE_DIR}"
if [[ -e "$SB_STATE_DIR" || -L "$SB_STATE_DIR" ]] && [[ ! -d "$SB_STATE_DIR" || -L "$SB_STATE_DIR" ]]; then
  # a file or symlink where the state directory belongs: deny instead of skipping every tier (R1-09)
  emit_block "🛑 COMPLETION AUDIT — the runtime state directory ${SB_STATE_DIR} is not a real directory (it is a file or a symlink), so recorded skills cannot be trusted. Restore it as a plain directory (rm the file, then run /sb:init or start a new session), then retry."
  exit 0
fi
sb_integrity_gate "$PWD"
# An install that never ran a session reads the live file as written: a config that is not JSON is an internal
# failure (the error handler denies on PreToolUse). With a record it is a drift, which the gates report.
if [[ "$SB_IV_STATUS" == none ]]; then sb_iv_jq -e '.invalid != true' >/dev/null || _ca_internal_error "$LINENO"; fi
sb_integrity_config_snapshot
config_file="$SB_IV_CONFIG_FILE"
if [[ -f "$_lib_dir/sb-project-gate.sh" ]]; then
  # shellcheck source=lib/sb-project-gate.sh
  source "$_lib_dir/sb-project-gate.sh"
  sb_project_is_initiated "$config_file" || exit 0
fi

# ── Read config values (from the verified record) ───────────────────────────────
mkdir -p "$SB_STATE_DIR"
state_file="${SB_STATE_DIR}/state"
trivial_file="${SB_STATE_DIR}/trivial"
quality_gate_state_file="${SB_STATE_DIR}/quality-gate-state"
verify_tests_state_file="${SB_STATE_DIR}/verify-tests-state"
required_planning_cfg=""
required_deploy_cfg=""
required_deploy_devops_cfg=""
required_planning_devops_cfg=""
active_workflow="full-dev-cycle"
release_require_plugin_runtime_matrix="false"
release_require_pre_release_quality_gate="false"
release_require_rc_matrix="false"

sb_default_state="${SB_STATE_DIR}/state"
sb_default_trivial="${SB_STATE_DIR}/trivial"
# shellcheck disable=SC2016  # the jq program
config_vals=$(sb_iv_jq -r --arg ds "$sb_default_state" --arg dt "$sb_default_trivial" '[
  (.state.state_file // $ds),
  (.state.trivial_file // $dt),
  ((.skills.required_planning // []) | join(" ")),
  ((.skills.required_planning_devops // []) | join(" ")),
  ((.skills.required_deploy // []) | join(" ")),
  ((.skills.required_deploy_devops // []) | join(" ")),
  (.project.active_workflow // "full-dev-cycle"),
  (.release.quality_gate_state_file // ""),
  ((.release.require_plugin_runtime_matrix // false) | tostring),
  ((.release.require_pre_release_quality_gate // false) | tostring),
  ((.release.require_rc_matrix // false) | tostring),
  (.project.push_to_default_branch_tier // "completion")
] | join("\n")')

state_file=$(printf '%s' "$config_vals" | sed -n '1p')
state_file="$(sb_expand_state_config_path "$state_file")"
trivial_file=$(printf '%s' "$config_vals" | sed -n '2p')
trivial_file="$(sb_expand_state_config_path "$trivial_file")"
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/planning-tier.sh
required_planning_cfg=$(printf '%s' "$config_vals" | sed -n '3p')
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/planning-tier.sh
required_planning_devops_cfg=$(printf '%s' "$config_vals" | sed -n '4p')
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
required_deploy_cfg=$(printf '%s' "$config_vals" | sed -n '5p')
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
required_deploy_devops_cfg=$(printf '%s' "$config_vals" | sed -n '6p')
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/*-tier.sh
active_workflow=$(printf '%s' "$config_vals" | sed -n '7p')
cfg_quality_gate_state_file=$(printf '%s' "$config_vals" | sed -n '8p')
[[ -n "$cfg_quality_gate_state_file" ]] && quality_gate_state_file="$(sb_expand_state_config_path "$cfg_quality_gate_state_file")"
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
release_require_plugin_runtime_matrix=$(printf '%s' "$config_vals" | sed -n '9p')
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
release_require_pre_release_quality_gate=$(printf '%s' "$config_vals" | sed -n '10p')
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
release_require_rc_matrix=$(printf '%s' "$config_vals" | sed -n '11p')
# The trivial marker is the user's, at the default path: the config does not name another one.
if [[ "$SB_IV_STATUS" != none ]]; then trivial_file="$sb_default_trivial"; fi

push_to_default_branch_tier=$(printf '%s' "$config_vals" | sed -n '12p')

# Env var override for state file
state_file="${SILVER_BULLET_STATE_FILE:-$state_file}"
# Env var override for pre-release quality gate file
quality_gate_state_file="${SILVER_BULLET_QUALITY_GATE_STATE_FILE:-$quality_gate_state_file}"
# Env var override for the test execution gate file
verify_tests_state_file="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-$verify_tests_state_file}"

# Security: validate paths stay within the host runtime state root (SB-002/SB-003)
if ! sb_runtime_path_is_state_scoped "$state_file"; then
  state_file="${SB_STATE_DIR}/state"
fi
# The trivial bypass file is never taken from project config except as the state directory's own
# `trivial` file: a config pointing it at any other existing file would disable every gate (R3-02).
sb_trivial_path_trusted "$trivial_file" "${SB_STATE_DIR}/trivial" || trivial_file="${SB_STATE_DIR}/trivial"
if ! sb_runtime_path_is_state_scoped "$quality_gate_state_file"; then
  quality_gate_state_file="${SB_STATE_DIR}/quality-gate-state"
fi
if ! sb_runtime_path_is_state_scoped "$verify_tests_state_file"; then
  verify_tests_state_file="${SB_STATE_DIR}/verify-tests-state"
fi

# ── Trivial bypass (reject symlinks; the default marker only counts while the record blesses it) ──
source "$_lib_dir/trivial-bypass.sh"
sb_trivial_bypass "$trivial_file"
# ── Detect current git branch ─────────────────────────────────────────────────
current_branch=""
current_branch=$(git -C "$PWD" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
# Validate branch name: only allow safe characters
if [[ -n "$current_branch" ]] && ! grep -qE '^[a-zA-Z0-9/_.-]+$' <<<"$current_branch"; then
  current_branch=""
fi
on_main=false
if [[ "$current_branch" == "main" || "$current_branch" == "master" ]]; then
  # shellcheck disable=SC2034  # read by the sourced lib/completion-audit/deploy-tier.sh
  on_main=true
fi

# ── Read state file ───────────────────────────────────────────────────────────
state_contents=""
# shellcheck disable=SC2034  # read by the sourced lib/completion-audit/*.sh
if [[ -f "$state_file" ]]; then
  # Only what the recorder sealed counts (hooks/lib/state-seal.sh): a state edited by anything else yields nothing.
  source "$_lib_dir/integrity.sh"
  state_contents=$(sb_integrity_state_contents "$state_file")
fi

# A push to the default branch (or any tag, --all, --mirror) is final delivery in every project (R1-22);
# project.push_to_default_branch_tier = "intermediate" is the explicit opt-out.
# shellcheck disable=SC2154  # is_intermediate is set by ca_classify in lib/completion-audit/classify.sh
if [[ "$is_intermediate" == true && "$push_to_default_branch_tier" != "intermediate" ]] && ca_push_targets_default_branch; then
  is_intermediate=false
  # shellcheck disable=SC2034  # read by the sourced lib/completion-audit tiers
  is_completion=true
  # shellcheck disable=SC2034  # read by lib/enterprise-policy.sh through the deploy tier
  ca_tier="completion"
fi

# The tiers run in a subshell: a failure inside a tier function (the ERR trap is not inherited into
# functions) then ends the subshell non-zero, which trips the ERR trap here and denies on PreToolUse.
if [[ "$is_intermediate" == true ]]; then
  # Contract: ca_run_planning_tier_gate always ends with exit 0 (inside the subshell).
  (ca_run_planning_tier_gate)
  exit 0
fi

(ca_run_deploy_tier_gate)
