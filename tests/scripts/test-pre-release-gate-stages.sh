#!/usr/bin/env bash
# scripts/pre-release-gate.sh in a temp tree whose stage scripts are stubs that log their name.
# P11: the full suite is a tripwire (must never launch locally); CI is served by a stub gh
# through hooks/lib/ci-decision.sh (GH_RUN_LIST_OVERRIDE / GH overrides in the sandbox).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

T="$TL_TMP/tree"
mkdir -p "$T/scripts/lib" "$T/tests/scripts" "$T/hooks/lib"
cp "$TL_REPO_ROOT/scripts/pre-release-gate.sh" "$T/scripts/"
cp "$TL_REPO_ROOT/scripts/lib/release-bypass-audit.sh" "$T/scripts/lib/"
for lib in runtime-paths.sh ci-decision.sh github-run-list.sh hook-subproc-timeout.sh cert-bypass.sh quality-gate-ledger.sh integrity.sh integrity-anchor.sh state-seal.sh contract-unlock.sh sb-project-gate.sh; do
  cp "$TL_REPO_ROOT/hooks/lib/$lib" "$T/hooks/lib/" 2>/dev/null || true
done
LOG="$TL_TMP/stages.log"
: >"$LOG"
mk_stub() { # path label
  cat >"$1" <<EOS
#!/usr/bin/env bash
echo "$2" >>"$LOG"
[[ "\${FAIL_STAGE:-}" == "$2" ]] && exit 1
exit 0
EOS
  chmod +x "$1"
}
mk_stub "$T/tests/scripts/test-site-content-freshness.sh" content
mk_stub "$T/tests/scripts/test-site-doc-freshness.sh" doc
# Tripwire: the local full suite must never be launched by the gate.
cat >"$T/tests/run-all-tests.sh" <<EOS
#!/usr/bin/env bash
echo "fullsuite" >>"$LOG"
echo "TRIPWIRE full suite launched locally" >&2
exit 99
EOS
chmod +x "$T/tests/run-all-tests.sh"
# Tripwire make on PATH (a make check / make test wrapper would also be a local full suite).
mkdir -p "$TL_TMP/bin"
cat >"$TL_TMP/bin/make" <<'EOS'
#!/usr/bin/env bash
echo "make $*" >>"$LOG"
echo "TRIPWIRE make launched locally" >&2
exit 99
EOS
chmod +x "$TL_TMP/bin/make"
mk_stub "$T/scripts/run-rc-validation-matrix.sh" rcmatrix
jq -n '{version:"1.0.0"}' >"$T/package.json"
git -C "$T" init -q -b main
git -C "$T" config user.email "test@example.com"
git -C "$T" config user.name "Test"
git -C "$T" config commit.gpgsign false
git -C "$T" remote add origin https://github.com/alo-exp/silver-bullet.git
git -C "$T" add -A
git -C "$T" commit -q -m init
SHA="$(git -C "$T" rev-parse HEAD)"

# --- stub gh: serves runs for any head_sha query from one fixture file, jobs per run id ---
mkdir -p "$TL_TMP/ghex"
cat >"$TL_TMP/ghex/gh" <<'GHSTUB'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"$GH_STUB_LOG"
args="$*"
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; "") ;; *) endpoint="$a" ;; esac; done
case "$endpoint" in
  *actions/runs\?head_sha=*)
    cat "$GH_FIXTURE_DIR/runs.json" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    cat "$GH_FIXTURE_DIR/jobs-$id.json" ;;
  *) echo "stub gh: unhandled endpoint: $endpoint" >&2; exit 1 ;;
esac
GHSTUB
chmod +x "$TL_TMP/ghex/gh"
export GH_STUB_LOG="$TL_TMP/gh.calls"
export GH_FIXTURE_DIR="$TL_TMP/ghexfx"
mkdir -p "$GH_FIXTURE_DIR"
: >"$GH_STUB_LOG"

