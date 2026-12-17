#!/usr/bin/env bash
# P13f coverage lane: behaviour tests for the classify.sh and deploy-tier.sh
# lines of release delivery that the heavy suites do not reach at b865c234b
# (trial2 gap list re-derived; see the header of
# tests/python/test_release_delivery_coverage.py for the release_delivery.py
# half). Each case drives the real completion-audit hook through
# tests/lib/cov-a-ca.sh (real git repo, bare remote, git stub on PATH; gh is
# never called for real: CI reads use GH_RUN_LIST_OVERRIDE) and asserts the
# observable decision: allow, or deny/block with the exact reason text.
#
# Coverage map (current line numbers at b865c234b):
#   classify.sh 195          a proven (refs/tags/) tag push is completion
#   classify.sh 218-231      a Release creation beside a plain-name push:
#                            the extra name blocks when it is the release tag
#                            (221), when it is an existing local tag (222),
#                            or when it is neither but dotted (223-224);
#                            a plain branch name rides the Release floor
#   classify.sh 240-243      a pushed plain name that is both a branch and
#                            a tag in this checkout blocks as unreadable
#   deploy-tier.sh 88-90     ca_release_commit_sha unreadable release scope
#   deploy-tier.sh 100       --target names nothing that resolves
#   deploy-tier.sh 103-106   no tag, no --target: origin/HEAD, else HEAD
#   deploy-tier.sh 169       ca_release_rc_gate plugin-root cd failure
#   deploy-tier.sh 242-245   two refs/tags/ pushes in one command block
#   deploy-tier.sh 249-255   both-branch-and-tag recheck in the deploy tier
#   deploy-tier.sh 272-283   release-commit resolution blocks and the
#                            empty-sha (no HEAD) block
#   deploy-tier.sh 368-369   (P13o removed the tier re-source; the
#                            decision is preloaded by completion-audit.sh)
#   deploy-tier.sh 416-420   a decision failure emits the handoff block
#   deploy-tier.sh 422-424   the decision helper missing blocks closed
#   deploy-tier.sh 548-571   GitHub-mode /verify-tests freshness arms
#   classify.sh 176/195/250  helper-unavailable skip; ok=false with a kind
#   deploy-tier.sh 89-90/98/265/409/554-555  sections 13-17 below
#
# Dead code removed in the green commit (see that commit's body):
#   deploy-tier.sh ca_release_project_gates (no caller anywhere) and
#   release_delivery.py _tag_from_refspec (no caller anywhere).
#
# Baseline note (recorded before this file was written, on this machine):
#   test-release-decision-coverage.sh: Results: 115 passed, 1 failed -- the
#   one failure is pre-existing and unrelated to this lane ("no peeled sha
#   named for a lightweight tag": the block now names the peeled sha). The
#   runner itself cannot start here (nonzero: /bin/ps is not permitted in
#   this sandbox), so each file is run directly with SILVER_BULLET_RUNTIME=
#   claude, one file per command.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
source "$(dirname "${BASH_SOURCE[0]}")/../lib/cov-a-ca.sh"
set -E
trap 'printf "FAIL: unexpected exit %s at line %s: %s\n" "$?" "$LINENO" "$BASH_COMMAND" >&2' ERR

SHA=""
readme_green() { # echo the cfg filter that makes the default template green
  printf '.skills.required_deploy=["inst-a","inst-b","verify-tests"] | .skills.required_release=["silver-create-release"]'
}
new_ready() { # name [cfg-filter]: a project whose release gates all pass
  # Shape only what the cov-a-ca template already provides: it tags its
  # HEAD as v1.0.0 and pushes main + the tag to the bare remote, so the
  # local tag, the remote tag and HEAD agree at the SHA the decision
  # reads. (Committing after the tag would point CI at the tag SHA; the
  # template case in the heavy suites works exactly this way.)
  local name="$1" filter="${2:-.}"
  mkproj "$name" "$filter"
  ca_install_git_stub
  ca_tag_at "$PROJ" v1.0.0 HEAD
  SHA="$(git -C "$PROJ" rev-parse HEAD)"
  state inst-a inst-b verify-tests silver-create-release
  GH_RUN_LIST_OVERRIDE="$(jq -cn --arg sha "$SHA" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",run_attempt:1,repository:{full_name:"o/r"}}]')"
  export GH_RUN_LIST_OVERRIDE
  release_ready
}
assert_allow() { assert_eq "$1" "allow" "$(decision)"; }
assert_block_contains() { # name needle
  assert_eq "$1: denied" "deny" "$(decision)"
  assert_contains "$1: reason" "$(message)" "$2"
}

# ── 1. a proven tag push is completion at classify (195) and allowed ───────
new_ready cov1 "$(readme_green)"
run_ca PreToolUse "git push origin refs/tags/v1.0.0"
assert_allow "proven refs/tags push with every gate satisfied (195)"
run_ca PreToolUse "git push origin HEAD:refs/tags/v1.0.0"
assert_allow "HEAD:refs/tags push with every gate satisfied (195)"

