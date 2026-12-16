#!/usr/bin/env bash
# Error, polling and gh-resolution paths of scripts/verify-release-commit-ci.sh and
# scripts/verify-release-announcement-ci.sh (a stub gh serves API-shaped fixtures;
# sleep is stubbed so the poll loop is observable without waiting).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

COMMIT="$TL_REPO_ROOT/scripts/verify-release-commit-ci.sh"
ANNOUNCE="$TL_REPO_ROOT/scripts/verify-release-announcement-ci.sh"
SHA=abc123
export GITHUB_REPOSITORY="o/r"
unset GH_RUN_LIST_OVERRIDE GH_RUN_LIST_OVERRIDE_CMD RELEASE_COMMIT_SHA_OVERRIDE RELEASE_TAG || true

run_obj() { # run_obj ID NAME PATH STATUS CONCLUSION EVENT BRANCH [head_sha] [repo]
  jq -cn --argjson id "$1" --arg name "$2" --arg path "$3" --arg st "$4" --arg cc "$5" \
    --arg ev "$6" --arg br "$7" --arg sha "${8:-$SHA}" --arg repo "${9:-o/r}" \
    '{id:$id, name:$name, path:$path, event:$ev, status:$st, conclusion:(if $cc=="" then null else $cc end),
      head_branch:$br, head_sha:$sha, created_at:"2026-05-07T00:00:01Z", run_attempt:1,
      repository:{full_name:$repo}}'
}
runs() { # runs CI_STATUS CI_CONCLUSION CI_CREATED SCAN_STATUS SCAN_CONCLUSION [sha]
  jq -cn --arg a "$1" --arg b "$2" --arg c "$3" --arg d "$4" --arg e "$5" \
    --argjson ci "$(run_obj 101 CI .github/workflows/ci.yml "$1" "$2" push main "${6:-$SHA}")" \
    --argjson sc "$(run_obj 102 "Secret Scan" .github/workflows/secret-scan.yml "$4" "$5" push main "${6:-$SHA}")" \
    '{total_count:2, workflow_runs:[$ci| .created_at=$c, $sc]}'
}
GREEN="$(runs completed success 2026-05-07T00:00:01Z completed success)"
mkdir -p "$TL_TMP/fx"
printf '%s' "$GREEN" >"$TL_TMP/fx/runs.json"
jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$TL_TMP/fx/jobs-101.json"
jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$TL_TMP/fx/jobs-102.json"
export GH_STUB_LOG="$TL_TMP/gh.calls" GH_STUB_DIR="$TL_TMP/fx" GH_STUB_STATE="$TL_TMP/state"
serve() { # serve BODY-AS-FIXTURE-FILE-NAME-OR-JSON
  printf '%s' "$1" >"$TL_TMP/fx/runs.json"
  : >"$GH_STUB_LOG"; rm -f "$GH_STUB_STATE"
}
install_gh_stub() {
  cat >"$TL_BIN/gh" <<'GHSTUB'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"${GH_STUB_LOG:?}"
args="$*"
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
mode="${GH_STUB_MODE:-ok}"
case "$mode" in
  fail) exit 1 ;;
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
esac
GHSTUB
  chmod +x "$TL_BIN/gh"
}
install_gh_stub
tl_stub sleep 'echo "$*" >>"'"$TL_TMP"'/sleep.calls"'

