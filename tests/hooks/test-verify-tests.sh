#!/usr/bin/env bash
# Tests for scripts/verify-tests.sh
# Verifies configured verify_commands, stack-default fallback, marker creation,
# and failure-path behavior.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1

HOOK="$(cd "$(dirname "$0")/../.." && pwd)/scripts/verify-tests.sh"
PASS=0
FAIL=0

SB_TEST_DIR="${SB_RUNTIME_HOME_ROOT}/.silver-bullet"
mkdir -p "$SB_TEST_DIR"
TEST_RUN_ID="$$"
VERIFY_MARKER="${SB_TEST_DIR}/verify-tests-marker-${TEST_RUN_ID}"

cleanup_all() {
  rm -rf "${TMP_REPO_CONFIGURED:-}" "${TMP_REPO_DEFAULT:-}" "${TMP_REPO_FAILING:-}" 2>/dev/null || true
  rm -f "$VERIFY_MARKER" 2>/dev/null || true
}
trap cleanup_all EXIT

assert_contains() {
  local label="$1"
  local output="$2"
  local needle="$3"
  if grep -q -e "$needle" <<<"$output"; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected '$needle' in: $output"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_exists() {
  local label="$1"
  local path="$2"
  if [[ -f "$path" ]]; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected file to exist: $path"
    FAIL=$((FAIL + 1))
  fi
}

assert_file_missing() {
  local label="$1"
  local path="$2"
  if [[ ! -f "$path" ]]; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected file to be absent: $path"
    FAIL=$((FAIL + 1))
  fi
}

run_hook() {
  local workdir="$1"
  HOOK_OUTPUT=""
  HOOK_EXIT=0
  set +e
  HOOK_OUTPUT=$(
    cd "$workdir" &&
    SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$VERIFY_MARKER" \
      bash "$HOOK" 2>&1
  )
  HOOK_EXIT=$?
  set -e
}

make_configured_repo() {
  TMP_REPO_CONFIGURED=$(mktemp -d)
  cat > "$TMP_REPO_CONFIGURED/.silver-bullet.json" <<'EOF'
{
  "verify_commands": [
    "echo configured-one >> verify.log",
    "echo configured-two >> verify.log"
  ]
}
EOF
}

make_default_repo() {
  TMP_REPO_DEFAULT=$(mktemp -d)
  cat > "$TMP_REPO_DEFAULT/.silver-bullet.json" <<'EOF'
{}
EOF
  mkdir -p "$TMP_REPO_DEFAULT/tests"
  cat > "$TMP_REPO_DEFAULT/tests/run-all-tests.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo default-ran > default.log
EOF
}

make_failing_repo() {
  TMP_REPO_FAILING=$(mktemp -d)
  cat > "$TMP_REPO_FAILING/.silver-bullet.json" <<'EOF'
{
  "verify_commands": [
    "false"
  ]
}
EOF
}

echo "=== verify-tests.sh tests ==="

# Test 1: configured verify_commands run in order and write the marker
echo "--- Test 1: configured verify_commands ---"
make_configured_repo
run_hook "$TMP_REPO_CONFIGURED"
if [[ $HOOK_EXIT -eq 0 ]]; then
  echo "  ✅ configured commands passed"
  PASS=$((PASS + 1))
else
  echo "  ❌ configured commands failed unexpectedly: $HOOK_OUTPUT"
  FAIL=$((FAIL + 1))
fi
assert_contains "configured gate reports config source" "$HOOK_OUTPUT" "Using verify_commands from .silver-bullet.json"
assert_contains "configured gate ran first command" "$(cat "$TMP_REPO_CONFIGURED/verify.log" 2>/dev/null || true)" "configured-one"
assert_contains "configured gate ran second command" "$(cat "$TMP_REPO_CONFIGURED/verify.log" 2>/dev/null || true)" "configured-two"
assert_file_exists "configured gate wrote freshness marker" "$VERIFY_MARKER"

rm -f "$VERIFY_MARKER"

# Test 2: stack-default fallback uses tests/run-all-tests.sh when no verify_commands exist
echo "--- Test 2: stack-default fallback ---"
make_default_repo
run_hook "$TMP_REPO_DEFAULT"
if [[ $HOOK_EXIT -eq 0 ]]; then
  echo "  ✅ default fallback passed"
  PASS=$((PASS + 1))
else
  echo "  ❌ default fallback failed unexpectedly: $HOOK_OUTPUT"
  FAIL=$((FAIL + 1))