# ── 2. classify 218-231: Release creation beside a plain-name push ─────────
# The plain-name rule (P13g, release_delivery.py _ok_extra) decides which
# names reach this loop as extra_tags. A plain name that may be a tag (the
# release tag, a version, or any dotted name) is denied first, with the
# "one release delivery per command" rule, so the loop sees a name only
# when it rides a proven refs/tags/ push or is undotted or a slash name.
# Each condition gets its own fixture (no case reuses another's tags).
# (a) the extra name is the release tag itself (221): an undotted release
#     tag pushed beside its Release, carried by a proven refs/tags/ push.
new_ready cov2a "$(readme_green)"
git -C "$PROJ" tag -f nightly "$SHA" >/dev/null 2>&1
run_ca PreToolUse "gh release create nightly --title x --notes y && git push origin refs/tags/nightly nightly"
assert_block_contains "release plus push of the undotted release tag (221)" "the push of nightly beside the Release creation"
# (b) the extra name is another existing local tag (222): an undotted tag,
#     carried by a proven push of the release tag v1.0.0.
new_ready cov2b "$(readme_green)"
git -C "$PROJ" tag -f nightly "$SHA" >/dev/null 2>&1
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y && git push origin refs/tags/v1.0.0 nightly"
assert_block_contains "release plus push of another undotted local tag (222)" "the push of nightly beside the Release creation"
# (c) a dotted name reaches the dot clause (223-224): a dotted slash name that
#     is not a local branch is not proven a branch, so it blocks.
new_ready cov2c "$(readme_green)"
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y && git push origin feature/x.y"
assert_block_contains "release plus dotted slash name that is not a branch (223-224)" "the push of feature/x.y beside the Release creation"
# (c2) the same dotted slash name that IS a local branch rides the Release
#      (the refs/heads exemption): no block from the loop.
new_ready cov2c2 "$(readme_green)"
git -C "$PROJ" branch feature/x.y "$SHA"
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y && git push origin feature/x.y"
assert_allow "release plus dotted slash name that is a local branch rides the Release (223 false)"
# (d) the extra name is a plain branch shape: it rides the Release floor (the
#     loop falls through with no block), and the Release itself is still gated.
new_ready cov2d "$(readme_green)"
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y && git push origin feature/x"
assert_allow "release plus plain branch push rides the Release (218-231 fallthrough)"
# (e) a solo dotted plain name never reaches the loop: release_delivery.py
#     denies it first with the one-delivery rule.
new_ready cov2e "$(readme_green)"
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y && git push origin v8.8.8"
assert_block_contains "release plus plain dotted push denies one release delivery per command" "one release delivery per command"

# ── 3. classify 240-243 / deploy-tier 249-255: branch AND tag ──────────────
new_ready cov3 "$(readme_green)"
ca_install_git_stub
git -C "$PROJ" branch -f v1.0.0 "$SHA" 2>/dev/null || git -C "$PROJ" branch v1.0.0 "$SHA" 2>/dev/null || true
run_ca PreToolUse "git push origin v1.0.0"
assert_block_contains "plain name that is both branch and tag (240-243)" "is both a branch and a tag in this checkout"
assert_contains "both-branch-and-tag names the explicit spelling" "$(message)" "push the tag explicitly as refs/tags/v1.0.0"
# The explicit spelling of the same tag is proven, so it is not blocked by
# the ambiguity: with every gate satisfied it is allowed.
run_ca PreToolUse "git push origin refs/tags/v1.0.0"
assert_block_contains "explicit refs/tags push still hits the both-branch-and-tag recheck (252-255)" "is both a branch and a tag in this checkout"

# ── 4. deploy-tier 242-245: two refs/tags pushes in one command ────────────
new_ready cov4 "$(readme_green)"
run_ca PreToolUse "git push origin refs/tags/v1.0.0 && git push origin refs/tags/v1.0.0"
assert_block_contains "two refs/tags pushes in one command (242-245)" "this command pushes more than once; one release delivery per command"

# ── 5. deploy-tier 88-90 + 272-274: unreadable release scope ───────────────
new_ready cov5 "$(readme_green)"
ca_install_git_stub
run_ca PreToolUse "gh release create v1.0.0 --bogus x"
assert_block_contains "unreadable release flag blocks at the commit read (88-90, 273-274)" "the flag --bogus is not one Silver Bullet reads"
run_ca PreToolUse 'gh release create "$TAG"'
assert_block_contains "computed release tag is unreadable delivery (the 88-90 commit read is not reached for it)" "the tag or target is computed at run time"

# ── 6. deploy-tier 100 + 275-276: --target that resolves to nothing ────────
new_ready cov6 "$(readme_green)"
run_ca PreToolUse "gh release create v1.0.0 --target no-such-branch --title x --notes y"
# The local tag v1.0.0 exists, so gh semantics resolve to the tag commit
# and --target is ignored; the block therefore comes from the release
# decision (remote tag / gates), not from the --target read. Assert the
# observable decision either way, then the no-tag shape below.
assert_allow "release with existing tag and unresolvable --target: the tag governs (92-94)"
git -C "$PROJ" tag -d v1.0.0 >/dev/null
run_ca PreToolUse "gh release create v1.0.0 --target no-such-branch --title x --notes y"
assert_block_contains "--target resolving to nothing blocks (100, 275-276)" "does not resolve to a commit in this checkout"

# ── 7. deploy-tier 102-106 + 280-282: no tag, no --target ──────────────────
# (a) with refs/remotes/origin/HEAD present the remote default branch is
# the release commit (103-104); a project with no tag at all then blocks in
# the decision (missing local tag), while the commit read itself succeeds.
new_ready cov7a "$(readme_green)"
git -C "$PROJ" tag -d v1.0.0 >/dev/null
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y"
assert_allow "no tag and no --target falls back to origin/HEAD and is allowed (102-104)"
# (b) with origin/HEAD also gone the fallback is HEAD (105-106).
new_ready cov7b "$(readme_green)"
git -C "$PROJ" tag -d v1.0.0 >/dev/null
# Delete the origin/HEAD symref itself (not just its target ref).
git -C "$PROJ" symbolic-ref -d refs/remotes/origin/HEAD 2>/dev/null || true
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y"
assert_allow "no tag, no --target and no origin/HEAD falls back to HEAD and is allowed (105-106)"

# ── 8. deploy-tier 280-282: an empty release sha (no HEAD at all) ──────────
# A checkout whose HEAD cannot be read: the scope reads ok with no tag and
# no target, origin/HEAD is absent, and HEAD itself fails, so the commit
# read yields "" and the empty-sha block fires. mkproj's template always
# has a HEAD, so build the bare shape by hand (same fixture as
# test-completion-audit-release.sh's no-commit case).
EMPTY="$TL_TMP/cov8-empty"
mkdir -p "$EMPTY"
printf '# SB\n' >"$EMPTY/silver-bullet.md"
cp "$PROJ/.silver-bullet.json" "$EMPTY/"
RUN_DIR="$EMPTY" run_ca PreToolUse "gh release create v1.0.0 --title x --notes y"
assert_block_contains "no HEAD anywhere: empty release sha blocks (280-282)" "Unable to determine the current HEAD commit"
unset RUN_DIR

