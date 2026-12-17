#!/usr/bin/env bash
# P13 release decision: one mandatory function gates tag pushes, Release creation and AP
# (agent-plugins marketplace) publication through the real completion-audit.sh entry point.
# A disposable project with a bare-repo remote; gh is a stub on PATH (never the real one).
# The hook DENIES and never runs the command, so the bare remote only proves tag/resume state.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
set -E
trap 'printf "FAIL: unexpected exit %s at line %s: %s\n" "$?" "$LINENO" "$BASH_COMMAND" >&2' ERR

# Plugin copy (hook + real support scripts) and fixtures.
PLUGIN="$(tl_fake_plugin_root)"
HOOK="$PLUGIN/hooks/completion-audit.sh"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"
SKILLS="$TL_TMP/skills"
for s in inst-a inst-b verify-tests silver-create-release; do
  mkdir -p "$SKILLS/skills/$s"; printf -- '---\nname: %s\n---\n' "$s" >"$SKILLS/skills/$s/SKILL.md"
done
export SILVER_BULLET_SKILL_ROOTS="$SKILLS"
export SILVER_BULLET_SKIP_ENFORCEMENT_TIER_GATE=1
STATE="$SB_RUNTIME_STATE_DIR/rd-state"
QG="$SB_RUNTIME_STATE_DIR/rd-quality-gate"
SD="$SB_RUNTIME_STATE_DIR"
export SILVER_BULLET_STATE_FILE="$STATE"
export SILVER_BULLET_QUALITY_GATE_STATE_FILE="$QG"
VT="$SB_RUNTIME_STATE_DIR/rd-verify-tests"
export SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$VT"

# gh stub: dispatch on argv, gated by env files the test writes; never the real gh.
GHLOG="$TL_TMP/gh-calls.log"
GHFAIL="$TL_TMP/gh-fail"
gh_stub() {
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%%s\\n" "$*" >>%q\n' "$GHLOG"
    printf 'if [[ -f %q && " $* " == *" "*$(cat %q)*" "* ]]; then printf "gh stubbed failure\\n" >&2; exit 1; fi\n' "$GHFAIL" "$GHFAIL"
    printf 'if [[ "$*" == *"releases/tags/"* ]]; then cat %q; exit 0; fi\n' "$TL_TMP/gh-release.json"
    printf 'if [[ "$*" == *"actions/runs"* ]]; then python3 %q %q; exit 0; fi\n' "$TL_TMP/gh-runs.py" "$TL_TMP/gh-runs.json"
    printf 'exit 7\n'
  } >"$TL_BIN/gh"
  chmod +x "$TL_BIN/gh"
}
gh_stub
cat >"$TL_TMP/gh-runs.py" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
r = d if isinstance(d, list) else d.get("workflow_runs", [])
print(json.dumps({"total_count": len(r), "workflow_runs": r}))
PYEOF

PROJ="$TL_TMP/proj"
BARE="$TL_TMP/bare.git"
mkdir -p "$PROJ"
git -C "$PROJ" init -q -b main
git -C "$PROJ" config user.email "t@e.x"; git -C "$PROJ" config user.name "T"; git -C "$PROJ" config commit.gpgsign false
printf '# SB\n' >"$PROJ/silver-bullet.md"
printf 'x\n' >"$PROJ/code.txt"
mkdir -p "$PROJ/.planning/phases/launch-readiness-adversarial-review" "$PROJ/docs/audits/sentinel-skills" "$PROJ/site" "$PROJ/tests/scripts" "$PROJ/scripts"
printf -- '---\nstatus: clean\ndiscovery_clean_streak: 2\nmanifest_completion: "1/1"\ngit_clean: true\n---\nbody\n' >"$PROJ/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md"
printf '{"audit-skill":{"status":"clean","findings_open":0}}\n' >"$PROJ/docs/audits/sentinel-skills/manifest.json"
printf 'security audit clean\n' >"$PROJ/.planning/pre-release-SECURITY.md"
printf 'site\n' >"$PROJ/site/landing.html"
for f in tests/scripts/test-site-content-freshness.sh tests/scripts/test-site-doc-freshness.sh scripts/validate-launch-review.sh scripts/validate-sentinel-skills-manifest.sh; do printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/$f"; chmod +x "$PROJ/$f"; done
printf '{"version":"0.1.0"}\n' >"$PROJ/package.json"
printf '# Verification\n\nEvidence from the test run:\n\n```bash\nmake test\nOK\n```\n' >"$PROJ/.planning/VERIFICATION.md"
printf '# Review\n\nNo issues found; clean pass over the change.\n' >"$PROJ/.planning/REVIEW.md"
printf '## Round 1\n\nclean\n\n## Round 2\n\nclean\n' >"$PROJ/.planning/REVIEW-ROUNDS.md"
jq -n --arg v "$CFG_VERSION" '{config_version:$v, sb_initiated:true,
  project:{active_workflow:"full-dev-cycle"},
  release:{require_pre_release_quality_gate:true, require_plugin_runtime_matrix:true, require_rc_matrix:true, canonical_repo:"acme/app", approved_plugin_version:"0.54.0"},
  skills:{required_planning:["inst-a"], required_deploy:["inst-a","inst-b"], required_release:["silver-create-release"]}}' >"$PROJ/.silver-bullet.json"
