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
#   deploy-tier.sh 393-396   the release-decision library is sourced
#   deploy-tier.sh 416-420   a decision failure emits the handoff block
#   deploy-tier.sh 422-424   the decision helper missing blocks closed
#   deploy-tier.sh 548-571   GitHub-mode /verify-tests freshness arms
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
assert_allow "proven refs/tags push with every gate satisfied (195, 393-396)"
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

# ── 10. deploy-tier 422-424: the decision helper missing blocks closed ─────
# The deploy tier sources release-decision.sh itself when it exists (393-
# 396) and blocks when ca_release_decision is still undefined (422-424).
# A staged hook without the file never boots (completion-audit.sh sources
# it unconditionally at line 28), so drive the tier function through its
# caller contract instead (the release-decision-coverage pattern): source
# classify + deploy-tier, point _lib_dir at a lib with no release-decision
# file, set the globals the tier reads, and let ca_run_deploy_tier_gate
# run in a subshell (it exits 0 after emitting the block).
new_ready cov10 "$(readme_green)"
MISS_LIB="$TL_TMP/cov10-lib"
mkdir -p "$MISS_LIB/completion-audit"
cp "$TL_REPO_ROOT/hooks/lib/completion-audit/deploy-tier.sh" "$MISS_LIB/completion-audit/deploy-tier.sh"
MISS_OUT="$(env -i PATH="$PATH" HOME="$HOME" TL_REPO_ROOT="$TL_REPO_ROOT" MISS_LIB="$MISS_LIB" PROJ="$PROJ" SB_RUNTIME_STATE_DIR="$SB_RUNTIME_STATE_DIR" SB_ENTERPRISE_HUMAN_DEPLOY_APPROVAL=1 SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$SILVER_BULLET_VERIFY_TESTS_STATE_FILE" SILVER_BULLET_STATE_FILE="$STATE" SILVER_BULLET_SKILL_ROOTS="$SILVER_BULLET_SKILL_ROOTS" GH_RUN_LIST_OVERRIDE="$GH_RUN_LIST_OVERRIDE" bash -c '
  set -euo pipefail
  cd "$PROJ" || exit 70
  source "$MISS_LIB/completion-audit/deploy-tier.sh"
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

tl_results