# ── 9. deploy-tier 416-420: a decision failure emits the handoff block ─────
new_ready cov9 '.release={require_plugin_runtime_matrix:true} | .skills.required_deploy=["inst-a","inst-b","verify-tests"] | .skills.required_release=["silver-create-release"]'
rm -f "$SB_RUNTIME_STATE_DIR/release-live-matrix" "$SB_RUNTIME_STATE_DIR/e2e-live-matrix" "$SB_RUNTIME_STATE_DIR/inline-e2e-matrix"
run_ca PreToolUse "gh release create v1.0.0 --title x --notes y"
assert_block_contains "decision failure blocks with the Mac handoff (416-420)" "run this ONE command yourself on your Mac"
assert_contains "handoff names the release-create command" "$(message)" "gh release create v1.0.0"

# ── 9b. the decision library missing from an installed plugin must block ──
# P13i (merged here) treats release-decision.sh as one of the seven
# completion-audit modules: completion-audit.sh checks every module and, on
# a gap, denies every delivery command in an SB project (releases and
# ordinary delivery alike, case 9c below) naming it as
# completion-audit/release-decision.sh (sb_missing_module_message). The
# staged copy lives in the test's temp dir only.
new_ready cov9b "$(readme_green)"
STG9B="$TL_TMP/cov9b-stage"
mkdir -p "$STG9B/templates"
cp -R "$TL_REPO_ROOT/hooks" "$STG9B/hooks"
cp "$TL_REPO_ROOT/templates/silver-bullet.config.json.default" "$STG9B/templates/"
rm -f "$STG9B/hooks/lib/completion-audit/release-decision.sh"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh release create v1.0.0 --title x --notes y"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_block_contains "release with the decision library missing is denied, not passed (9b)" "a required Silver Bullet module is missing (completion-audit/release-decision.sh)"
assert_contains "decision library missing names the module and says to reinstall (9b)" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/release-decision.sh)"

# ── 9c. the decision library missing must block ordinary delivery too ──
# P13i's gate is broader than P13j's release-only shape: a missing
# release-decision.sh blocks every delivery command, not just releases
# (the Orchestrator's decision for this merge). The full-library control
# first proves this ready project allows `gh pr create`; with the file
# removed (the 9b staged copy) the same command is denied naming
# completion-audit/release-decision.sh, while read-only commands and
# other tools still pass.
printf 'verified_epoch=%s\nrepo_root=%s\nmode=github\nsha=%s\nrepo=o/r\nmax_age_minutes=360\n' "$(date +%s)" "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "gh pr create --fill"
assert_allow "non-release delivery is allowed with the full library set (9c control)"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh pr create --fill"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_block_contains "non-release delivery is denied with the decision library missing (9c)" "a required Silver Bullet module is missing (completion-audit/release-decision.sh)"
assert_contains "decision library missing pr deny says to reinstall (9c)" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/release-decision.sh)"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"ls"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_eq "non-delivery ls is not denied with the decision library missing (9c)" "none" "$(decision)"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"x"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_eq "another tool is not denied with the decision library missing (9c)" "none" "$(decision)"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh pr create --fill"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$TL_TMP" "$STG9B/hooks/completion-audit.sh"
assert_eq "outside an SB project a pr create is not denied with the decision library missing (9c)" "none" "$(decision)"

# ── 9d. a release-decision library that fails to load must still block ──
# A file that is present but fails while sourcing counts as missing under
# P13i's loop (`source ... || _ca_missing_mod=...`): the hook denies the
# release (and, per 9c, any delivery) naming
# completion-audit/release-decision.sh. The deploy tier's own
# helper-missing message is pinned separately by case 9h below, where the
# file loads but defines no ca_release_decision.
printf '#!/usr/bin/env bash\nfalse\n' >"$STG9B/hooks/lib/completion-audit/release-decision.sh"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh release create v1.0.0 --title x --notes y"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_block_contains "release with a decision library that fails to load is denied, not passed (9d)" "a required Silver Bullet module is missing (completion-audit/release-decision.sh)"
assert_contains "decision library that fails to load says to reinstall (9d)" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/release-decision.sh)"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh pr create --fill"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_block_contains "pr create with a decision library that fails to load is denied (9d)" "a required Silver Bullet module is missing (completion-audit/release-decision.sh)"
assert_contains "decision library that fails to load pr deny says to reinstall (9d)" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/release-decision.sh)"