git -C "$PROJ" add -A; git -C "$PROJ" commit -q -m init
git -C "$PROJ" tag -a v0.1.0 -m "release v0.1.0"
TAGV="v0.1.0"
SHA="$(git -C "$PROJ" rev-parse HEAD)"
TAGREF_V1="$(git -C "$PROJ" rev-parse refs/tags/$TAGV)"
# bare remote holds main and the tag at the same object initially
git init -q --bare "$BARE"
git -C "$PROJ" remote add origin "$BARE"
git -C "$PROJ" push -q "$BARE" main "$TAGV"
git -C "$PROJ" update-ref refs/remotes/origin/main "$SHA"
git -C "$PROJ" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"
printf 'verified\n' >"$VT"
GIT_REAL="$(command -v git)"
{
  printf '#!/usr/bin/env bash\n'
  printf 'printf "git %%s\\n" "$*" >>%q\n' "$GHLOG"
  printf 'if [[ "$*" == *"ls-remote"* ]]; then exec %q -C %q ls-remote . "${@: -1}"; fi\n' "$GIT_REAL" "$BARE"
  printf 'exec %q "$@"\n' "$GIT_REAL"
} >"$TL_BIN/git"
chmod +x "$TL_BIN/git"

state() {
  printf '%s\n' "$@" >"$STATE"
  sb_state_seal_write "$STATE"
}
full_state() { state inst-a inst-b verify-tests silver-create-release; }
run_rd() { # [env assignments via "$@" after cmd]
  local cmd="$1"; shift
  local json
  json="$(jq -cn --arg c "$cmd" --arg cwd "$PROJ" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$cwd}')"
  tl_run_stdin "$json" env "$@" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$HOOK"
}
decision() {
  if [[ -z "$TL_OUT" ]]; then echo none; return; fi
  jq -r 'if .hookSpecificOutput.permissionDecision then .hookSpecificOutput.permissionDecision
         elif .decision then .decision else "allow" end' <<<"$TL_OUT" 2>/dev/null || echo invalid
}
message() { jq -r '.reason // .hookSpecificOutput.permissionDecisionReason // .hookSpecificOutput.message // ""' <<<"$TL_OUT"; }
# assert_no_delivery_write LABEL: the hook judged but never performed the action
# itself, so its gh/git logs show no write call for this run (P13c).
assert_no_delivery_write() {
  local label="$1" hits=""
  hits="$(grep -E 'release create|releases.*-X POST|releases.*--method[= ]POST| push ' "$GHLOG" 2>/dev/null || true)"
  assert_eq "$label: hook performed no delivery write" "" "$hits"
}
# assert_remote_tag_reads LABEL N: exactly N ls-remote reads this run (P13c).
assert_remote_tag_reads() {
  local label="$1" want="$2" got=""
  got="$(grep -c 'ls-remote' "$GHLOG" || true)"
  assert_eq "$label: remote tag read $want time(s)" "$want" "$got"
}
# Seed a real quality-gate ledger through the recorder (the decision verifies with
# sb_quality_gate_verify; hand-written markers alone must NOT satisfy it).
# shellcheck source=../../hooks/lib/state-seal.sh
source "$TL_REPO_ROOT/hooks/lib/state-seal.sh"
# shellcheck source=../../hooks/lib/integrity.sh
source "$TL_REPO_ROOT/hooks/lib/integrity.sh"
rec_bash() {
  local json
  json="$(jq -cn --arg c "$1" --argjson ec "$2" --arg s "$3" --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:$s,cwd:$cwd,tool_input:{command:$c},tool_response:{exit_code:$ec,stdout:"ok"}}')"
  tl_run_stdin "$json" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"
}
rec_skill() {
  local json
  json="$(jq -cn --arg s "$1" --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Skill",session_id:$s,cwd:$cwd,tool_input:{skill:"security"},tool_response:{exit_code:0}}')"
  printf '%s\n' security >"$STATE"
  sb_state_seal_write "$STATE"
  tl_run_stdin "$json" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"
}
rec_approve() {
  local json
  json="$(jq -cn --arg p "$1" --arg s "$2" --arg cwd "$PROJ" '{hook_event_name:"UserPromptSubmit",tool_name:"",session_id:$s,prompt:$p,cwd:$cwd}')"
  tl_run_stdin "$json" bash -c 'cd "$1" && exec bash "$2"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"
}
seed_ledger() {
  rm -f "$SD/quality-gate-ledger.jsonl" "$SD/quality-gate-ledger.key" "$SD/quality-gate-pending-4a-content" "$SD/quality-gate-pending-4a-doc"
  # Baseline BEFORE recording so every entry binds the recorded policy version.
  sb_integrity_baseline "$(cd "$PROJ" && pwd -P)" session
  sb_integrity_forget
  rec_bash 'bash scripts/validate-launch-review.sh' 0 sess-a
  rec_bash 'bash scripts/validate-sentinel-skills-manifest.sh' 0 sess-a
  rec_skill sess-a
  rec_bash 'bash tests/scripts/test-site-content-freshness.sh' 0 sess-a
  rec_bash 'bash tests/scripts/test-site-doc-freshness.sh' 0 sess-a
  local p7="${SHA:0:7}"
  rec_approve "SB APPROVE 4a $p7" sess-owner
  rec_approve "SB APPROVE manual-review $p7" sess-owner
  rec_bash 'bash tests/run-all-tests.sh' 0 sess-a
  full_state
}
setup_gates() {
  full_state
  printf 'matrix=claude-only\n' >"$SD/release-live-matrix"
  printf 'matrix=claude-only\n' >"$SD/e2e-live-matrix"
  printf 'matrix=inline-full-surface\ncommit=%s\n' "$SHA" >"$SD/inline-e2e-matrix"
  printf '%s\n' adversarial-review-clean sentinel-skills-clean quality-gate-stage-3 full-test-suite-rerun >"$QG"
  mkdir -p "$SD/rc-validation"
  local h m
  for h in codex claude; do for m in fresh upgrade; do
    printf 'host=%s\nmode=%s\nstatus=pass\ncommit=%s\n' "$h" "$m" "$SHA" >"$SD/rc-validation/$h-$m"
  done; done
  jq -cn --arg sha "$SHA" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-01-01T00:00:00Z",run_attempt:1,repository:{full_name:"acme/app"}}]' >"$TL_TMP/gh-runs.json"
  jq -cn --arg sha "$SHA" --arg tag "$TAGV" '{tag_name:$tag,target_commitish:$sha,draft:false,prerelease:false}' >"$TL_TMP/gh-release.json"
  : >"$GHLOG"
  rm -f "$GHFAIL"
  printf '{"plugins":{"silver-bullet@alo-labs":[{"version":"0.54.0"}]}}' >"$TL_TMP/registry.json"
}
export SILVER_BULLET_INSTALLED_PLUGINS_FILE="$TL_TMP/registry.json"
approve() { : >"$SD/enterprise-human-deploy-approved"; }
unapprove() { rm -f "$SD/enterprise-human-deploy-approved"; }
reset_remote_tag() { # $1 = sha the remote tag should peel to (default: unchanged)
  local want="${1:-$SHA}"
  if [[ "$want" != "$SHA" ]]; then
    git -C "$BARE" update-ref "refs/tags/$TAGV" "$want"
  else
    git -C "$BARE" update-ref "refs/tags/$TAGV" "$TAGREF_V1"
  fi
}
seed_ledger
setup_gates
approve

