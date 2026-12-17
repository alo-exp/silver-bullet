#!/usr/bin/env bash
# completion-audit: fault injection through a staged copy of hooks/ whose libraries are missing,
# partial or refusing (cert-bypass helper absent, tool-input lib absent, required-skills lacking
# the list normaliser, project gate refusing).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

HOOK="$TL_REPO_ROOT/hooks/completion-audit.sh"
# shellcheck disable=SC2034  # used by the sourced fixture
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"
SKILLS="$TL_TMP/skills"
for s in inst-a inst-b; do
  mkdir -p "$SKILLS/skills/$s"; printf -- '---\nname: %s\n---\n' "$s" >"$SKILLS/skills/$s/SKILL.md"
done
STATE="$SB_RUNTIME_STATE_DIR/state-test"
QG="$SB_RUNTIME_STATE_DIR/quality-gate-test"
export SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SKILLS"
export SILVER_BULLET_SKIP_ENFORCEMENT_TIER_GATE=1 SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1
export SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SB_RUNTIME_STATE_DIR/verify-tests-test" SILVER_BULLET_QUALITY_GATE_STATE_FILE="$QG"
printf 'verified\n' >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/cov-a-ca.sh"

stage() {
  STG="$TL_TMP/$1"
  mkdir -p "$STG/templates"
  cp -R "$TL_REPO_ROOT/hooks" "$STG/hooks"
  cp "$TL_REPO_ROOT/templates/silver-bullet.config.json.default" "$STG/templates/"
  HOOK="$STG/hooks/completion-audit.sh"
}
# perl, not sed -i: BSD sed (macOS) has neither a bare -i nor \b.
rename_fn() { perl -pi -e "s/\\b\Q$2\E\\b/zz_$2/g" "$1"; }
REAL_HOOK="$HOOK"
unstage() { HOOK="$REAL_HOOK"; }
COMMIT='git commit -m x'
PR='gh pr create --fill'
REL='gh release create v1'

# ── cert-bypass helper absent: the fallback predicate still bypasses ─────────
mkproj c1
stage s1
rename_fn "$STG/hooks/lib/hook-bootstrap.sh" sb_hook_exit_on_cert_run
run_ca PreToolUse "$PR" SB_AGENT_CERT_RUN=1
assert_eq "cert run bypasses via the predicate when the exit helper is missing" "none" "$(decision)"
assert_eq "bypass exits 0" 0 "$TL_STATUS"
run_ca PreToolUse "$COMMIT"
assert_eq "without the cert switch the gate still enforces" "deny" "$(decision)"
unstage

# ── tool-input lib absent: jq fallbacks give the same decisions ──────────────
mkproj c2
state inst-a
stage s2
rm -f "$STG/hooks/lib/tool-input.sh"
run_ca PreToolUse "$COMMIT"
assert_eq "no tool-input lib: planning satisfied is allowed" "allow" "$(decision)"
state ""
run_ca PreToolUse "$COMMIT"
assert_eq "no tool-input lib: missing planning is denied" "deny" "$(decision)"
run_ca PreToolUse 'ls -la'
assert_eq "no tool-input lib: other commands are ignored" "none" "$(decision)"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"x"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$HOOK"
assert_eq "no tool-input lib: non-command tools are ignored" "" "$TL_OUT"
state inst-a inst-b
run_ca PreToolUse "$PR"
assert_eq "no tool-input lib: delivery with all skills is allowed" "allow" "$(decision)"
unstage

# ── required-skills without the list normaliser ──────────────────────────────
stage s3
rename_fn "$STG/hooks/lib/required-skills.sh" sb_required_skills_normalize_configured_list
mkproj c3
state ""
run_ca PreToolUse "$COMMIT"
assert_contains "configured planning list is used as is" "$(message)" "/inst-a"
mkproj c3b 'del(.skills.required_planning)'
state ""
run_ca PreToolUse "$COMMIT"
assert_contains "default planning list applies when none is configured" "$(message)" "/silver-quality-gates"
mkproj c3c
state inst-a
run_ca PreToolUse "$PR"
assert_contains "configured deploy list is used as is" "$(message)" "/inst-b"
mkproj c3d 'del(.skills.required_deploy)'
state inst-a
run_ca PreToolUse "$PR"
assert_contains "default deploy list applies when none is configured" "$(message)" "/silver-execute"
mkproj c3e '.skills.required_release=["inst-b"]'
git -C "$PROJ" tag v1 HEAD
ca_sync_remote_tag "$PROJ" v1
state inst-a inst-b
run_ca PreToolUse "$REL"
assert_eq "configured release list satisfied: allowed" "allow" "$(decision)"
state inst-a
run_ca PreToolUse "$REL"
assert_contains "configured release list blocks when unmet" "$(message)" "/inst-b"
mkproj c3f
state inst-a inst-b
run_ca PreToolUse "$REL"
assert_contains "default release list applies when none is configured" "$(message)" "silver-create-release"
unstage