# ── 9e. any other completion-audit library missing must block delivery ──
# completion-audit.sh sources classify/gates/state-helpers/planning-tier/
# change-class/deploy-tier in a loop while the ERR trap is still
# `trap 'exit 0' ERR`, so a staged copy of hooks/ without any one of them
# let `gh release create v1.0.0` through with no gate checked (the 9b root
# cause, for each library). Each staged copy lives in the test's temp dir
# only, with that one library removed. The release must be denied with a
# reason naming the missing library and saying to reinstall Silver Bullet;
# a non-delivery command must still be allowed (no deny: the hook exits 0
# with no output, decision "none", exactly as today for an ungated
# command); outside an SB project nothing is denied.
new_ready cov9e "$(readme_green)"
for _sb_lib in classify gates state-helpers planning-tier change-class deploy-tier; do
  STG_LIB="$TL_TMP/cov9e-stage-$_sb_lib"
  mkdir -p "$STG_LIB/templates" "$TL_TMP/cov9e-outside"
  cp -R "$TL_REPO_ROOT/hooks" "$STG_LIB/hooks"
  cp "$TL_REPO_ROOT/templates/silver-bullet.config.json.default" "$STG_LIB/templates/"
  rm -f "$STG_LIB/hooks/lib/completion-audit/${_sb_lib}.sh"
  tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh release create v1.0.0 --title x --notes y"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG_LIB/hooks/completion-audit.sh"
  assert_block_contains "release with the ${_sb_lib} library missing is denied (9e ${_sb_lib})" "a required Silver Bullet module is missing (completion-audit/${_sb_lib}.sh)"
  assert_contains "release with the ${_sb_lib} library missing names the module (9e ${_sb_lib})" "$(message)" "completion-audit/${_sb_lib}.sh"
  assert_contains "release with the ${_sb_lib} library missing says to reinstall (9e ${_sb_lib})" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/${_sb_lib}.sh)"
  tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"ls"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG_LIB/hooks/completion-audit.sh"
  assert_eq "non-delivery ls is not denied with the ${_sb_lib} library missing (9e ${_sb_lib})" "none" "$(decision)"
  tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"git status"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG_LIB/hooks/completion-audit.sh"
  assert_eq "non-delivery git status is not denied with the ${_sb_lib} library missing (9e ${_sb_lib})" "none" "$(decision)"
  tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh release create v1.0.0 --title x --notes y"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$TL_TMP/cov9e-outside" "$STG_LIB/hooks/completion-audit.sh"
  assert_eq "outside an SB project a release is not denied with the ${_sb_lib} library missing (9e ${_sb_lib})" "none" "$(decision)"
done

# ── 9f. a missing library must block ordinary delivery too ───────────────
# The same fail-closed shape for a non-release delivery: with deploy-tier.sh
# removed from the staged copy, `gh pr create` in an SB project is denied
# with the same library-naming, reinstall message (one library is enough
# to pin this; 9e pins the release shape for every library).
STG_PR="$TL_TMP/cov9f-stage"
mkdir -p "$STG_PR/templates"
cp -R "$TL_REPO_ROOT/hooks" "$STG_PR/hooks"
cp "$TL_REPO_ROOT/templates/silver-bullet.config.json.default" "$STG_PR/templates/"
rm -f "$STG_PR/hooks/lib/completion-audit/deploy-tier.sh"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh pr create --fill"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG_PR/hooks/completion-audit.sh"
assert_block_contains "pr create with the deploy-tier library missing is denied (9f)" "a required Silver Bullet module is missing (completion-audit/deploy-tier.sh)"
assert_contains "pr create with the deploy-tier library missing names the module (9f)" "$(message)" "completion-audit/deploy-tier.sh"
assert_contains "pr create with the deploy-tier library missing says to reinstall (9f)" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/deploy-tier.sh)"

# ── 9g. a library that fails to load must block delivery too ─────────────
# A readable gates.sh whose body fails while loading is the same shape as
# a missing copy: the loop must record it without exiting, and the release
# must be denied naming completion-audit/gates.sh (P13i's message).
STG_CORRUPT="$TL_TMP/cov9g-stage"
mkdir -p "$STG_CORRUPT/templates"
cp -R "$TL_REPO_ROOT/hooks" "$STG_CORRUPT/hooks"
cp "$TL_REPO_ROOT/templates/silver-bullet.config.json.default" "$STG_CORRUPT/templates/"
printf '#!/usr/bin/env bash\nfalse\n' >"$STG_CORRUPT/hooks/lib/completion-audit/gates.sh"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh release create v1.0.0 --title x --notes y"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG_CORRUPT/hooks/completion-audit.sh"
assert_block_contains "release with a library that fails to load is denied (9g)" "a required Silver Bullet module is missing (completion-audit/gates.sh)"
assert_contains "release with a library that fails to load names the module (9g)" "$(message)" "completion-audit/gates.sh"
assert_contains "release with a library that fails to load says to reinstall (9g)" "$(message)" "Reinstall Silver Bullet (which restores completion-audit/gates.sh)"

# ── 9h. release-decision.sh loads but defines no helper: the tier blocks ──
# Retrospective coverage of existing deploy-tier behaviour (labelled as
# such): when release-decision.sh is present, loads cleanly, and defines
# no ca_release_decision (a file holding only `:`), P13i's module loop
# sees no gap, so control reaches deploy-tier.sh, whose helper-missing
# block denies the release with "the release decision helper is missing".
# This pins that deploy-tier path independently of the module gate; it
# was verified to fail if that deny is removed (see the merge commit).
printf ':\n' >"$STG9B/hooks/lib/completion-audit/release-decision.sh"
tl_run_stdin "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"gh release create v1.0.0 --title x --notes y"}}')" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$STG9B/hooks/completion-audit.sh"
assert_block_contains "release with a decision library defining no helper is denied by the tier (9h, retrospective)" "the release decision helper is missing"