# ── fully satisfied: exactly one action allowed per kind ────────────────────
: >"$GHLOG"
run_rd "git push origin $TAGV"
assert_eq "tag push: fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "tag push"
assert_remote_tag_reads "tag push" 1
: >"$GHLOG"
run_rd "gh release create $TAGV --verify-tag --title $TAGV --notes x"
assert_eq "release create: fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "release create"
assert_remote_tag_reads "release create (--verify-tag)" 1
: >"$GHLOG"
run_rd "gh release create $TAGV --title $TAGV --notes x"
assert_eq "release create without --verify-tag: fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "release create without --verify-tag"
assert_remote_tag_reads "release create without --verify-tag" 1
: >"$GHLOG"
run_rd "gh api repos/{owner}/{repo}/releases -f tag_name=$TAGV -f target_commitish=$SHA"
assert_eq "gh api release: fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "gh api release"
assert_remote_tag_reads "gh api release" 1
: >"$GHLOG"
run_rd "bash scripts/sync-release-marketplace-versions.sh --publish 0.1.0"
assert_eq "AP publish: fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "AP publish"
assert_remote_tag_reads "AP publish" 1
: >"$GHLOG"
run_rd "bash scripts/sync-marketplace-version.sh --publish 0.1.0"
assert_eq "AP publish (claude sync): fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "AP publish (claude sync)"
assert_remote_tag_reads "AP publish (claude sync)" 1
: >"$GHLOG"
run_rd "bash scripts/sync-codex-marketplace-version.sh --publish v0.1.0"
assert_eq "AP publish (codex sync): fully satisfied allows" "allow" "$(decision)"
assert_no_delivery_write "AP publish (codex sync)"
assert_remote_tag_reads "AP publish (codex sync)" 1

