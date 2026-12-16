#!/usr/bin/env bash
# Branch coverage for scripts/check-release-github-ci.sh and the P11 additions
# to scripts/pre-release-gate.sh: -h/--help, an unknown argument, --sha with no
# value, the fallback stubs defined when hooks/lib/ci-decision.sh is missing
# (sb_ci_decide, sb_ci_fetch_runs, sb_ci_fetch_jobs,
# sb_ci_sb_release_requirements), repo derivation from the origin remote and
# its failure, custom-ledger freshness, ledger-unavailable recording, the
# gate's unknown-argument and --stage-4b delegation paths, and the gate's
# link-only ledger guard, and the P11c last-uncovered fallbacks (failing cd,
# no-commit rev-parse, scalar/empty-id run payloads, unknown fetch classes,
# unavailable or empty requirement sets, crashing/unknown evaluator
# decisions, unreadable winner and corrupt-ledger freshness, ledger-lib
# fallbacks, append refusal text, the gate's corrupt-ledger refusal, the
# fetch-jobs fallback reached with requirements available, and the
# unparsable-runs run-url lookup).
# Every case runs the real scripts in a temp tree
# with a stub gh on PATH; the real gh is never called.
set -euo pipefail
# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

REPO="$TL_REPO_ROOT"
SRC_CHECK="$REPO/scripts/check-release-github-ci.sh"
SRC_GATE="$REPO/scripts/pre-release-gate.sh"
LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"
KEYF="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.key"
CUSTOM_LEDGER="$SB_RUNTIME_STATE_DIR/custom-ledger.jsonl"
CUSTOM_KEY="$SB_RUNTIME_STATE_DIR/custom-ledger.key"
export GH_FX="$TL_TMP/fx"
mkdir -p "$GH_FX"
cat >"$TL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
mode="${GH_STUB_MODE:-ok}"
case "$mode" in
  http500) echo "gh: HTTP 500" >&2; exit 1 ;;
  http403) echo "gh: HTTP 403" >&2; exit 1 ;;
  badjson) printf 'this is not json'; exit 0 ;;
esac
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
case "$mode" in
  job403)
    case "$endpoint" in
      *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ;;
      *jobs*) echo "gh: HTTP 403" >&2; exit 1 ;;
    esac
    ;;
  job500)
    case "$endpoint" in
      *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ;;
      *jobs*) echo "gh: HTTP 500" >&2; exit 1 ;;
    esac
    ;;
  jobbadjson)
    case "$endpoint" in
      *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ; exit 0 ;;
      *jobs*) printf '{"nope":true}'; exit 0 ;;
    esac
    ;;
esac
case "$endpoint" in
  *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    cat "$GH_FX/jobs-$id.json" ;;
  *) echo "stub gh: unhandled endpoint: $endpoint" >&2; exit 1 ;;
esac
EOF
chmod +x "$TL_BIN/gh"

mk_tree() { # dir [nolibs]
  local dir="$1" nolibs="${2:-}"
  mkdir -p "$dir/scripts/lib" "$dir/hooks/lib" "$dir/tests/scripts"
  cp "$SRC_CHECK" "$dir/scripts/check-release-github-ci.sh"
  cp "$SRC_GATE" "$dir/scripts/pre-release-gate.sh"
  if [[ -z "$nolibs" ]]; then cp -a "$REPO/hooks/lib/." "$dir/hooks/lib/"; fi
  cp "$REPO/scripts/lib/release-bypass-audit.sh" "$dir/scripts/lib/" 2>/dev/null || true
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test"
  git -C "$dir" config commit.gpgsign false
  git -C "$dir" add -A
  git -C "$dir" commit -q -m fixture
}
mk_run() { # id path status conclusion sha created updated
  jq -cn --argjson id "$1" --arg p "$2" --arg st "$3" --arg cc "$4" --arg sha "$5" --arg ca "$6" --arg ua "$7" \
    '{id:$id, name:"CI", path:$p, event:"push", status:$st,
      conclusion:(if $cc=="" then null else $cc end), head_branch:"main", head_sha:$sha,
      created_at:$ca, updated_at:$ua, run_attempt:1,
      html_url:("https://github.com/o/r/actions/runs/"+($id|tostring)),
      repository:{full_name:"o/r"}}'
}
serve_green() { # sha created updated
  jq -n --argjson runs "[$(mk_run 101 .github/workflows/ci.yml completed success "$1" "$2" "$3"), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$1" "$2" "$3")]" \
    '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-101.json"
  jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-102.json"
}
run_check_tree() { # tree [args...]
  local dir="$1"; shift
  tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main bash "$dir/scripts/check-release-github-ci.sh" "$@"
}
seed_stage() { # tree sha stage time [performer]
  ( cd "$1" && QG_STAGE="$3" QG_SHA="$2" QG_PERFORMER="${5:-fixture}" QG_TOOL=Bash \
      QG_COMMAND="bash fixture-$3.sh" QG_EXIT=0 QG_STDOUT_SHA="" QG_ARTIFACTS='{}' QG_TIME="$4" \
      QG_PROJECT="$1|" bash -c 'source hooks/lib/quality-gate-ledger.sh && sb_quality_gate_append >/dev/null' )
}

