#!/usr/bin/env bash
# Single-shot GitHub CI check for exactly one candidate commit M.
#
# Reuses the shared evaluator (hooks/lib/ci-decision.sh: sb_ci_fetch_runs,
# sb_ci_fetch_jobs, sb_ci_decide, sb_ci_sb_release_requirements) — never a
# local test run, never a polling loop. One fresh read decides:
#   green    -> 0 (all required jobs of ci.yml + secret-scan.yml green for M)
#   pending / missing / red           -> 1, with the run URL(s) printed
#   denied / invalid / transient fetch (incl. an unavailable or empty
#                                          requirement set) -> 3 at once (denied/invalid:
#                                          retrying will not help; transient: re-run
#                                          the check, never poll here)
#   usage (bad --sha, unresolvable repo) -> 2
#
# Freshness (--require-fresh-after-stages): the winning green run's
# updated_at must be newer than the latest recorded quality-gate stage time
# for M in the trusted ledger — an earlier green run cannot satisfy a later
# rerun. With no recorded stage for M the fresh check fails.
#
# --record-stage-4b appends the Stage-4b ledger entry through
# sb_quality_gate_append (which refuses until stages 1-4a + approvals exist).
# The recorder hook also records this command's exit code as Stage 4b when it
# sees `bash scripts/check-release-github-ci.sh ... --record-stage-4b ...`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT" 2>/dev/null || true
if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
fi
if [[ -f "${REPO_ROOT}/hooks/lib/github-run-list.sh" ]]; then
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/hooks/lib/github-run-list.sh"
fi
if [[ -f "${REPO_ROOT}/hooks/lib/ci-decision.sh" ]]; then
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/hooks/lib/ci-decision.sh"
fi
if ! declare -F sb_ci_decide >/dev/null 2>&1; then
  sb_ci_decide() {
    printf 'DECISION=transient\n'
    return 0
  }
fi
if ! declare -F sb_ci_fetch_runs >/dev/null 2>&1; then
  sb_ci_fetch_runs() {
    printf 'transient' >"${4:-/dev/null}"
    return 1
  }
fi
if ! declare -F sb_ci_fetch_jobs >/dev/null 2>&1; then
  sb_ci_fetch_jobs() {
    printf 'transient' >"${4:-/dev/null}"
    return 1
  }
fi
if ! declare -F sb_ci_sb_release_requirements >/dev/null 2>&1; then
  sb_ci_sb_release_requirements() {
    return 1
  }
fi

usage() { echo "usage: check-release-github-ci.sh [--sha SHA] [--require-fresh-after-stages] [--record-stage-4b]" >&2; }

COMMIT_SHA=""
REQUIRE_FRESH=0
RECORD_4B=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sha)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --sha needs a value (a 40-64 char hex sha)" >&2
        usage
        exit 2
      fi
      COMMIT_SHA="$2"; shift 2 ;;
    --require-fresh-after-stages) REQUIRE_FRESH=1; shift ;;
    --record-stage-4b) RECORD_4B=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done
if [[ -z "$COMMIT_SHA" ]]; then
  COMMIT_SHA="${RELEASE_COMMIT_SHA_OVERRIDE:-}"
fi
if [[ -z "$COMMIT_SHA" ]]; then
  COMMIT_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
fi
if [[ ! "$COMMIT_SHA" =~ ^[0-9a-f]{40,64}$ ]]; then
  echo "::error::invalid candidate commit sha: ${COMMIT_SHA:-<empty>} (expected a 40-64 char hex sha)" >&2
  exit 2
fi

REPO="${GITHUB_REPOSITORY:-}"
if [[ -z "$REPO" ]]; then
  origin_url="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null || true)"
  if [[ "$origin_url" =~ github\.com[:/]([^/]+)/([^/]+)$ ]]; then
    REPO="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
  fi
fi
if [[ -z "$REPO" ]]; then
  echo "::error::GITHUB_REPOSITORY is required (set it to owner/repo; origin is not a GitHub remote)" >&2
  exit 2
fi

WORK_BRANCH="${RELEASE_CI_BRANCH:-main}"
TMPD=""
cleanup_tmp() { [[ -n "${TMPD:-}" && -d "${TMPD:-}" ]] && rm -rf -- "$TMPD"; return 0; }
trap cleanup_tmp EXIT
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sb-check-ci.XXXXXX")"