# ── each missing gate blocks every kind ─────────────────────────────────────
check_block() { # name cmd needle
  local name="$1" cmd="$2" needle="$3"
  run_rd "$cmd"; assert_eq "$name: denied" "deny" "$(decision)"; assert_contains "$name: reason" "$(message)" "$needle"
}
AP="bash scripts/sync-release-marketplace-versions.sh --publish 0.1.0"
REL="gh release create $TAGV --verify-tag --title $TAGV --notes x"
TP="git push origin $TAGV"

state inst-a verify-tests silver-create-release
check_block "tag push missing deploy skill" "$TP" "/inst-b"
check_block "release create missing deploy skill" "$REL" "/inst-b"
check_block "AP publish missing deploy skill" "$AP" "/inst-b"
state inst-a inst-b verify-tests
check_block "tag push missing release skill" "$TP" "/silver-create-release"
check_block "release create missing release skill" "$REL" "/silver-create-release"
check_block "AP publish missing release skill" "$AP" "/silver-create-release"
unapprove
check_block "tag push lost approval" "$TP" "ENTERPRISE POLICY BLOCK"
check_block "release create lost approval" "$REL" "ENTERPRISE POLICY BLOCK"
check_block "AP publish lost approval" "$AP" "ENTERPRISE POLICY BLOCK"
approve
full_state
# stale quality ledger: hand markers only, no ledger entries
rm -f "$SD/quality-gate-ledger.jsonl" "$SD/quality-gate-ledger.key"
check_block "tag push stale quality ledger" "$TP" "quality"
check_block "release create stale quality ledger" "$REL" "quality"
check_block "AP publish stale quality ledger" "$AP" "quality"
seed_ledger
# red CI for the exact sha
jq -cn --arg sha "$SHA" '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"failure",head_branch:"main",head_sha:$sha,created_at:"2026-01-01T00:00:00Z",run_attempt:1,repository:{full_name:"acme/app"}}]' >"$TL_TMP/gh-runs.json"
check_block "tag push red CI" "$TP" "CI"
check_block "release create red CI" "$REL" "CI"
check_block "AP publish red CI" "$AP" "CI"
seed_ledger
setup_gates
approve
# missing matrix / rc markers
rm -f "$SD/release-live-matrix"
check_block "tag push missing matrix" "$TP" "matrix"
check_block "release create missing matrix" "$REL" "matrix"
check_block "AP publish missing matrix" "$AP" "matrix"
seed_ledger
setup_gates
approve
rm -rf "$SD/rc-validation"
check_block "tag push missing RC matrix" "$TP" "RC"
check_block "release create missing RC matrix" "$REL" "RC"
check_block "AP publish missing RC matrix" "$AP" "RC"
seed_ledger
setup_gates
approve