# ── project gate refusing ────────────────────────────────────────────────────
stage s4
printf 'sb_project_is_initiated() { return 1; }\n' >>"$STG/hooks/lib/sb-project-gate.sh"
mkproj c4
state ""
run_ca PreToolUse "$COMMIT"
assert_eq "project gate refusing: hook exits quietly" "none" "$(decision)"
assert_eq "exit status 0" 0 "$TL_STATUS"
unstage


# ── a missing completion-audit module must fail closed (P13i) ────────────────
# A partial plugin copy (a module file gone) used to source-fail, trip the ERR
# trap, and exit 0 — letting release and push through. In an initiated SB
# project a delivery command must instead deny, naming the missing file and
# telling the user to reinstall; read-only commands and non-SB repos pass.
REL_FULL='gh release create v1.0.0 --title x --notes y'
PUSH='git push origin main'
for _missing_mod in release-decision deploy-tier; do
  stage "s5-$_missing_mod"
  rm -f "$STG/hooks/lib/completion-audit/$_missing_mod.sh"
  mkproj "c5-$_missing_mod"
  run_ca PreToolUse "$REL_FULL"
  assert_eq "missing $_missing_mod: release create is denied" "deny" "$(decision)"
  assert_contains "missing $_missing_mod: the deny names the file" "$(message)" "completion-audit/$_missing_mod.sh"
  assert_contains "missing $_missing_mod: the deny says to reinstall" "$(message)" "Reinstall Silver Bullet"
  run_ca PreToolUse "$PUSH"
  assert_eq "missing $_missing_mod: push is denied" "deny" "$(decision)"
  assert_contains "missing $_missing_mod: the push deny names the file" "$(message)" "completion-audit/$_missing_mod.sh"
  run_ca PreToolUse 'git status'
  assert_eq "missing $_missing_mod: read-only commands still pass" "none" "$(decision)"
  assert_eq "missing $_missing_mod: exit status 0" 0 "$TL_STATUS"
  OTHER="$TL_TMP/other-$_missing_mod"
  tl_git_repo "$OTHER"
  RUN_DIR="$OTHER" run_ca PreToolUse "$REL_FULL"
  assert_eq "missing $_missing_mod: a non-SB repository still passes" "none" "$(decision)"
  assert_eq "missing $_missing_mod: non-SB exit status 0" 0 "$TL_STATUS"
  unstage
done
unset _missing_mod OTHER RUN_DIR

