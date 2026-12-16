#!/usr/bin/env bash
set -euo pipefail
trap 'exit 0' ERR

# Security: restrict file creation permissions (user-only)
umask 0077

# Source runtime path selector so the CI override and trivial files follow the host.
_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/lib" && pwd 2>/dev/null)" || _lib_dir=""
if [[ -f "$_lib_dir/runtime-paths.sh" ]]; then
  # shellcheck source=lib/runtime-paths.sh
  source "$_lib_dir/runtime-paths.sh"
fi
if [[ -f "$_lib_dir/sb-project-gate.sh" ]]; then
  # shellcheck source=lib/sb-project-gate.sh
  source "$_lib_dir/sb-project-gate.sh"
  sb_project_active_or_exit
fi
if [[ -f "$_lib_dir/tool-input.sh" ]]; then
  # shellcheck source=lib/tool-input.sh
  source "$_lib_dir/tool-input.sh"
fi

# PreToolUse + PostToolUse hook (matcher: Bash)
# Checks last completed CI run status before/after git push and deploy commands.
# BLOCKING on failure — outputs decision:block and instructs immediate /sb:debug.
# Non-blocking for in_progress (informational only).
# Scoped to current branch when possible to avoid cross-branch false positives.
#
# Trigger scope differs by event:
#   PreToolUse:  git push, gh pr create/merge, gh release create
#                (NOT git commit — blocking local commits creates a deadlock when
#                 Claude needs to commit a CI fix; commits never touch the remote)
#   PostToolUse: git commit, git push, gh pr create/merge, gh release create
#                (warn after committing so Claude knows CI is red before pushing)

# jq required — session-start already warns visibly if missing
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)

# Detect hook event type (PreToolUse vs PostToolUse)
hook_event=$(printf '%s' "$input" | jq -r '.hook_event_name // "PostToolUse"')

# Emit a block in the correct format for the hook event type
emit_block() {
  local reason="$1"
  local json_reason
  json_reason=$(printf '%s' "$reason" | jq -Rs '.')
  if [[ "$hook_event" == "PreToolUse" ]]; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}' "$json_reason"
  else
    printf '{"decision":"block","reason":%s,"hookSpecificOutput":{"message":%s}}' "$json_reason" "$json_reason"
  fi
}

if declare -f sb_tool_name >/dev/null 2>&1; then
  tool_name="$(sb_tool_name "$input")"
else
  tool_name=$(printf '%s' "$input" | jq -r '.tool_name // ""') || true
fi
# Shell tools and MCP tools (the GitHub server's create/merge/push tools) are judged by the shell analysis
# helper, not by text matching: aliases, global options, wrappers, gh api writes and MCP spellings all count.
_ci_gate_tool=false
case "$tool_name" in
  mcp__* | MCP) _ci_gate_tool=true ;;
  # an empty name (the extraction failed) cannot exclude the call: the analysis below decides, and its
  # plain-verb fallback applies when the helper cannot read the payload either
  Bash | Shell | shell | exec_command | "") _ci_gate_tool=true ;;
  *)
    # without the tool-input library the tool name cannot be classified: treat the call as a shell call
    if ! declare -f sb_tool_is_shell_like >/dev/null 2>&1; then
      _ci_gate_tool=true
    fi
    ;;
esac
[[ "$_ci_gate_tool" == true ]] || exit 0
SB_TI_STATUS="helper_unavailable"
! declare -f sb_tool_input_load >/dev/null 2>&1 || sb_tool_input_load "$input"
[[ "$SB_TI_STATUS" != "empty" ]] || exit 0

# Trigger scope differs by event (see header comment above). When the helper could not read the payload the
# call counts as gated: the CI check is the safe default.
if [[ "$SB_TI_STATUS" == "ok" ]]; then
  _ci_trigger=false
  for _ci_action in push pr_create pr_merge release_create remote_write unseen; do
    ! sb_shell_analysis_may_deliver "$_ci_action" || _ci_trigger=true
  done
  [[ "$hook_event" == "PreToolUse" ]] || ! sb_shell_analysis_may_deliver commit || _ci_trigger=true
  [[ "$_ci_trigger" == true ]] || exit 0