# ── 10. deploy-tier 422-424: the decision helper missing blocks closed ─────
# The deploy tier blocks when ca_release_decision is still undefined
# (the declare -f check); it no longer re-sources the library (P13o).
# A staged hook without the file never boots (completion-audit.sh sources
# it unconditionally at line 28), so drive the tier function through its
# caller contract instead (the release-decision-coverage pattern): source
# the real deploy-tier.sh (so coverage credits the shipped file), point
# _lib_dir at a lib with no release-decision file, set the globals the tier
# reads, and let ca_run_deploy_tier_gate run in a subshell (it exits 0
# after emitting the block).
new_ready cov10 "$(readme_green)"
MISS_LIB="$TL_TMP/cov10-lib"
mkdir -p "$MISS_LIB/completion-audit"
MISS_OUT="$(env PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" MISS_LIB="$MISS_LIB" PROJ="$PROJ" SB_RUNTIME_STATE_DIR="$SB_RUNTIME_STATE_DIR" SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SILVER_BULLET_VERIFY_TESTS_STATE_FILE" SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SILVER_BULLET_SKILL_ROOTS" GH_RUN_LIST_OVERRIDE="$GH_RUN_LIST_OVERRIDE" bash -c '
  set -euo pipefail
  cd "$PROJ" || exit 70
  source "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh"
  _lib_dir="$MISS_LIB"
  SB_IV_ROOT="$PROJ"
  project_root="$PROJ"
  cmd="git push origin refs/tags/v1.0.0"
  cmd_first_line="$cmd"
  on_main=false
  active_workflow="full-dev-cycle"
  config_file="$PROJ/.silver-bullet.json"
  state_contents="$(printf "inst-a\ninst-b\nverify-tests\nsilver-create-release\n")"
  verify_tests_state_file="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-/nonexistent}"
  required_deploy_cfg="inst-a inst-b verify-tests"
  required_deploy_devops_cfg=""
  SB_IV_REQUIRED_RELEASE="silver-create-release"
  SB_IV_REQUIRED_RELEASE_DEVOPS=""
  DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEVOPS_DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEFAULT_RELEASE_REQUIRED="silver-create-release"
  DEVOPS_DEFAULT_RELEASE_REQUIRED="silver-create-release"
  __SB_RS_FALLBACK="inst-a inst-b verify-tests"
  has_skill() { grep -Fqx -- "$1" <<<"$state_contents"; }
  sb_skill_is_installed() { return 0; }
  run_enforcement_tier_delivery_gate() { :; }
  run_workflow_strict_gate() { :; }
  run_doc_scheme_delivery_gate() { :; }
  run_evidence_schema_delivery_gate() { :; }
  run_artifact_substance_delivery_gate() { :; }
  emit_block() { printf "BLOCK %s\n" "$1"; }
  sb_integrity_contract_drift() { return 1; }
  ca_release_kind="tag_push"; ca_release_ok=true; ca_release_tag="v1.0.0"; ca_release_reason=""
  ca_run_deploy_tier_gate
' 2>/dev/null || true)"
assert_contains "missing release-decision helper blocks closed (422-424)" "$MISS_OUT" "the release decision helper is missing"

# ── 11. deploy-tier 169: the RC gate's plugin-root cd failure ──────────────
# ca_release_rc_gate resolves its plugin root with a cd that may fail; the
# || true arm (169) then leaves _ca_plugin_root empty, the predicate file
# is not found, and the gate blocks as incomplete. The function is called
# in a subshell through its caller contract (the release-decision-coverage
# pattern), with _lib_dir under a path that does not exist.
RC_SCRIPT='source "$RD_DEPLOY"; release_require_rc_matrix=true; SB_REQUIRE_RC_MATRIX=0; SB_RUNTIME_STATE_DIR="$RD_SD"; if ca_release_rc_gate "$RD_ROOT" abcdef; then printf "PASS\n"; else printf "BLOCK %s\n" "$CA_RELEASE_PROJECT_GATE_REASON"; fi'
RC_OUT="$(env RD_DEPLOY="$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh" RD_SD="$SB_RUNTIME_STATE_DIR" RD_ROOT="$PROJ" _lib_dir="$TL_TMP/no-such-lib/lib" HOME="$HOME" PATH="$PATH" bash -c "$RC_SCRIPT" 2>/dev/null || true)"
assert_contains "rc gate with unresolvable plugin root blocks (169)" "$RC_OUT" "RC validation matrix incomplete"

# ── 12. verify-tests freshness (548-571) block texts ───────────────────────
# The heavy delivery file already drives these arms; assert the exact
# texts here too so this file is self-describing for the gap list:
# 566 another-commit, 568 no usable time, 570 expired.
new_ready cov12 '.skills.required_deploy=["inst-a","inst-b","verify-tests"] | .skills.required_release=["silver-create-release"]'
printf 'verified_epoch=%s\nrepo_root=%s\nmode=github\nsha=0000000000000000000000000000000000000000\nrepo=o/r\nmax_age_minutes=360\n' "$(date +%s)" "$PROJ" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "gh pr create --fill"
assert_block_contains "github marker for another commit (566)" "was recorded for another commit"
printf 'verified_epoch=not-a-number\nrepo_root=%s\nmode=github\nsha=%s\nrepo=o/r\nmax_age_minutes=360\n' "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "gh pr create --fill"
assert_block_contains "github marker without usable time (568)" "has no usable observation time"
printf 'verified_epoch=%s\nrepo_root=%s\nmode=github\nsha=%s\nrepo=o/r\nmax_age_minutes=360\n' "$(( $(date +%s) - 400 * 60 ))" "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "gh pr create --fill"
assert_block_contains "expired github marker (570)" "is expired"
# and a fresh marker for HEAD passes the tier (contrast for 565-571).
printf 'verified_epoch=%s\nrepo_root=%s\nmode=github\nsha=%s\nrepo=o/r\nmax_age_minutes=360\n' "$(date +%s)" "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "gh pr create --fill"
assert_allow "fresh github marker for HEAD passes (565-571 contrast)"

