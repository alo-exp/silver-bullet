#!/usr/bin/env bash
# Verify the current release commit is fully green before tag/release publish.
# This is the release-gate counterpart to verify-release-announcement-ci.sh.
#
# One shared evaluator (hooks/lib/ci-decision.sh, required mode): a requirement is a
# workflow PATH + event + branch whose newest run concluded success with every required
# job green in its latest attempt. A terminal failure (red) exits 1 at once — it will
# never turn green by waiting. denied/invalid exit 3 at once: a permission or payload
# problem will not fix itself by polling. pending/missing/transient keep polling until
# the deadline. Green is re-read once more (fresh fetch) immediately before exit 0, so a
# rerun started after the first green read is caught.
#
# Exit codes: 0 green, 1 red or deadline, 2 usage (missing SHA/tag/repo), 3 denied or
# invalid payload. Callers (sync-release-marketplace-versions.sh,
# scripts/lib/agent-plugins-common.sh) and the announce workflow only test non-zero, so
# exit 3 is safe there.
#
# Arguments and environment are unchanged: [SHA] or RELEASE_COMMIT_SHA_OVERRIDE,
# RELEASE_CI_POLL_INTERVAL_SECONDS (30), RELEASE_CI_TIMEOUT_SECONDS (1800),
# GITHUB_REPOSITORY (else derived from origin).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -f "$ROOT/hooks/lib/github-run-list.sh" ]]; then
  # shellcheck source=/dev/null
  source "$ROOT/hooks/lib/github-run-list.sh"
fi
if [[ -f "$ROOT/hooks/lib/ci-decision.sh" ]]; then
  # shellcheck source=/dev/null
  source "$ROOT/hooks/lib/ci-decision.sh"
fi
if ! declare -f sb_ci_decide >/dev/null 2>&1; then
  sb_ci_decide() { printf 'DECISION=transient\n'; return 0; }
fi
if ! declare -f sb_ci_fetch_runs >/dev/null 2>&1; then
  sb_ci_fetch_runs() { printf 'transient' >"${4:-/dev/null}"; return 1; }
fi
if ! declare -f sb_ci_fetch_jobs >/dev/null 2>&1; then
  sb_ci_fetch_jobs() { printf 'transient' >"${4:-/dev/null}"; return 1; }
fi
if ! declare -f sb_ci_sb_release_requirements >/dev/null 2>&1; then
  sb_ci_sb_release_requirements() { printf 'DECISION=transient\n'; }
fi

COMMIT_SHA="${1:-${RELEASE_COMMIT_SHA_OVERRIDE:-}}"
if [[ -z "$COMMIT_SHA" ]]; then
  if command -v git >/dev/null 2>&1; then
    COMMIT_SHA="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
  fi
fi

if [[ -z "$COMMIT_SHA" ]]; then
  echo "::error::Missing release commit SHA"
  exit 2
fi

REPO="${GITHUB_REPOSITORY:-}"
if [[ -z "$REPO" ]]; then
  # Derive owner/repo from origin (https://github.com/o/r[.git] or git@github.com:o/r[.git]).
  origin_url="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
  if [[ "$origin_url" =~ github\.com[:/]([^/]+)/([^/]+)$ ]]; then
    REPO="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
  fi
fi
if [[ -z "$REPO" ]]; then
  echo "::error::GITHUB_REPOSITORY is required (set it to owner/repo; origin is not a GitHub remote)"
  exit 2
fi

poll_interval_seconds="${RELEASE_CI_POLL_INTERVAL_SECONDS:-30}"
timeout_seconds="${RELEASE_CI_TIMEOUT_SECONDS:-1800}"
deadline=$(( $(date +%s) + timeout_seconds ))
WORK_BRANCH="${RELEASE_CI_BRANCH:-main}"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sb-release-ci.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