# ---- shared behaviours, once per script ------------------------------------
for which in commit announce; do
  if [[ $which == commit ]]; then
    script="$COMMIT"; args=("$SHA"); pfx=RELEASE_CI; envmode=""
  else
    script="$ANNOUNCE"; args=(v1.0.0); pfx=ANNOUNCE_CI; envmode=""
  fi
  export RELEASE_COMMIT_SHA_OVERRIDE="$SHA"
  export "${pfx}_TIMEOUT_SECONDS=0"

  serve "$GREEN"
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: green passes" 0 "$TL_STATUS"
  assert_contains "$which: green message" "$TL_OUT" "Release commit $SHA is fully green"

  # in required mode a skipped workflow run is red, not settled
  serve "$(runs completed skipped 2026-05-07T00:00:01Z completed neutral)"
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: skipped+neutral is red in required mode (exit 1 at once)" 1 "$TL_STATUS"
  assert_contains "$which: the skipped run is named" "$TL_OUT" "conclusion=skipped"

  # latest run per requirement wins: old failure + newer success passes, newer failure is red at once
  both="$(jq -cn --argjson a "$(run_obj 101 CI .github/workflows/ci.yml completed failure push main "$SHA" o/r)" \
    --argjson b "$(run_obj 105 CI .github/workflows/ci.yml completed success push main "$SHA" o/r)" \
    --argjson s "$(run_obj 102 "Secret Scan" .github/workflows/secret-scan.yml completed success push main "$SHA" o/r)" \
    '{total_count:3, workflow_runs:[$a, $b| .created_at="2026-05-07T00:00:09Z", $s]}')"
  # the winning (newer) run's jobs are fetched, so its latest attempt must serve green jobs
  cp "$TL_TMP/fx/jobs-101.json" "$TL_TMP/fx/jobs-105.json"
  serve "$both"
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: newer success supersedes older failure" 0 "$TL_STATUS"
  rm -f "$TL_TMP/fx/jobs-105.json"
  serve "$(runs completed failure 2026-05-07T00:00:09Z completed success)"
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: failed latest run is red at once" 1 "$TL_STATUS"
  assert_contains "$which: failure details listed" "$TL_OUT" ".github/workflows/ci.yml [push@main]: red"
  assert_contains "$which: waiting timeout error" "$TL_OUT" "::error::Release"

  # a required workflow with no run for this commit -> missing timeout naming it
  serve "$(runs completed success 2026-05-07T00:00:01Z completed success other999)"
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: runs for another commit are missing" 1 "$TL_STATUS"
  assert_contains "$which: missing workflows named" "$TL_OUT" "no push run of .github/workflows/ci.yml on main for $SHA"
  assert_contains "$which: missing says the run never started" "$TL_OUT" "never started"
  serve '{"total_count":0,"workflow_runs":[]}'
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: empty run list blocks" 1 "$TL_STATUS"

  # invalid payload: exit 3 at once (a payload problem, retrying will not help)
  serve 'this is not json'
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: invalid payload exits 3" 3 "$TL_STATUS"
  assert_contains "$which: invalid payload message" "$TL_OUT" "invalid"
  # a denied fetch: exit 3 at once
  serve "$GREEN"
  export GH_STUB_MODE=http403
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: a denied gh exits 3" 3 "$TL_STATUS"
  assert_contains "$which: denied is named" "$TL_OUT" "denied"
  unset GH_STUB_MODE || true

  # run list unavailable: no gh at all -> transient; polls to the (zero) deadline, exit 1
  rm -f "$TL_BIN/gh"
  PATH="$(tl_path_without gh)" tl_run bash "$script" "${args[@]}"
  assert_eq "$which: no gh -> still cannot verify at the deadline" 1 "$TL_STATUS"
  assert_contains "$which: missing gh is classified transient" "$TL_OUT" "transient"
  install_gh_stub

  # real gh path: the API is queried by head_sha, and a failing gh is transient
  serve "$GREEN"
  tl_run bash "$script" "${args[@]}"
  assert_eq "$which: gh stub green passes" 0 "$TL_STATUS"
  assert_contains "$which: runs asked for by head_sha" "$(cat "$TL_TMP/gh.calls")" "actions/runs?head_sha=$SHA&per_page=100&page=1"
  GH_STUB_MODE=fail tl_run bash "$script" "${args[@]}"
  assert_eq "$which: failing gh -> transient at the deadline" 1 "$TL_STATUS"
  unset GH_STUB_MODE || true
  rm -f "$TL_BIN/gh"

  # polling: waits with the configured interval, then succeeds (two more fresh reads)
  install_gh_stub
  export "${pfx}_POLL_INTERVAL_SECONDS=7"
  : >"$TL_TMP/sleep.calls"; rm -f "$TL_TMP/state"
  serve '{"total_count":0,"workflow_runs":[]}'
  printf '%s' "$GREEN" >"$TL_TMP/fx/runs-3.json"
  export "${pfx}_TIMEOUT_SECONDS=30"
  tl_run bash "$script" "${args[@]}"
  unset GH_STUB_MODE || true
  assert_eq "$which: eventually green" 0 "$TL_STATUS"
  assert_eq "$which: slept twice with the poll interval" "7