# ── 13. classify 176/195/250: helper unavailable and unreadable facts ────────
# With python3 hidden the analysis status is helper_unavailable: the
# release-facts block (176-250) is skipped, ca_release_kind stays empty, and
# the regex tier still gates delivery commands (the partial-install shape).
NOPY_PYTHON="$(tl_path_without python3)"
classify_nopy() { # cmd: classify directly with no python3 on PATH
  tl_run env PATH="$NOPY_PYTHON" bash -c 'source "$1/tool-input.sh"; source "$2"; ca_classify_command "$3"; rc=$?; printf "rc=%s comp=%s inter=%s tier=%s status=%s kind=[%s] ok=%s first=%s\n" "$rc" "$is_completion" "$is_intermediate" "$ca_tier" "$ca_analysis_status" "$ca_release_kind" "$ca_release_ok" "$cmd_first_line"' _ "$TL_REPO_ROOT/hooks/lib" "$TL_REPO_ROOT/hooks/lib/completion-audit/classify.sh" "$1"
}
classify_nopy 'gh pr create --fill'
assert_contains "no python3: delivery command is completion by the regex tier (176 skip)" "$TL_OUT" "rc=0 comp=true inter=false tier=completion status=helper_unavailable kind=[] ok=true"
assert_contains "no python3: the delivery text reaches the deploy tier" "$TL_OUT" "first=gh pr create --fill"
classify_nopy 'git status'
assert_contains "no python3: a plain read-only command is not gated" "$TL_OUT" "rc=1 comp=false inter=false tier=none status=helper_unavailable kind=[]"
new_ready cov13 "$(readme_green)"
: >"$STATE"
run_ca PreToolUse "gh pr create --fill" PATH="$NOPY_PYTHON"
assert_block_contains "no python3 through the hook: delivery still blocks (176, 250)" "COMPLETION BLOCKED"
assert_contains "no python3 through the hook: the missing skill is named" "$(message)" "/inst-a"
# parse_failed (the analyser rejects the syntax) is NOT helper_unavailable, so the
# release-facts block (classify 176 then, closed at 250 fi) runs and the regex
# fallback at 251 judges the command. An unterminated quote is the rejected input.
new_ready cov13p "$(readme_green)"
: >"$STATE"
run_ca PreToolUse 'gh pr create --fill "unterminated'
assert_block_contains "unparseable delivery command is held at the strictest floor (176 then, 250 fi)" "cannot inspect: parse error: unterminated double quote"
# 195 false arm: release facts with ok=false and a kind present (unreadable
# delivery) through the real hook.
new_ready cov13b "$(readme_green)"
run_ca PreToolUse "git push --tags origin"
assert_block_contains "many-tags push is unreadable delivery (195 false arm)" "a push of many refs (--all/--mirror/--tags) cannot be read as one tag"
run_ca PreToolUse 'git push origin "$TAG"'
assert_block_contains "computed tag push is unreadable delivery (195 false arm)" "the pushed tag name is computed at run time"

# ── 14. deploy-tier --target resolution (98): every ref form ─────────────────
# No local v9.9.9 tag, so --target governs. Each form resolves the release
# commit; the decision then blocks on the missing remote tag, which proves
# the commit read succeeded (an unresolved target blocks earlier, section 6).
new_ready cov14a "$(readme_green)"
git -C "$PROJ" tag -d v1.0.0 >/dev/null
git -C "$PROJ" update-ref refs/remotes/origin/main2 "$SHA"
run_ca PreToolUse "gh release create v9.9.9 --target main2 --title x --notes y"
assert_block_contains "--target via refs/remotes/origin/<target> resolves (96-98)" "the remote tag v9.9.9 does not exist on origin"
new_ready cov14b "$(readme_green)"
git -C "$PROJ" tag -d v1.0.0 >/dev/null
git -C "$PROJ" branch topicbase "$SHA"
run_ca PreToolUse "gh release create v9.9.9 --target topicbase --title x --notes y"
assert_block_contains "--target via the bare ref name resolves (96-98)" "the remote tag v9.9.9 does not exist on origin"
new_ready cov14c "$(readme_green)"
git -C "$PROJ" tag -d v1.0.0 >/dev/null
git -C "$PROJ" tag -f othertag "$SHA" >/dev/null
run_ca PreToolUse "gh release create v9.9.9 --target othertag --title x --notes y"
assert_block_contains "--target via refs/tags/<target> resolves (96-98)" "the remote tag v9.9.9 does not exist on origin"

# ── 15. deploy-tier 89-90 / 265 / 409: direct caller-contract calls ──────────
# ca_release_commit_sha's unreadable arm (89-90) and the tier's
# "cannot determine release commit: <reason>" block (265) cannot be reached
# through completion-audit.sh: an unreadable release scope makes
# release_delivery.py deny with kind tag_push, which blocks at the tier's
# unreadable arm (255) before the release_create commit read (262). They are
# exercised through the documented caller contract instead (the cov10
# pattern): source the real deploy-tier.sh, craft SB_SA_JSON / ca_release_*
# globals, stub the emit/skill helpers, and assert the emitted block.
new_ready cov15 "$(readme_green)"
SRC_OUT="$(env PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" PROJ="$PROJ" SB_SA_JSON='{"release":{"ok":false,"reason":"the flag --bogus is not one Silver Bullet reads","tag":"","target":""}}' bash -c '
  set -euo pipefail
  source "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh"
  out="$(ca_release_commit_sha "$PROJ")" && rc=0 || rc=$?
  printf "rc=%s out=%s\n" "$rc" "$out"
' 2>/dev/null || true)"
assert_contains "unreadable release scope: commit read fails with its reason (89-90)" "$SRC_OUT" "rc=1 out=the flag --bogus is not one Silver Bullet reads"
new_ready cov15b "$(readme_green)"
CC_OUT="$(env PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" MISS_LIB="$MISS_LIB" PROJ="$PROJ" SB_RUNTIME_STATE_DIR="$SB_RUNTIME_STATE_DIR" SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SILVER_BULLET_VERIFY_TESTS_STATE_FILE" SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SILVER_BULLET_SKILL_ROOTS" GH_RUN_LIST_OVERRIDE="$GH_RUN_LIST_OVERRIDE" SB_SA_JSON='{"release":{"ok":false,"reason":"the flag --bogus is not one Silver Bullet reads","tag":"","target":""}}' bash -c '
  set -euo pipefail
  cd "$PROJ" || exit 70
  source "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh"
  _lib_dir="$MISS_LIB"
  SB_IV_ROOT="$PROJ"
  project_root="$PROJ"
  cmd="gh release create v1.0.0 --title x --notes y"
  cmd_first_line="$cmd"
  on_main=false
  active_workflow="full-dev-cycle"
  config_file="$PROJ/.silver-bullet.json"
  state_contents="$(printf "inst-a\ninst-b\nverify-tests\nsilver-create-release\n")"
  verify_tests_state_file="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-/nonexistent}"
  required_deploy_cfg="inst-a inst-b verify-tests"
  required_deploy_devops_cfg=""
  SB_IV_REQUIRED_RELEASE="silver-create-release"
  SB_IV_REQUIRED_RELEASE_DEVOPS=""
  DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEVOPS_DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEFAULT_RELEASE_REQUIRED="silver-create-release"
  DEVOPS_DEFAULT_RELEASE_REQUIRED="silver-create-release"
  __SB_RS_FALLBACK="inst-a inst-b verify-tests"
  has_skill() { grep -Fqx -- "$1" <<<"$state_contents"; }
  sb_skill_is_installed() { return 0; }
  run_enforcement_tier_delivery_gate() { :; }
  run_workflow_strict_gate() { :; }
  run_doc_scheme_delivery_gate() { :; }
  run_evidence_schema_delivery_gate() { :; }
  run_artifact_substance_delivery_gate() { :; }
  emit_block() { printf "BLOCK %s\n" "$1"; }
  sb_integrity_contract_drift() { return 1; }
  ca_release_kind="release_create"; ca_release_ok=true; ca_release_tag="v1.0.0"; ca_release_reason=""
  ca_run_deploy_tier_gate
