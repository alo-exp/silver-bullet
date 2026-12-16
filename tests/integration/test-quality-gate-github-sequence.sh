#!/usr/bin/env bash
# Real sequence through the real hook entry points: stages 1, 2, 3, 4a are
# recorded by hooks/record-quality-gate.sh from validator payloads, the owner
# approvals land as ledger entries, then Stage 4b is the record of a NEW
# GitHub CI run for the same commit M (checked and recorded by
# scripts/check-release-github-ci.sh, whose exit code the recorder sees).
# A green run that predates the recorded stages cannot satisfy 4b.
set -euo pipefail
# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"
KEYF="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.key"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"
PROJ="$TL_TMP/project"
mkdir -p "$PROJ/.planning/phases/launch-readiness-adversarial-review" \
         "$PROJ/docs/audits/sentinel-skills" "$PROJ/site" "$PROJ/tests/scripts" "$PROJ/scripts" \
         "$PROJ/hooks/lib" "$PROJ/hooks" "$PROJ/tests"
git -C "$PROJ" init -q -b main
git -C "$PROJ" config user.email "test@example.com"
git -C "$PROJ" config user.name "Test"
git -C "$PROJ" config commit.gpgsign false
git -C "$PROJ" remote add origin "https://github.com/o/r.git"
printf '# Silver Bullet\n' >"$PROJ/silver-bullet.md"
jq -n --arg v "$CFG_VERSION" --arg sf "$SB_RUNTIME_STATE_DIR/state" \
  '{config_version:$v, sb_initiated:true, project:{active_workflow:"full-dev-cycle"},
    skills:{required_deploy:["security"]},
    state:{state_file:$sf},
    release:{require_pre_release_quality_gate:true}}' >"$PROJ/.silver-bullet.json"
printf 'status: clean\n' >"$PROJ/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md"
printf '{"audit-skill":{"status":"clean"}}\n' >"$PROJ/docs/audits/sentinel-skills/manifest.json"
printf 'site\n' >"$PROJ/site/landing.html"
printf 'security audit clean\n' >"$PROJ/.planning/pre-release-SECURITY.md"
printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/scripts/validate-launch-review.sh"; chmod +x "$PROJ/scripts/validate-launch-review.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/scripts/validate-sentinel-skills-manifest.sh"; chmod +x "$PROJ/scripts/validate-sentinel-skills-manifest.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/tests/scripts/test-site-content-freshness.sh"; chmod +x "$PROJ/tests/scripts/test-site-content-freshness.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$PROJ/tests/scripts/test-site-doc-freshness.sh"; chmod +x "$PROJ/tests/scripts/test-site-doc-freshness.sh"
# the trap: a local full-suite launch fails this test
cat >"$PROJ/tests/run-all-tests.sh" <<'EOF'
#!/usr/bin/env bash
echo "LOCAL FULL SUITE LAUNCHED" >&2
exit 99
EOF
chmod +x "$PROJ/tests/run-all-tests.sh"
cp "$TL_REPO_ROOT/scripts/check-release-github-ci.sh" "$PROJ/scripts/check-release-github-ci.sh" 2>/dev/null || true
cp -a "$TL_REPO_ROOT/hooks/lib/." "$PROJ/hooks/lib/"
cp "$TL_REPO_ROOT/hooks/record-quality-gate.sh" "$PROJ/hooks/record-quality-gate.sh"
git -C "$PROJ" add -A
git -C "$PROJ" commit -q -m fixture
M="$(git -C "$PROJ" rev-parse HEAD)"
REC="$TL_REPO_ROOT/hooks/record-quality-gate.sh"

# stub gh serving the CI + Secret Scan runs for M
export GH_FX="$TL_TMP/fx"; mkdir -p "$GH_FX"
cat >"$TL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
case "$endpoint" in
  *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    cat "$GH_FX/jobs-$id.json" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$TL_BIN/gh"
mk_run() { # id path sha created updated
  jq -cn --argjson id "$1" --arg p "$2" --arg sha "$3" --arg ca "$4" --arg ua "$5" \
    '{id:$id, name:"CI", path:$p, event:"push", status:"completed", conclusion:"success",
      head_branch:"main", head_sha:$sha, created_at:$ca, updated_at:$ua, run_attempt:1,
      html_url:("https://github.com/o/r/actions/runs/"+($id|tostring)),
      repository:{full_name:"o/r"}}'
}
serve_runs() { # created updated
  jq -n --argjson runs "[$(mk_run 101 .github/workflows/ci.yml "$M" "$1" "$2"), $(mk_run 102 .github/workflows/secret-scan.yml "$M" "$1" "$2")]" \
    '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-101.json"
  jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-102.json"
}
# an early green run (before the stages below are recorded)
serve_runs "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"

