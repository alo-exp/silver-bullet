#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are consumed by the sourcing tests
# shellcheck shell=bash
# Shared completion-audit fixture (sourced after tl_init).
# The push scope refuses a hook environment that redirects git (GIT_CONFIG_*, GIT_DIR, ...): the fixture runs
# the hook in a clean one, whatever the caller (a CI runner, a sandboxed agent) exports.
for _ca_var in $(compgen -e | grep -E '^GIT_(DIR|WORK_TREE|COMMON_DIR|NAMESPACE|EXEC_PATH|CONFIG($|_))'); do
  unset "$_ca_var"
done
unset _ca_var ENV
_ca_tpl() {
  if [[ -z "${_CA_TPL:-}" ]]; then
    _CA_TPL="$TL_TMP/.tpl"
    tl_git_repo "$_CA_TPL"
    _CA_SHA="$(git -C "$_CA_TPL" rev-parse HEAD)"
    GH_OK="$(jq -cn --arg sha "$_CA_SHA" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",run_attempt:1,repository:{full_name:"o/r"}}]')"
  fi
}
mkproj() {
  PROJ="$TL_TMP/$1"
  _ca_tpl
  # a name used twice is a fresh project (cp -a into an existing directory would nest the template, and fails for a non-root user: its objects are read-only)
  rm -rf "$PROJ"
  cp -a "$_CA_TPL" "$PROJ"
  printf '# Silver Bullet\n' >"$PROJ/silver-bullet.md"
  jq -n --arg v "$CFG_VERSION" "{config_version:\$v, sb_initiated:true,
      project:{active_workflow:\"full-dev-cycle\"},
      skills:{required_planning:[\"inst-a\"], required_deploy:[\"inst-a\",\"inst-b\"]}} | ${2:-.}" >"$PROJ/.silver-bullet.json"
  GH_RUN_LIST_OVERRIDE="$GH_OK"
  export GH_RUN_LIST_OVERRIDE
  : >"$STATE"
  rm -f "$SB_RUNTIME_STATE_DIR"/release-live-matrix "$SB_RUNTIME_STATE_DIR"/e2e-live-matrix "$SB_RUNTIME_STATE_DIR"/inline-e2e-matrix "$QG" "$SB_RUNTIME_STATE_DIR"/quality-gate-ledger.jsonl "$SB_RUNTIME_STATE_DIR"/quality-gate-ledger.key
  # Once the install has made its key every project needs its record (hooks/lib/integrity.sh).
  if [[ -f "$SB_RUNTIME_STATE_DIR/seal.key" ]]; then sb_integrity_baseline "$(cd "$PROJ" && pwd -P)" session; sb_integrity_forget; fi
}

PLUGIN="$(tl_fake_plugin_root)"
HOOK="$PLUGIN/hooks/completion-audit.sh"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"

SKILLS="$TL_TMP/skills"
for s in inst-a inst-b verify-tests devops-quality-gates silver-blast-radius; do
  mkdir -p "$SKILLS/skills/$s"; printf -- '---\nname: %s\n---\n' "$s" >"$SKILLS/skills/$s/SKILL.md"
done

STATE="$SB_RUNTIME_STATE_DIR/state-test"
QG="$SB_RUNTIME_STATE_DIR/quality-gate-test"
export SILVER_BULLET_STATE_FILE="$STATE"
export SILVER_BULLET_SKILL_ROOTS="$SKILLS"
export SILVER_BULLET_SKIP_ENFORCEMENT_TIER_GATE=1
export SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1
export SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SB_RUNTIME_STATE_DIR/verify-tests-test"
export SILVER_BULLET_QUALITY_GATE_STATE_FILE="$QG"
printf 'verified\n' >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"

source "$TL_REPO_ROOT/hooks/lib/integrity.sh"
state() {
  printf '%s\n' "$@" >"$STATE"
  if [[ -f "$SB_RUNTIME_STATE_DIR/seal.key" ]]; then sb_state_seal_write "$STATE"; fi
}
run_ca() {
  local event="$1" cmd="$2"
  shift 2
  local json
  json="$(jq -cn --arg e "$event" --arg c "$cmd" '{hook_event_name:$e,tool_name:"Bash",tool_input:{command:$c}}')"
  tl_run_stdin "$json" env "$@" bash -c 'cd "$1" && exec bash "$2"' _ "${RUN_DIR:-$PROJ}" "$HOOK"
}
decision() {
  if [[ -z "$TL_OUT" ]]; then echo none; return; fi
  jq -r 'if .hookSpecificOutput.permissionDecision then .hookSpecificOutput.permissionDecision
         elif .decision then .decision else "allow" end' <<<"$TL_OUT" 2>/dev/null || echo invalid
}
message() { jq -r '.reason // .hookSpecificOutput.permissionDecisionReason // .hookSpecificOutput.message // ""' <<<"$TL_OUT"; }
# Seed a real quality-gate ledger for SHA in DIR through the ledger appends (P13:
# the decision requires sb_quality_gate_verify; hand markers alone no longer pass).
# $1 = project dir, $2 = sha. Artifacts are empty (vacuous hash check).
seed_quality_ledger() {
  local dir="$1" sha="$2"
  (
    cd "$dir" || exit 1
    source "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh"
    local stg
    for stg in 1 2 3 4a; do
      QG_STAGE="$stg" QG_SHA="$sha" QG_PERFORMER="sess-seed" QG_TOOL="Bash" \
        QG_COMMAND="seed" QG_EXIT=0 QG_ARTIFACTS='{}' sb_quality_gate_append >/dev/null || return 1
    done
    QG_STAGE=4a QG_SHA="$sha" QG_PERFORMER="sess-owner" QG_PREFIX="${sha:0:7}" \
      sb_quality_gate_append_approval >/dev/null || return 1
    QG_STAGE=manual-review QG_SHA="$sha" QG_PERFORMER="sess-owner" QG_PREFIX="${sha:0:7}" \
      sb_quality_gate_append_approval >/dev/null || return 1
    QG_STAGE=4b QG_SHA="$sha" QG_PERFORMER="sess-seed" QG_TOOL="Bash" \
      QG_COMMAND="seed" QG_EXIT=0 QG_ARTIFACTS='{}' sb_quality_gate_append >/dev/null || return 1
  )
}
release_ready() {
  printf 'matrix=claude-only\n' >"$SB_RUNTIME_STATE_DIR/release-live-matrix"
  printf 'matrix=claude-only\n' >"$SB_RUNTIME_STATE_DIR/e2e-live-matrix"
  printf 'matrix=inline-full-surface\ncommit=%s\n' "$(git -C "$PROJ" rev-parse HEAD)" >"$SB_RUNTIME_STATE_DIR/inline-e2e-matrix"
  printf '%s\n' adversarial-review-clean sentinel-skills-clean quality-gate-stage-3 full-test-suite-rerun >"$QG"
  seed_quality_ledger "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)"
}
# write_exec <file> <exit-code>: install an executable validator atomically (write, chmod, rename)
# so an immediate exec cannot race an open writer ("Text file busy").
write_exec() {
  printf '#!/usr/bin/env bash\nexit %s\n' "$2" >"$1.tmp"
  chmod +x "$1.tmp"
  mv -f "$1.tmp" "$1"
}
PR='gh pr create --fill'