fi
assert_contains "default gate reports fallback source" "$HOOK_OUTPUT" "Using stack default test command(s)"
assert_contains "default gate ran run-all-tests" "$HOOK_OUTPUT" "Running: bash tests/run-all-tests.sh"
assert_file_exists "default gate wrote freshness marker" "$VERIFY_MARKER"
assert_file_exists "default gate wrote default log" "$TMP_REPO_DEFAULT/default.log"

rm -f "$VERIFY_MARKER"

# Test 3: failure path does not write the marker
echo "--- Test 3: failure path ---"
make_failing_repo
run_hook "$TMP_REPO_FAILING"
if [[ $HOOK_EXIT -ne 0 ]]; then
  echo "  ✅ failing command returned non-zero"
  PASS=$((PASS + 1))
else
  echo "  ❌ failing command unexpectedly succeeded: $HOOK_OUTPUT"
  FAIL=$((FAIL + 1))
fi
assert_contains "failing gate reports command" "$HOOK_OUTPUT" "Running: false"
assert_file_missing "failing gate does not write freshness marker" "$VERIFY_MARKER"

# ── GitHub mode: observe full GitHub results, run no local command ──────────
# A stub gh serves canned runs/jobs payloads; the script must refuse on a dirty
# tree, a moved HEAD, the wrong repo, an expired marker, an incomplete suite
# (missing workflow, pending run, cancelled or skipped required job, another
# SHA), and must accept push-event runs for a candidate branch (no PR needed).

assert_eq() {
  local label="$1"
  local expected="$2"
  local actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected '$expected', got '$actual'"
    FAIL=$((FAIL + 1))
  fi
}

assert_not_contains() {
  local label="$1"
  local output="$2"
  local needle="$3"
  if grep -q "$needle" <<<"$output"; then
    echo "  ❌ $label — unexpected '$needle' in: $output"
    FAIL=$((FAIL + 1))
  else
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  fi
}

assert_contains_file() {
  local label="$1"
  local path="$2"
  local needle="$3"
  if [[ -f "$path" ]] && grep -q -e "$needle" "$path"; then
    echo "  ✅ $label"
    PASS=$((PASS + 1))
  else
    echo "  ❌ $label — expected '$needle' in file: $path"
    FAIL=$((FAIL + 1))
  fi
}

GH_REPO=""
GH_SHA=""
GH_BIN=""
GH_SCENARIO="good"
GH_MARKER=""

setup_gh_bins() {
  GH_BIN="$(mktemp -d)"
  cat >"$GH_BIN/gh" <<'STUB'
#!/usr/bin/env bash
# Stub gh for verify-tests --github tests. Scenarios are selected through
# GH_SCENARIO; job payloads are keyed by the requested run id.
set -u
printf '%s\n' "$*" >>"${GH_CALL_LOG:-/dev/null}" 2>/dev/null || true
scenario="${GH_SCENARIO:-good}"
if [[ "${1:-}" == "api" ]]; then
  ep="${2:-}"
  case "$ep" in
    repos/*/actions/runs*)
      if [[ -n "${GH_MOVE_REPO:-}" ]]; then
        _move_flag="${GH_MOVE_FLAG:-$GH_MOVE_REPO/.gh-moved-flag}"
        if [[ ! -f "$_move_flag" ]]; then
          : >"$_move_flag" 2>/dev/null || true
          printf 'moved\n' >>"$GH_MOVE_REPO/VERSION"
          git -C "$GH_MOVE_REPO" add VERSION >/dev/null 2>&1 || true
          git -C "$GH_MOVE_REPO" -c user.email=test@example.com -c user.name=Test commit -q -m moved >/dev/null 2>&1 || true
        fi
      fi
      if [[ "$ep" == *"/jobs"* ]]; then
        # repos/{owner}/{repo}/actions/runs/{id}/jobs[?...]
        run_id="$(printf '%s' "$ep" | sed -E 's#.*/runs/([0-9]+)/jobs.*#\1#')"
        if [[ "$run_id" == "111" ]]; then
          if [[ "$scenario" == "skipped-job" ]]; then
            printf '%s' "${GH_JOBS_SKIPPED}"
          elif [[ "$scenario" == "cancelled-job" ]]; then
            printf '%s' "${GH_JOBS_BAD}"
          else
            printf '%s' "${GH_JOBS_OK}"
          fi
        else
          printf '%s' "${GH_JOBS_OK}"
        fi
        exit 0
      fi
      case "$scenario" in
        malformed)
          printf 'not-json'
          ;;
        missing-secret)
          printf '%s' "${GH_RUNS_NO_SECRET}"
          ;;
        pending)
          printf '%s' "${GH_RUNS_PENDING}"
          ;;
        other-sha)
          printf '%s' "${GH_RUNS_OTHER_SHA}"
          ;;
        pr-event-only)
          printf '%s' "${GH_RUNS_PR_ONLY}"
          ;;
        paged)
          if [[ "$ep" == *"page=2"* ]]; then
            printf '%s' "${GH_RUNS_OK}"
          else
            # a full page of inert runs, so the script must fetch page 2
            jq -cn '{total_count:101, workflow_runs: [range(100) | {id:(1000+.), name:"Other", head_sha:"0000000000000000000000000000000000000000", event:"push", status:"completed", conclusion:"success"}]}'
          fi
          ;;
        *)
          printf '%s' "${GH_RUNS_OK}"
          ;;
      esac
      exit 0
      ;;
  esac
  printf 'stub gh: unexpected api endpoint: %s\n' "$ep" >&2
  exit 1
