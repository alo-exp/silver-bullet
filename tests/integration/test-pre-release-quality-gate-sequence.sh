#!/usr/bin/env bash
# Real-sequence integration (P11): stages 1, 2, 3, 4a recorded through the real
# recorder hook, then stage 4b from a fresh single-shot GitHub check recorded
# through the ledger — never a local full-suite launch, never a hand-written marker.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"
PROJ="$TL_TMP/project"
mkdir -p "$PROJ/.planning/phases/launch-readiness-adversarial-review" \
         "$PROJ/docs/audits/sentinel-skills" "$PROJ/site" "$PROJ/scripts" \
         "$PROJ/tests/scripts" "$PROJ/hooks/lib" "$PROJ/scripts/lib"
git -C "$PROJ" init -q -b main
git -C "$PROJ" config user.email "test@example.com"
git -C "$PROJ" config user.name "Test"
git -C "$PROJ" config commit.gpgsign false
git -C "$PROJ" remote add origin https://github.com/alo-exp/silver-bullet.git
printf '# Silver Bullet\n' >"$PROJ/silver-bullet.md"
jq -n --arg v "$CFG_VERSION" --arg sf "$SB_RUNTIME_STATE_DIR/state" \
  '{config_version:$v, sb_initiated:true, project:{active_workflow:"full-dev-cycle"},
    skills:{required_deploy:["security"]}, state:{state_file:$sf},
    release:{require_pre_release_quality_gate:true}}' >"$PROJ/.silver-bullet.json"
printf -- '---\nstatus: clean\ndiscovery_clean_streak: 2\nmanifest_completion: "1/1"\ngit_clean: true\n---\nbody\n' >"$PROJ/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md"
printf '{"audit-skill":{"status":"clean"}}\n' >"$PROJ/docs/audits/sentinel-skills/manifest.json"
printf 'security audit clean\n' >"$PROJ/.planning/pre-release-SECURITY.md"
printf 'site\n' >"$PROJ/site/landing.html"
for f in scripts/validate-launch-review.sh scripts/validate-sentinel-skills-manifest.sh; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/$f"; chmod +x "$PROJ/$f"
done
for f in tests/scripts/test-site-content-freshness.sh tests/scripts/test-site-doc-freshness.sh; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/$f"; chmod +x "$PROJ/$f"
done
# Tripwire full suite + make: any local launch fails this test loudly.
LOG="$TL_TMP/tripwire.log"; : >"$LOG"
cat >"$PROJ/tests/run-all-tests.sh" <<EOS
#!/usr/bin/env bash
echo "suite" >>"$LOG"
exit 99
EOS
chmod +x "$PROJ/tests/run-all-tests.sh"
mkdir -p "$TL_TMP/bin"
cat >"$TL_TMP/bin/make" <<EOS
#!/usr/bin/env bash
echo "make \$*" >>"$LOG"
exit 99
EOS
chmod +x "$TL_TMP/bin/make"
# The real gate + libraries under test, copied into the disposable project.
cp "$TL_REPO_ROOT/scripts/pre-release-gate.sh" "$PROJ/scripts/"
cp "$TL_REPO_ROOT/scripts/check-release-github-ci.sh" "$PROJ/scripts/"
cp "$TL_REPO_ROOT/scripts/lib/release-bypass-audit.sh" "$PROJ/scripts/lib/"
for lib in runtime-paths.sh ci-decision.sh github-run-list.sh hook-subproc-timeout.sh cert-bypass.sh quality-gate-ledger.sh integrity.sh integrity-anchor.sh state-seal.sh contract-unlock.sh sb-project-gate.sh skill-discovery.sh tool-input.sh hook-output.sh; do
  cp "$TL_REPO_ROOT/hooks/lib/$lib" "$PROJ/hooks/lib/" 2>/dev/null || true
done
cp -a "$TL_REPO_ROOT/hooks/record-quality-gate.sh" "$PROJ/hooks/record-quality-gate.sh" 2>/dev/null || true
git -C "$PROJ" add -A
git -C "$PROJ" commit -q -m init
SHA="$(git -C "$PROJ" rev-parse HEAD)"
LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"

# Stub gh serving one green CI run pair for exactly HEAD, runs created "now".
mkdir -p "$TL_TMP/ghex" "$TL_TMP/ghexfx"
CREATED="$(date -u -v+1d '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d '+1 day' '+%Y-%m-%dT%H:%M:%SZ')"
jq -n --arg sha "$SHA" --arg ca "$CREATED" '{total_count:2,workflow_runs:[
  {id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:$ca,updated_at:$ca,run_attempt:1,html_url:"https://example.test/runs/101",repository:{full_name:"alo-exp/silver-bullet"}},
  {id:102,name:"Secret Scan",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:$ca,updated_at:$ca,run_attempt:1,html_url:"https://example.test/runs/102",repository:{full_name:"alo-exp/silver-bullet"}}]}' >"$TL_TMP/ghexfx/runs.json"