T="$TL_TMP/tree"; mk_tree "$T"
M="$(git -C "$T" rev-parse HEAD)"

# usage: -h, --help and an unknown argument
run_check_tree "$T" --help
assert_eq "--help exits 0" 0 "$TL_STATUS"
assert_contains "--help prints usage" "$TL_ERR$TL_OUT" "usage: check-release-github-ci.sh"
run_check_tree "$T" -h
assert_eq "-h exits 0" 0 "$TL_STATUS"
assert_contains "-h prints usage" "$TL_ERR$TL_OUT" "usage: check-release-github-ci.sh"
run_check_tree "$T" --bogus
assert_eq "unknown argument exits 2" 2 "$TL_STATUS"
assert_contains "unknown argument is named" "$TL_ERR$TL_OUT" "unknown argument: --bogus"
assert_contains "unknown argument prints usage" "$TL_ERR$TL_OUT" "usage: check-release-github-ci.sh"

# --sha with no value: a usage error naming --sha, exit 2 (never a silent
# shift failure, never a fall-back to HEAD)
run_check_tree "$T" --sha
assert_eq "--sha without value exits 2" 2 "$TL_STATUS"
assert_contains "--sha without value is named" "$TL_ERR$TL_OUT" "--sha"
assert_not_contains "--sha without value never reports green" "$TL_OUT" "is green"
run_check_tree "$T" --require-fresh-after-stages --sha
assert_eq "--sha last after a flag without value exits 2" 2 "$TL_STATUS"
assert_contains "--sha after a flag is named" "$TL_ERR$TL_OUT" "--sha"
# a following flag is not a value either: --require-fresh-after-stages as the
# --sha value fails the sha validation, exit 2
run_check_tree "$T" --sha --require-fresh-after-stages
assert_eq "--sha given a flag as its value exits 2" 2 "$TL_STATUS"
assert_contains "flag-as-sha is named as an invalid sha" "$TL_ERR$TL_OUT" "invalid candidate commit sha"

# repo derivation from a github origin when GITHUB_REPOSITORY is unset, and
# its failure for a non-github or missing origin
git -C "$T" remote add origin "https://github.com/o/r.git"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
tl_run env -u GITHUB_REPOSITORY -u RELEASE_COMMIT_SHA_OVERRIDE bash "$T/scripts/check-release-github-ci.sh" --sha "$M"
assert_eq "repo derived from a github origin exits 0" 0 "$TL_STATUS"
assert_contains "derived repo green reported" "$TL_OUT" "GitHub CI for $M is green"
git -C "$T" remote set-url origin "git@github.com:o/r.git"
tl_run env -u GITHUB_REPOSITORY -u RELEASE_COMMIT_SHA_OVERRIDE bash "$T/scripts/check-release-github-ci.sh" --sha "$M"
assert_eq "repo derived from an ssh github origin exits 0" 0 "$TL_STATUS"
git -C "$T" remote set-url origin "https://example.com/o/r.git"
tl_run env -u GITHUB_REPOSITORY -u RELEASE_COMMIT_SHA_OVERRIDE bash "$T/scripts/check-release-github-ci.sh" --sha "$M"
assert_eq "non-github origin without GITHUB_REPOSITORY exits 2" 2 "$TL_STATUS"
assert_contains "repo requirement named for a non-github origin" "$TL_ERR$TL_OUT" "GITHUB_REPOSITORY is required"
git -C "$T" remote remove origin
tl_run env -u GITHUB_REPOSITORY -u RELEASE_COMMIT_SHA_OVERRIDE bash "$T/scripts/check-release-github-ci.sh" --sha "$M"
assert_eq "missing origin without GITHUB_REPOSITORY exits 2" 2 "$TL_STATUS"
assert_contains "repo requirement named for a missing origin" "$TL_ERR$TL_OUT" "GITHUB_REPOSITORY is required"
tl_run env GITHUB_REPOSITORY= RELEASE_COMMIT_SHA_OVERRIDE= bash "$T/scripts/check-release-github-ci.sh" --sha "$M"
assert_eq "empty GITHUB_REPOSITORY with no origin exits 2" 2 "$TL_STATUS"

