#!/usr/bin/env bash
set -euo pipefail
trap 'exit 0' ERR

# PostToolUse (Bash|exec_command|Skill) + UserPromptSubmit recorder for the
# pre-release quality stages.
#
# The AGENT no longer hand-writes the stage markers: when the tool call that
# just ran is one of the stage validators (stage 1 launch review, stage 2
# SENTINEL manifest, the two stage-4a site freshness tests, the stage-4b full
# suite rerun) and the payload proves it exited 0, this hook appends a signed
# entry to the quality-gate ledger (hooks/lib/quality-gate-ledger.sh) binding
# the stage to HEAD, the project, the policy and the performer (the payload's
# session id). The security skill's completion (stage 3) records the same way
# when the sealed skill state (record-skill.sh) proves it ran. A validator-
# only green run — artifact missing, prior stage missing, non-zero exit —
# records nothing and says why. Owner approvals for the manual parts are
# typed by the user as a first line `SB APPROVE <stage> <sha-prefix>` (the
# UserPromptSubmit channel is the user alone, as with SB OVERRIDE) and land
# as approval entries in the same ledger, never in the skill state file.
#
# Inert outside SB projects, without jq, and on any payload it cannot read
# (the ERR trap keeps it fail-open like the other recorders; failing to
# record is visible because verification will not pass).

umask 0077

_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/lib" && pwd 2>/dev/null)" || _lib_dir=""
[[ -n "$_lib_dir" && -d "$_lib_dir" ]] || exit 0
# shellcheck source=lib/runtime-paths.sh
source "$_lib_dir/runtime-paths.sh"
# shellcheck source=lib/quality-gate-ledger.sh
source "$_lib_dir/quality-gate-ledger.sh"
if [[ -f "$_lib_dir/hook-output.sh" ]]; then
  # shellcheck source=lib/hook-output.sh
  source "$_lib_dir/hook-output.sh"
fi
if [[ -f "$_lib_dir/sb-project-gate.sh" ]]; then
  # shellcheck source=lib/sb-project-gate.sh
  source "$_lib_dir/sb-project-gate.sh"
fi

command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0

input="$(cat 2>/dev/null || true)"
[[ -n "$input" ]] || exit 0
printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1 || exit 0

hook_event="$(printf '%s' "$input" | jq -r '.hook_event_name // "" | strings' 2>/dev/null || true)"
tool_name="$(printf '%s' "$input" | jq -r '.tool_name // "" | strings' 2>/dev/null || true)"
session_id="$(printf '%s' "$input" | jq -r '.session_id // "" | strings' 2>/dev/null || true)"
case "$session_id" in
  *[!A-Za-z0-9_-]* | "") session_id="unknown" ;;
