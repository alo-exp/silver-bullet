#!/usr/bin/env bash
# scripts/pre-release-gate.sh + scripts/check-release-github-ci.sh:
# the pre-release gate runs only fast local checks (site freshness) and then
# CHECKS GitHub CI for the exact candidate commit. It must never launch the
# full local suite (a fake tests/run-all-tests.sh and a fake make fail this
# test if they are invoked) and never poll: a pending run exits non-zero at
# once with its URL. Stage 4b freshness: a green run older than the latest
# recorded quality-gate stage does not satisfy a later rerun.
set -euo pipefail
# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

REPO="$TL_REPO_ROOT"
GATE="$REPO/scripts/pre-release-gate.sh"
CHECK="$REPO/scripts/check-release-github-ci.sh"
LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"
KEYF="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.key"

assert_eq "gate script is executable" "yes" "$([[ -x "$GATE" ]] && echo yes || echo no)"
[[ -x "$GATE" ]] || chmod +x "$GATE"

# bypass on the real gate exits before anything runs
tl_run env SB_SKIP_PRE_RELEASE_GATE=1 bash "$GATE"
assert_eq "skip env exits 0" 0 "$TL_STATUS"

gate_text="$(cat "$GATE")"
check_text="$(cat "$CHECK" 2>/dev/null || true)"
assert_not_contains "gate does not launch the full local suite" "$gate_text" "run-all-tests"
assert_not_contains "github check does not launch the full local suite" "$check_text" "run-all-tests"
assert_contains "gate delegates the CI check to the github check script" "$gate_text" "check-release-github-ci.sh"
assert_contains "github check reuses the shared CI evaluator" "$check_text" "sb_ci_decide"
assert_contains "github check reuses the shared CI fetcher" "$check_text" "sb_ci_fetch_runs"
assert_not_contains "github check never sleeps or polls" "$check_text" "sleep"
assert_contains "gate keeps the v0.51.0 counterexample" "$gate_text" "v0.51.0"
assert_contains "gate still runs site freshness" "$gate_text" "test-site-content-freshness.sh"

# ── temp tree: real gate + real check script, stubbed fast stages, stub gh ───
T="$TL_TMP/tree"
mkdir -p "$T/scripts/lib" "$T/tests/scripts" "$T/hooks/lib" "$TL_TMP/fx"
cp "$GATE" "$T/scripts/pre-release-gate.sh"
if [[ -f "$CHECK" ]]; then cp "$CHECK" "$T/scripts/check-release-github-ci.sh"; fi
cp "$REPO/scripts/lib/release-bypass-audit.sh" "$T/scripts/lib/"
cp -a "$REPO/hooks/lib/." "$T/hooks/lib/"
LOG="$TL_TMP/stages.log"; FULLLOG="$TL_TMP/fullsuite.log"; MAKELOG="$TL_TMP/make.log"
mk_stub() { # path label
  cat >"$1" <<EOS
#!/usr/bin/env bash
echo "$2" >>"$LOG"
exit 0
EOS
  chmod +x "$1"
}
mk_stub "$T/tests/scripts/test-site-content-freshness.sh" content
mk_stub "$T/tests/scripts/test-site-doc-freshness.sh" doc
mk_stub "$T/scripts/run-rc-validation-matrix.sh" rcmatrix
# the trap: launching the full suite or make locally fails the test
cat >"$T/tests/run-all-tests.sh" <<EOS
#!/usr/bin/env bash
echo "fullsuite launched: \$*" >>"$FULLLOG"
exit 99
EOS
chmod +x "$T/tests/run-all-tests.sh"
cat >"$TL_BIN/make" <<EOS
#!/usr/bin/env bash
echo "make launched: \$*" >>"$MAKELOG"
exit 99
EOS
chmod +x "$TL_BIN/make"
# stub gh: serves fixture JSON by endpoint, modes for fetch failures
export GH_STUB_LOG="$TL_TMP/gh.calls" GH_FX="$TL_TMP/fx"
cat >"$TL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"${GH_STUB_LOG:?}"
mode="${GH_STUB_MODE:-ok}"
case "$mode" in
  timeout) exit 124 ;;
  http500) echo "gh: HTTP 500" >&2; exit 1 ;;
  http403) echo "gh: HTTP 403" >&2; exit 1 ;;
  badjson) printf 'this is not json'; exit 0 ;;