# jobs-fetch failures are classified from the jobs call, exit 3
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
GH_STUB_MODE=job403 run_check_tree "$T" --sha "$M"
assert_eq "jobs denied exits 3" 3 "$TL_STATUS"
assert_contains "jobs denied is named" "$TL_OUT" "denied"
unset GH_STUB_MODE || true
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
GH_STUB_MODE=job500 run_check_tree "$T" --sha "$M"
assert_eq "jobs transient exits 3" 3 "$TL_STATUS"
assert_contains "jobs transient is named" "$TL_OUT" "transient"
unset GH_STUB_MODE || true

# a ledger whose only stage is for another sha: no recorded stage for M
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
OTHER="2222222222222222222222222222222222222222"
seed_stage "$T" "$OTHER" 1 "2026-05-07T00:00:01Z"
serve_green "$M" "2026-05-07T00:00:20Z" "2026-05-07T00:00:20Z"
run_check_tree "$T" --sha "$M" --require-fresh-after-stages
assert_eq "no stage for M fails the fresh check" 1 "$TL_STATUS"
assert_contains "no recorded stage for M is named" "$TL_ERR$TL_OUT" "no recorded quality-gate stage for $M"

# freshness reads the custom ledger named by
# SILVER_BULLET_QUALITY_GATE_LEDGER_FILE (sb_quality_gate_ledger_file): a stage
# recorded only there decides the fresh check for M
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
( cd "$T" && SILVER_BULLET_QUALITY_GATE_LEDGER_FILE="$CUSTOM_LEDGER" QG_STAGE=1 QG_SHA="$M" \
    QG_PERFORMER=fixture QG_TOOL=Bash QG_COMMAND="bash fixture-1.sh" QG_EXIT=0 QG_STDOUT_SHA="" \
    QG_ARTIFACTS='{}' QG_TIME="2026-05-07T00:00:10Z" QG_PROJECT="$T|" \
    bash -c 'source hooks/lib/quality-gate-ledger.sh && sb_quality_gate_append >/dev/null' )
assert_eq "custom ledger seeded" "yes" "$([[ -f "$CUSTOM_LEDGER" ]] && echo yes || echo no)"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main SILVER_BULLET_QUALITY_GATE_LEDGER_FILE="$CUSTOM_LEDGER" \
  bash "$T/scripts/check-release-github-ci.sh" --sha "$M" --require-fresh-after-stages
assert_eq "custom-ledger stage makes the early run stale" 1 "$TL_STATUS"
assert_contains "custom-ledger staleness is named" "$TL_ERR$TL_OUT" "not newer than the latest recorded"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:30Z"
tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main SILVER_BULLET_QUALITY_GATE_LEDGER_FILE="$CUSTOM_LEDGER" \
  bash "$T/scripts/check-release-github-ci.sh" --sha "$M" --require-fresh-after-stages
assert_eq "custom-ledger fresh rerun passes" 0 "$TL_STATUS"
assert_contains "custom-ledger fresh line reported" "$TL_OUT" "fresh:"

# recording stage 4b with the ledger library absent: the check still decides
# first (green here via the ci-decision fallbacks is impossible, so a tree
# without hooks/lib/ci-decision.sh but with the ledger library records
# nothing and exits 1) -- covered by the no-libs tree below, where the
# fallbacks make the fetch transient and exit 3 before any recording.

# missing-library fallbacks: no hooks/lib at all, so every sb_ci_* stub is
# defined by the script itself; the runs fetch stub reports transient
T2="$TL_TMP/nolibs"; mk_tree "$T2" nolibs
M2="$(git -C "$T2" rev-parse HEAD)"
serve_green "$M2" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T2" --sha "$M2"
assert_eq "missing ci-decision: runs fallback exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "missing ci-decision: transient is named" "$TL_OUT" "transient"
run_check_tree "$T2" --sha "$M2" --record-stage-4b
assert_eq "missing ci-decision: record attempt still exits 3 (transient first)" 3 "$TL_STATUS"

# partial library: ci-decision.sh present but with only sb_ci_fetch_jobs
# removed, so the real fetch-runs and requirements run, a completed required
# run for the sha is fetched, and the jobs loop calls the fetch-jobs fallback
# stub (check lines 55-56), whose transient class exits 3. Removing the
# requirements function too would exit 3 at the requirements guard first and
# never reach the jobs loop.
T3="$TL_TMP/partial"; mk_tree "$T3"
python3 - "$T3/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
for fn in ("sb_ci_fetch_jobs",):
    s = re.sub(r"(?m)^%s\(\) \{.*?^\}\n" % fn, "", s, count=1, flags=re.S)
open(p, "w").write(s)
PY
M3="$(git -C "$T3" rev-parse HEAD)"
serve_green "$M3" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T3" --sha "$M3"
assert_eq "missing fetch-jobs fallback exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "missing fetch-jobs fallback is transient" "$TL_OUT" "transient"
assert_contains "missing fetch-jobs fallback names the fetch failure" "$TL_OUT" "fetch kept failing (transient)"