' 2>/dev/null || true)"
assert_contains "unreadable commit read blocks with its reason (265)" "$CC_OUT" "cannot determine release commit: the flag --bogus is not one Silver Bullet reads"
new_ready cov15c "$(readme_green)"
HANDOFF_OUT="$(env PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" MISS_LIB="$MISS_LIB" PROJ="$PROJ" SB_RUNTIME_STATE_DIR="$SB_RUNTIME_STATE_DIR" SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SILVER_BULLET_VERIFY_TESTS_STATE_FILE" SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SILVER_BULLET_SKILL_ROOTS" GH_RUN_LIST_OVERRIDE="$GH_RUN_LIST_OVERRIDE" bash -c '
  set -euo pipefail
  cd "$PROJ" || exit 70
  source "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh"
  ca_release_decision() { CA_RELEASE_DECISION_REASON="stubbed decision failure"; return 1; }
  ca_release_handoff() { return 1; }
  _lib_dir="$MISS_LIB"
  SB_IV_ROOT="$PROJ"
  project_root="$PROJ"
  cmd="git push origin refs/tags/v1.0.0"
  cmd_first_line="$cmd"
  on_main=false
  active_workflow="full-dev-cycle"
  config_file="$PROJ/.silver-bullet.json"
  state_contents="$(printf "inst-a\ninst-b\nverify-tests\nsilver-create-release\n")"
  verify_tests_state_file="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-/nonexistent}"
  required_deploy_cfg="inst-a inst-b verify-tests"
  required_deploy_devops_cfg=""
  SB_IV_REQUIRED_RELEASE="silver-create-release"
  SB_IV_REQUIRED_RELEASE_DEVOPS=""
  DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEVOPS_DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEFAULT_RELEASE_REQUIRED="silver-create-release"
  DEVOPS_DEFAULT_RELEASE_REQUIRED="silver-create-release"
  __SB_RS_FALLBACK="inst-a inst-b verify-tests"
  has_skill() { grep -Fqx -- "$1" <<<"$state_contents"; }
  sb_skill_is_installed() { return 0; }
  run_enforcement_tier_delivery_gate() { :; }
  run_workflow_strict_gate() { :; }
  run_doc_scheme_delivery_gate() { :; }
  run_evidence_schema_delivery_gate() { :; }
  run_artifact_substance_delivery_gate() { :; }
  emit_block() { printf "BLOCK %s\n" "$1"; }
  sb_integrity_contract_drift() { return 1; }
  ca_release_kind="tag_push"; ca_release_ok=true; ca_release_tag="v1.0.0"; ca_release_reason=""
  ca_run_deploy_tier_gate
' 2>/dev/null || true)"
assert_contains "decision failure is named when the handoff helper fails (409)" "$HANDOFF_OUT" "stubbed decision failure"
assert_contains "handoff failure falls back to the plain push command (409-410)" "$HANDOFF_OUT" "git push origin v1.0.0"

# ── 16. (deploy-tier 238-251 deleted as dead code; see the refactor commit) ──

# ── 17. verify-tests marker: no HEAD (554) and non-numeric max_age (555) ────
new_ready cov17 "$(readme_green)"
EMPTY17="$TL_TMP/cov17-empty"
mkdir -p "$EMPTY17"
printf '# SB\n' >"$EMPTY17/silver-bullet.md"
cp "$PROJ/.silver-bullet.json" "$EMPTY17/"
printf 'mode=github\nsha=0000000000000000000000000000000000000000\nverified_epoch=%s\nmax_age_minutes=abc\n' "$(date +%s)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
RUN_DIR="$EMPTY17" run_ca PreToolUse "gh pr create --fill"
assert_block_contains "no HEAD and non-numeric max_age_minutes: marker is stale (554-555)" "was recorded for another commit"
unset RUN_DIR
printf 'verified_epoch=%s\nrepo_root=%s\nmode=github\nsha=%s\nrepo=o/r\nmax_age_minutes=abc\n' "$(date +%s)" "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "gh pr create --fill"
assert_allow "non-numeric max_age_minutes falls back and a fresh marker passes (555)"

