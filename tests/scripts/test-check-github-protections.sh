#!/usr/bin/env bash
# scripts/check-github-protections.sh — verifies the repository's effective GitHub rulesets
# protect the release path (S0 of the release-process repair plan): main requires a pull
# request, an up-to-date branch and every always-emitted CI context from GitHub Actions;
# commits stay signed; release tags (v*) cannot be moved or deleted by anyone, and only
# repository admins can create them. Fixtures are JSON arrays of detailed rulesets, the
# shape `gh api repos/<repo>/rulesets/<id>` returns.
set -euo pipefail

# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

SCRIPT="$TL_REPO_ROOT/scripts/check-github-protections.sh"
FIX="$TL_REPO_ROOT/tests/fixtures/github-protections"

run_check() {
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" --rulesets-file "$FIX/$1" 2>&1)" || TL_STATUS=$?
}

echo "[check-github-protections]"

assert_file_exists "checker script exists" "$SCRIPT"

run_check desired.json
assert_eq "desired rulesets pass" 0 "$TL_STATUS"
assert_contains "desired rulesets report OK" "$TL_OUT" "OK"

run_check current.json
assert_eq "today's rulesets fail" 1 "$TL_STATUS"
assert_contains "today: no pull request rule on main" "$TL_OUT" "pull_request"
assert_contains "today: no required checks on main" "$TL_OUT" "required_status_checks"
assert_contains "today: release tags unprotected" "$TL_OUT" "refs/tags/v*"

run_check missing-check.json
assert_eq "a missing required context fails" 1 "$TL_STATUS"
assert_contains "names the missing context" "$TL_OUT" "test-macos"

run_check not-strict.json
assert_eq "checks without an up-to-date branch fail" 1 "$TL_STATUS"
assert_contains "names the strict policy" "$TL_OUT" "strict"

run_check wrong-provider.json
assert_eq "checks from another provider fail" 1 "$TL_STATUS"
assert_contains "names the provider" "$TL_OUT" "GitHub Actions"

run_check tag-bypass.json
assert_eq "a bypass on tag immutability fails" 1 "$TL_STATUS"
assert_contains "names the bypass" "$TL_OUT" "bypass"

run_check tag-evaluate.json
assert_eq "an evaluate-only tag ruleset fails" 1 "$TL_STATUS"

run_check no-signatures.json
assert_eq "dropping signed commits fails" 1 "$TL_STATUS"
assert_contains "names required_signatures" "$TL_OUT" "required_signatures"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --rulesets-file "$FIX/desired.json" --min-approvals 1 2>&1)" || TL_STATUS=$?
assert_eq "an approval floor above the configured count fails" 1 "$TL_STATUS"
assert_contains "names the approval count" "$TL_OUT" "approv"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --rulesets-file "$TL_TMP/absent.json" 2>&1)" || TL_STATUS=$?
assert_eq "an unreadable rulesets file is a usage error" 2 "$TL_STATUS"

tl_results