# decide-less library: sb_ci_decide removed, so the decide fallback prints
# DECISION=transient after a real fetch; exit 3
T4="$TL_TMP/nodecide"; mk_tree "$T4"
python3 - "$T4/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"(?m)^sb_ci_decide\(\) \{.*?^\}\n", "", s, count=1, flags=re.S)
open(p, "w").write(s)
PY
M4="$(git -C "$T4" rev-parse HEAD)"
serve_green "$M4" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T4" --sha "$M4"
assert_eq "missing decide fallback exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "missing decide fallback is transient" "$TL_OUT" "transient"

# recording stage 4b without the ledger library: green first (real libs for
# CI), but no hooks/lib/quality-gate-ledger.sh to append through -> exit 1
T5="$TL_TMP/noledger"; mk_tree "$T5"
rm -f "$T5/hooks/lib/quality-gate-ledger.sh"
M5="$(git -C "$T5" rev-parse HEAD)"
serve_green "$M5" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T5" --sha "$M5" --record-stage-4b
assert_eq "ledger library absent: record exits 1" 1 "$TL_STATUS"
assert_contains "ledger unavailable is named" "$TL_ERR$TL_OUT" "quality-gate ledger unavailable; stage 4b not recorded"

# recording stage 4b refused when priors are missing (append failure): exit 1
# and the append error is surfaced
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T" --sha "$M" --record-stage-4b
assert_eq "record without priors exits 1" 1 "$TL_STATUS"
assert_contains "record refusal is named" "$TL_ERR$TL_OUT" "stage 4b not recorded"

# ── pre-release-gate.sh P11 additions ────────────────────────────────────────
LOG="$TL_TMP/stages.log"
mk_stage_stub() { # path label
  cat >"$1" <<EOS
#!/usr/bin/env bash
echo "$2" >>"$LOG"
exit 0
EOS
  chmod +x "$1"
}
mk_stage_stub "$T/tests/scripts/test-site-content-freshness.sh" content
mk_stage_stub "$T/tests/scripts/test-site-doc-freshness.sh" doc
mk_stage_stub "$T/scripts/run-rc-validation-matrix.sh" rcmatrix
run_gate_tree() { # tree [args...]  (env via caller)
  tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main bash "$1/scripts/pre-release-gate.sh" "${@:2}"
}

# unknown argument: usage error, exit 2, before any stage runs
: >"$LOG"
run_gate_tree "$T" --bogus
assert_eq "gate unknown argument exits 2" 2 "$TL_STATUS"
assert_contains "gate unknown argument is named" "$TL_ERR$TL_OUT" "unknown argument: --bogus"
assert_eq "gate unknown argument runs no stage" "" "$(cat "$LOG")"
: >"$LOG"
run_gate_tree "$T" --stage-4b extra
assert_eq "gate extra argument after --stage-4b exits 2" 2 "$TL_STATUS"

# --stage-4b delegates to the check script with ledger recording: priors
# missing -> the check refuses the append, exit 1, no site stage runs
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
seed_stage "$T" "$M" 1 "2026-05-07T00:00:30Z"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:40Z"
: >"$LOG"
run_gate_tree "$T" --stage-4b
assert_eq "gate --stage-4b without priors exits 1" 1 "$TL_STATUS"
assert_contains "gate --stage-4b names the ledger refusal" "$TL_ERR$TL_OUT" "stage 4b not recorded"
assert_eq "gate --stage-4b runs no site stage" "" "$(cat "$LOG")"

# a symlinked ledger is not trusted for the gate's freshness decision: the
# gate checks plain green-for-M instead of requiring freshness
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
seed_stage "$T" "$M" 1 "2026-05-07T00:00:30Z"
rm -f "$LEDGER"; ln -s /dev/null "$LEDGER"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
: >"$LOG"
run_gate_tree "$T"
assert_eq "gate with symlinked ledger checks plain green" 0 "$TL_STATUS"
assert_contains "gate with symlinked ledger reaches the rc matrix" "$TL_OUT" "RC validation matrix passed."
rm -f "$LEDGER"

# the gate shelling out to the check script with a recorded stage adds
# --require-fresh-after-stages (the early green run is stale)
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
seed_stage "$T" "$M" 1 "2026-05-07T00:00:30Z"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
: >"$LOG"
run_gate_tree "$T"
assert_eq "gate with recorded stage requires freshness" 1 "$TL_STATUS"
assert_contains "gate staleness is named" "$TL_ERR$TL_OUT" "not newer than the latest recorded"