else
  # the helper could not read the payload (python3 or the library is missing): fall back to the plain
  # verbs so unrelated commands are not held, while the common spellings stay covered
  case "$tool_name" in
    mcp__* | MCP)
      # no command text to read: only delivery-style MCP tools are held
      case "${tool_name##*__}" in
        create_pull_request* | merge_pull_request | create_release | enable_pr_auto_merge | actions_run_trigger | \
          create_merge_request | accept_merge_request | push_files | create_or_update_file | delete_file | create_commit | \
          update_pull_request_branch | create_branch | create_tag | create_ref | update_ref) ;;
        *) exit 0 ;;
      esac
      _ci_cmd="git push"
      ;;
    *)
      _ci_cmd=""
      ;;
  esac
  [[ -n "$_ci_cmd" ]] || ! declare -f sb_tool_command_string >/dev/null 2>&1 || _ci_cmd="$(sb_tool_command_string "$input")"
  [[ -n "$_ci_cmd" ]] || _ci_cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // ""') || true
  if [[ "$hook_event" == "PreToolUse" ]]; then
    grep -qE '\bgit push\b|\bgh pr (create|new|merge)\b|\bgh release (create|new)\b' <<<"$_ci_cmd" || exit 0
  else
    grep -qE '\bgit (commit|push)\b|\bgh pr (create|new|merge)\b|\bgh release (create|new)\b' <<<"$_ci_cmd" || exit 0
  fi
fi

# ── Resolve the project — exit silently if not a Silver Bullet project ───────
# The nearest root with a record, else the nearest directory with both contract files (hooks/lib/integrity.sh).
_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/lib" && pwd)"
# shellcheck source=lib/integrity.sh
source "$_lib_dir/integrity.sh"
sb_integrity_gate "$PWD" || exit 0
config_file="$SB_IV_ROOT/.silver-bullet.json"
if declare -f sb_project_active >/dev/null 2>&1; then
  sb_project_active "$config_file" || exit 0
elif declare -f sb_project_is_initiated >/dev/null 2>&1; then
  sb_project_is_initiated "$config_file" || exit 0
fi

# ── CI-red override bypass ────────────────────────────────────────────────────
# Separate from trivial-session bypass — allows commits when CI is red so the
# user can push a fix. Uses a dedicated flag to avoid semantic conflation (#31).
_sb_state_dir="${SB_RUNTIME_STATE_DIR}"
_ci_override_file="${_sb_state_dir}/ci-red-override"
# Default trivial path — used by backward compat check (always hardcoded
# because that check specifically detects old-style usage of the default path).
_trivial_file="${_sb_state_dir}/trivial"
# The real trivial-session bypass is the default marker, and only while the record blesses it.
_bypass_trivial="${_trivial_file}"
# The CI-red override is a short-lived human decision: it expires after SB_CI_OVERRIDE_TTL_MINUTES
# (default 30), so it can no longer waive CI checks for good (R1-21).
_ci_override_ttl="${SB_CI_OVERRIDE_TTL_MINUTES:-30}"
[[ "$_ci_override_ttl" =~ ^[0-9]+$ ]] || _ci_override_ttl=30
if [[ -f "$_ci_override_file" && ! -L "$_ci_override_file" ]]; then
  if [[ -n "$(find "$_ci_override_file" -mmin "-${_ci_override_ttl}" -print 2>/dev/null)" ]]; then
    exit 0
  fi
  rm -f -- "$_ci_override_file"
fi
# Backward compat (v0.23.6 → v0.24): always checks the hardcoded default path —
# detects when the old default trivial file is used as CI-red override.
# trivial-bypass helper exits 0 silently, which would swallow this notice.
# Remove this block in v0.25.
if sb_integrity_trivial_ok "$SB_IV_ROOT"; then
  printf '{"hookSpecificOutput":{"message":"[deprecation] host-runtime/.silver-bullet/trivial used as CI-red override. This flag moved to ci-red-override in v0.23.6 and will stop working in v0.25. See silver-bullet#31."}}'
  exit 0
fi

# ── Trivial bypass (sourced from shared helper — REF-01) ────────────────────
# shellcheck source=lib/trivial-bypass.sh
if [[ -f "$_lib_dir/trivial-bypass.sh" ]]; then
  # shellcheck disable=SC1090
  source "$_lib_dir/trivial-bypass.sh"
  sb_trivial_bypass "$_bypass_trivial"
fi

# gh CLI required for real runs; test overrides feed the same evaluator (sandbox only:
# GH_STATUS_OVERRIDE would otherwise let an environment variable replace CI status, R1-36)
# shellcheck source=lib/github-run-list.sh
source "$_lib_dir/github-run-list.sh"
# shellcheck source=lib/ci-decision.sh
if [[ -f "$_lib_dir/ci-decision.sh" ]]; then
  # shellcheck disable=SC1091
  source "$_lib_dir/ci-decision.sh"
