#!/usr/bin/env bash
# scripts/verify-release-announcement-ci.sh: the second required-mode consumer of
# hooks/lib/ci-decision.sh. Stub gh serves API-shaped fixtures and logs every call.
set -euo pipefail
umask 022

PASS=0
FAIL=0

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if grep -qF "$needle" <<<"$haystack"; then echo "PASS: $desc"; (( PASS++ )) || true; else echo "FAIL: $desc — missing [$needle]"; (( FAIL++ )) || true; fi
}
assert_not_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if grep -qF "$needle" <<<"$haystack"; then echo "FAIL: $desc — unexpectedly found [$needle]"; (( FAIL++ )) || true; else echo "PASS: $desc"; (( PASS++ )) || true; fi
}
assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then echo "PASS: $desc"; (( PASS++ )) || true; else echo "FAIL: $desc (expected [$expected], got [$actual])"; (( FAIL++ )) || true; fi
}

SCRIPT="$(cd "$(dirname "$0")/../.." && pwd)/scripts/verify-release-announcement-ci.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/fx"
export GH_STUB_LOG="$TMP/gh.calls" GH_STUB_DIR="$TMP/fx" GH_STUB_STATE="$TMP/state"
export GITHUB_REPOSITORY="alo-exp/silver-bullet"

cat >"$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"${GH_STUB_LOG:?}"
args="$*"
case "$args" in "api "*) ;; *) echo "stub gh: unexpected call: $args" >&2; exit 1 ;; esac
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
mode="${GH_STUB_MODE:-ok}"
case "$mode" in
  timeout) exit 124 ;;
  http403) echo "gh: HTTP 403" >&2; exit 1 ;;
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
serve_runs() {
  rm -f "$TMP"/fx/runs*.json "$TMP"/fx/jobs-*.json
  jq -n --argjson runs "$1" '{total_count:($runs|length), workflow_runs:$runs}' >"$TMP/fx/runs.json"
}
serve_jobs_green() {
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$TMP/fx/jobs-101.json"
  jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$TMP/fx/jobs-102.json"
}
reset_calls() { : >"$TMP/gh.calls"; rm -f "$TMP/state"; unset GH_STUB_MODE || true; }

run_script() { # sets RC, OUT
  set +e
  OUT="$(
    RELEASE_COMMIT_SHA_OVERRIDE="$SHA" \
    ANNOUNCE_CI_POLL_INTERVAL_SECONDS=0 \
    ANNOUNCE_CI_TIMEOUT_SECONDS=2 \
    env "$@" bash "$SCRIPT" "v1.2.3" 2>&1
  )"
  RC=$?
  set -e
}

echo "--- green passes; unrelated workflows do not block the announcement ---"
serve_runs "[$(ci_run 101 completed success push main), $(secret_run 102 completed success push main), \
  {\"id\":103,\"name\":\"Deploy to GitHub Pages\",\"path\":\".github/workflows/pages.yml\",\"event\":\"push\",\"status\":\"in_progress\",\"conclusion\":null,\"head_branch\":\"main\",\"head_sha\":\"$SHA\",\"created_at\":\"2026-05-07T00:00:03Z\",\"run_attempt\":1,\"repository\":{\"full_name\":\"alo-exp/silver-bullet\"}}, \
  {\"id\":104,\"name\":\"Announce Release\",\"path\":\".github/workflows/announce-release.yml\",\"event\":\"release\",\"status\":\"in_progress\",\"conclusion\":null,\"head_branch\":\"v1.2.3\",\"head_sha\":\"$SHA\",\"created_at\":\"2026-05-07T00:00:04Z\",\"run_attempt\":1,\"repository\":{\"full_name\":\"alo-exp/silver-bullet\"}}]"
serve_jobs_green; reset_calls
run_script
assert_eq "passes when release-critical workflows are green" 0 "$RC"
assert_contains "passes when release-critical workflows are green" "fully green for announcement" "$OUT"
assert_not_contains "the pages workflow does not block the announcement" "Deploy to GitHub Pages" "$OUT"

echo "--- still-running blocks until the deadline ---"
serve_runs "[$(ci_run 101 in_progress '' push main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script ANNOUNCE_CI_TIMEOUT_SECONDS=1
assert_eq "blocks when CI is still running" 1 "$RC"
assert_contains "timeout message mentions announcement" "timed out waiting" "$OUT"
assert_contains "timeout message mentions release commit" "release commit" "$OUT"
assert_contains "still queued is named" "still queued" "$OUT"