# ── P11c: the last uncovered fallbacks of the two scripts ────────────────────
# Every case below pins observable behaviour (exit code + named diagnostic),
# not just line execution. Failure-mode trees are built the same way as T3/T4
# above: the copied tree's hooks/lib/ci-decision.sh is edited so exactly one
# collaborator misbehaves, while the scripts under test stay real.

# no-commit tree: git rev-parse HEAD fails (no HEAD yet) -> the || true on the
# rev-parse line fires, the sha stays empty, usage error exit 2, never green
NOGIT_C="$TL_TMP/nogit-check"
mkdir -p "$NOGIT_C/scripts/lib" "$NOGIT_C/hooks/lib"
cp "$SRC_CHECK" "$NOGIT_C/scripts/check-release-github-ci.sh"
cp "$SRC_GATE" "$NOGIT_C/scripts/pre-release-gate.sh"
cp -a "$REPO/hooks/lib/." "$NOGIT_C/hooks/lib/"
git -C "$NOGIT_C" init -q -b main
git -C "$NOGIT_C" config user.email "test@example.com"
git -C "$NOGIT_C" config user.name "Test"
git -C "$NOGIT_C" config commit.gpgsign false
tl_run env -u RELEASE_COMMIT_SHA_OVERRIDE GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main bash "$NOGIT_C/scripts/check-release-github-ci.sh"
assert_eq "no-commit tree: unresolvable sha exits 2" 2 "$TL_STATUS"
assert_contains "no-commit tree: invalid sha is named" "$TL_ERR$TL_OUT" "invalid candidate commit sha"
assert_not_contains "no-commit tree: never green" "$TL_OUT" "is green"

# a jobs payload that is not a jobs page (valid JSON, wrong shape) is
# classified invalid from the jobs fetch, exit 3
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
GH_STUB_MODE=jobbadjson run_check_tree "$T" --sha "$M"
assert_eq "jobs wrong-shape payload exits 3 (invalid)" 3 "$TL_STATUS"
assert_contains "jobs invalid is named" "$TL_OUT" "invalid"
unset GH_STUB_MODE || true

# a scalar element in the runs payload: the run-id extraction jq fails (the
# || true there fires, the jobs loop reads nothing) and the evaluator reports
# pending with no run number, so print_run_urls' grep finds no match (its
# || true fires too) — exit 1, pending named, never green
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
jq -n --argjson runs "[42, $(mk_run 101 .github/workflows/ci.yml completed success "$M" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z)]" \
  '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
run_check_tree "$T" --sha "$M"
assert_eq "scalar run element exits 1 (pending)" 1 "$TL_STATUS"
assert_contains "scalar run element is pending" "$TL_OUT" "pending"
assert_not_contains "scalar run element never reports green" "$TL_OUT" "is green"