fi
# Evaluate with the one shared evaluator (generic mode): the SHA is the newest run's on the
# current branch (today's behaviour), then a single bounded read decides. Failures are
# classified (transient/denied/invalid) and reported, never blocked on here.
_ci_decision="missing"
_ci_detail=""
_ci_red_lines=""
_ci_conclusion=""
_ci_status_note=""
if ! declare -f sb_ci_decide >/dev/null 2>&1; then
  _ci_decision="invalid"
  _ci_detail="invalid"
elif [[ -n "${GH_STATUS_OVERRIDE:-}" || -n "${SB_CI_TEST_SHA:-}" || -n "${SB_CI_TEST_CLASS:-}" ]] && sb_github_overrides_allowed; then
  _ci_tmp="$(mktemp -d "${TMPDIR:-/tmp}/sb-ci-status.XXXXXX")"
  if [[ -n "${SB_CI_TEST_CLASS:-}" ]]; then
    _ci_decision="$SB_CI_TEST_CLASS"
    _ci_detail="$SB_CI_TEST_CLASS"
  else
    printf '%s' "${GH_STATUS_OVERRIDE:-[]}" >"$_ci_tmp/runs.json"
    _ci_out="$(sb_ci_decide generic "${SB_CI_TEST_SHA:-}" "{owner}/{repo}" "" "$_ci_tmp/runs.json" 2>/dev/null || true)"
    _ci_decision="$(printf '%s' "$_ci_out" | head -n 1 | cut -d= -f2)"
    [[ -n "$_ci_decision" ]] || _ci_decision="invalid"
    _ci_detail="$_ci_decision"
    _ci_red_lines="$(printf '%s\n' "$_ci_out" | tail -n +2)"
  fi
  rm -rf -- "$_ci_tmp"
else
  if ! command -v gh >/dev/null 2>&1; then
    printf '{"hookSpecificOutput":{"message":"ℹ️ ci-status-check: the gh CLI is not installed, so CI status was not checked for this command."}}'
    exit 0
  fi
  current_branch=$(git branch --show-current 2>/dev/null || echo "")
  _ci_tmp="$(mktemp -d "${TMPDIR:-/tmp}/sb-ci-status.XXXXXX")"
  # First read: the newest run on this branch names the SHA (one bounded call, as today).
  _ci_url="repos/{owner}/{repo}/actions/runs?per_page=30"
  [[ -n "$current_branch" ]] && _ci_url="${_ci_url}&branch=${current_branch}"
  _ci_rc=0
  _ci_sha=""
  sb_run_hooked_command "${SB_GH_TIMEOUT_SECONDS:-8}" /dev/null "$_ci_tmp/branch.json" "$_ci_tmp/branch.err"     gh api "$_ci_url" || _ci_rc=$?
  if [[ "$_ci_rc" -eq 0 ]]; then
    _ci_sha="$(jq -r '(.workflow_runs // [])[0].head_sha // ""' "$_ci_tmp/branch.json" 2>/dev/null || true)"
  fi
  if [[ -z "$_ci_sha" ]]; then
    if [[ "$_ci_rc" -ne 0 ]]; then
      _ci_class="$(_sb_ci_classify "$_ci_rc" "$_ci_tmp/branch.err" 2>/dev/null || echo transient)"
      printf '{"hookSpecificOutput":{"message":"ℹ️ ci-status-check: CI status could not be determined (%s), so it was not checked for this command."}}' "$_ci_class"
      exit 0
    fi
    rm -rf -- "$_ci_tmp"
    exit 0
  fi
  # Second read: every run for that SHA, decided by the shared evaluator (generic mode).
  _ci_fetch_rc=0
  sb_ci_fetch_runs "{owner}/{repo}" "$_ci_sha" "$_ci_tmp/runs.json" "$_ci_tmp/fetch.err" || _ci_fetch_rc=$?
  if [[ "$_ci_fetch_rc" -ne 0 ]]; then
    _ci_class="$(cat "$_ci_tmp/fetch.err" 2>/dev/null || echo transient)"
    case "$_ci_class" in transient|denied|invalid) ;; *) _ci_class="transient" ;; esac
    printf '{"hookSpecificOutput":{"message":"ℹ️ ci-status-check: CI status could not be determined (%s), so it was not checked for this command."}}' "$_ci_class"
    rm -rf -- "$_ci_tmp"
    exit 0
  fi
  _ci_out="$(sb_ci_decide generic "$_ci_sha" "{owner}/{repo}" "$current_branch" "$_ci_tmp/runs.json" 2>/dev/null || true)"
  _ci_decision="$(printf '%s' "$_ci_out" | head -n 1 | cut -d= -f2)"
  [[ -n "$_ci_decision" ]] || _ci_decision="invalid"
  _ci_detail="$_ci_decision"
  _ci_red_lines="$(printf '%s\n' "$_ci_out" | tail -n +2)"
  rm -rf -- "$_ci_tmp"
  # Back-compat handles for the message below.
  _ci_branch_for_msg="$current_branch"
