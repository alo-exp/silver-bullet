#!/usr/bin/env bash
# P13d: ordinary pushes must not be held at the release-delivery floor.
#
# A push with no tag evidence (a default push with no refspec, a plain branch
# push, `git subtree push` whose positionals are a remote and a branch) yields
# no release-delivery kind, so Invariant P classification is unchanged: the
# planning tier judges it (a push the scope proves to a feature branch passes
# with the planning skills recorded; a push it cannot prove is final delivery
# by Invariant P) and it never reaches the release decision.
# Tag evidence still reaches the release decision: a refs/tags/ destination
# (also under `su -c`), --tags/--follow-tags/--all/--mirror, a computed
# refspec, a delete refspec, a glob and several tags all block as unreadable
# release delivery. `git subtree push` targets a branch ref, so even a
# tag-looking branch name (v1.2.3) is not a tag push.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
set -E
trap 'printf "FAIL: unexpected exit %s at line %s: %s\n" "$?" "$LINENO" "$BASH_COMMAND" >&2' ERR

HOOK="$(tl_fake_plugin_root)/hooks/completion-audit.sh"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"
STATE="$SB_RUNTIME_STATE_DIR/push-scope-state"
export SILVER_BULLET_STATE_FILE="$STATE"
export SILVER_BULLET_SKIP_ENFORCEMENT_TIER_GATE=1
# The enterprise-policy human-deploy gate is on by default; these cases judge
# the release-push scope, not that gate (the release decision file tests it).
export SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1

SUB="$TL_TMP/sub"
mkdir -p "$SUB"
git -C "$SUB" init -q -b main
git -C "$SUB" config user.email "t@e.x"
git -C "$SUB" config user.name "T"
git -C "$SUB" config commit.gpgsign false
printf '# SB\n' >"$SUB/silver-bullet.md"
printf 'x\n' >"$SUB/code.txt"
jq -n --arg v "$CFG_VERSION" --arg st "$STATE" '{config_version:$v, sb_initiated:true,
  project:{active_workflow:"full-dev-cycle"},
  state:{state_file:$st},
  skills:{required_planning:["inst-a"], required_deploy:["inst-a","silver-create-release"]}}' \
  >"$SUB/.silver-bullet.json"
git -C "$SUB" add -A
git -C "$SUB" commit -q -m init
git -C "$SUB" tag -a v0.1.0 -m "release v0.1.0"
# A feature branch and the push-scope facts for it: origin's default branch is
# main, recorded locally, so a plain feature push is a proved feature push.
git -C "$SUB" remote add origin https://example.test/acme/app.git
git -C "$SUB" update-ref refs/remotes/origin/main HEAD
git -C "$SUB" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$SUB" checkout -q -b feature/x
git -C "$SUB" commit -q --allow-empty -m feat

run_hook() { # <command>
  local json
  json="$(jq -cn --arg c "$1" --arg cwd "$SUB" \
    '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$cwd}')"
  tl_run_stdin "$json" env SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_STATE_FILE="$STATE" \
    bash -c 'cd "$1" && exec bash "$2"' _ "$SUB" "$HOOK"
}
decision() {
  if [[ -z "$TL_OUT" ]]; then echo allow; return; fi
  jq -r 'if .hookSpecificOutput.permissionDecision then .hookSpecificOutput.permissionDecision
         elif .decision then .decision else "allow" end' <<<"$TL_OUT" 2>/dev/null || echo invalid
}
message() { jq -r '.reason // .hookSpecificOutput.permissionDecisionReason // .hookSpecificOutput.message // ""' <<<"$TL_OUT"; }
# A command is ordinary when no tag evidence reaches the release decision:
# with the planning skill recorded it is judged at the intermediate tier (and
# a push the push scope cannot prove to a feature branch is then judged as
# final delivery by Invariant P -- the deploy floor, not the release
# decision). The assertion is therefore that the reason never names the
# release gate: no RELEASE BLOCKED, no "cannot determine release", no tag-push
# verdict. A proved feature push additionally passes outright.
assert_intermediate() { # <name> <command>
  local name="$1" cmd="$2"
  printf '%s\n' inst-a >"$STATE"
  run_hook "$cmd"
  assert_not_contains "$name: no release block" "$(message)" "RELEASE BLOCKED"
  assert_not_contains "$name: no release-decision reason" "$(message)" "cannot determine release"
  assert_not_contains "$name: not a tag push" "$(message)" "tag_push"
}
assert_release_block() { # <name> <command> <needle in the reason>
  local name="$1" cmd="$2" needle="$3"
  printf '%s\n' inst-a >"$STATE"
  run_hook "$cmd"
  assert_eq "$name: denied" "deny" "$(decision)"
  assert_contains "$name: release reason" "$(message)" "$needle"
}

# ── ordinary pushes: no tag evidence, no release kind ───────────────────────
assert_intermediate "default push under su -c" "su -c 'git push' deploy"
assert_intermediate "default push" "git push"
assert_intermediate "default push to origin" "git push origin"
assert_intermediate "default push under bash -c" "bash -c 'git push'"
assert_intermediate "feature branch push" "git push origin feature/x"
assert_intermediate "subtree push to gh-pages" "git subtree push --prefix=dist origin gh-pages"
assert_intermediate "subtree push with tag-looking branch" "git subtree push --prefix=dist origin v1.2.3"

# ── tag evidence: still release delivery ────────────────────────────────────
assert_release_block "su -c refs/tags push reaches the release decision" \
  "su -c 'git push origin refs/tags/v0.1.0' deploy" "RELEASE BLOCKED"
assert_release_block "computed tag push" 'git push origin "$TAG"' "cannot determine"
assert_release_block "ambiguous --tags push" "git push --tags origin" "cannot determine"
assert_release_block "ambiguous --follow-tags push" "git push --follow-tags origin" "cannot determine"
assert_release_block "several tags" "git push origin v0.1.0 v9.9.9" "exactly one"
assert_release_block "delete refspec" "git push origin :v0.1.0" "cannot determine"
assert_release_block "glob refspec" "git push origin refs/tags/*" "cannot determine"
assert_release_block "plain tag name resolves to the checkout tag" "git push origin v0.1.0" "RELEASE BLOCKED"

tl_results