fi
printf 'stub gh: unexpected args: %s\n' "$*" >&2
exit 1
STUB
  chmod +x "$GH_BIN/gh"
}

make_gh_runs_json() {
  # make_gh_runs_json SHA -> JSON wrappers (total_count, workflow_runs) on stdout as NUL-free text files
  local sha="$1"
  GH_RUNS_OK="$(jq -cn --arg sha "$sha" '{total_count:2, workflow_runs:[
    {id:111, name:"CI", head_sha:$sha, event:"push", status:"completed", conclusion:"success"},
    {id:222, name:"Secret Scan", head_sha:$sha, event:"push", status:"completed", conclusion:"success"}
  ]}')"
  GH_RUNS_NO_SECRET="$(jq -cn --arg sha "$sha" '{total_count:1, workflow_runs:[
    {id:111, name:"CI", head_sha:$sha, event:"push", status:"completed", conclusion:"success"}
  ]}')"
  GH_RUNS_PENDING="$(jq -cn --arg sha "$sha" '{total_count:2, workflow_runs:[
    {id:111, name:"CI", head_sha:$sha, event:"push", status:"in_progress", conclusion:null},
    {id:222, name:"Secret Scan", head_sha:$sha, event:"push", status:"completed", conclusion:"success"}
  ]}')"
  GH_RUNS_OTHER_SHA="$(jq -cn --arg sha "${sha}fffffffffffffffffffffffffffffffffff" '{total_count:2, workflow_runs:[
    {id:111, name:"CI", head_sha:$sha, event:"push", status:"completed", conclusion:"success"},
    {id:222, name:"Secret Scan", head_sha:$sha, event:"push", status:"completed", conclusion:"success"}
  ]}')"
  GH_RUNS_PR_ONLY="$(jq -cn --arg sha "$sha" '{total_count:2, workflow_runs:[
    {id:111, name:"CI", head_sha:$sha, event:"pull_request", status:"completed", conclusion:"success"},
    {id:222, name:"Secret Scan", head_sha:$sha, event:"pull_request", status:"completed", conclusion:"success"}
  ]}')"
  GH_JOBS_OK="$(jq -cn '{total_count:2, jobs:[
    {id:1, name:"validate", status:"completed", conclusion:"success"},
    {id:2, name:"test", status:"completed", conclusion:"success"}
  ]}')"
  GH_JOBS_BAD="$(jq -cn '{total_count:2, jobs:[
    {id:1, name:"validate", status:"completed", conclusion:"cancelled"},
    {id:2, name:"test", status:"completed", conclusion:"success"}
  ]}')"
  GH_JOBS_SKIPPED="$(jq -cn '{total_count:2, jobs:[
    {id:1, name:"validate", status:"completed", conclusion:"skipped"},
    {id:2, name:"test", status:"completed", conclusion:"success"}
  ]}')"
}