fi

[[ "$_ci_decision" == "missing" ]] && exit 0

if [[ "$_ci_decision" == "transient" || "$_ci_decision" == "denied" || "$_ci_decision" == "invalid" ]]; then
  printf '{"hookSpecificOutput":{"message":"ℹ️ ci-status-check: CI status could not be determined (%s), so it was not checked for this command."}}' "$_ci_detail"
  exit 0
fi

# The first red/pending diagnostic drives the message, One line names the
# workflow path, its event/branch, and the run that decided it. The evaluator already
# stripped control characters and capped names.
_ci_diag=""
if [[ -n "$_ci_red_lines" ]]; then
  _ci_diag="$(printf '%s\n' "$_ci_red_lines" | grep -E ': (red|pending)( |$)' | head -n 1 || true)"
fi
conclusion=""
status=""
if [[ "$_ci_decision" == "red" ]]; then
  conclusion="failure"
  case "$_ci_diag" in
    *conclusion=cancelled*) conclusion="cancelled" ;;
    *) conclusion="failure" ;;
  esac
elif [[ "$_ci_decision" == "pending" ]]; then
  status="in_progress"
fi

if [[ "$conclusion" == "failure" ]] || [[ "$conclusion" == "cancelled" ]]; then
  # ── CI-fix bypass (issue #95): allow pushes that ARE the fix ─────────────
  # The push may only change CI/test files (every changed path); a commit-message convention is
  # agent-controlled text and no longer waives the block (R1-21a).
  if [[ "${SB_SA_ACTIONS:-}" == "push" && -z "${SB_SA_POSSIBLE_ACTIONS:-}" ]]; then
    if git rev-parse "@{u}" >/dev/null 2>&1; then
      _changed=$(git diff "@{u}..HEAD" --name-only 2>/dev/null || true)
      if [[ -n "$_changed" ]] && ! grep -qvE '^\.github/workflows/|^tests/|^package\.json$' <<<"$_changed"; then
        printf '{"hookSpecificOutput":{"message":"ℹ️ CI is red but the push only touches CI/test files — allowing push (suspected CI fix)."}}'
        exit 0
      fi
    fi
  fi
  msg="🛑 CI FAILURE DETECTED — conclusion=${conclusion}.

${_ci_diag}

STOP all other work immediately. Do NOT proceed to any other step.
Invoke /sb:debug now to investigate the failing CI run before continuing.
Run: gh run list --limit 3 --json status,conclusion,name,headBranch
Then: gh run view <run-id> --log-failed

If you need to push a CI fix: a push whose every changed file is under .github/workflows/, tests/ or
package.json is allowed. A human can also waive the block for ${_ci_override_ttl} minutes from their own terminal:
  touch ${SB_RUNTIME_HOME_ROOT}/.silver-bullet/ci-red-override"

  # PostToolUse/git commit: warn only — the commit already happened; emitting
  # decision:block here confuses the model about whether the commit succeeded and
  # can cause deadlock (can't commit the CI fix because PostToolUse blocks it).
  # Push, PR, and release operations are still hard-blocked (remote-state mutations).
  if [[ "$hook_event" == "PostToolUse" && "${SB_SA_ACTIONS:-}" == "commit" && -z "${SB_SA_POSSIBLE_ACTIONS:-}" ]]; then
    json_msg=$(printf '%s' "$msg" | jq -Rs '.')
    printf '{"hookSpecificOutput":{"message":%s}}' "$json_msg"
  else
    emit_block "$msg"
  fi

elif [[ "$status" == "in_progress" ]]; then
  printf '{"hookSpecificOutput":{"message":"ℹ️ CI in progress. Step 17 will poll for result before deploy."}}'
fi
# success or unknown: silent exit