# an empty-string run id on a successful secret-scan run: the id extraction
# yields a blank line, the loop skips it (|| continue fires, no jobs fetch
# for it), and the evaluator then finds no jobs file for that run -> invalid,
# exit 3. Malformed payloads fail closed, never green.
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
jq -n --arg sha "$M" '{total_count:2, workflow_runs:[
  {id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",updated_at:"2026-05-07T00:00:01Z",run_attempt:1,html_url:"https://github.com/o/r/actions/runs/101",repository:{full_name:"o/r"}},
  {id:"",name:"CI",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",updated_at:"2026-05-07T00:00:01Z",run_attempt:1,html_url:"https://github.com/o/r/actions/runs/",repository:{full_name:"o/r"}}]}' \
  >"$GH_FX/runs.json"
run_check_tree "$T" --sha "$M"
assert_eq "empty-id success run exits 3 (invalid)" 3 "$TL_STATUS"
assert_contains "empty-id success run is invalid" "$TL_OUT" "invalid"
assert_not_contains "empty-id success run never reports green" "$TL_OUT" "is green"

# an empty-string run id on a failed ci run: red is still named (fail-closed),
# exit 1
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
jq -n --arg sha "$M" '{total_count:2, workflow_runs:[
  {id:"",name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"failure",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",updated_at:"2026-05-07T00:00:01Z",run_attempt:1,html_url:"https://github.com/o/r/actions/runs/",repository:{full_name:"o/r"}},
  {id:102,name:"CI",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",updated_at:"2026-05-07T00:00:01Z",run_attempt:1,html_url:"https://github.com/o/r/actions/runs/102",repository:{full_name:"o/r"}}]}' \
  >"$GH_FX/runs.json"
run_check_tree "$T" --sha "$M"
assert_eq "empty-id failed run exits 1 (red)" 1 "$TL_STATUS"
assert_contains "empty-id failed run is red" "$TL_OUT" "(red)"
assert_contains "empty-id failed run names its conclusion" "$TL_OUT" "conclusion=failure"
assert_not_contains "empty-id failed run never reports green" "$TL_OUT" "is green"

# fetch_class with an errfile holding an unrecognised status, and with the
# errfile missing entirely: both classify transient, exit 3. (The missing
# case is the cat || echo transient arm; the bogus case is the case * arm.)
T6="$TL_TMP/bogusfetch"; mk_tree "$T6"
M6="$(git -C "$T6" rev-parse HEAD)"
python3 - "$T6/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_fetch_runs() { printf 'bogus' >"${4}"; return 1; }"""
s2 = re.sub(r"(?m)^sb_ci_fetch_runs\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
serve_green "$M6" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T6" --sha "$M6"
assert_eq "unknown fetch status exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "unknown fetch status is transient" "$TL_OUT" "transient"
python3 - "$T6/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_fetch_runs() { return 1; }"""
s2 = re.sub(r"(?m)^sb_ci_fetch_runs\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
run_check_tree "$T6" --sha "$M6"
assert_eq "missing fetch errfile exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "missing fetch errfile is transient" "$TL_OUT" "transient"

# the requirement set unavailable is transient, exit 3 — never missing
# (exit 1) and never green. Two shapes: the requirements function missing
# entirely (the script's fallback stub fires) and a function that prints an
# empty requirement set with status 0 (an empty set must not decide green).
T7="$TL_TMP/noreqs"; mk_tree "$T7"
M7="$(git -C "$T7" rev-parse HEAD)"
python3 - "$T7/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
s2 = re.sub(r"(?m)^sb_ci_sb_release_requirements\(\) \{.*?^\}\n", "", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
serve_green "$M7" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T7" --sha "$M7"
assert_eq "missing requirements function exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "missing requirements function is transient" "$TL_OUT" "transient"
assert_not_contains "missing requirements function never reports green" "$TL_OUT" "is green"
python3 - "$T7/hooks/lib/ci-decision.sh" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s2 = s.replace("# Sourcing has no side effects", "sb_ci_sb_release_requirements() { :; }\n# Sourcing has no side effects", 1)
assert s2 != s
open(p, "w").write(s2)
PY
run_check_tree "$T7" --sha "$M7"
assert_eq "empty requirement set exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "empty requirement set is transient" "$TL_OUT" "transient"
assert_not_contains "empty requirement set never reports green" "$TL_OUT" "is green"

# an evaluator that crashes (non-zero, partial output) and an evaluator that
# returns an unrecognised decision: both land in the catch-all arm — "GitHub
# CI is not green for M (decision):" plus diagnostics, exit 1. The evaluate
# || true fires on the crash. With a scalar element before the named run the
# html_url lookup jq fails and prints no RUN_URL (its || true fires). The
# catch-all arm never prints URLs, so the scalar-after case below uses a red
# decision (which does): first() stops at the named run and prints its URL
# even though a later element would fail a full scan. (The old pipeline also
# printed it - jq had already emitted the line - so that case adds coverage
# of the rewritten lookup, it does not go red on the old code.)
T8="$TL_TMP/crashdecide"; mk_tree "$T8"
M8="$(git -C "$T8" rev-parse HEAD)"
python3 - "$T8/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_decide() { printf 'DECISION=banana\\ndiag-banana (run 101, attempt 1)\\n'; return 7; }"""
s2 = re.sub(r"(?m)^sb_ci_decide\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
serve_green "$M8" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
jq -n --argjson runs "[42, $(mk_run 101 .github/workflows/ci.yml completed success "$M8" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M8" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z)]" \
  '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
run_check_tree "$T8" --sha "$M8"
assert_eq "unknown decision exits 1" 1 "$TL_STATUS"
assert_contains "unknown decision is named in the catch-all" "$TL_OUT" "GitHub CI is not green for $M8 (banana):"
assert_contains "unknown decision keeps its diagnostics" "$TL_OUT" "diag-banana"
assert_not_contains "scalar before the named run suppresses its URL" "$TL_OUT" "RUN_URL="
python3 - "$T8/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_decide() { return 7; }"""
s2 = re.sub(r"(?m)^sb_ci_decide\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
serve_green "$M8" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T8" --sha "$M8"
assert_eq "empty decision exits 1" 1 "$TL_STATUS"
assert_contains "empty decision lands in the catch-all" "$TL_OUT" "GitHub CI is not green for $M8 ():"

# scalar after the named run, red decision (which prints URLs): first()
# stops at the match, so the named run URL is printed even though a later
# element would fail a full scan of the array.
T8R="$TL_TMP/redscalar"; mk_tree "$T8R"
M8R="$(git -C "$T8R" rev-parse HEAD)"
python3 - "$T8R/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_decide() { printf 'DECISION=red\nci: red (run 101, attempt 1)\n'; return 0; }"""
s2 = re.sub(r"(?m)^sb_ci_decide\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
serve_green "$M8R" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
jq -n --argjson runs "[$(mk_run 101 .github/workflows/ci.yml completed success "$M8R" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z), 42, $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M8R" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z)]" \
  '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
run_check_tree "$T8R" --sha "$M8R"
assert_eq "scalar after the named run exits 1 (red)" 1 "$TL_STATUS"
assert_contains "scalar after the named run keeps its URL" "$TL_OUT" "RUN_URL=https://github.com/o/r/actions/runs/101"

# freshness against a winner lookup that fails (scalar element in runs.json,
# green decision from a stub evaluator): the winner jq || true fires, the
# winner is empty, and the fresh check fails as not-newer — exit 1, and the
# message is the not-newer one, not the no-recorded-stage one.
T9="$TL_TMP/greenstub"; mk_tree "$T9"
M9="$(git -C "$T9" rev-parse HEAD)"
python3 - "$T9/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_decide() { printf 'DECISION=green\\nci: green (run 101, attempt 1)\\n'; return 0; }"""
s2 = re.sub(r"(?m)^sb_ci_decide\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
seed_stage "$T9" "$M9" 1 "2026-05-07T00:00:01Z"
serve_green "$M9" "2026-05-07T00:00:01Z" "2026-05-07T00:00:09Z"
jq -n --argjson runs "[42, $(mk_run 101 .github/workflows/ci.yml completed success "$M9" 2026-05-07T00:00:01Z 2026-05-07T00:00:09Z), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M9" 2026-05-07T00:00:01Z 2026-05-07T00:00:09Z)]" \
  '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
run_check_tree "$T9" --sha "$M9" --require-fresh-after-stages
assert_eq "unreadable winner fails the fresh check" 1 "$TL_STATUS"
assert_contains "unreadable winner is the not-newer failure" "$TL_ERR$TL_OUT" "not newer than the latest recorded"
assert_not_contains "unreadable winner is not the no-stage failure" "$TL_ERR$TL_OUT" "no recorded quality-gate stage"

# an unparsable ledger in the fresh check: the ledger jq || printf '' fires,
# latest is empty, and the check fails as no-recorded-stage — exit 1
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
printf 'not json\n' >"$LEDGER"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:09Z"
run_check_tree "$T" --sha "$M" --require-fresh-after-stages
assert_eq "unparsable ledger fails the fresh check" 1 "$TL_STATUS"
assert_contains "unparsable ledger reads as no recorded stage" "$TL_ERR$TL_OUT" "no recorded quality-gate stage for $M"
rm -f "$LEDGER"

# freshness fallbacks to the default ledger path: (a) no ledger library at
# all — the source || true fires and the default path is used; (b) a ledger
# library whose ledger-file function fails — the || true there fires and the
# default path is used. Both still decide freshness from the seeded stage.
T10="$TL_TMP/noledfresh"; mk_tree "$T10"
M10="$(git -C "$T10" rev-parse HEAD)"
rm -f "$T10/hooks/lib/quality-gate-ledger.sh"
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
seed_stage "$T" "$M10" 1 "2026-05-07T00:00:01Z"
serve_green "$M10" "2026-05-07T00:00:01Z" "2026-05-07T00:00:09Z"
run_check_tree "$T10" --sha "$M10" --require-fresh-after-stages
assert_eq "ledger library absent: fresh check uses the default ledger" 0 "$TL_STATUS"
assert_contains "ledger library absent: fresh line reported" "$TL_OUT" "fresh:"
cat >"$T10/hooks/lib/quality-gate-ledger.sh" <<'EOF'
sb_quality_gate_ledger_file() { return 1; }
EOF
run_check_tree "$T10" --sha "$M10" --require-fresh-after-stages
assert_eq "ledger-file function failing: fresh check uses the default ledger" 0 "$TL_STATUS"
assert_contains "ledger-file function failing: fresh line reported" "$TL_OUT" "fresh:"

# recording stage 4b through a ledger library whose append refuses with a
# reason on stderr: the reason is surfaced (the cat of append.err), exit 1
T11="$TL_TMP/appendstub"; mk_tree "$T11"
M11="$(git -C "$T11" rev-parse HEAD)"
cat >"$T11/hooks/lib/quality-gate-ledger.sh" <<'EOF'
sb_quality_gate_ledger_file() { printf '%s' "${SB_RUNTIME_STATE_DIR}/quality-gate-ledger.jsonl"; }
sb_quality_gate_append() { printf 'refusal-reason-xyz\n' >&2; return 1; }
EOF
serve_green "$M11" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T11" --sha "$M11" --record-stage-4b
assert_eq "append refusal with a reason exits 1" 1 "$TL_STATUS"
assert_contains "append refusal is named" "$TL_ERR$TL_OUT" "stage 4b not recorded"
assert_contains "append refusal reason is surfaced" "$TL_ERR" "refusal-reason-xyz"

# cd "$REPO_ROOT" failing (exported failing cd keyed on CD_FAIL_TARGET, the
# fault-injection pattern the hook fault tests use): the check's || true
# fires and it carries on via the absolute REPO_ROOT (still green); the gate
# has no fallback - REPO_ROOT was just produced by a successful cd && pwd,
# so a failing cd there aborts under set -e before any stage runs.
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
cd() { case "${1:-}" in "${CD_FAIL_TARGET:-__none__}") return 1 ;; esac; builtin cd "$@"; }
export -f cd
export CD_FAIL_TARGET="$T"
run_check_tree "$T" --sha "$M"
unset -f cd
unset CD_FAIL_TARGET
assert_eq "cd failure: check still decides green" 0 "$TL_STATUS"
assert_contains "cd failure: green still reported" "$TL_OUT" "GitHub CI for $M is green"
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
: >"$LOG"
cd() { case "${1:-}" in "${CD_FAIL_TARGET:-__none__}") return 1 ;; esac; builtin cd "$@"; }
export -f cd
export CD_FAIL_TARGET="$T"
run_gate_tree "$T"
unset -f cd
unset CD_FAIL_TARGET
assert_eq "cd failure: gate aborts" 1 "$TL_STATUS"
assert_not_contains "cd failure: gate never reports green" "$TL_OUT" "RC validation matrix passed."
assert_eq "cd failure: gate runs no stage" "" "$(cat "$LOG")"

# an unparsable quality-gate ledger must not silently downgrade the gate to
# a plain green-for-M check: the gate refuses (exit 1, before the RC matrix)
# rather than guessing freshness from unreadable data
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
printf 'not json\n' >"$LEDGER"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
: >"$LOG"
run_gate_tree "$T"
assert_eq "gate with unparsable ledger exits 1" 1 "$TL_STATUS"
assert_contains "gate with unparsable ledger names the problem" "$TL_ERR$TL_OUT" "unparsable"
assert_eq "gate with unparsable ledger stops before the rc matrix" "content doc" "$(awk '{printf "%s%s", (NR>1?" ":""), $1}' "$LOG")"
rm -f "$LEDGER"

# gate failure plumbing: a red check's stdout and stderr are both surfaced
# by the gate (stdout kept, stderr kept, stdout repeated on stderr), exit 1,
# RC matrix not reached
rm -f "$LEDGER" "$KEYF" "$CUSTOM_LEDGER" "$CUSTOM_KEY"
serve_green "$M" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
jq -n --argjson runs "[$(mk_run 101 .github/workflows/ci.yml completed failure "$M" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z)]" \
  '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
: >"$LOG"
run_gate_tree "$T"
assert_eq "gate with red CI exits 1" 1 "$TL_STATUS"
assert_contains "gate keeps the check stdout" "$TL_OUT" "(red)"
assert_contains "gate keeps the check output on stderr too" "$TL_ERR" "(red)"
assert_eq "gate with red CI stops before the rc matrix" "content doc" "$(awk '{printf "%s%s", (NR>1?" ":""), $1}' "$LOG")"


# run-url lookup against an unparsable runs.json: the fetch stub writes
# garbage but reports success and the evaluator stub names run 101 as
# pending, so print_run_urls calls run_url_for on the garbage file. The
# lookup must yield no URL (never a bogus one), the pending decision is
# still reported, exit 1.
T12="$TL_TMP/badrunsurl"; mk_tree "$T12"
M12="$(git -C "$T12" rev-parse HEAD)"
python3 - "$T12/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
body = """sb_ci_fetch_runs() { printf 'not json' >"$3"; return 0; }"""
s2 = re.sub(r"(?m)^sb_ci_fetch_runs\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
s = s2
body = """sb_ci_decide() { printf 'DECISION=pending\nci run pending (run 101, attempt 1)\n'; return 0; }"""
s2 = re.sub(r"(?m)^sb_ci_decide\(\) \{.*?^\}\n", body + "\n", s, count=1, flags=re.S)
assert s2 != s
open(p, "w").write(s2)
PY
run_check_tree "$T12" --sha "$M12"
assert_eq "unparsable runs at url lookup exits 1 (pending)" 1 "$TL_STATUS"
assert_contains "unparsable runs at url lookup is pending" "$TL_OUT" "GitHub CI pending for $M12"
assert_not_contains "unparsable runs at url lookup prints no URL" "$TL_OUT" "RUN_URL="
assert_not_contains "unparsable runs at url lookup never reports green" "$TL_OUT" "is green"


tl_results