ci_run() { # id status conclusion created [extra]
  jq -cn --argjson id "$1" --arg st "$2" --arg cc "$3" --arg ca "${4:-2026-05-07T00:00:01Z}" --argjson x "${5:-{\}}" --arg sha "$SHA" \
    '{id:$id,name:"CI",path:".github/workflows/ci.yml",event:"push",status:$st,conclusion:(if $cc=="" then null else $cc end),head_branch:"main",head_sha:$sha,created_at:$ca,run_attempt:1,html_url:"https://example.test/runs/\($id)",repository:{full_name:"alo-exp/silver-bullet"}} + $x'
}
secret_run() {
  jq -cn --argjson id "$1" --arg st "$2" --arg cc "$3" --arg ca "${4:-2026-05-07T00:00:02Z}" --argjson x "${5:-{\}}" --arg sha "$SHA" \
    '{id:$id,name:"Secret Scan",path:".github/workflows/secret-scan.yml",event:"push",status:$st,conclusion:(if $cc=="" then null else $cc end),head_branch:"main",head_sha:$sha,created_at:$ca,run_attempt:1,html_url:"https://example.test/runs/\($id)",repository:{full_name:"alo-exp/silver-bullet"}} + $x'
}
serve_runs() { jq -n --argjson runs "$1" '{total_count:($runs|length),workflow_runs:$runs}' >"$GH_FIXTURE_DIR/runs.json"; }
serve_jobs_green() {
  jq -n '{total_count:5,jobs:[{name:"validate",status:"completed",conclusion:"success",run_id:101},{name:"test (claude)",status:"completed",conclusion:"success",run_id:101},{name:"test (codex)",status:"completed",conclusion:"success",run_id:101},{name:"test-macos",status:"completed",conclusion:"success",run_id:101},{name:"coverage",status:"completed",conclusion:"success",run_id:101}]}' >"$GH_FIXTURE_DIR/jobs-101.json"
  jq -n '{total_count:1,jobs:[{name:"gitleaks",status:"completed",conclusion:"success",run_id:102}]}' >"$GH_FIXTURE_DIR/jobs-102.json"
}
serve_green() { serve_runs "[$(ci_run 101 completed success), $(secret_run 102 completed success)]"; serve_jobs_green; }

G="$T/scripts/pre-release-gate.sh"
run() {
  : >"$LOG"; : >"$GH_STUB_LOG"
  local gate_args=()
  if [[ "${1:-}" == --stage-4b ]]; then gate_args=(--stage-4b); shift; fi
  tl_run env "$@" PATH="$TL_TMP/ghex:$TL_TMP/bin:$PATH" GITHUB_REPOSITORY=alo-exp/silver-bullet SB_GH_TIMEOUT_SECONDS=5 bash -c 'cd "$1" && shift && exec bash "$@"' _ "$T" "$G" "${gate_args[@]}"
}
stages() { awk '{printf "%s%s", (NR>1?" ":""), $1}' "$LOG"; }
tripwire_hit() { grep -q "fullsuite\|TRIPWIRE" "$LOG" && echo yes || echo no; }

# bypass
serve_green
run SB_SKIP_PRE_RELEASE_GATE=1
assert_eq "bypass exits 0" 0 "$TL_STATUS"
assert_contains "bypass notice" "$TL_ERR" "SB_SKIP_PRE_RELEASE_GATE=1 — pre-release gate skipped"
assert_contains "R13-20: the bypass is announced as an audit line" "$TL_ERR" "AUDIT: release gate bypass SB_SKIP_PRE_RELEASE_GATE=1"
assert_contains "R13-20: the bypass is logged" "$(cat "$SB_RUNTIME_STATE_DIR/release-bypass-log.jsonl")" '"switch":"SB_SKIP_PRE_RELEASE_GATE"'
assert_eq "bypass runs nothing" "" "$(cat "$LOG")"

# all green: site + GitHub check (no local suite), then RC matrix
serve_green
run
assert_eq "all stages pass" 0 "$TL_STATUS"
assert_eq "stage order: content doc github rcmatrix (no local suite)" "content doc rcmatrix" "$(stages)"
assert_eq "tripwire not hit on the green path" "no" "$(tripwire_hit)"
assert_contains "banner" "$TL_OUT" "PRE-RELEASE GATE"
assert_contains "site ok" "$TL_OUT" "Site freshness tests passed."
assert_not_contains "no five-tool stage (it was Cursor-only)" "$TL_OUT" "Five-tool"
assert_contains "CI checked message" "$TL_OUT" "GitHub CI checked"
assert_contains "matrix ok" "$TL_OUT" "RC validation matrix passed."
assert_not_contains "no local-suite pass claim" "$TL_OUT" "local CI-equivalent suite is green"