esac
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
case "$endpoint" in
  *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    [[ -f "$GH_FX/jobs-$id.json" ]] || { echo "stub gh: no jobs fixture for run $id" >&2; exit 1; }
    cat "$GH_FX/jobs-$id.json" ;;
  *) echo "stub gh: unhandled endpoint: $endpoint" >&2; exit 1 ;;
esac
EOF
chmod +x "$TL_BIN/gh"
git -C "$T" init -q -b main
git -C "$T" config user.email "test@example.com"
git -C "$T" config user.name "Test"
git -C "$T" config commit.gpgsign false
git -C "$T" add -A
git -C "$T" commit -q -m fixture
M="$(git -C "$T" rev-parse HEAD)"
OTHER="1111111111111111111111111111111111111111"
GATE_T="$T/scripts/pre-release-gate.sh"
CHECK_T="$T/scripts/check-release-github-ci.sh"

run_gate() { : >"$LOG"; : >"$FULLLOG"; : >"$MAKELOG"; tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main bash "$GATE_T"; }
run_check() { tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main bash "$CHECK_T" "$@"; }
stages() { awk '{printf "%s%s", (NR>1?" ":""), $1}' "$LOG"; }
assert_no_local_suite() { # label
  assert_eq "$1: full suite never launched" "" "$(cat "$FULLLOG")"
  assert_eq "$1: make never launched" "" "$(cat "$MAKELOG")"
}

mk_run() { # id path status conclusion sha created updated
  jq -cn --argjson id "$1" --arg p "$2" --arg st "$3" --arg cc "$4" --arg sha "$5" --arg ca "$6" --arg ua "$7" \
    '{id:$id, name:"CI", path:$p, event:"push", status:$st,
      conclusion:(if $cc=="" then null else $cc end), head_branch:"main", head_sha:$sha,
      created_at:$ca, updated_at:$ua, run_attempt:1,
      html_url:("https://github.com/o/r/actions/runs/"+($id|tostring)),
      repository:{full_name:"o/r"}}'
}
serve_runs() { jq -n --argjson runs "$1" '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"; }
green_jobs() {
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-101.json"
  jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-102.json"
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-103.json"
}
T_EARLY="2026-05-07T00:00:01Z"
serve_green() { # sha created updated [extra ci run json]
  serve_runs "[$(mk_run 101 .github/workflows/ci.yml completed success "$1" "$2" "$3"), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$1" "$2" "$3")${4:+, $4}]"
  green_jobs
}
reset_ledger() { rm -f "$LEDGER" "$KEYF"; }
seed_append() { # stage time [performer]
  ( cd "$T" && QG_STAGE="$1" QG_SHA="$M" QG_PERFORMER="${3:-fixture}" QG_TOOL=Bash \
      QG_COMMAND="bash fixture-$1.sh" QG_EXIT=0 QG_STDOUT_SHA='' QG_ARTIFACTS='{}' QG_TIME="$2" \
      bash -c 'source hooks/lib/quality-gate-ledger.sh && sb_quality_gate_append >/dev/null' )
}
seed_approval() { # stage time
  ( cd "$T" && QG_STAGE="$1" QG_SHA="$M" QG_PERFORMER=owner QG_TIME="$2" \
      bash -c 'source hooks/lib/quality-gate-ledger.sh && sb_quality_gate_append_approval >/dev/null' )
}
ledger_has_4b() { [[ -f "$LEDGER" ]] && jq -e 'select((.stage|tostring)=="4b")' "$LEDGER" >/dev/null 2>&1; }

# ── green for exactly M: gate passes, order, no local suite ──────────────────
reset_ledger
serve_green "$M" "$T_EARLY" "$T_EARLY"
run_gate
assert_eq "green exact-M gate exits 0" 0 "$TL_STATUS"
assert_eq "stage order: site, github ci, rc matrix" "content doc rcmatrix" "$(stages)"
assert_contains "gate reports github ci green" "$TL_OUT" "GitHub CI for $M is green"
assert_contains "run URL is reported" "$TL_OUT" "RUN_URL=https://github.com/o/r/actions/runs/101"
assert_contains "site ok line kept" "$TL_OUT" "Site freshness tests passed."
assert_no_local_suite "green case"