echo "--- terminal failure stops at once ---"
serve_runs "[$(ci_run 101 completed failure push main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script ANNOUNCE_CI_POLL_INTERVAL_SECONDS=30 ANNOUNCE_CI_TIMEOUT_SECONDS=1800
assert_eq "a failed run exits 1 at once" 1 "$RC"
assert_contains "the failure is named" ".github/workflows/ci.yml [push@main]: red" "$OUT"
runs_calls=$(grep -c 'actions/runs?head_sha=' "$TMP/gh.calls" || true)
assert_eq "exactly one fetch round after red" 1 "$runs_calls"

echo "--- wrong event is missing evidence ---"
serve_runs "[$(ci_run 101 completed success pull_request main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
run_script ANNOUNCE_CI_TIMEOUT_SECONDS=1
assert_eq "a pull_request-only run never announces" 1 "$RC"
assert_contains "the missing requirement is named" "no push run of .github/workflows/ci.yml on main for $SHA" "$OUT"
assert_contains "the run never started" "never started" "$OUT"

echo "--- fetch failures are classified ---"
serve_runs "[$(ci_run 101 completed success push main), $(secret_run 102 completed success push main)]"
serve_jobs_green; reset_calls
GH_STUB_MODE=http403 run_script ANNOUNCE_CI_TIMEOUT_SECONDS=1800
assert_eq "denied exits 3 at once" 3 "$RC"
assert_contains "denied is named" "denied" "$OUT"
reset_calls
GH_STUB_MODE=badjson run_script
assert_eq "an invalid payload exits 3" 3 "$RC"
assert_contains "invalid is named" "invalid" "$OUT"
reset_calls
GH_STUB_MODE=timeout run_script ANNOUNCE_CI_TIMEOUT_SECONDS=1
assert_eq "a timing-out gh polls to the deadline" 1 "$RC"
assert_contains "gh kept timing out is said" "gh kept timing out" "$OUT"

echo "--- polling: waits until the run settles ---"
serve_runs "[$(ci_run 101 in_progress '' push main), $(secret_run 102 completed success push main)]"
jq -n '{total_count:2, workflow_runs:[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:01Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}},{id:102,name:"Secret Scan",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:"abc123def456",created_at:"2026-05-07T00:00:02Z",run_attempt:1,repository:{full_name:"alo-exp/silver-bullet"}}]}' >"$TMP/fx/runs-2.json"
serve_jobs_green; reset_calls
run_script ANNOUNCE_CI_TIMEOUT_SECONDS=10
assert_eq "waits until CI becomes green" 0 "$RC"
assert_contains "the wait is announced" "Waiting for release commit" "$OUT"
assert_contains "wait succeeds once CI settles" "fully green for announcement" "$OUT"

echo "--- the workflow file still wires the wait before the post ---"
announce_workflow="$(cd "$(dirname "$0")/../.." && pwd)/.github/workflows/announce-release.yml"
assert_contains "workflow requests actions: read" "$(cat "$announce_workflow")" "actions: read"
assert_contains "workflow waits for release CI" "$(cat "$announce_workflow")" "Wait for release commit CI to settle"
assert_contains "workflow invokes release CI script" "$(cat "$announce_workflow")" "verify-release-announcement-ci.sh"
wait_line=$(grep -n "Wait for release commit CI to settle" "$announce_workflow" | head -1 | cut -d: -f1 || echo 0)
post_line=$(grep -n "Post to Google Chat" "$announce_workflow" | head -1 | cut -d: -f1 || echo 0)
assert_contains "workflow posts after CI wait step" "$([[ "$wait_line" -gt 0 && "$post_line" -gt 0 && "$wait_line" -lt "$post_line" ]] && echo pass || echo fail)" "pass"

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
cp "$SCRIPT" "$TMP/bigtest/scripts/verify-release-announcement-ci.sh"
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
OUT="$(SB_BIG_DECISION=green RELEASE_COMMIT_SHA_OVERRIDE="$SHA" ANNOUNCE_CI_POLL_INTERVAL_SECONDS=0 ANNOUNCE_CI_TIMEOUT_SECONDS=5 bash "$TMP/bigtest/scripts/verify-release-announcement-ci.sh" v1.2.3 2>&1)"; RC=$?
set -e
assert_eq "a >256 KB evaluator output still exits 0 on green" 0 "$RC"
assert_contains "a >256 KB evaluator output still prints the success line" "fully green for announcement" "$OUT"
set +e
OUT="$(SB_BIG_DECISION=red=x RELEASE_COMMIT_SHA_OVERRIDE="$SHA" ANNOUNCE_CI_POLL_INTERVAL_SECONDS=0 ANNOUNCE_CI_TIMEOUT_SECONDS=5 bash "$TMP/bigtest/scripts/verify-release-announcement-ci.sh" v1.2.3 2>&1)"; RC=$?
set -e
assert_eq "DECISION=red=x decides red (cut field 2), exit 1 at once" 1 "$RC"


echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