run_url_for() { # run-id
  if [[ -f "${TMPD}/runs.json" ]]; then
    jq -rn --arg id "$1" 'inputs | first(.[] | select((.id|tostring) == $id) | .html_url // "" | strings)' "$TMPD/runs.json" 2>/dev/null || true
  fi
}

fetch_class() { # errfile -> transient|denied|invalid
  local c
  c="$(cat "$1" 2>/dev/null || echo transient)"
  case "$c" in transient | denied | invalid) printf '%s' "$c" ;; *) printf 'transient' ;; esac
}

evaluate_once() {
  local fetch_rc=0
  sb_ci_fetch_runs "$REPO" "$COMMIT_SHA" "$TMPD/runs.json" "$TMPD/fetch.err" || fetch_rc=$?
  if [[ "$fetch_rc" -ne 0 ]]; then
    printf 'DECISION=%s\nfetch: %s\n' "$(fetch_class "$TMPD/fetch.err")" "$(fetch_class "$TMPD/fetch.err")"
    return 0
  fi
  if ! sb_ci_sb_release_requirements "$WORK_BRANCH" >"$TMPD/reqs.tsv" || [[ ! -s "$TMPD/reqs.tsv" ]]; then
    printf 'DECISION=transient\nfetch: requirements unavailable\n'
    return 0
  fi
  : >"$TMPD/jobfiles.tsv"
  local run_id jf_rc=0 jcls
  while IFS= read -r run_id; do
    [[ -n "$run_id" ]] || continue
    jf_rc=0
    sb_ci_fetch_jobs "$REPO" "$run_id" "$TMPD/jobs-$run_id.json" "$TMPD/fetch.err" || jf_rc=$?
    if [[ "$jf_rc" -ne 0 ]]; then
      jcls="$(fetch_class "$TMPD/fetch.err")"
      printf 'DECISION=%s\nfetch: %s\n' "$jcls" "$jcls"
      return 0
    fi
    printf '%s\t%s\n' "$run_id" "$TMPD/jobs-$run_id.json" >>"$TMPD/jobfiles.tsv"
  done < <(jq -r --arg sha "$COMMIT_SHA" --arg repo "$REPO" '
    [.[] | select((.head_sha // "") == $sha and ((.repository.full_name // "") == $repo or $repo == "")
                  and (.status // "") == "completed" and (.conclusion // "") == "success"
                  and (((.path // "") | split("@")[0]) as $w | $w == ".github/workflows/ci.yml" or $w == ".github/workflows/secret-scan.yml"))]
    | map(.id) | .[]' "$TMPD/runs.json" 2>/dev/null || true)
  sb_ci_decide required "$COMMIT_SHA" "$REPO" "" "$TMPD/runs.json" "$TMPD/reqs.tsv" "$TMPD/jobfiles.tsv"
}

latest_stage_time() {
  local ledger=""
  # Called only from freshness_ok, itself only called in an if-condition
  # (set -e ignored there): a missing library or failing lookup falls
  # through to the default ledger path below instead of aborting.
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/hooks/lib/quality-gate-ledger.sh" 2>/dev/null
  if declare -F sb_quality_gate_ledger_file >/dev/null 2>&1; then
    ledger="$(sb_quality_gate_ledger_file 2>/dev/null)"
  fi
  if [[ -z "$ledger" || ! -f "$ledger" ]]; then
    ledger="${SB_RUNTIME_STATE_DIR:-}/quality-gate-ledger.jsonl"
  fi
  [[ -f "$ledger" && ! -L "$ledger" ]] || { printf ''; return 0; }
  jq -r --arg sha "$COMMIT_SHA" '
    [ .[]? | select((.sha // "") == $sha and .type == "stage") | .time // "" | strings | select(length > 0) ]
    | if length == 0 then "" else max end' -s "$ledger" 2>/dev/null || printf ''
}

freshness_ok() { # winning-run updated_at vs latest recorded stage time
  local latest winner
  latest="$(latest_stage_time)"
  if [[ -z "$latest" ]]; then
    echo "::error::no recorded quality-gate stage for $COMMIT_SHA — record stages 1-4a first, then re-run with --require-fresh-after-stages" >&2
    return 1
  fi
  winner="$(jq -r --arg sha "$COMMIT_SHA" '
    [.[] | select(.head_sha == $sha and .status == "completed" and .conclusion == "success")]
    | map(.updated_at // .created_at // "") | max // ""' "$TMPD/runs.json" 2>/dev/null)"
  if [[ "$winner" > "$latest" ]]; then
    printf 'fresh: winning run updated_at %s is newer than the latest recorded stage %s\n' "$winner" "$latest"
    return 0
  fi
  echo "::error::GitHub CI for $COMMIT_SHA is not newer than the latest recorded quality-gate stage ($latest); an earlier green run cannot satisfy a later rerun" >&2
  return 1
}

print_run_urls() { # diagnostics text -> RUN_URL= lines for named runs
  local ids id url
  ids="$(grep -oE 'run [0-9]+' <<<"$1" | awk '{print $2}' | sort -u || true)"
  for id in $ids; do
    url="$(run_url_for "$id")"
    [[ -n "$url" ]] && printf 'RUN_URL=%s\n' "$url"
  done
}

output="$(evaluate_once 2>/dev/null || true)"
decision="$(printf '%s\n' "$output" | head -n 1 | cut -d= -f2)"
diag="$(printf '%s\n' "$output" | tail -n +2)"

case "$decision" in
  green) ;;
  denied)
    echo "GitHub CI denied for $COMMIT_SHA: fetch classified denied (permission problem — retrying will not help)"
    printf '%s\n' "denied"
    exit 3
    ;;
  invalid)
    echo "GitHub CI invalid for $COMMIT_SHA: runs payload unparsable (retrying will not help)"
    printf '%s\n' "invalid"
    exit 3
    ;;
  transient)
    echo "GitHub CI transient for $COMMIT_SHA: fetch kept failing (transient); no local polling — re-run this check"
    printf '%s\n' "transient"
    exit 3
    ;;
  pending)
    echo "GitHub CI pending for $COMMIT_SHA (single-shot check, not polled):"
    printf '%s\n' "$diag"
    print_run_urls "$diag"
    exit 1
    ;;
  red)
    echo "GitHub CI is not green for $COMMIT_SHA (red):"
    printf '%s\n' "$diag"
    print_run_urls "$diag"
    exit 1
    ;;
  missing)
    echo "GitHub CI is not green for $COMMIT_SHA (missing):"
    printf '%s\n' "$diag"
    exit 1
    ;;
  *)
    echo "GitHub CI is not green for $COMMIT_SHA ($decision):"
    printf '%s\n' "$diag"
    exit 1
    ;;
esac

if [[ "$REQUIRE_FRESH" -eq 1 ]]; then
  if ! fresh_line="$(freshness_ok 2>"$TMPD/fresh.err")"; then
    cat "$TMPD/fresh.err"
    cat "$TMPD/fresh.err" >&2
    echo "GitHub CI is not green for $COMMIT_SHA (stale: not newer than the latest recorded stage)" >&2
    exit 1
  fi
  printf '%s\n' "$fresh_line"
fi

echo "GitHub CI for $COMMIT_SHA is green"
printf '%s\n' "$diag"
print_run_urls "$diag"

if [[ "$RECORD_4B" -eq 1 ]]; then
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/hooks/lib/quality-gate-ledger.sh" 2>/dev/null || true
  if ! declare -F sb_quality_gate_append >/dev/null 2>&1; then
    echo "::error::quality-gate ledger unavailable; stage 4b not recorded" >&2
    exit 1
  fi
  performer="${SB_QUALITY_GATE_PERFORMER:-pre-release-gate}"
  record_cmd="bash scripts/check-release-github-ci.sh --sha $COMMIT_SHA --require-fresh-after-stages --record-stage-4b"
  if QG_STAGE=4b QG_SHA="$COMMIT_SHA" QG_PERFORMER="$performer" QG_TOOL="Bash" \
     QG_COMMAND="$record_cmd" QG_EXIT=0 QG_STDOUT_SHA="" QG_ARTIFACTS="{}" \
     sb_quality_gate_append >/dev/null 2>"$TMPD/append.err"; then
    echo "Stage 4b recorded through the trusted ledger for $COMMIT_SHA"
    exit 0
  fi
  echo "::error::stage 4b not recorded (a prior stage 1/2/3/4a or owner approval is missing for $COMMIT_SHA, or the ledger refused)" >&2
  if [[ -s "$TMPD/append.err" ]]; then
    cat "$TMPD/append.err" >&2
  fi
  exit 1
fi
exit 0