# ── green for another SHA only: not evidence for M ───────────────────────────
serve_green "$OTHER" "$T_EARLY" "$T_EARLY"
run_gate
assert_eq "green other-sha gate exits 1" 1 "$TL_STATUS"
assert_contains "gate names the github failure" "$TL_ERR" "GitHub CI is not green for $M"
assert_contains "missing requirement is named" "$TL_OUT" "missing"
assert_eq "rc matrix not reached" "content doc" "$(stages)"
assert_no_local_suite "other-sha case"

# ── red for M ─────────────────────────────────────────────────────────────────
serve_runs "[$(mk_run 101 .github/workflows/ci.yml completed failure "$M" "$T_EARLY" "$T_EARLY"), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M" "$T_EARLY" "$T_EARLY")]"
green_jobs
run_gate
assert_eq "red gate exits 1" 1 "$TL_STATUS"
assert_contains "red run is named" "$TL_OUT" "red"
assert_contains "red run id is named" "$TL_OUT" "(run 101, attempt 1)"
assert_no_local_suite "red case"

# ── pending for M: exits at once (no polling) with the run URL ───────────────
serve_green "$M" "$T_EARLY" "$T_EARLY" "$(mk_run 103 .github/workflows/ci.yml in_progress "" "$M" 2026-05-07T00:00:09Z 2026-05-07T00:00:09Z)"
start_s="$(date +%s)"
run_gate
elapsed_s=$(( $(date +%s) - start_s ))
assert_eq "pending gate exits 1" 1 "$TL_STATUS"
assert_contains "pending is named" "$TL_OUT" "pending"
assert_contains "pending run URL reported" "$TL_OUT" "RUN_URL=https://github.com/o/r/actions/runs/103"
assert_eq "pending exits at once without polling" "yes" "$([[ "$elapsed_s" -lt 20 ]] && echo yes || echo no)"
assert_no_local_suite "pending case"

# ── missing entirely ──────────────────────────────────────────────────────────
serve_runs "[$(mk_run 102 .github/workflows/secret-scan.yml completed success "$M" "$T_EARLY" "$T_EARLY")]"
green_jobs
run_gate
assert_eq "missing gate exits 1" 1 "$TL_STATUS"
assert_contains "missing names the requirement" "$TL_OUT" "no push run of .github/workflows/ci.yml on main for $M"
unset GH_STUB_MODE || true

# ── direct check: fetch failures are classified, never green ─────────────────
serve_green "$M" "$T_EARLY" "$T_EARLY"
GH_STUB_MODE=http403 run_check
assert_eq "denied fetch exits 3" 3 "$TL_STATUS"
assert_contains "denied is named" "$TL_OUT" "denied"
GH_STUB_MODE=badjson run_check
assert_eq "invalid payload exits 3" 3 "$TL_STATUS"
assert_contains "invalid is named" "$TL_OUT" "invalid"
GH_STUB_MODE=timeout run_check
assert_eq "transient fetch exits 3" 3 "$TL_STATUS"
assert_contains "transient is named" "$TL_OUT" "transient"
unset GH_STUB_MODE || true

# ── direct check: usage ───────────────────────────────────────────────────────
run_check --sha not-a-sha
assert_eq "bad --sha exits 2" 2 "$TL_STATUS"
tl_run env -u GITHUB_REPOSITORY bash "$CHECK_T"
assert_eq "unresolvable repo exits 2" 2 "$TL_STATUS"
assert_contains "repo requirement is named" "$TL_ERR$TL_OUT" "GITHUB_REPOSITORY is required"

# ── freshness: an earlier green run cannot satisfy a later rerun ─────────────
reset_ledger
seed_append 1 "2026-05-07T00:00:10Z"
serve_green "$M" "$T_EARLY" "$T_EARLY"
run_gate
assert_eq "green older than recorded stage fails the gate" 1 "$TL_STATUS"
assert_contains "staleness is explained" "$TL_OUT" "not newer than the latest recorded"
assert_eq "rc matrix not reached when stale" "content doc" "$(stages)"
assert_no_local_suite "stale case"