# each local stage failing stops the gate with its own message
chk_fail() { # stage message stages-run
  run FAIL_STAGE="$1"
  assert_eq "$1 failure -> exit 1" 1 "$TL_STATUS"
  assert_contains "$1 failure message" "$TL_ERR" "$2"
  assert_eq "$1 failure stops later stages" "$3" "$(stages)"
}
chk_fail content "site content freshness test failed" "content"
chk_fail doc "site doc freshness test failed" "content doc"
chk_fail rcmatrix "RC validation matrix failed" "content doc rcmatrix"
assert_contains "rc matrix bypass hint" "$TL_ERR" "bypass: SB_SKIP_RC_MATRIX=1"

# --- GitHub CI cases: only exact-M fresh green passes ---
serve_green
run
assert_eq "green for M passes" 0 "$TL_STATUS"
assert_eq "tripwire not hit (green M)" "no" "$(tripwire_hit)"

jq '(.workflow_runs |= map(.head_sha = "0000000000000000000000000000000000000000"))' "$GH_FIXTURE_DIR/runs.json" >"$TL_TMP/runs-other.json" && cp "$TL_TMP/runs-other.json" "$GH_FIXTURE_DIR/runs.json"
run
assert_eq "green for another SHA fails" 1 "$TL_STATUS"
assert_contains "another-SHA failure is explained" "$TL_ERR" "no push run"
assert_eq "another-SHA stops before RC matrix" "content doc" "$(stages)"
assert_eq "tripwire not hit (another SHA)" "no" "$(tripwire_hit)"

serve_runs "[$(ci_run 101 completed failure), $(secret_run 102 completed success)]"; serve_jobs_green
run
assert_eq "red CI for M fails" 1 "$TL_STATUS"
assert_contains "red failure is named" "$TL_ERR" "red"
assert_eq "red stops before RC matrix" "content doc" "$(stages)"

serve_runs "[$(ci_run 101 in_progress ''), $(secret_run 102 completed success)]"; serve_jobs_green
run
assert_eq "pending CI for M fails without polling" 1 "$TL_STATUS"
assert_contains "pending names the run URL" "$TL_ERR" "example.test/runs/101"
assert_eq "pending stops before RC matrix" "content doc" "$(stages)"
# exactly one runs fetch round: no polling loop (jobs fetched only for green runs)
runs_calls="$(grep -c 'actions/runs?head_sha=' "$GH_STUB_LOG" || true)"
assert_eq "pending: single fetch, no polling loop" "1" "$runs_calls"

# green run older than the latest recorded stage: an earlier green cannot satisfy a later rerun
serve_green
LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"
mkdir -p "$(dirname "$LEDGER")"
jq -cn --arg sha "$SHA" --arg proj "$T|" '{type:"stage",stage:1,sha:$sha,project:$proj,policy:"",performer:"sess-a",time:"2999-01-01T00:00:00Z",prev:"",evidence:{tool:"Bash",command:"x",exit_code:0,stdout_sha256:""},artifacts:{},approve_sha:"",prompt_sha256:"",hmac:"0000000000000000000000000000000000000000000000000000000000000000"}' >"$LEDGER"
run
assert_eq "green older than latest recorded stage fails" 1 "$TL_STATUS"
assert_contains "stale-green failure is explained" "$TL_ERR" "newer than every recorded"
assert_eq "stale green stops before RC matrix" "content doc" "$(stages)"
rm -f "$LEDGER"

# --stage-4b: records through the trusted ledger only after priors; never launches the suite
serve_green
run --stage-4b
assert_eq "4b before priors refuses (exit 1)" 1 "$TL_STATUS"
assert_contains "4b refusal names the missing prior" "$TL_ERR" "stage"
assert_eq "4b attempted no local suite" "no" "$(tripwire_hit)"
assert_eq "4b does not run site stubs directly" "" "$(stages)"

tl_results