7" "$(cat "$TL_TMP/sleep.calls")"
  runs_calls=$(grep -c 'actions/runs?head_sha=' "$TL_TMP/gh.calls" || true)
  assert_eq "$which: polled, then re-read once more before green" 4 "$runs_calls"
  unset "${pfx}_POLL_INTERVAL_SECONDS"
  rm -f "$TL_TMP/fx/runs-3.json"
done

# ---- verify-release-commit-ci.sh specifics ---------------------------------
unset RELEASE_COMMIT_SHA_OVERRIDE
export RELEASE_CI_TIMEOUT_SECONDS=0

# SHA defaults to the git HEAD of the script's checkout
HEAD_SHA="$(git -C "$TL_REPO_ROOT" rev-parse HEAD)"
serve "$(runs completed success 2026-05-07T00:00:01Z completed success "$HEAD_SHA")"
tl_run bash "$COMMIT"
assert_eq "commit: defaults to git HEAD" 0 "$TL_STATUS"
assert_contains "commit: reports HEAD sha" "$TL_OUT" "Release commit $HEAD_SHA is fully green"

# positional argument beats the override variable
serve "$GREEN"
RELEASE_COMMIT_SHA_OVERRIDE=zzz tl_run bash "$COMMIT" "$SHA"
assert_eq "commit: positional sha wins over override" 0 "$TL_STATUS"
assert_contains "commit: reports the positional sha" "$TL_OUT" "Release commit $SHA is fully green"

# git absent, or the script outside any git checkout -> missing SHA
PATH="$(tl_path_without git)" tl_run bash "$COMMIT"
assert_eq "commit: no git and no sha exits 2" 2 "$TL_STATUS"
assert_contains "commit: missing sha message" "$TL_OUT" "::error::Missing release commit SHA"
mkdir -p "$TL_TMP/nogit/scripts"
cp "$COMMIT" "$TL_TMP/nogit/scripts/"
serve "$GREEN"
tl_run bash "$TL_TMP/nogit/scripts/verify-release-commit-ci.sh"
assert_eq "commit: not a git checkout exits 2" 2 "$TL_STATUS"
assert_contains "commit: not-a-checkout message" "$TL_OUT" "::error::Missing release commit SHA"

# without the evaluator library the lookup cannot work -> cannot verify at the deadline, no crash
serve "$GREEN"
tl_run bash "$TL_TMP/nogit/scripts/verify-release-commit-ci.sh" "$SHA"
assert_eq "commit: evaluator library absent cannot verify" 1 "$TL_STATUS"
assert_contains "commit: absent evaluator message" "$TL_OUT" "transient"

# No GITHUB_REPOSITORY and no GitHub origin: the repository cannot be derived.
mkdir -p "$TL_TMP/noorigin/scripts"
cp "$COMMIT" "$TL_TMP/noorigin/scripts/"
git init -q "$TL_TMP/noorigin"
GITHUB_REPOSITORY="" tl_run bash "$TL_TMP/noorigin/scripts/verify-release-commit-ci.sh" "$SHA"
assert_eq "commit: repo required exits 2" 2 "$TL_STATUS"
assert_contains "commit: repo required message" "$TL_OUT" "::error::GITHUB_REPOSITORY is required"