reset_ledger
run_check --sha "$M" --require-fresh-after-stages
assert_eq "require-fresh with no recorded stages fails" 1 "$TL_STATUS"
assert_contains "no recorded stages is named" "$TL_OUT" "no recorded quality-gate stage"

# a rerun (same run id, updated_at after the stage) is fresh
reset_ledger
seed_append 1 "2026-05-07T00:00:10Z"
serve_green "$M" "$T_EARLY" "2026-05-07T00:00:20Z"
run_check --sha "$M" --require-fresh-after-stages
assert_eq "rerun newer than the stage passes fresh check" 0 "$TL_STATUS"
assert_contains "fresh rerun reported" "$TL_OUT" "fresh"

# ── record stage 4b through the ledger ────────────────────────────────────────
reset_ledger
seed_append 1 "2026-05-07T00:00:01Z"
seed_append 2 "2026-05-07T00:00:02Z"
seed_append 3 "2026-05-07T00:00:03Z"
seed_append 4a "2026-05-07T00:00:04Z"
seed_approval 4a "2026-05-07T00:00:05Z"
seed_approval manual-review "2026-05-07T00:00:06Z"
serve_green "$M" "$T_EARLY" "2026-05-07T00:00:20Z"
run_check --sha "$M" --require-fresh-after-stages --record-stage-4b
assert_eq "record 4b exits 0" 0 "$TL_STATUS"
assert_eq "ledger gains a 4b entry" "yes" "$(ledger_has_4b && echo yes || echo no)"
if [[ -f "$LEDGER" ]]; then
  assert_eq "4b entry binds M" "$M" "$(jq -r 'select((.stage|tostring)=="4b") | .sha' "$LEDGER" | tail -n 1)"
  assert_contains "4b entry keeps the exact verification command" "$(jq -r 'select((.stage|tostring)=="4b") | .evidence.command' "$LEDGER" | tail -n 1)" "check-release-github-ci.sh"
fi

# recording is refused (and exits non-zero) when prior stages are missing
reset_ledger
seed_append 1 "2026-05-07T00:00:01Z"
run_check --sha "$M" --require-fresh-after-stages --record-stage-4b
assert_eq "record 4b without prior stages exits 1" 1 "$TL_STATUS"
assert_eq "no 4b entry when refused" "no" "$(ledger_has_4b && echo yes || echo no)"

# ── candidate commit resolution failures fail before any stage ───────────────
reset_ledger
: >"$LOG"
tl_run env RELEASE_COMMIT_SHA_OVERRIDE=not-a-sha GITHUB_REPOSITORY=o/r bash "$GATE_T"
assert_eq "invalid candidate override exits 1" 1 "$TL_STATUS"
assert_contains "invalid candidate is named" "$TL_ERR" "candidate commit"
assert_eq "no stage ran for invalid candidate" "" "$(cat "$LOG")"

NOGIT="$TL_TMP/nogit"
mkdir -p "$NOGIT/scripts/lib" "$NOGIT/tests/scripts" "$NOGIT/hooks/lib"
cp "$GATE" "$NOGIT/scripts/pre-release-gate.sh"
cp "$REPO/scripts/lib/release-bypass-audit.sh" "$NOGIT/scripts/lib/"
cp -a "$REPO/hooks/lib/." "$NOGIT/hooks/lib/"
mk_stub "$NOGIT/tests/scripts/test-site-content-freshness.sh" content
: >"$LOG"
tl_run env -u RELEASE_COMMIT_SHA_OVERRIDE GITHUB_REPOSITORY=o/r bash "$NOGIT/scripts/pre-release-gate.sh"
assert_eq "unresolvable candidate exits 1" 1 "$TL_STATUS"
assert_contains "unresolvable candidate is named" "$TL_ERR" "candidate commit"
assert_eq "no stage ran without a candidate" "" "$(cat "$LOG")"

tl_results