make_gh_repo() {
  # make_gh_repo NAME [CONFIG_JSON] -> sets GH_REPO, GH_SHA, runs in repo scope
  local cfg="${2:-}"
  GH_REPO="$(mktemp -d)"
  git -C "$GH_REPO" init -q -b main
  git -C "$GH_REPO" config user.email "test@example.com"
  git -C "$GH_REPO" config user.name "Test"
  git -C "$GH_REPO" config commit.gpgsign false
  printf 'one\n' >"$GH_REPO/VERSION"
  if [[ -n "$cfg" ]]; then
    printf '%s\n' "$cfg" >"$GH_REPO/.silver-bullet.json"
  else
    cat >"$GH_REPO/.silver-bullet.json" <<'EOF'
{
  "verify_commands": ["echo local-command-ran >> local.log"]
}
EOF
  fi
  git -C "$GH_REPO" add VERSION .silver-bullet.json
  git -C "$GH_REPO" commit -q -m init
  git -C "$GH_REPO" remote add origin "https://github.com/alo-exp/silver-bullet.git"
  GH_SHA="$(git -C "$GH_REPO" rev-parse HEAD)"
  make_gh_runs_json "$GH_SHA"
  export GH_RUNS_OK GH_RUNS_NO_SECRET GH_RUNS_PENDING GH_RUNS_OTHER_SHA GH_RUNS_PR_ONLY GH_JOBS_OK GH_JOBS_BAD GH_JOBS_SKIPPED
}

run_gh_verify() {
  # run_gh_verify WORKDIR [ARGS...] sets HOOK_OUTPUT/HOOK_EXIT and GH_MARKER
  local workdir="$1"
  shift
  GH_MARKER="${SB_TEST_DIR}/verify-tests-marker-${TEST_RUN_ID}"
  # GH_SCENARIO may be unset by a scenario that never exported it; default here.
  local scenario="${GH_SCENARIO:-good}"
  set +e
  HOOK_OUTPUT=$(
    cd "$workdir" &&
    GH_SCENARIO="$scenario" \
    GH_RUNS_OK="$GH_RUNS_OK" GH_RUNS_NO_SECRET="$GH_RUNS_NO_SECRET" \
    GH_RUNS_PENDING="$GH_RUNS_PENDING" GH_RUNS_OTHER_SHA="$GH_RUNS_OTHER_SHA" \
    GH_RUNS_PR_ONLY="$GH_RUNS_PR_ONLY" GH_JOBS_OK="$GH_JOBS_OK" GH_JOBS_BAD="$GH_JOBS_BAD" GH_JOBS_SKIPPED="$GH_JOBS_SKIPPED" \
    GH_CALL_LOG="$GH_CALL_LOG" \
    PATH="$GH_BIN:$PATH" \
    SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$GH_MARKER" \
      bash "$HOOK" "$@" 2>&1
  )
  HOOK_EXIT=$?
  set -e
}

setup_gh_bins
GH_CALL_LOG="$(mktemp -d)/gh-calls.log"
: >"$GH_CALL_LOG"

echo "--- GitHub mode: green path writes a marker and runs no local command ---"
make_gh_repo gh-good
GH_SCENARIO="good"
rm -f "$GH_MARKER" "$GH_REPO/local.log"
run_gh_verify "$GH_REPO" --github
assert_eq "github mode exits 0 on green runs" "0" "$HOOK_EXIT"
assert_file_exists "github mode writes the freshness marker" "$GH_MARKER"
assert_contains_file "github marker records mode" "$GH_MARKER" "^mode=github$"
assert_contains_file "github marker records head sha" "$GH_MARKER" "^sha=${GH_SHA}$"
assert_contains_file "github marker records repo" "$GH_MARKER" "^repo=alo-exp/silver-bullet$"
assert_contains_file "github marker records observed runs" "$GH_MARKER" "^runs="
assert_contains_file "github marker keeps the local verify shape" "$GH_MARKER" "^verified_at="
assert_contains "github mode reports GitHub observation" "$HOOK_OUTPUT" "GitHub"
assert_file_missing "github mode runs no local verify command" "$GH_REPO/local.log"
assert_contains "github mode queried runs for the exact SHA" "$(cat "$GH_CALL_LOG")" "head_sha=${GH_SHA}"

echo "--- GitHub mode: push-event runs satisfy a candidate branch (no PR check needed) ---"
make_gh_repo gh-push-only
GH_SCENARIO="good"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --repo alo-exp/silver-bullet
assert_eq "explicit --repo match passes" "0" "$HOOK_EXIT"
assert_file_exists "push-event runs satisfied the gate (marker written)" "$GH_MARKER"

echo "--- GitHub mode: dirty tree refused ---"
make_gh_repo gh-dirty
GH_SCENARIO="good"
printf 'dirty\n' >>"$GH_REPO/VERSION"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "dirty tracked tree exits non-zero" "1" "$HOOK_EXIT"
assert_contains "dirty tree message names the dirty tree" "$HOOK_OUTPUT" "dirty"
assert_file_missing "dirty tree writes no marker" "$GH_MARKER"