# ── stage-appropriate inputs ────────────────────────────────────────────────
# remote tag differs from local tag
git -C "$PROJ" -c user.email=t@e.x -c user.name=T commit -q --allow-empty -m second
SHA2="$(git -C "$PROJ" rev-parse HEAD)"
git -C "$PROJ" push -q "$BARE" "$SHA2:refs/heads/tmp-$SHA2" && git -C "$BARE" update-ref "refs/tags/$TAGV" "$SHA2"
check_block "tag push local/remote tag differ" "$TP" "differ"
check_block "release create local/remote tag differ" "$REL" "differ"
check_block "AP publish local/remote tag differ" "$AP" "differ"
reset_remote_tag
# foreign origin: refuses (canonical slug comes from the catalog when present, else origin)
git -C "$PROJ" config remote.origin.url "https://github.com/evil/fork.git"
check_block "tag push foreign origin" "$TP" "origin"
check_block "release create foreign origin" "$REL" "origin"
check_block "AP publish foreign origin" "$AP" "origin"
git -C "$PROJ" config remote.origin.url "https://github.com/acme/app.git"
# release creation needs the remote tag at that sha: tag only local
git -C "$BARE" update-ref -d "refs/tags/$TAGV"
check_block "release create without remote tag" "$REL" "remote tag"
run_rd "$TP"; assert_eq "tag push with no remote tag yet: allowed (the push creates it)" "allow" "$(decision)"
# P13c gap 1: Release creation always needs the remote tag, whatever flags are given.
check_block "release create without --verify-tag and no remote tag" "gh release create $TAGV --title $TAGV --notes x" "remote tag"
check_block "gh api release and no remote tag" "gh api repos/{owner}/{repo}/releases -f tag_name=$TAGV -f target_commitish=$SHA" "remote tag"
reset_remote_tag
git -C "$BARE" update-ref "refs/tags/$TAGV" "$SHA2"
check_block "release create without --verify-tag and differing remote tag" "gh release create $TAGV --title $TAGV --notes x" "differ"
check_block "gh api release and differing remote tag" "gh api repos/{owner}/{repo}/releases -f tag_name=$TAGV -f target_commitish=$SHA" "differ"
reset_remote_tag
# AP publication additionally needs the published Release (draft / missing)
jq -cn --arg sha "$SHA" --arg tag "$TAGV" '{tag_name:$tag,target_commitish:$sha,draft:true,prerelease:false}' >"$TL_TMP/gh-release.json"
check_block "AP publish with draft Release" "$AP" "Release"
run_rd "$TP"; assert_eq "tag push does not need the Release" "allow" "$(decision)"
run_rd "$REL"; assert_eq "release create does not need a pre-existing Release" "allow" "$(decision)"
jq -cn --arg sha "$SHA" --arg tag "$TAGV" '{tag_name:$tag,target_commitish:$sha,draft:false,prerelease:false}' >"$TL_TMP/gh-release.json"

