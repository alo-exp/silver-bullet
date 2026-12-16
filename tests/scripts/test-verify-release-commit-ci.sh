#!/usr/bin/env bash
# scripts/verify-release-commit-ci.sh: the required-mode consumer of hooks/lib/ci-decision.sh.
# A stub gh serves API-shaped fixtures, logs every call, and serves a per-round sequence
# where a case changes its answer between polls.
set -euo pipefail
umask 022

PASS=0
FAIL=0

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if grep -qF "$needle" <<<"$haystack"; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — missing [$needle]"
    (( FAIL++ )) || true
  fi
}
assert_lacks() {
  local desc="$1" needle="$2" haystack="$3"
  if grep -qF "$needle" <<<"$haystack"; then echo "FAIL: $desc — found [$needle]"; (( FAIL++ )) || true; else echo "PASS: $desc"; (( PASS++ )) || true; fi
}
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then echo "PASS: $desc"; (( PASS++ )) || true; else echo "FAIL: $desc (expected [$expected], got [$actual])"; (( FAIL++ )) || true; fi
}

SCRIPT="$(cd "$(dirname "$0")/../.." && pwd)/scripts/verify-release-commit-ci.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/fx"
export GH_STUB_LOG="$TMP/gh.calls" GH_STUB_DIR="$TMP/fx" GH_STUB_STATE="$TMP/state"
unset GH_RUN_LIST_OVERRIDE GH_RUN_LIST_OVERRIDE_CMD || true

cat >"$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# Stub gh for the Actions API: answers from fixture files named by the query.
#   runs?head_sha=SHA...        -> $GH_STUB_DIR/runs.json (or runs-<round>.json)
#   runs/<id>/jobs?...          -> $GH_STUB_DIR/jobs-<id>.json
#   api repos/O/R/git/ref/tags  -> served by the announcement suite, not needed here
# Every call is appended to $GH_STUB_LOG. Rounds: a counter file bumps once per
# head_sha runs call (page 1); fixtures runs-<round>.json / jobs-<id>-<round>.json
# fall back to the round-less fixture.
printf 'gh %s\n' "$*" >>"${GH_STUB_LOG:?}"
args="$*"
case "$args" in
  "api "*) ;;
  *) echo "stub gh: unexpected call: $args" >&2; exit 1 ;;
esac
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
mode="${GH_STUB_MODE:-ok}"
case "$mode" in
  timeout) exit 124 ;;
  sleep) sleep 5 ;;
  http500) echo "gh: HTTP 500" >&2; exit 1 ;;
  http403) echo "gh: HTTP 403" >&2; exit 1 ;;
  deniedtext) echo "Resource not accessible by integration" >&2; exit 1 ;;
  badjson) printf 'this is not json'; exit 0 ;;
esac
pick() { # pick BASE [ROUND]: highest numbered fixture at or below ROUND, else BASE.json
  local base="$1" round="${2:-1}" best="" n
  local k=1
  while (( k <= round )); do
    [[ -f "$GH_STUB_DIR/$base-$k.json" ]] && best="$GH_STUB_DIR/$base-$k.json"
    k=$((k + 1))
  done
  [[ -n "$best" ]] && { printf '%s' "$best"; return; }
  printf '%s' "$GH_STUB_DIR/$base.json"
}
page_of() { case "$args" in *"page="*) a="${args##*page=}"; a="${a%%[^0-9]*}"; printf '%s' "${a:-1}" ;; *) printf '1' ;; esac; }
round=1
if [[ -f "$GH_STUB_STATE" ]]; then round=$(( $(cat "$GH_STUB_STATE") + 1 )); fi
case "$endpoint" in
  *actions/runs\?head_sha=*)
    if [[ "$args" == *"page=1"* ]]; then printf '%s' "$round" >"$GH_STUB_STATE"; fi
    f="$(pick runs "$round")"
    page_n="${args##*page=}"
    if [[ "$page_n" == "2" ]]; then f="$GH_STUB_DIR/runs-page2.json"; [[ -f "$f" ]] || { printf '{"total_count":0,"workflow_runs":[]}'; exit 0; };
    elif [[ "$page_n" =~ ^[0-9]+$ && "$page_n" -gt 2 ]]; then printf '{"total_count":130,"workflow_runs":[]}'; exit 0; fi
    cat "$f" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    f="$(pick "jobs-$id" "$round")"
    [[ -f "$f" ]] || { echo "stub gh: no jobs fixture for run $id" >&2; exit 1; }
    cat "$f" ;;
  *) echo "stub gh: unhandled endpoint: $endpoint" >&2; exit 1 ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