jq -n '{total_count:5,jobs:[{name:"validate",status:"completed",conclusion:"success",run_id:101},{name:"test (claude)",status:"completed",conclusion:"success",run_id:101},{name:"test (codex)",status:"completed",conclusion:"success",run_id:101},{name:"test-macos",status:"completed",conclusion:"success",run_id:101},{name:"coverage",status:"completed",conclusion:"success",run_id:101}]}' >"$TL_TMP/ghexfx/jobs-101.json"
jq -n '{total_count:1,jobs:[{name:"gitleaks",status:"completed",conclusion:"success",run_id:102}]}' >"$TL_TMP/ghexfx/jobs-102.json"
cat >"$TL_TMP/ghex/gh" <<'GHSTUB'
#!/usr/bin/env bash
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; "") ;; *) endpoint="$a" ;; esac; done
case "$endpoint" in
  *actions/runs\?head_sha=*) cat "$GH_FIXTURE_DIR/runs.json" ;;
  *actions/runs/*/jobs*) id="${endpoint#*actions/runs/}"; id="${id%%/*}"; cat "$GH_FIXTURE_DIR/jobs-$id.json" ;;
  *) echo "stub gh: unhandled: $endpoint" >&2; exit 1 ;;
esac
GHSTUB
chmod +x "$TL_TMP/ghex/gh"
export GH_FIXTURE_DIR="$TL_TMP/ghexfx"

rec() { # payload-json
  tl_run_stdin "$1" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"
}
bash_payload() {
  jq -cn --arg c "$1" --argjson ec "${2:-0}" --arg o "${3:-ok}" --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",cwd:$cwd,tool_input:{command:$c},tool_response:{exit_code:$ec,stdout:$o}}'
}
ups_payload() {
  jq -cn --arg p "$1" --arg cwd "$PROJ" \
    '{hook_event_name:"UserPromptSubmit",tool_name:"",session_id:"sess-owner",cwd:$cwd,prompt:$p}'
}
skill_payload() {
  jq -cn --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Skill",session_id:"sess-a",cwd:$cwd,tool_input:{skill:"security"},tool_response:{exit_code:0}}'
}
verify() { tl_run bash -c 'cd "$1" && shift && source "$1" && sb_quality_gate_verify "$2"' _ "$PROJ" "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh" "$SHA"; }
stage4b() { tl_run env PATH="$TL_TMP/bin:$TL_TMP/ghex:$PATH" GITHUB_REPOSITORY=alo-exp/silver-bullet SB_GH_TIMEOUT_SECONDS=5 bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PROJ" "$PROJ/scripts/pre-release-gate.sh" --stage-4b; }
ledger_lines() { [[ -f "$LEDGER" ]] && wc -l <"$LEDGER" | tr -d ' ' || echo 0; }

# Baseline: seal the security skill record the way record-skill.sh would, so stage 3 can record.
# shellcheck source=../../hooks/lib/state-seal.sh
source "$TL_REPO_ROOT/hooks/lib/state-seal.sh"
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
sb_state_seal_write "$SB_RUNTIME_STATE_DIR/state" 2>/dev/null || true

# Stages 1, 2, 3, 4a through the real recorder hook entry point.
rec "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1 ok')"
assert_contains "stage 1 recorded via recorder hook" "$TL_OUT" "stage 1"
rec "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2 ok')"
assert_contains "stage 2 recorded via recorder hook" "$TL_OUT" "stage 2"
rec "$(skill_payload)"
assert_contains "stage 3 recorded via recorder hook" "$TL_OUT" "stage 3"
for t in test-site-content-freshness test-site-doc-freshness; do
  rec "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok)"
done
assert_contains "stage 4a recorded via recorder hook" "$TL_OUT" "stage 4a"
first7="$(printf '%s' "$SHA" | cut -c1-7)"
rec "$(ups_payload "SB APPROVE 4a ${first7}")"
assert_contains "4a owner approval recorded" "$TL_OUT" "SB APPROVE"
rec "$(ups_payload "SB APPROVE manual-review ${first7}")"
assert_contains "manual-review approval recorded" "$TL_OUT" "SB APPROVE"
before4b="$(ledger_lines)"
assert_eq "priors recorded before 4b (5 entries + approvals)" "6" "$before4b"

# 4b from a fresh GitHub run: cited run must be at/after the latest recorded stage time.
stage4b
assert_eq "stage 4b gate command exits 0" 0 "$TL_STATUS"
assert_contains "4b reports the GitHub check" "$TL_OUT" "GitHub CI for $SHA is green"
assert_eq "4b appended exactly one ledger entry" "$((before4b + 1))" "$(ledger_lines)"
assert_eq "no local suite or make launched" "" "$(cat "$LOG")"
verify
assert_eq "sb_quality_gate_verify passes after the real sequence" 0 "$TL_STATUS"
assert_contains "verifier names the sha" "$TL_OUT" "$SHA"
s4b="$(jq -r 'select(.type=="stage" and ((.stage|tostring)=="4b")) | .evidence.command // ""' "$LEDGER" 2>/dev/null | tail -n 1)"
assert_contains "4b evidence names the GitHub check command" "$s4b" "check-release-github-ci.sh"
assert_contains "4b evidence names the exact sha" "$s4b" "$SHA"
assert_eq "hand-written full-test-suite-rerun marker never written by the gate" "" "$(grep -rl "full-test-suite-rerun" "$SB_RUNTIME_STATE_DIR/quality-gate-state" 2>/dev/null || true)"

tl_results