# ── computed parameters block with a clear reason ───────────────────────────
check_block "computed tag push" 'git push origin "$TAG"' "cannot determine"
check_block "computed tag substitution" 'git push origin "v$(cat VERSION)"' "cannot determine"
check_block "computed release tag" 'gh release create "v$(cat VERSION)"' "cannot determine"
check_block "computed AP version" 'bash scripts/sync-release-marketplace-versions.sh --publish "$VER"' "cannot determine"
check_block "ambiguous --tags push" 'git push --tags origin' "cannot determine"
check_block "multiple tags push" "git push origin $TAGV v9.9.9" "exactly one"
# P13c gap 2: one release delivery per command; a readable Release creation
# must not hide another delivery in the same command.
check_block "release create plus another tag push" "gh release create $TAGV --title $TAGV --notes x && git push origin v9.9.9" "one release delivery per command"
check_block "release create plus many-tags push" "gh release create $TAGV --title $TAGV --notes x; git push origin --tags" "one release delivery per command"
check_block "release create plus marketplace publish" "gh release create $TAGV --title $TAGV --notes x && bash scripts/sync-release-marketplace-versions.sh --publish 0.1.0" "one release delivery per command"
check_block "release create plus same-tag plain push" "gh release create $TAGV --title $TAGV --notes x && git push origin $TAGV" "one release delivery per command"
check_block "release create plus proven push of another tag" "gh release create $TAGV --title $TAGV --notes x && git push origin refs/tags/v9.9.9" "one release delivery per command"
check_block "two proven tag pushes" "git push origin refs/tags/$TAGV && git push origin refs/tags/$TAGV" "one release delivery per command"
run_rd "gh release create $TAGV --title $TAGV --notes x && git push origin refs/tags/$TAGV"
assert_eq "release create plus proven push of the same tag: allowed" "allow" "$(decision)"
git -C "$PROJ" branch -f feature/x HEAD 2>/dev/null || git -C "$PROJ" branch feature/x HEAD
run_rd "gh release create $TAGV --title $TAGV --notes x && git push origin feature/x"
assert_eq "release create plus branch push: allowed (not a release delivery)" "allow" "$(decision)"

# ── core-rules integrity ────────────────────────────────────────────────────
printf 'tampered\n' >>"$PLUGIN/hooks/core-rules.md"
check_block "tag push tampered core-rules" "$TP" "integrity"
check_block "release create tampered core-rules" "$REL" "integrity"
check_block "AP publish tampered core-rules" "$AP" "integrity"
git -C "$PLUGIN" checkout -- hooks/core-rules.md 2>/dev/null || git checkout -- hooks/core-rules.md 2>/dev/null || true
# restore from the source tree copy (the fake plugin copied hooks/ wholesale)
cp "$TL_REPO_ROOT/hooks/core-rules.md" "$PLUGIN/hooks/core-rules.md"

# ── stale installed plugin version ──────────────────────────────────────────
REG="$TL_TMP/registry.json"
printf '{"plugins":{"silver-bullet@alo-labs":[{"version":"0.1.0"}]}}' >"$REG"
run_rd "$TP" SILVER_BULLET_INSTALLED_PLUGINS_FILE="$REG"
assert_eq "tag push stale installed plugin: denied" "deny" "$(decision)"
assert_contains "stale installed plugin names the update command" "$(message)" "/sb:update"
run_rd "$REL" SILVER_BULLET_INSTALLED_PLUGINS_FILE="$REG"
assert_eq "release create stale installed plugin: denied" "deny" "$(decision)"
assert_contains "release create stale plugin names the update command" "$(message)" "/sb:update"
run_rd "$AP" SILVER_BULLET_INSTALLED_PLUGINS_FILE="$REG"
assert_eq "AP publish stale installed plugin: denied" "deny" "$(decision)"
assert_contains "AP publish stale plugin names the update command" "$(message)" "/sb:update"
printf '{"plugins":{"silver-bullet@alo-labs":[{"version":"0.54.0"}]}}' >"$REG"
run_rd "$TP"
assert_eq "tag push approved installed version: allowed" "allow" "$(decision)"
run_rd "$REL"
assert_eq "release create approved installed version: allowed" "allow" "$(decision)"
run_rd "$AP"
assert_eq "AP publish approved installed version: allowed" "allow" "$(decision)"

# ── tag-only resume: remote tag already at sha, local gates still required ──
reset_remote_tag
state inst-a inst-b verify-tests silver-create-release
run_rd "$TP"
assert_eq "tag-only resume still requires every gate" "allow" "$(decision)"
run_rd "$REL"
assert_eq "tag-only resume: release create with every gate allowed" "allow" "$(decision)"
run_rd "$AP"
assert_eq "tag-only resume: AP publish with every gate allowed" "allow" "$(decision)"
state inst-a
run_rd "$TP"
assert_eq "tag-only resume with gates lost: denied" "deny" "$(decision)"
run_rd "$REL"
assert_eq "tag-only resume: release create with gates lost denied" "deny" "$(decision)"
run_rd "$AP"
assert_eq "tag-only resume: AP publish with gates lost denied" "deny" "$(decision)"

tl_results