SHA="abc123def456"
REPO="alo-exp/silver-bullet"

# ci_run / secret_run: one API run object (id status conclusion event branch [created] [extra])
ci_run() {
  jq -cn --argjson id "$1" --arg st "$2" --arg cc "$3" --arg ev "$4" --arg br "$5" \
    --arg ca "${6:-2026-05-07T00:00:01Z}" --argjson x "${7:-{\}}" \
    '{id:$id, name:"CI", path:".github/workflows/ci.yml", event:$ev, status:$st, conclusion:(if $cc=="" then null else $cc end),
      head_branch:$br, head_sha:"abc123def456", created_at:$ca, run_attempt:1,
      repository:{full_name:"alo-exp/silver-bullet"}} + $x'
}
secret_run() {
  jq -cn --argjson id "$1" --arg st "$2" --arg cc "$3" --arg ev "$4" --arg br "$5" \
    --arg ca "${6:-2026-05-07T00:00:02Z}" --argjson x "${7:-{\}}" \
    '{id:$id, name:"Secret Scan", path:".github/workflows/secret-scan.yml", event:$ev, status:$st, conclusion:(if $cc=="" then null else $cc end),
      head_branch:$br, head_sha:"abc123def456", created_at:$ca, run_attempt:1,
      repository:{full_name:"alo-exp/silver-bullet"}} + $x'
}
serve_runs() { # jq-array-expression -> runs.json wrap
  rm -f "$TMP"/fx/runs*.json "$TMP"/fx/jobs-*.json
  jq -n --argjson runs "$1" '{total_count:($runs|length), workflow_runs:$runs}' >"$TMP/fx/runs.json"
}
serve_jobs_green() {
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$TMP/fx/jobs-101.json"
  jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$TMP/fx/jobs-102.json"
}
reset_calls() { : >"$TMP/gh.calls"; rm -f "$TMP/state"; unset GH_STUB_MODE || true; }

run_script() { # [extra env assignments...] — sets RC and OUT
  set +e
  OUT="$(
    RELEASE_COMMIT_SHA_OVERRIDE="$SHA" \
    GITHUB_REPOSITORY="$REPO" \
    RELEASE_CI_POLL_INTERVAL_SECONDS=0 \
    RELEASE_CI_TIMEOUT_SECONDS=2 \
    env "$@" bash "$SCRIPT" 2>&1
  )"
  RC=$?
  set -e
}

echo "--- green: exits 0 only after a second fresh read ---"
serve_runs "[$(ci_run 101 completed success push main), $(secret_run 102 completed success push main)]"
serve_jobs_green
reset_calls
run_script
assert_eq "green release commit exits 0" 0 "$RC"
assert_contains "green is reported" "fully green" "$OUT"
runs_calls=$(grep -c 'actions/runs?head_sha=' "$TMP/gh.calls" || true)
assert_eq "two fresh fetch rounds happen before exit 0" 2 "$runs_calls"

echo "--- terminal failure stops at once (no polling) ---"
serve_runs "[$(ci_run 101 completed failure push main), $(secret_run 102 completed success push main)]"
serve_jobs_green
reset_calls
run_script RELEASE_CI_POLL_INTERVAL_SECONDS=30 RELEASE_CI_TIMEOUT_SECONDS=1800
assert_eq "a failed run exits 1" 1 "$RC"
assert_contains "the failure is named with its run" ".github/workflows/ci.yml [push@main]: red" "$OUT"
assert_contains "conclusion=failure is shown" "conclusion=failure" "$OUT"
runs_calls=$(grep -c 'actions/runs?head_sha=' "$TMP/gh.calls" || true)
assert_eq "exactly one fetch round: no further call after red" 1 "$runs_calls"

echo "--- wrong event / wrong ref are not main evidence ---"
serve_runs "[$(ci_run 101 completed success pull_request main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "pull_request-only CI never goes green" 1 "$RC"
assert_contains "timeout names the missing requirement" "no push run of .github/workflows/ci.yml on main for $SHA" "$OUT"
assert_contains "the timeout says the run never started" "never started" "$OUT"
serve_runs "[$(ci_run 101 completed success push v0.54.0), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "a tag-push run is not taken as main evidence" 1 "$RC"
assert_contains "the tag-push case is also missing" "no push run of .github/workflows/ci.yml on main for $SHA" "$OUT"
serve_runs "[$(ci_run 101 completed success push main)]"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "a missing Secret Scan run never goes green" 1 "$RC"
assert_contains "the missing Secret Scan requirement is named" "no push run of .github/workflows/secret-scan.yml on main for $SHA" "$OUT"
serve_runs "[$(ci_run 201 completed failure push main), $(ci_run 202 completed success push main 2026-05-07T00:00:01Z '{"path":".github/workflows/other.yml"}'), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script
assert_eq "a same-name unrelated workflow does not turn a red release green" 1 "$RC"