echo "--- GitHub mode: untracked file refused ---"
make_gh_repo gh-untracked
GH_SCENARIO="good"
printf 'x\n' >"$GH_REPO/untracked-probe.txt"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "untracked file exits non-zero" "1" "$HOOK_EXIT"
assert_contains "untracked message names the dirty tree" "$HOOK_OUTPUT" "dirty"
assert_file_missing "untracked file writes no marker" "$GH_MARKER"

echo "--- GitHub mode: HEAD changed mid-check refused ---"
make_gh_repo gh-moved
GH_SCENARIO="good"
rm -f "$GH_MARKER"
set +e
HOOK_OUTPUT=$(
  cd "$GH_REPO" &&
  GH_SCENARIO="$GH_SCENARIO" \
  GH_RUNS_OK="$GH_RUNS_OK" GH_RUNS_NO_SECRET="$GH_RUNS_NO_SECRET" \
  GH_RUNS_PENDING="$GH_RUNS_PENDING" GH_RUNS_OTHER_SHA="$GH_RUNS_OTHER_SHA" \
  GH_RUNS_PR_ONLY="$GH_RUNS_PR_ONLY" GH_JOBS_OK="$GH_JOBS_OK" GH_JOBS_BAD="$GH_JOBS_BAD" GH_JOBS_SKIPPED="$GH_JOBS_SKIPPED" \
  GH_CALL_LOG="$GH_CALL_LOG" GH_MOVE_REPO="$GH_REPO" GH_MOVE_FLAG="$GH_REPO/.gh-moved-flag" \
  PATH="$GH_BIN:$PATH" \
  SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$GH_MARKER" \
    bash "$HOOK" --github 2>&1
)
HOOK_EXIT=$?
set -e
# The moved HEAD is simulated by committing after the first rev-parse: the stub
# gh commits on its first runs query, so HEAD genuinely moves between the
# script's two reads. (If a scenario without the move is ever used, this case
# still asserts the refusal contract.)
assert_eq "changed HEAD mid-check exits non-zero" "1" "$HOOK_EXIT"
assert_contains "changed HEAD message names the move" "$HOOK_OUTPUT" "HEAD"
assert_file_missing "changed HEAD writes no marker" "$GH_MARKER"

echo "--- GitHub mode: wrong repo refused ---"
make_gh_repo gh-wrongrepo
GH_SCENARIO="good"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --repo other-owner/other-repo
assert_eq "wrong --repo exits non-zero" "1" "$HOOK_EXIT"
assert_contains "wrong repo message names the mismatch" "$HOOK_OUTPUT" "repo"
assert_file_missing "wrong repo writes no marker" "$GH_MARKER"

echo "--- GitHub mode: missing Secret Scan refused ---"
make_gh_repo gh-nosecret
GH_SCENARIO="missing-secret"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "missing Secret Scan exits non-zero" "1" "$HOOK_EXIT"
assert_contains "missing workflow message names Secret Scan" "$HOOK_OUTPUT" "Secret Scan"
assert_file_missing "missing Secret Scan writes no marker" "$GH_MARKER"

echo "--- GitHub mode: one cancelled job refused ---"
make_gh_repo gh-cancelled
GH_SCENARIO="cancelled-job"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "cancelled job exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "cancelled job writes no marker" "$GH_MARKER"

echo "--- GitHub mode: pending run refused ---"
make_gh_repo gh-pending
GH_SCENARIO="pending"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "pending run exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "pending run writes no marker" "$GH_MARKER"

echo "--- GitHub mode: run for another SHA refused ---"
make_gh_repo gh-othersha
GH_SCENARIO="other-sha"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "runs for another SHA exit non-zero" "1" "$HOOK_EXIT"
assert_file_missing "another SHA writes no marker" "$GH_MARKER"

echo "--- GitHub mode via config verify.mode=github (default stays local) ---"
make_gh_repo gh-configmode '{"verify":{"mode":"github"},"verify_commands":["echo local-command-ran >> local.log"]}'
GH_SCENARIO="good"
rm -f "$GH_MARKER" "$GH_REPO/local.log"
run_gh_verify "$GH_REPO"
assert_eq "config verify.mode=github exits 0" "0" "$HOOK_EXIT"
assert_file_exists "config github mode writes the marker" "$GH_MARKER"
assert_file_missing "config github mode runs no local command" "$GH_REPO/local.log"

echo "--- GitHub mode: skipped required job refused ---"
make_gh_repo gh-skipped
GH_SCENARIO="skipped-job"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "skipped job exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "skipped job writes no marker" "$GH_MARKER"

