#!/usr/bin/env bash
# shellcheck shell=bash
# Silver Bullet — GitHub Actions sandbox overrides and the fail-closed stub.
#
# The fetching and deciding now live in hooks/lib/ci-decision.sh (sb_ci_fetch_runs,
# sb_ci_fetch_jobs, sb_ci_decide). What remains here:
#   - sb_github_overrides_allowed: the GH_*_OVERRIDE test switches are honoured ONLY
#     inside a throw-away sandbox (R1-36).
#   - sb_github_run_list_json: a fail-closed compatibility stub. Nothing in-tree calls
#     it any more; it returns 1 so any missed caller treats CI as unverifiable instead
#     of guessing. hook-bootstrap.sh gives it the same treatment when this file is
#     absent entirely.
#
# An override replaces the FETCHED JSON (see ci-decision.sh), never the decision.

_sb_gh_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -f sb_runtime_in_test_sandbox >/dev/null 2>&1 && [[ -f "$_sb_gh_lib_dir/cert-bypass.sh" ]]; then
  # shellcheck source=cert-bypass.sh
  source "$_sb_gh_lib_dir/cert-bypass.sh"
fi

# The GH_*_OVERRIDE switches replace fetched CI data for the test suites. They are honoured
# only in a throw-away sandbox (R1-36); the _CMD form runs a shell command and is never taken
# from a real home.
sb_github_overrides_allowed() {
  declare -f sb_runtime_in_test_sandbox >/dev/null 2>&1 && sb_runtime_in_test_sandbox
}

# Compatibility stub: the run list is fetched by sb_ci_fetch_runs now. Returning 1 keeps
# any stale caller fail-closed ("cannot verify") instead of silently wrong.
sb_github_run_list_json() {
  return 1
}

# The fetchers and the evaluator live in ci-decision.sh; callers that source only this file
# get them too, so sb_ci_fetch_runs is never an undefined command (rc 127).
if ! declare -f sb_ci_fetch_runs >/dev/null 2>&1 && [[ -f "$_sb_gh_lib_dir/ci-decision.sh" ]]; then
  # shellcheck source=ci-decision.sh
  source "$_sb_gh_lib_dir/ci-decision.sh"
fi