echo "--- pagination reaches page 2 ---"
serve_runs "[$(secret_run 102 completed success push main)]"
# Page 1 must be full (per_page=100) for paging to continue: pad with 99 fillers.
jq -n --argjson fillers "[$(printf '%s,' $(seq 1 99) | sed 's/,$//')]" --argjson secret "$(secret_run 102 completed success push main)" '{total_count:130, workflow_runs:([range(1;100) | {id:(1000+.), name:"Filler", path:".github/workflows/filler.yml", event:"push", status:"completed", conclusion:"success", head_branch:"main", head_sha:"abc123def456", created_at:"2026-05-07T00:00:01Z", run_attempt:1, repository:{full_name:"alo-exp/silver-bullet"}}] + [$secret])}' >"$TMP/fx/runs.json"
jq -n --argjson runs "[$(ci_run 101 completed success push main)]" '{total_count:130, workflow_runs:$runs}' >"$TMP/fx/runs-page2.json"
serve_jobs_green; reset_calls
run_script
assert_eq "the real CI run on page 2 is found" 0 "$RC"
assert_contains "page 2 was requested" "page=2" "$(cat "$TMP/gh.calls")"

echo "--- newest attempt pending / stale success ---"
serve_runs "[$(ci_run 101 completed success push main 2026-05-07T00:00:01Z), $(ci_run 103 in_progress '' push main 2026-05-07T00:00:09Z), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "a newer pending run keeps the gate waiting (timeout, not green)" 1 "$RC"
assert_contains "still queued is named" "still queued" "$OUT"
serve_runs "[$(ci_run 101 completed success push main 2026-05-07T00:00:01Z), $(ci_run 104 completed failure push main 2026-05-07T00:00:09Z), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script
assert_eq "an older success does not mask a newer failure" 1 "$RC"
assert_contains "the newer failing run is the one named" "(run 104, attempt 1)" "$OUT"

echo "--- required jobs: cancelled cell, skipped job, absent job ---"
serve_runs "[$(ci_run 101 completed success push main), $(secret_run 102 completed success push main)]"
serve_jobs_green
jq '.jobs |= map(if .name=="test (codex)" then .conclusion="cancelled" else . end)' "$TMP/fx/jobs-101.json" >"$TMP/fx/jobs-101.json.tmp" && mv "$TMP/fx/jobs-101.json.tmp" "$TMP/fx/jobs-101.json"
reset_calls
run_script
assert_eq "a cancelled matrix cell makes the release red" 1 "$RC"
assert_contains "the cancelled job is named" "test (codex)" "$OUT"
serve_jobs_green
jq '.jobs |= map(if .name=="validate" then .conclusion="skipped" else . end)' "$TMP/fx/jobs-101.json" >"$TMP/fx/jobs-101.json.tmp" && mv "$TMP/fx/jobs-101.json.tmp" "$TMP/fx/jobs-101.json"
reset_calls
run_script
assert_eq "a skipped required job is red" 1 "$RC"
assert_contains "the skipped job is named" "validate" "$OUT"
serve_jobs_green
jq '.jobs |= map(select(.name != "coverage")) | .total_count=(.jobs|length)' "$TMP/fx/jobs-101.json" >"$TMP/fx/jobs-101.json.tmp" && mv "$TMP/fx/jobs-101.json.tmp" "$TMP/fx/jobs-101.json"
reset_calls
run_script
assert_eq "an absent required job is red" 1 "$RC"
assert_contains "the absent job is named" "coverage" "$OUT"

echo "--- workflow-level skipped is red here (unlike downstream) ---"
serve_runs "[$(ci_run 101 completed skipped push main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script
assert_eq "a skipped CI run proves nothing for a release" 1 "$RC"

echo "--- fork run is not evidence ---"
serve_runs "[$(ci_run 101 completed success push main 2026-05-07T00:00:01Z '{"repository":{"full_name":"someone/fork"}}'), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "a fork's green run does not satisfy the requirement" 1 "$RC"
assert_contains "the fork run is treated as missing" "no push run of .github/workflows/ci.yml on main for $SHA" "$OUT"