# ── jq-gate.sh missing as well: no library to judge with, delivery must still block ──
# jq-gate.sh is itself a required file. Without it (or when it cannot be read) the hook decides on the
# raw payload with plain Bash: an SB project (a root holding both contract files, found the way the
# project gate walks: up from the cwd to the first .git, or SILVER_BULLET_PROJECT_ROOT), a shell tool
# and a delivery verb in its command.
MSG_GATE=$'🛑 ENFORCEMENT BLOCKED — a required Silver Bullet module is missing (jq-gate.sh), so this delivery command cannot be verified.\n\nReinstall Silver Bullet (which restores jq-gate.sh), then retry. Read-only commands are not affected.'
shape() { jq -cS . <<<"$1"; }
PRE_GATE="$(shape "$(jq -cn --arg r "$MSG_GATE" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}')")"
POST_GATE="$(shape "$(jq -cn --arg r "$MSG_GATE" '{decision:"block",reason:$r}')")"
OTHER="$TL_TMP/other-s6"
tl_git_repo "$OTHER"
PLAIN="$TL_TMP/plain-s6"
mkdir -p "$PLAIN"
stage s6
rm -f "$STG/hooks/lib/jq-gate.sh" "$STG/hooks/lib/completion-audit/release-decision.sh"
mkproj c6
mkdir -p "$PROJ/sub/deep"
run_ca PreToolUse "$REL_FULL"
assert_eq "jq-gate.sh and a module missing: release create is denied" "deny" "$(decision)"
assert_eq "jq-gate.sh missing: the PreToolUse deny is exact" "$PRE_GATE" "$(shape "$TL_OUT")"
assert_eq "jq-gate.sh missing: exit status 0" 0 "$TL_STATUS"
run_ca PreToolUse "$PUSH"
assert_eq "jq-gate.sh missing: push is denied" "deny" "$(decision)"
run_ca PostToolUse "$PUSH"
assert_eq "jq-gate.sh missing: the PostToolUse block is exact" "$POST_GATE" "$(shape "$TL_OUT")"
run_ca PreToolUse $'cd sub\ngit push origin main'
assert_eq "jq-gate.sh missing: a delivery verb on a later line is denied" "deny" "$(decision)"
run_ca PreToolUse 'git status'
assert_eq "jq-gate.sh missing: read-only commands still pass" "none" "$(decision)"
assert_eq "jq-gate.sh missing: read-only exit status 0" 0 "$TL_STATUS"
tl_run_stdin "$(jq -cn --arg c "$PUSH" '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"x",new_string:$c}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$HOOK"
assert_eq "jq-gate.sh missing: a non-shell tool passes, whatever its text says" "" "$TL_OUT"
tl_run_stdin "$(jq -cn --arg c "$PUSH" '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"x",new_string:("\"tool_name\":\"Bash\" " + $c)}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$HOOK"
assert_eq "jq-gate.sh missing: a tool_name quoted inside tool_input does not decide" "" "$TL_OUT"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$HOOK"
assert_eq "jq-gate.sh missing: a shell tool without a command passes" "" "$TL_OUT"
RUN_DIR="$PROJ/sub/deep" run_ca PreToolUse "$PUSH"
assert_eq "jq-gate.sh missing: a subdirectory of the project is denied" "deny" "$(decision)"
RUN_DIR="$OTHER" run_ca PreToolUse "$PUSH"
assert_eq "jq-gate.sh missing: a non-SB repository passes" "none" "$(decision)"
RUN_DIR="$OTHER" run_ca PreToolUse "$PUSH" SILVER_BULLET_PROJECT_ROOT="$PROJ"
assert_eq "jq-gate.sh missing: SILVER_BULLET_PROJECT_ROOT names the project" "deny" "$(decision)"
RUN_DIR="$PLAIN" run_ca PreToolUse "$PUSH"
assert_eq "jq-gate.sh missing: a directory outside any repository passes" "none" "$(decision)"
unstage
# Without jq as well the same decisions hold (the payload is read as text).
stage s6a
rm -f "$STG/hooks/lib/jq-gate.sh"
mkproj c6a
NOJQ="$(tl_path_without jq)"
run_ca PreToolUse "$PUSH" PATH="$NOJQ"
assert_eq "jq-gate.sh and jq missing: push is denied" "deny" "$(decision)"
run_ca PreToolUse 'git status' PATH="$NOJQ"
assert_eq "jq-gate.sh and jq missing: read-only commands still pass" "none" "$(decision)"
RUN_DIR="$OTHER" run_ca PreToolUse "$PUSH" PATH="$NOJQ"
assert_eq "jq-gate.sh and jq missing: a non-SB repository passes" "none" "$(decision)"
unstage
# jq-gate.sh alone missing is a gap too: with every skill satisfied the delivery would otherwise be
# allowed, and the jq-missing gate would fail open the day jq goes.
stage s6b
rm -f "$STG/hooks/lib/jq-gate.sh"
mkproj c6b
state inst-a inst-b
run_ca PreToolUse "$PR"
assert_eq "jq-gate.sh alone missing: delivery is denied" "deny" "$(decision)"
assert_eq "jq-gate.sh alone missing: the deny is exact" "$PRE_GATE" "$(shape "$TL_OUT")"
unstage
if [[ "$(id -u)" == 0 ]]; then
  echo "NOTE: running as root: the unreadable jq-gate.sh case is skipped (chmod 000 does not stop root)"
else
  stage s6c
  chmod 000 "$STG/hooks/lib/jq-gate.sh"
  mkproj c6c
  state inst-a inst-b
  run_ca PreToolUse "$PR"
  assert_eq "jq-gate.sh unreadable: delivery is denied" "deny" "$(decision)"
  assert_eq "jq-gate.sh unreadable: the deny is exact" "$PRE_GATE" "$(shape "$TL_OUT")"
  chmod 644 "$STG/hooks/lib/jq-gate.sh"
  unstage