# One fresh read + evaluation. Prints the evaluator output; sets _eval_rc_class.
# Returns 0 with DECISION=... on stdout (possibly after internal retries are NOT done).
evaluate_once() {
  local fetch_rc=0
  sb_ci_fetch_runs "$REPO" "$COMMIT_SHA" "$TMPD/runs.json" "$TMPD/fetch.err" || fetch_rc=$?
  if [[ "$fetch_rc" -ne 0 ]]; then
    local cls
    cls="$(cat "$TMPD/fetch.err" 2>/dev/null || echo transient)"
    case "$cls" in transient|denied|invalid) ;; *) cls="transient" ;; esac
    printf 'DECISION=%s\nfetch: %s\n' "$cls" "$cls"
    return 0
  fi
  sb_ci_sb_release_requirements "$WORK_BRANCH" >"$TMPD/reqs.tsv"
  # Jobs are fetched only for runs that completed with success, per the evaluator's rules.
  : >"$TMPD/jobfiles.tsv"
  local run_id
  run_id="$(jq -r --arg sha "$COMMIT_SHA" --arg repo "$REPO" '
    [.[] | select((.head_sha // "") == $sha and ((.repository.full_name // "") == $repo)
                  and (.status // "") == "completed" and (.conclusion // "") == "success"
                  and (((.path // "") | split("@")[0]) as $p | $p == ".github/workflows/ci.yml" or $p == ".github/workflows/secret-scan.yml"))]
    | map(.id) | .[]' "$TMPD/runs.json" 2>/dev/null || true)"
  local jf_rc=0
  for run_id in $run_id; do
    jf_rc=0
    sb_ci_fetch_jobs "$REPO" "$run_id" "$TMPD/jobs-$run_id.json" "$TMPD/fetch.err" || jf_rc=$?
    if [[ "$jf_rc" -ne 0 ]]; then
      local jcls
      jcls="$(cat "$TMPD/fetch.err" 2>/dev/null || echo transient)"
      case "$jcls" in transient|denied|invalid) ;; *) jcls="transient" ;; esac
      printf 'DECISION=%s\nfetch: %s\n' "$jcls" "$jcls"
      return 0
    fi
    printf '%s\t%s\n' "$run_id" "$TMPD/jobs-$run_id.json" >>"$TMPD/jobfiles.tsv"
  done
  sb_ci_decide required "$COMMIT_SHA" "$REPO" "" "$TMPD/runs.json" "$TMPD/reqs.tsv" "$TMPD/jobfiles.tsv"
}

green_confirmed=0
last_lines=""
while true; do
  # shellcheck disable=SC2119
  output="$(evaluate_once)"
  decision="$(printf '%s\n' "$output" | head -n 1 | cut -d= -f2)"
  diag_lines="$(printf '%s\n' "$output" | tail -n +2)"
  last_lines="$diag_lines"
  case "$decision" in
    green)
      if [[ "$green_confirmed" -eq 1 ]]; then
        echo "✓ Release commit $COMMIT_SHA is fully green"
        exit 0
      fi
      # Re-read once more, fresh, immediately: a rerun started after this read must be caught.
      green_confirmed=1
      continue
      ;;
    red)
      echo "::error::Release CI is red for commit $COMMIT_SHA — a terminal failure will not turn green by waiting:"
      printf '%s\n' "$diag_lines"
      exit 1
      ;;
    denied)
      echo "::error::Unable to verify GitHub Actions status for release commit $COMMIT_SHA (denied): permission problem — retrying will not help."
      printf '%s\n' "$diag_lines"
      exit 3
      ;;
    invalid)
      echo "::error::GitHub Actions status payload for release commit $COMMIT_SHA is invalid — retrying will not help."
      printf '%s\n' "$diag_lines"
      exit 3
      ;;
    *)
      green_confirmed=0
      if (( $(date +%s) >= deadline )); then
        case "$decision" in
          missing)
            echo "::error::Release CI timed out waiting for GitHub workflow runs for commit $COMMIT_SHA — the run never started:"
            printf '%s\n' "$diag_lines"
            ;;
          transient)
            echo "::error::Release CI timed out waiting for commit $COMMIT_SHA — gh kept timing out (transient):"
            printf '%s\n' "$diag_lines"
            ;;
          pending)
            echo "::error::Release CI timed out waiting for commit $COMMIT_SHA to become fully green — still queued:"
            printf '%s\n' "$diag_lines"
            ;;
          *)
            echo "::error::Release CI timed out waiting for commit $COMMIT_SHA to become fully green ($decision):"
            printf '%s\n' "$diag_lines"
            ;;
        esac
        exit 1
      fi
      echo "Waiting for release commit $COMMIT_SHA to become fully green before tagging..."
      sleep "$poll_interval_seconds"
      ;;
  esac
done