echo "--- fetch failures: classified, polled or stopped ---"
serve_runs "[$(ci_run 101 completed success push main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
GH_STUB_MODE=timeout run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "gh timing out keeps polling until the deadline" 1 "$RC"
assert_contains "the timeout says gh kept timing out" "gh kept timing out" "$OUT"
assert_contains "the classified reason is transient" "transient" "$OUT"
reset_calls
GH_STUB_MODE=http500 run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "HTTP 5xx keeps polling until the deadline" 1 "$RC"
assert_contains "HTTP 5xx is classified transient" "transient" "$OUT"
reset_calls
GH_STUB_MODE=http403 run_script RELEASE_CI_TIMEOUT_SECONDS=1800 RELEASE_CI_POLL_INTERVAL_SECONDS=30
assert_eq "HTTP 403 (denied) exits 3 at once" 3 "$RC"
assert_contains "denied is named" "denied" "$OUT"
assert_contains "denied says retrying will not help" "permission" "$OUT"
runs_calls=$(grep -c 'actions/runs?head_sha=' "$TMP/gh.calls" || true)
assert_eq "denied stops after one round" 1 "$runs_calls"
reset_calls
GH_STUB_MODE=deniedtext run_script
assert_eq "Resource not accessible exits 3" 3 "$RC"
reset_calls
GH_STUB_MODE=badjson run_script RELEASE_CI_TIMEOUT_SECONDS=1800
assert_eq "an unparsable payload exits 3 at once" 3 "$RC"
assert_contains "invalid is named" "invalid" "$OUT"

echo "--- a rerun started after the first green read is caught ---"
serve_runs "[$(ci_run 101 completed success push main), $(secret_run 102 completed success push main)]"
jq -n '{total_count:2, workflow_runs:[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:01Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}},{id:102,name:"Secret Scan",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:02Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}},{id:105,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"in_progress",conclusion:null,head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:09Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}}]}' >"$TMP/fx/runs-2.json"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=1
assert_eq "the second read sees the pending rerun: no exit 0" 1 "$RC"
assert_contains "the rerun is named" "(run 105, attempt 1)" "$OUT"

echo "--- polling still waits for a run that settles ---"
serve_runs "[$(ci_run 101 in_progress '' push main), $(secret_run 102 completed success push main)]"
jq -n '{total_count:2, workflow_runs:[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:01Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}},{id:102,name:"Secret Scan",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:02Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}}]}' >"$TMP/fx/runs-3.json"
serve_jobs_green; reset_calls
run_script RELEASE_CI_TIMEOUT_SECONDS=10
assert_eq "eventually green after polling" 0 "$RC"
assert_contains "the wait is announced" "Waiting for release commit" "$OUT"

echo "--- usage and repository resolution are unchanged ---"
# no SHA anywhere (run outside a git checkout, no override)
mkdir -p "$TMP/nogit"
set +e
# SCRIPT resolves HEAD from its own ROOT, so a copy outside any checkout is what proves the missing-SHA path.
mkdir -p "$TMP/nogit/scripts" "$TMP/nogit/hooks/lib"
cp "$SCRIPT" "$TMP/nogit/scripts/verify-release-commit-ci.sh"
OUT="$(cd "$TMP/nogit" && env -u RELEASE_COMMIT_SHA_OVERRIDE GITHUB_REPOSITORY="$REPO" bash "$TMP/nogit/scripts/verify-release-commit-ci.sh" 2>&1)"; RC=$?
set -e
assert_eq "a missing SHA still exits 2" 2 "$RC"
# GITHUB_REPOSITORY derived from origin when unset
mkdir -p "$TMP/derive/scripts"
cp "$SCRIPT" "$TMP/derive/scripts/verify-release-commit-ci.sh"
mkdir -p "$TMP/derive/hooks/lib"
cp "$(cd "$(dirname "$0")/../.." && pwd)"/hooks/lib/ci-decision.sh "$TMP/derive/hooks/lib/" 2>/dev/null || true
cp "$(cd "$(dirname "$0")/../.." && pwd)"/hooks/lib/github-run-list.sh "$TMP/derive/hooks/lib/" 2>/dev/null || true
cp "$(cd "$(dirname "$0")/../.." && pwd)"/hooks/lib/hook-subproc-timeout.sh "$TMP/derive/hooks/lib/" 2>/dev/null || true
cp "$(cd "$(dirname "$0")/../.." && pwd)"/hooks/lib/cert-bypass.sh "$TMP/derive/hooks/lib/" 2>/dev/null || true
git init -q "$TMP/derive"
git -C "$TMP/derive" remote add origin "git@github.com:acme/widget.git"
serve_runs "[$(ci_run 101 completed success push main 2026-05-07T00:00:01Z '{"repository":{"full_name":"acme/widget"}}'), $(secret_run 102 completed success push main 2026-05-07T00:00:02Z '{"repository":{"full_name":"acme/widget"}}')]"
serve_jobs_green; reset_calls
set +e
OUT="$(cd "$TMP/derive" && RELEASE_COMMIT_SHA_OVERRIDE="$SHA" RELEASE_CI_POLL_INTERVAL_SECONDS=0 RELEASE_CI_TIMEOUT_SECONDS=5 env -u GITHUB_REPOSITORY PATH="$TMP/bin:$PATH" bash "$TMP/derive/scripts/verify-release-commit-ci.sh" 2>&1)"; RC=$?
set -e
assert_eq "the repository is derived from origin when unset" 0 "$RC"
assert_contains "the derived-repo run is green" "fully green" "$OUT"
# no repository derivable: exit 2
git -C "$TMP/derive" remote set-url origin "https://example.com/acme/widget"
set +e
OUT="$(cd "$TMP/derive" && RELEASE_COMMIT_SHA_OVERRIDE="$SHA" env -u GITHUB_REPOSITORY PATH="$TMP/bin:$PATH" bash "$TMP/derive/scripts/verify-release-commit-ci.sh" 2>&1)"; RC=$?
set -e
assert_eq "a non-GitHub origin still exits 2" 2 "$RC"
assert_contains "the repository requirement is named" "GITHUB_REPOSITORY is required" "$OUT"