esac
if [[ ${#session_id} -gt 64 ]]; then session_id="unknown"; fi

# Project: walk only (a cached root from another session never activates this
# recorder here). Outside an SB project: inert.
proj=""
if declare -f sb_find_project_root_walk_only >/dev/null 2>&1; then
  proj="$(sb_find_project_root_walk_only 2>/dev/null || true)"
fi
if [[ -z "$proj" ]]; then
  # Fallback walk (same shape as record-skill's): nearest dir with both files.
  _d="$PWD"
  while true; do
    if [[ -f "$_d/.silver-bullet.json" && -f "$_d/silver-bullet.md" ]]; then proj="$_d"; break; fi
    if [[ -d "$_d/.git" || "$_d" == "/" ]]; then break; fi
    _d="$(dirname "$_d")"
  done
fi
[[ -n "$proj" ]] || exit 0
if declare -f sb_project_active >/dev/null 2>&1; then
  sb_project_active "$proj/.silver-bullet.json" || exit 0
fi
cd "$proj" 2>/dev/null || exit 0

head_sha="$(git rev-parse HEAD 2>/dev/null || true)"
[[ "$head_sha" =~ ^[0-9a-f]{40,64}$ ]] || exit 0

emit_msg() {  # MESSAGE
  if declare -F sb_emit_hook_message >/dev/null 2>&1; then
    sb_emit_hook_message "${hook_event:-PostToolUse}" "$1" || true
  else
    printf '%s' "$1"
  fi
}

# stdout text of the tool call (for its sha256 evidence), never its bytes stored.
tool_stdout() {
  printf '%s' "$input" | jq -r '
    (.tool_response // {}) as $r
    | if ($r|type) != "object" then ""
      elif ($r.stdout // null) != null then ($r.stdout|tostring)
      elif ($r.output // null) != null then ($r.output|tostring)
      else "" end' 2>/dev/null || true
}
# exit code of a Bash call: number or numeric string; "" when unknown (fail closed).
tool_exit_code() {
  printf '%s' "$input" | jq -r '
    (.tool_response // null) as $r
    | if ($r|type) != "object" then ""
      elif (($r.exit_code // $r.exitCode) != null) then (($r.exit_code // $r.exitCode)|tostring)
      else "" end' 2>/dev/null || true
}
tool_command() {
  printf '%s' "$input" | jq -r '
    (.tool_input // {}) as $t
    | ($t.command // $t.cmd) as $c
    | if ($c|type) == "string" then $c
      elif ($c|type) == "array" then ($c|map(tostring|@sh)|join(" "))
      else "" end' 2>/dev/null || true
}

# sha256 of a project-relative artifact, or "" when it is not a plain file.
artifact_sha() {  # REL
  local rel="$1" f
  case "$rel" in /* | *".."* | *$'\n'*) return 0 ;; esac
  f="$proj/$rel"
  [[ -f "$f" && ! -L "$f" ]] || return 0
  _sb_qg_file_sha256 "$f" 2>/dev/null || true
}
artifacts_json() {  # REL...
  local rel hash out='{}'
  for rel in "$@"; do
    hash="$(artifact_sha "$rel")"
    [[ -n "$hash" ]] || continue
    out="$(printf '%s' "$out" | jq -c --arg k "$rel" --arg v "$hash" '. + {($k):$v}' 2>/dev/null || printf '{}')"
  done
  printf '%s' "$out"
}
emit_refusal() { emit_msg "ℹ️ Quality-gate stage $1 not recorded: $2"; }

# ── UserPromptSubmit: SB APPROVE <stage> <sha-prefix> ──────────────────────────
if [[ "$hook_event" == "UserPromptSubmit" ]]; then
  prompt="$(printf '%s' "$input" | jq -r '.prompt // "" | strings' 2>/dev/null || true)"
  [[ -n "$prompt" ]] || exit 0
  first_line="$(printf '%s\n' "$prompt" | awk 'NF { print; exit }')"
  approve_re='^[[:space:]]*SB APPROVE[[:space:]]+(manual-review|4a-site-scan|site-scan|adversarial|4a)[[:space:]]+([0-9a-fA-F]{7,64})[[:space:]]*$'
  [[ "$first_line" =~ $approve_re ]] || exit 0
    a_stage="${BASH_REMATCH[1]}"; a_prefix="$(printf '%s' "${BASH_REMATCH[2]}" | tr '[:upper:]' '[:lower:]')"
  case "$a_stage" in
    4a-site-scan | site-scan) a_stage=4a ;;
    adversarial) a_stage=manual-review ;;
  esac
  # provenance (same discipline as SB OVERRIDE): a host session id must be present.
  raw_sid="$(printf '%s' "$input" | jq -r '.session_id // "" | strings' 2>/dev/null || true)"
  [[ -n "$raw_sid" ]] || { emit_msg "⚠️ SB APPROVE not recorded: the prompt payload has no host session_id, so it cannot be verified as your own message."; exit 0; }
  raw_agent="$(printf '%s' "$input" | jq -r '.agent_id // "" | strings' 2>/dev/null || true)"
  [[ -z "$raw_agent" ]] || { emit_msg "⚠️ SB APPROVE ${a_stage} not recorded: the payload comes from a worker agent (agent_id), not from the user, so it cannot be verified as your own message."; exit 0; }
  case "${head_sha}" in
    "${a_prefix}"*) ;;
    *)
      emit_msg "⚠️ SB APPROVE ${a_stage} not recorded: prefix '${a_prefix}' does not match HEAD (${head_sha}). Nothing was recorded; type SB APPROVE ${a_stage} <first 7+ chars of the current HEAD sha>."
      exit 0
      ;;
  esac
  psha="$(printf '%s' "$prompt" | _sb_qg_sha256 2>/dev/null || true)"
  if QG_STAGE="$a_stage" QG_SHA="$head_sha" QG_PERFORMER="$session_id" QG_PREFIX="$a_prefix" \
     QG_PROMPT_SHA256="$psha" sb_quality_gate_append_approval >/dev/null 2>&1; then
    emit_msg "✅ SB APPROVE ${a_stage} recorded for ${head_sha}."
  else
    emit_msg "⚠️ SB APPROVE ${a_stage} could not be recorded (ledger locked, key missing over an existing ledger, or its chain is broken). Nothing was recorded."
  fi
  exit 0
fi

[[ "$hook_event" == "PostToolUse" ]] || exit 0

# ── Skill completion: the security skill is stage 3 ────────────────────────────
if [[ "$tool_name" == "Skill" || "$tool_name" == "skill" ]]; then
  raw_skill="$(printf '%s' "$input" | jq -r '.tool_input.skill // .tool_input.skillName // "" | strings' 2>/dev/null || true)"
  canon="$raw_skill"
  if [[ -f "$_lib_dir/skill-discovery.sh" ]]; then
    # shellcheck source=lib/skill-discovery.sh
    source "$_lib_dir/skill-discovery.sh"
    if declare -F sb_skill_canonical_name >/dev/null 2>&1; then canon="$(sb_skill_canonical_name "$raw_skill" 2>/dev/null || printf '%s' "$raw_skill")"; fi
  fi
  [[ "$canon" == "security" ]] || exit 0
  # The sealed skill state record-skill.sh keeps is the proof this skill ran;
  # a bare payload claiming it records nothing.
  if [[ -f "$_lib_dir/state-seal.sh" ]]; then
    # shellcheck source=lib/state-seal.sh
    source "$_lib_dir/state-seal.sh"
  fi
  state_file="${SILVER_BULLET_STATE_FILE:-${SB_RUNTIME_STATE_DIR}/state}"
  if declare -f sb_runtime_path_is_state_scoped >/dev/null 2>&1 && ! sb_runtime_path_is_state_scoped "$state_file"; then
    state_file="${SB_RUNTIME_STATE_DIR}/state"
  fi
  trusted=""
  if declare -F sb_state_seal_trusted >/dev/null 2>&1; then trusted="$(sb_state_seal_trusted "$state_file" 2>/dev/null || true)"; fi
  if ! printf '%s\n' "$trusted" | grep -Fqx -- "security"; then
    emit_refusal 3 "no sealed security completion in the skill state (record-skill.sh has not recorded it)"
    exit 0
  fi
  ec="$(tool_exit_code)"
  if [[ -n "$ec" && "$ec" != "0" ]]; then emit_refusal 3 "the skill call reported exit $ec"; exit 0; fi
  sha_out="$(tool_stdout | _sb_qg_sha256 2>/dev/null || true)"
  arts="$(artifacts_json ".planning/pre-release-SECURITY.md" "SECURITY.md" ".planning/SECURITY.md")"
  if QG_STAGE=3 QG_SHA="$head_sha" QG_PERFORMER="$session_id" QG_TOOL="Skill" \
     QG_COMMAND="Skill security" QG_EXIT=0 QG_STDOUT_SHA="$sha_out" QG_ARTIFACTS="$arts" \
     sb_quality_gate_append >/dev/null 2>&1; then
    emit_msg "✅ Quality-gate stage 3 recorded for ${head_sha}."
  else
    emit_refusal 3 "the ledger refused the entry (a prior stage is missing for this sha, or the ledger is locked/broken/keyless)"
  fi
  exit 0
fi

# ── Bash / exec_command: the stage validators ──────────────────────────────────
case "$tool_name" in Bash | Shell | shell | exec_command) ;; *) exit 0 ;; esac
cmd="$(tool_command)"
[[ -n "$cmd" ]] || exit 0

stage=""; kind=""
case "$cmd" in
  *validate-launch-review.sh*) stage=1; kind=launch ;;
  *validate-sentinel-skills-manifest.sh*) stage=2; kind=sentinel ;;
  *test-site-content-freshness.sh*) stage=4a; kind=site-content ;;
  *test-site-doc-freshness.sh*) stage=4a; kind=site-doc ;;
  *run-all-tests.sh*) stage=4b; kind=bundle ;;
  *) exit 0 ;;
esac
# A chained command that merely mentions a validator among others does not prove
# it ran green on its own; the payload exit code judged here is the whole call's.
ec="$(tool_exit_code)"
if [[ -z "$ec" ]]; then emit_refusal "$stage" "the payload shows no exit code, so the run is never taken as success"; exit 0; fi
if [[ "$ec" != "0" ]]; then emit_refusal "$stage" "exit $ec (only exit 0 records)"; exit 0; fi

sha_out="$(tool_stdout | _sb_qg_sha256 2>/dev/null || true)"
[[ "$sha_out" =~ ^[0-9a-f]{64}$ ]] || sha_out=""

case "$kind" in
  launch)
    arts="$(artifacts_json ".planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md")"
    if [[ -z "$(printf '%s' "$arts" | jq -r 'keys[]' 2>/dev/null)" ]]; then
      emit_refusal 1 "validator green but .planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md is missing (validator-only runs record nothing)"
      exit 0
    fi
    ;;
  sentinel)
    arts="$(artifacts_json "docs/audits/sentinel-skills/manifest.json")"
    if [[ -z "$(printf '%s' "$arts" | jq -r 'keys[]' 2>/dev/null)" ]]; then
      emit_refusal 2 "validator green but docs/audits/sentinel-skills/manifest.json is missing (validator-only runs record nothing)"
      exit 0
    fi
    ;;
  site-content|site-doc)
    # Stage 4a completes when BOTH freshness halves passed for this sha.
    pend="${SB_RUNTIME_STATE_DIR}/quality-gate-pending-4a-${kind#site-}"
    other="${SB_RUNTIME_STATE_DIR}/quality-gate-pending-4a-$([[ "$kind" == site-content ]] && echo doc || echo content)"
    if [[ -L "$pend" || -L "$other" ]]; then emit_refusal 4a "a pending-half file is a symlink; refusing to trust it"; exit 0; fi
    if [[ -f "$other" ]]; then
      osha="$(head -n 1 "$other" 2>/dev/null || true)"
      if [[ "$osha" != "$head_sha" ]]; then
        emit_refusal 4a "the other freshness half was recorded for a different sha"
        rm -f -- "$other" 2>/dev/null || true
        exit 0
      fi
      arts="$(artifacts_json "site/landing.html")"
      if QG_STAGE=4a QG_SHA="$head_sha" QG_PERFORMER="$session_id" QG_TOOL="$tool_name" \
         QG_COMMAND="$cmd" QG_EXIT=0 QG_STDOUT_SHA="$sha_out" QG_ARTIFACTS="$arts" \
         sb_quality_gate_append >/dev/null 2>&1; then
        rm -f -- "$other" 2>/dev/null || true
        emit_msg "✅ Quality-gate stage 4a recorded for ${head_sha} (both freshness halves green)."
      else
        emit_refusal 4a "the ledger refused the entry (stage 3 is missing for this sha, or the ledger is locked/broken/keyless)"
      fi
      exit 0
    fi
    # First half: keep progress (plain file, this state dir only); no entry yet.
    (umask 077 && printf '%s\n%s\n' "$head_sha" "$kind" >"$pend") 2>/dev/null || true
    chmod 600 "$pend" 2>/dev/null || true
    emit_msg "ℹ️ Quality-gate stage 4a half recorded (${kind}); the other freshness test must also pass for this sha before stage 4a is recorded."
    exit 0
    ;;
  bundle)
    arts="{}"
    ;;
  *) arts="{}" ;;
esac

if QG_STAGE="$stage" QG_SHA="$head_sha" QG_PERFORMER="$session_id" QG_TOOL="$tool_name" \
   QG_COMMAND="$cmd" QG_EXIT=0 QG_STDOUT_SHA="$sha_out" QG_ARTIFACTS="$arts" \
   sb_quality_gate_append >/dev/null 2>&1; then
  emit_msg "✅ Quality-gate stage ${stage} recorded for ${head_sha}."
else
  emit_refusal "$stage" "the ledger refused the entry (a required prior stage, the 4a owner approval or the manual-review approval is missing for this sha, or the ledger is locked/broken/keyless)"
fi
exit 0