# ---- verify-release-announcement-ci.sh specifics ---------------------------
export ANNOUNCE_CI_TIMEOUT_SECONDS=0
tl_run bash "$ANNOUNCE"
assert_eq "announce: missing tag exits 2" 2 "$TL_STATUS"
assert_contains "announce: missing tag message" "$TL_OUT" "::error::Missing release tag"
serve "$GREEN"
RELEASE_TAG=v2 RELEASE_COMMIT_SHA_OVERRIDE="$SHA" tl_run bash "$ANNOUNCE"
assert_eq "announce: tag from RELEASE_TAG" 0 "$TL_STATUS"
GITHUB_REPOSITORY="" tl_run bash "$ANNOUNCE" v1
assert_eq "announce: repo required exits 2" 2 "$TL_STATUS"
assert_contains "announce: repo required message" "$TL_OUT" "::error::GITHUB_REPOSITORY is required"

# tag -> commit resolution through gh api (the stub answers the ref/tag calls)
cat >"$TL_BIN/gh" <<'GHSTUB'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"${GH_STUB_LOG:?}"
args="$*"
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
case "$args" in
  "api repos/o/r/git/ref/tags/light --jq"*) printf "commit\tsha-light\n" ;;
  "api repos/o/r/git/ref/tags/annot --jq"*) printf "tag\ttagobj1\n" ;;
  "api repos/o/r/git/tags/tagobj1 --jq"*) printf "sha-annot" ;;
  "api repos/o/r/git/ref/tags/empty --jq"*) exit 0 ;;
  "api repos/o/r/git/ref/tags/partial --jq"*) printf "commit\t\n" ;;
  "api repos/o/r/git/ref/tags/broken --jq"*) echo "HTTP 404" >&2; exit 1 ;;
  *actions/runs\?head_sha=*)
    if [[ "$args" == *"page=1"* ]]; then round=1; [[ -f "$GH_STUB_STATE" ]] && round=$(( $(cat "$GH_STUB_STATE") + 1 )); printf '%s' "$round" >"$GH_STUB_STATE"; fi
    f="$GH_STUB_DIR/runs.json"; [[ -f "$GH_STUB_DIR/runs-$round.json" ]] && f="$GH_STUB_DIR/runs-$round.json"
    cat "$f" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    f="$GH_STUB_DIR/jobs-$id.json"; cat "$f" ;;
  *) echo "stub gh: unhandled: $args" >&2; exit 1 ;;
esac
GHSTUB
chmod +x "$TL_BIN/gh"
GHLOG="$TL_TMP/api.calls"
export GH_STUB_LOG="$GHLOG"
: >"$GHLOG"
serve "$(runs completed success 2026-05-07T00:00:01Z completed success sha-light)"
RELEASE_COMMIT_SHA_OVERRIDE="" tl_run bash "$ANNOUNCE" light
assert_eq "announce: lightweight tag resolves" 0 "$TL_STATUS"
assert_contains "announce: lightweight tag used ref sha" "$TL_OUT" "Release commit sha-light is fully green"
serve "$(runs completed success 2026-05-07T00:00:01Z completed success sha-annot)"
RELEASE_COMMIT_SHA_OVERRIDE="" tl_run bash "$ANNOUNCE" annot
assert_eq "announce: annotated tag resolves via tag object" 0 "$TL_STATUS"
assert_contains "announce: annotated tag dereferenced" "$TL_OUT" "Release commit sha-annot is fully green"
assert_contains "announce: both api calls made" "$(cat "$GHLOG")" "api repos/o/r/git/tags/tagobj1 --jq .object.sha"
for t in empty partial broken; do
  RELEASE_COMMIT_SHA_OVERRIDE="" tl_run bash "$ANNOUNCE" "$t"
  assert_eq "announce: tag '$t' cannot be resolved" 1 "$TL_STATUS"
  assert_contains "announce: '$t' resolution message" "$TL_OUT" "::error::Unable to resolve the release commit for tag $t"
done
RELEASE_COMMIT_SHA_OVERRIDE="" PATH="$(tl_path_without gh)" tl_run bash "$ANNOUNCE" light
assert_eq "announce: no gh cannot resolve tag" 1 "$TL_STATUS"
assert_contains "announce: no gh message" "$TL_OUT" "Unable to resolve the release commit for tag light"

tl_results