bash_payload() {
  local cmd="$1" ec="${2:-0}" out="${3:-validator ok}" sid="${4:-sess-a}"
  jq -cn --arg c "$cmd" --argjson ec "$ec" --arg o "$out" --arg s "$sid" --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:$s,cwd:$cwd,tool_input:{command:$c},tool_response:{exit_code:$ec,stdout:$o}}'
}
skill_payload() {
  jq -cn --arg sk "$1" --arg s "${2:-sess-a}" --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Skill",session_id:$s,cwd:$cwd,tool_input:{skill:$sk},tool_response:{exit_code:0}}'
}
ups_payload() {
  jq -cn --arg p "$1" --arg s "${2:-sess-owner}" \
    '{hook_event_name:"UserPromptSubmit",tool_name:"",session_id:$s,prompt:$p,cwd:"'"$PROJ"'"}'
}
rec() { tl_run_stdin "$1" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PROJ" "$REC"; }
ledger_lines() { [[ -f "$LEDGER" ]] && wc -l <"$LEDGER" | tr -d ' ' || echo 0; }
verify_qg() { tl_run bash -c 'cd "$1" && shift && source "$1" && sb_quality_gate_verify "$2"' _ "$PROJ" "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh" "$M"; }
status_qg() { (cd "$PROJ" && source "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh" && sb_quality_gate_status "$M"); }
run_github_check_record() {
  # the real Stage 4b command, through the recorder as the host would deliver it
  local out_file="$TL_TMP/check.out" err_file="$TL_TMP/check.err" ec=0
  ( cd "$PROJ" && GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main \
      bash scripts/check-release-github-ci.sh --sha "$M" --require-fresh-after-stages --record-stage-4b \
      >"$out_file" 2>"$err_file" ) || ec=$?
  CHECK_OUT="$(cat "$out_file")"; CHECK_ERR="$(cat "$err_file")"; CHECK_STATUS="$ec"
  rec "$(bash_payload "bash scripts/check-release-github-ci.sh --sha $M --require-fresh-after-stages --record-stage-4b" "$ec" "$CHECK_OUT")"
}

rm -f "$LEDGER" "$KEYF"
rec "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 'launch clean')"
rec "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 'sentinel clean')"
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
rec "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do
  rec "$(bash_payload "bash tests/scripts/${t}.sh" 0 "${t} ok")"
done
first7="$(printf '%s' "$M" | cut -c1-7)"
rec "$(ups_payload "SB APPROVE 4a ${first7}")"
rec "$(ups_payload "SB APPROVE manual-review ${first7}")"
assert_eq "stages 1-4a plus approvals recorded (6 entries)" "6" "$(ledger_lines)"
assert_contains "status shows 4a done, 4b pending" "$(status_qg)" "stage 4b: pending"

# 4b attempt 1: only the early green run exists -> refused, nothing recorded
run_github_check_record
assert_eq "stale early run: check exits 1" 1 "$CHECK_STATUS"
assert_contains "stale early run is named" "$CHECK_OUT$CHECK_ERR" "not newer than the latest recorded"
assert_eq "stale 4b records nothing (recorder sees non-zero)" "6" "$(ledger_lines)"
verify_qg
assert_eq "ledger does not verify yet" 1 "$TL_STATUS"

# 4b attempt 2: a fresh GitHub run for M (created after the recorded stages)
serve_runs "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
run_github_check_record
assert_eq "fresh run: check exits 0" 0 "$CHECK_STATUS"
assert_contains "fresh run is green for M" "$CHECK_OUT" "GitHub CI for $M is green"
assert_eq "stage 4b recorded (7 entries)" "7" "$(ledger_lines)"
stage4b_cmd="$(jq -r 'select((.stage|tostring)=="4b") | .evidence.command' "$LEDGER" | tail -n 1)"
assert_contains "4b evidence is the github check command" "$stage4b_cmd" "check-release-github-ci.sh"
assert_not_contains "4b evidence is not the local suite" "$stage4b_cmd" "run-all-tests"
verify_qg
assert_eq "full sequence verifies for M" 0 "$TL_STATUS"
assert_contains "status complete" "$(status_qg)" "verdict: complete"

tl_results