fi
unset OTHER PLAIN NOJQ RUN_DIR

# ── more missing-module shapes (P13i review) ─────────────────────────────────
MODMSG() { # FILES...: the exact deny text for the missing module names
  printf '🛑 ENFORCEMENT BLOCKED — a required Silver Bullet module is missing (%s), so this delivery command cannot be verified.\n\nReinstall Silver Bullet (which restores %s), then retry. Read-only commands are not affected.' "$*" "$*"
}
# classify.sh missing: nothing classifies, so the jq-gate fallback pattern decides.
stage s7a
rm -f "$STG/hooks/lib/completion-audit/classify.sh"
mkproj c7a
run_ca PreToolUse "$PUSH"
assert_eq "missing classify: push is denied" "deny" "$(decision)"
assert_contains "missing classify: the deny names the file" "$(message)" "completion-audit/classify.sh"
run_ca PreToolUse "$REL_FULL"
assert_eq "missing classify: release create is denied" "deny" "$(decision)"
run_ca PreToolUse 'git status'
assert_eq "missing classify: git status passes" "none" "$(decision)"
assert_eq "missing classify: git status exit status 0" 0 "$TL_STATUS"
unstage
# an unreadable module (root ignores the mode: skipped there)
if [[ "$(id -u)" == 0 ]]; then
  echo "NOTE: running as root: the unreadable module case is skipped (chmod 000 does not stop root)"
else
  stage s7b
  chmod 000 "$STG/hooks/lib/completion-audit/release-decision.sh"
  mkproj c7b
  run_ca PreToolUse "$REL_FULL"
  assert_eq "unreadable module: release create is denied" "deny" "$(decision)"
  assert_contains "unreadable module: the deny names the file" "$(message)" "completion-audit/release-decision.sh"
  run_ca PreToolUse 'git status'
  assert_eq "unreadable module: read-only commands pass" "none" "$(decision)"
  chmod 644 "$STG/hooks/lib/completion-audit/release-decision.sh"
  unstage
fi
# a module that is readable but fails to load counts as missing too
stage s7c
printf 'return 1\n' >"$STG/hooks/lib/completion-audit/change-class.sh"
mkproj c7c
run_ca PreToolUse "$PUSH"
assert_eq "module that fails to load: push is denied" "deny" "$(decision)"
assert_contains "module that fails to load: the deny names the file" "$(message)" "completion-audit/change-class.sh"
unstage
# two modules missing: the message names both, exactly
stage s7d
rm -f "$STG/hooks/lib/completion-audit/release-decision.sh" "$STG/hooks/lib/completion-audit/deploy-tier.sh"
mkproj c7d
run_ca PreToolUse "$REL_FULL"
assert_eq "two modules missing: release create is denied" "deny" "$(decision)"
assert_contains "two modules missing: the deny names the first" "$(message)" "completion-audit/release-decision.sh"
assert_contains "two modules missing: the deny names the second" "$(message)" "completion-audit/deploy-tier.sh"
assert_eq "two modules missing: the deny is exact" "$(shape "$(jq -cn --arg r "$(MODMSG completion-audit/release-decision.sh completion-audit/deploy-tier.sh)" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}')")" "$(shape "$TL_OUT")"
unstage
# PostToolUse: the event's own shape (decision/reason, no hookSpecificOutput), asserted exactly
stage s7e
rm -f "$STG/hooks/lib/completion-audit/deploy-tier.sh"
mkproj c7e
run_ca PostToolUse "$PUSH"
assert_eq "PostToolUse, module missing: the block is exact" "$(shape "$(jq -cn --arg r "$(MODMSG completion-audit/deploy-tier.sh)" '{decision:"block",reason:$r}')")" "$(shape "$TL_OUT")"
run_ca PostToolUse 'git status'
assert_eq "PostToolUse, module missing: read-only commands pass" "" "$TL_OUT"
# a non-shell tool passes, whatever its text says
tl_run_stdin "$(jq -cn --arg c "$PUSH" '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"x",new_string:$c}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$HOOK"
assert_eq "module missing: a non-Bash tool (Edit) passes" "" "$TL_OUT"
assert_eq "module missing: the Edit exit status is 0" 0 "$TL_STATUS"
unstage

tl_results
