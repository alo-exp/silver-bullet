#!/usr/bin/env bash
# Branch coverage for scripts/check-release-github-ci.sh and the P11 additions
# to scripts/pre-release-gate.sh: -h/--help, an unknown argument, --sha with no
# value, the fallback stubs defined when hooks/lib/ci-decision.sh is missing
# (sb_ci_decide, sb_ci_fetch_runs, sb_ci_fetch_jobs,
# sb_ci_sb_release_requirements), repo derivation from the origin remote and
# its failure, custom-ledger freshness, ledger-unavailable recording, the
# gate's unknown-argument and --stage-4b delegation paths, and the gate's
# link-only ledger guard. Every case runs the real scripts in a temp tree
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

# partial library: ci-decision.sh present but with sb_ci_fetch_jobs and
# sb_ci_sb_release_requirements removed, so those two fallbacks fire while the
# real fetch-runs and decide run. A stubbed decide fallback is unreachable in
# that shape (decide exists), so seed a decide-less copy for it below.
T3="$TL_TMP/partial"; mk_tree "$T3"
python3 - "$T3/hooks/lib/ci-decision.sh" <<'PY'
import re
import sys
p = sys.argv[1]
s = open(p).read()
for fn in ("sb_ci_fetch_jobs", "sb_ci_sb_release_requirements"):
    s = re.sub(r"(?m)^%s\(\) \{.*?^\}\n" % fn, "", s, count=1, flags=re.S)
open(p, "w").write(s)
PY
M3="$(git -C "$T3" rev-parse HEAD)"
serve_green "$M3" "2026-05-07T00:00:01Z" "2026-05-07T00:00:01Z"
run_check_tree "$T3" --sha "$M3"
assert_eq "missing fetch-jobs fallback exits 3 (transient)" 3 "$TL_STATUS"
assert_contains "missing fetch-jobs fallback is transient" "$TL_OUT" "transient"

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

tl_results
