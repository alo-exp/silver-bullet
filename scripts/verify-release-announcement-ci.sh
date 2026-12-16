#!/usr/bin/env bash
# Verify the CI workflows for a release commit are fully settled before announcing it.
# This is intentionally narrower than the release gate: it checks the release-critical
# CI workflows only, so the announcement workflow never self-blocks on its own run.
#
# One shared evaluator (hooks/lib/ci-decision.sh, required mode), same contract as
# verify-release-commit-ci.sh: red exits 1 at once, denied/invalid exit 3 at once
# (callers only test non-zero), pending/missing/transient poll to the deadline, and
# green is re-read once more fresh before exit 0.
#
# Arguments and environment are unchanged: [TAG] or RELEASE_TAG,
# RELEASE_COMMIT_SHA_OVERRIDE, ANNOUNCE_CI_POLL_INTERVAL_SECONDS (30),
# ANNOUNCE_CI_TIMEOUT_SECONDS (1800), GITHUB_REPOSITORY (required).
# Exit codes: 0 green, 1 red or deadline, 2 usage, 3 denied/invalid.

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

TAG="${1:-${RELEASE_TAG:-}}"
if [[ -z "$TAG" ]]; then
  echo "::error::Missing release tag"
  exit 2
fi

REPO="${GITHUB_REPOSITORY:-}"
if [[ -z "$REPO" ]]; then
  echo "::error::GITHUB_REPOSITORY is required"
  exit 2
fi

poll_interval_seconds="${ANNOUNCE_CI_POLL_INTERVAL_SECONDS:-30}"
timeout_seconds="${ANNOUNCE_CI_TIMEOUT_SECONDS:-1800}"
deadline=$(( $(date +%s) + timeout_seconds ))
WORK_BRANCH="${ANNOUNCE_CI_BRANCH:-main}"

resolve_release_commit_sha() {
  if [[ -n "${RELEASE_COMMIT_SHA_OVERRIDE:-}" ]]; then
    printf '%s' "$RELEASE_COMMIT_SHA_OVERRIDE"
    return 0
  fi

  command -v gh >/dev/null 2>&1 || return 1

  local ref_type ref_sha tag_sha
  read -r ref_type ref_sha < <(
    gh api "repos/$REPO/git/ref/tags/$TAG" --jq '.object | [.type, .sha] | @tsv'
  )

  [[ -n "${ref_type:-}" && -n "${ref_sha:-}" ]] || return 1

  if [[ "$ref_type" == "tag" ]]; then
    tag_sha="$ref_sha"
    gh api "repos/$REPO/git/tags/$tag_sha" --jq '.object.sha'
  else
    printf '%s' "$ref_sha"
  fi
}

commit_sha="$(resolve_release_commit_sha)" || {
  echo "::error::Unable to resolve the release commit for tag $TAG"
  exit 1
}

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/sb-announce-ci.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

evaluate_once() {
  local fetch_rc=0
  sb_ci_fetch_runs "$REPO" "$commit_sha" "$TMPD/runs.json" "$TMPD/fetch.err" || fetch_rc=$?
  if [[ "$fetch_rc" -ne 0 ]]; then
    local cls
    cls="$(cat "$TMPD/fetch.err" 2>/dev/null || echo transient)"
    case "$cls" in transient|denied|invalid) ;; *) cls="transient" ;; esac
    printf 'DECISION=%s\nfetch: %s\n' "$cls" "$cls"
    return 0
  fi
  sb_ci_sb_release_requirements "$WORK_BRANCH" >"$TMPD/reqs.tsv"
  : >"$TMPD/jobfiles.tsv"
  local run_id
  run_id="$(jq -r --arg sha "$commit_sha" --arg repo "$REPO" '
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
  sb_ci_decide required "$commit_sha" "$REPO" "" "$TMPD/runs.json" "$TMPD/reqs.tsv" "$TMPD/jobfiles.tsv"
}

green_confirmed=0
while true; do
  output="$(evaluate_once)"
  first="${output%%$'\n'*}"; decision="${first#*=}"; decision="${decision%%=*}"
  diag_lines="$(printf '%s\n' "$output" | tail -n +2)"
  case "$decision" in
    green)
      if [[ "$green_confirmed" -eq 1 ]]; then
        echo "✓ Release commit $commit_sha is fully green for announcement"
        exit 0
      fi
      green_confirmed=1
      continue
      ;;
    red)
      echo "::error::Release CI is red for release commit $commit_sha — a terminal failure will not turn green by waiting:"
      printf '%s\n' "$diag_lines"
      exit 1
      ;;
    denied)
      echo "::error::Unable to verify GitHub Actions status for release tag $TAG (commit $commit_sha) (denied): permission problem — retrying will not help."
      printf '%s\n' "$diag_lines"
      exit 3
      ;;
    invalid)
      echo "::error::GitHub Actions status payload for release tag $TAG is invalid — retrying will not help."
      printf '%s\n' "$diag_lines"
      exit 3
      ;;
    *)
      green_confirmed=0
      if (( $(date +%s) >= deadline )); then
        case "$decision" in
          missing)
            echo "::error::Release announcement timed out waiting for CI workflow runs for tag $TAG — the run never started:"
            printf '%s\n' "$diag_lines"
            ;;
          transient)
            echo "::error::Release announcement timed out waiting for release commit $commit_sha — gh kept timing out (transient):"
            printf '%s\n' "$diag_lines"
            ;;
          pending)
            echo "::error::Release announcement timed out waiting for release commit $commit_sha to become fully green — still queued:"
            printf '%s\n' "$diag_lines"
            ;;
          *)
            echo "::error::Release announcement timed out waiting for release commit $commit_sha to become fully green ($decision):"
            printf '%s\n' "$diag_lines"
            ;;
        esac
        exit 1
      fi
      echo "Waiting for release commit $commit_sha to settle before posting announcement..."
      sleep "$poll_interval_seconds"
      ;;
  esac
done