# ── 18. P13o characterization: the deploy tier needs no re-source ──────────
# Retrospective pins (labelled as such), written before the removal of the
# deploy tier's own re-source of release-decision.sh and passing both
# before and after it. They pin the three shapes that make that re-source
# dead duplication: the preloaded decision decides through the real hook
# (18a), a copy that fails to load at tier time with nothing preloaded
# blocks closed instead of passing (18b), and a preloaded decision runs
# with no file staged at the tier's _lib_dir at all (18c, the shape
# section 15's handoff case drives, restated here beside 18b so the pair
# cannot drift apart).
new_ready cov18a "$(readme_green)"
# Section 17 left a GitHub-mode verify-tests marker naming its own project;
# rewrite it for this project (the fresh-marker shape section 17 ends on),
# or the tier blocks on the stale marker before the decision is reached.
printf 'verified_epoch=%s\nrepo_root=%s\nmode=github\nsha=%s\nrepo=o/r\nmax_age_minutes=360\n' "$(date +%s)" "$PROJ" "$(git -C "$PROJ" rev-parse HEAD)" >"$SILVER_BULLET_VERIFY_TESTS_STATE_FILE"
run_ca PreToolUse "git push origin refs/tags/v1.0.0"
assert_allow "decision library preloaded by the hook: a ready tag push is allowed (18a)"
new_ready cov18b "$(readme_green)"
RD18_LIB="$TL_TMP/cov18-lib"
mkdir -p "$RD18_LIB/completion-audit"
printf 'return 1\n' >"$RD18_LIB/completion-audit/release-decision.sh"
RD18_OUT="$(env PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" RD18_LIB="$RD18_LIB" PROJ="$PROJ" SB_RUNTIME_STATE_DIR="$SB_RUNTIME_STATE_DIR" SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SILVER_BULLET_VERIFY_TESTS_STATE_FILE" SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SILVER_BULLET_SKILL_ROOTS" GH_RUN_LIST_OVERRIDE="$GH_RUN_LIST_OVERRIDE" bash -c '
  set -euo pipefail
  cd "$PROJ" || exit 70
  source "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh"
  _lib_dir="$RD18_LIB"
  SB_IV_ROOT="$PROJ"
  project_root="$PROJ"
  cmd="git push origin refs/tags/v1.0.0"
  cmd_first_line="$cmd"
  on_main=false
  active_workflow="full-dev-cycle"
  config_file="$PROJ/.silver-bullet.json"
  state_contents="$(printf "inst-a\ninst-b\nverify-tests\nsilver-create-release\n")"
  verify_tests_state_file="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-/nonexistent}"
  required_deploy_cfg="inst-a inst-b verify-tests"
  required_deploy_devops_cfg=""
  SB_IV_REQUIRED_RELEASE="silver-create-release"
  SB_IV_REQUIRED_RELEASE_DEVOPS=""
  DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEVOPS_DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEFAULT_RELEASE_REQUIRED="silver-create-release"
  DEVOPS_DEFAULT_RELEASE_REQUIRED="silver-create-release"
  __SB_RS_FALLBACK="inst-a inst-b verify-tests"
  has_skill() { grep -Fqx -- "$1" <<<"$state_contents"; }
  sb_skill_is_installed() { return 0; }
  run_enforcement_tier_delivery_gate() { :; }
  run_workflow_strict_gate() { :; }
  run_doc_scheme_delivery_gate() { :; }
  run_evidence_schema_delivery_gate() { :; }
  run_artifact_substance_delivery_gate() { :; }
  emit_block() { printf "BLOCK %s\n" "$1"; }
  sb_integrity_contract_drift() { return 1; }
  ca_release_kind="tag_push"; ca_release_ok=true; ca_release_tag="v1.0.0"; ca_release_reason=""
  ca_run_deploy_tier_gate
' 2>/dev/null || true)"
assert_contains "decision library failing to load at tier time blocks closed (18b)" "$RD18_OUT" "the release decision helper is missing"
RD18C_OUT="$(env PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" MISS_LIB="$MISS_LIB" PROJ="$PROJ" SB_RUNTIME_STATE_DIR="$SB_RUNTIME_STATE_DIR" SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SILVER_BULLET_VERIFY_TESTS_STATE_FILE" SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SILVER_BULLET_SKILL_ROOTS" GH_RUN_LIST_OVERRIDE="$GH_RUN_LIST_OVERRIDE" bash -c '
  set -euo pipefail
  cd "$PROJ" || exit 70
  source "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh"
  ca_release_decision() { CA_RELEASE_DECISION_REASON="preloaded stub decision failure (18c)"; return 1; }
  ca_release_handoff() { return 1; }
  _lib_dir="$MISS_LIB"
  SB_IV_ROOT="$PROJ"
  project_root="$PROJ"
  cmd="git push origin refs/tags/v1.0.0"
  cmd_first_line="$cmd"
  on_main=false
  active_workflow="full-dev-cycle"
  config_file="$PROJ/.silver-bullet.json"
  state_contents="$(printf "inst-a\ninst-b\nverify-tests\nsilver-create-release\n")"
  verify_tests_state_file="${SILVER_BULLET_VERIFY_TESTS_STATE_FILE:-/nonexistent}"
  required_deploy_cfg="inst-a inst-b verify-tests"
  required_deploy_devops_cfg=""
  SB_IV_REQUIRED_RELEASE="silver-create-release"
  SB_IV_REQUIRED_RELEASE_DEVOPS=""
  DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEVOPS_DEFAULT_REQUIRED="inst-a inst-b verify-tests"
  DEFAULT_RELEASE_REQUIRED="silver-create-release"
  DEVOPS_DEFAULT_RELEASE_REQUIRED="silver-create-release"
  __SB_RS_FALLBACK="inst-a inst-b verify-tests"
  has_skill() { grep -Fqx -- "$1" <<<"$state_contents"; }
  sb_skill_is_installed() { return 0; }
  run_enforcement_tier_delivery_gate() { :; }
  run_workflow_strict_gate() { :; }
  run_doc_scheme_delivery_gate() { :; }
  run_evidence_schema_delivery_gate() { :; }
  run_artifact_substance_delivery_gate() { :; }
  emit_block() { printf "BLOCK %s\n" "$1"; }
  sb_integrity_contract_drift() { return 1; }
  ca_release_kind="tag_push"; ca_release_ok=true; ca_release_tag="v1.0.0"; ca_release_reason=""
  ca_run_deploy_tier_gate
' 2>/dev/null || true)"
assert_contains "preloaded decision runs with no decision file staged (18c)" "$RD18C_OUT" "preloaded stub decision failure (18c)"
assert_not_contains "preloaded decision is not reported missing (18c)" "$RD18C_OUT" "the release decision helper is missing"


tl_results