echo
echo "--- large evaluator output: no SIGPIPE death (pipefail + head race) ---"
# A stub evaluator (a copy of the script under test in a temp tree whose
# hooks/lib/ci-decision.sh prints a huge diagnostic tail) exercises the
# DECISION= parsing line. The old
#   decision="$(printf '%s\n' "$output" | head -n 1 | cut -d= -f2)"
# dies of SIGPIPE once the tail exceeds the 64 KB pipe buffer: head exits after
# line 1 while printf is still writing, pipefail surfaces 141, and set -e kills
# the script instead of honouring the decision.
mkdir -p "$TMP/bigtest/scripts" "$TMP/bigtest/hooks/lib"
cp "$SCRIPT" "$TMP/bigtest/scripts/verify-release-commit-ci.sh"
cat >"$TMP/bigtest/hooks/lib/ci-decision.sh" <<'CISTUB'
sb_ci_decide() {
  printf 'DECISION=%s\n' "${SB_BIG_DECISION:?}"
  local i=0
  while (( i < 8192 )); do printf 'diag padding line %s xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n' "$i"; i=$((i + 1)); done
}
CISTUB
cat >"$TMP/bigtest/hooks/lib/github-run-list.sh" <<'FETCHSTUB'
sb_ci_fetch_runs() { printf '[]' >"$3"; printf '' >"$4"; return 0; }
sb_ci_fetch_jobs() { printf '{"jobs":[]}' >"$3"; printf '' >"$4"; return 0; }
sb_ci_sb_release_requirements() { printf 'x\tpush\tmain\t\n'; }
FETCHSTUB
set +e
OUT="$(SB_BIG_DECISION=green RELEASE_COMMIT_SHA_OVERRIDE="$SHA" GITHUB_REPOSITORY="$REPO" RELEASE_CI_POLL_INTERVAL_SECONDS=0 RELEASE_CI_TIMEOUT_SECONDS=5 bash "$TMP/bigtest/scripts/verify-release-commit-ci.sh" 2>&1)"; RC=$?
set -e
assert_eq "a >256 KB evaluator output still exits 0 on green" 0 "$RC"
assert_contains "a >256 KB evaluator output still prints the success line" "fully green" "$OUT"
set +e
OUT="$(SB_BIG_DECISION=red=x RELEASE_COMMIT_SHA_OVERRIDE="$SHA" GITHUB_REPOSITORY="$REPO" RELEASE_CI_POLL_INTERVAL_SECONDS=0 RELEASE_CI_TIMEOUT_SECONDS=5 bash "$TMP/bigtest/scripts/verify-release-commit-ci.sh" 2>&1)"; RC=$?
set -e
assert_eq "DECISION=red=x decides red (cut field 2), exit 1 at once" 1 "$RC"


echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