echo "--- GitHub mode: malformed runs payload refused ---"
make_gh_repo gh-malformed
GH_SCENARIO="malformed"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "malformed payload exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "malformed payload writes no marker" "$GH_MARKER"

echo "--- GitHub mode: paginated runs (green on page 2) ---"
make_gh_repo gh-paged
GH_SCENARIO="paged"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "paginated green runs exit 0" "0" "$HOOK_EXIT"
assert_file_exists "paginated green runs write the marker" "$GH_MARKER"

echo "--- GitHub mode: custom --workflows list ---"
make_gh_repo gh-customwf
GH_SCENARIO="good"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --workflows "CI"
assert_eq "custom workflow list with green CI exits 0" "0" "$HOOK_EXIT"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --workflows "NoSuchWorkflow"
assert_eq "custom workflow list naming a missing workflow exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "missing custom workflow writes no marker" "$GH_MARKER"

echo "--- GitHub mode: no gh on PATH refused ---"
# A PATH with every tool the script needs except gh (this file predates
# tests/lib/testlib.sh, so build it inline rather than via tl_path_without).
NOGH_BIN="$(mktemp -d)"
for _tool in bash jq git date mkdir dirname printf cat head sed awk; do
  _src="$(command -v "$_tool" 2>/dev/null || true)"
  [[ -n "$_src" ]] && ln -s "$_src" "$NOGH_BIN/$_tool"
done
unset _tool _src
set +e
HOOK_OUTPUT=$(
  cd "$GH_REPO" &&
  PATH="$NOGH_BIN" \
  SILVER_BULLET_VERIFY_TESTS_STATE_FILE="$GH_MARKER" \
    bash "$HOOK" --github 2>&1
)
HOOK_EXIT=$?
set -e
rm -rf "$NOGH_BIN"
assert_eq "no gh exits non-zero" "1" "$HOOK_EXIT"
assert_contains "no gh message names gh" "$HOOK_OUTPUT" "gh"
assert_file_missing "no gh writes no marker" "$GH_MARKER"

echo "--- GitHub mode: non-GitHub origin refused ---"
make_gh_repo gh-sshorigin
GH_SCENARIO="good"
git -C "$GH_REPO" remote set-url origin "https://example.com/alo-exp/silver-bullet.git"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github
assert_eq "non-GitHub origin exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "non-GitHub origin writes no marker" "$GH_MARKER"

echo "--- GitHub mode: --max-age 0 rejected ---"
make_gh_repo gh-maxage0
GH_SCENARIO="good"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --max-age 0
assert_eq "--max-age 0 exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "--max-age 0 writes no marker" "$GH_MARKER"

echo "--- GitHub mode: --repo with equals form ---"
make_gh_repo gh-repoeq
GH_SCENARIO="good"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --repo=alo-exp/silver-bullet
assert_eq "--repo= form exits 0" "0" "$HOOK_EXIT"

echo "--- GitHub mode: help ---"
make_gh_repo gh-help
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --help
assert_eq "--help exits 0" "0" "$HOOK_EXIT"
assert_contains "--help documents github mode" "$HOOK_OUTPUT" "--github"

echo "--- default mode still runs the local commands (no gh needed) ---"
make_gh_repo gh-default
GH_SCENARIO="good"
rm -f "$GH_MARKER" "$GH_REPO/local.log"
run_gh_verify "$GH_REPO"
assert_eq "default mode exits 0" "0" "$HOOK_EXIT"
assert_file_exists "default mode ran the local command" "$GH_REPO/local.log"
assert_contains_file "default marker is not a github marker" "$GH_MARKER" "^verified_at="

echo "--- GitHub mode expired marker: completion-audit treats it as stale ---"
# Full consumer behaviour is covered by the delivery tests; here the script's
# own garbage inputs are refused instead of writing a marker.
make_gh_repo gh-badargs
GH_SCENARIO="good"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --max-age notanumber
assert_eq "non-numeric --max-age exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "bad --max-age writes no marker" "$GH_MARKER"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --repo missing-slash
assert_eq "malformed --repo exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "malformed --repo writes no marker" "$GH_MARKER"
rm -f "$GH_MARKER"
run_gh_verify "$GH_REPO" --github --bogus-flag
assert_eq "unknown flag exits non-zero" "1" "$HOOK_EXIT"
assert_file_missing "unknown flag writes no marker" "$GH_MARKER"

rm -rf "$GH_BIN"

# ── Results ───────────────────────────────────────────────────────────────────
echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
