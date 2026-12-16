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

# ---- usage errors, --help and the --repo path -------------------------------
# usage() prints script header lines 4-16 to stderr; run_script merges stderr
# into TL_OUT, as the file-based cases above already do.

run_script() {
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" "$@" 2>&1)" || TL_STATUS=$?
}

run_script --help
assert_eq "--help exits 0" 0 "$TL_STATUS"
assert_contains "--help prints usage" "$TL_OUT" "check-github-protections.sh [--repo"
assert_contains "--help states exit codes" "$TL_OUT" "Exit 0 = protected, 1 = a protection is missing, 2 = usage or read error."

run_script -h
assert_eq "-h exits 0" 0 "$TL_STATUS"
assert_contains "-h prints usage" "$TL_OUT" "check-github-protections.sh [--repo"

run_script --repo
assert_eq "a flag without a value is a usage error" 2 "$TL_STATUS"
assert_contains "missing value names the flag" "$TL_OUT" "ERROR: --repo requires a value"

run_script --min-approvals
assert_eq "--min-approvals without a value is a usage error" 2 "$TL_STATUS"
assert_contains "--min-approvals missing value message" "$TL_OUT" "ERROR: --min-approvals requires a value"

run_script --bogus
assert_eq "an unknown argument is a usage error" 2 "$TL_STATUS"
assert_contains "unknown argument message" "$TL_OUT" "ERROR: unknown argument: --bogus"
assert_contains "unknown argument prints usage" "$TL_OUT" "check-github-protections.sh [--repo"

run_script --rulesets-file "$FIX/desired.json" --min-approvals fractional
assert_eq "a non-numeric --min-approvals is a usage error" 2 "$TL_STATUS"
assert_contains "non-numeric --min-approvals message" "$TL_OUT" "ERROR: --min-approvals must be a whole number"

run_script
assert_eq "neither --repo nor --rulesets-file is a usage error" 2 "$TL_STATUS"
assert_contains "neither source message" "$TL_OUT" "ERROR: pass exactly one of --repo or --rulesets-file"

run_script --repo owner/repo --rulesets-file "$FIX/desired.json"
assert_eq "both --repo and --rulesets-file is a usage error" 2 "$TL_STATUS"
assert_contains "both sources message" "$TL_OUT" "ERROR: pass exactly one of --repo or --rulesets-file"

TL_STATUS=0
TL_OUT="$(PATH="$(tl_path_without jq)" bash "$SCRIPT" --rulesets-file "$FIX/desired.json" 2>&1)" || TL_STATUS=$?
assert_eq "missing jq is a usage error" 2 "$TL_STATUS"
assert_contains "missing jq message" "$TL_OUT" "ERROR: jq is required"

# A rulesets file that is valid JSON but not an array is rejected before the
# protection checks run.
printf '{"rulesets": []}\n' >"$TL_TMP/not-an-array.json"
run_script --rulesets-file "$TL_TMP/not-an-array.json"
assert_eq "a non-array rulesets file is a usage error" 2 "$TL_STATUS"
assert_contains "non-array message" "$TL_OUT" "ERROR: rulesets are not a JSON array"

# --repo path, with gh stubbed. The desired fixture's three entries without an
# id get synthetic ids, so the stub list call and the per-id detail calls both
# return detailed rulesets drawn from desired.json.
jq -c 'to_entries | map(.value + (if (.value | has("id")) then {} else {id: (910000 + .key)} end))' \
  "$FIX/desired.json" >"$TL_TMP/with-ids.json"
export CHECK_GH_FIXTURE="$TL_TMP/with-ids.json"
export CHECK_GH_LOG="$TL_TMP/gh.log"
tl_stub gh '
printf "%s\n" "$*" >>"$CHECK_GH_LOG"
case "$*" in
  *"api repos/owner/repo/rulesets?includes_parents=true&per_page=100"*)
    jq -r ".[].id" "$CHECK_GH_FIXTURE" ;;
  *"api repos/owner/repo/rulesets/"*)
    id="${2##*/}"
    id="${id%%\\?*}"
    jq -c --argjson id "$id" "map(select(.id == \$id)) | .[0]" "$CHECK_GH_FIXTURE" ;;
  *)
    echo "unexpected gh args: $*" >&2
    exit 1 ;;
esac
'
: >"$CHECK_GH_LOG"
run_script --repo owner/repo
assert_eq "--repo with the desired rulesets passes" 0 "$TL_STATUS"
assert_contains "--repo desired rulesets report OK" "$TL_OUT" "OK"
assert_contains "gh listed the rulesets" "$(cat "$CHECK_GH_LOG")" "api repos/owner/repo/rulesets?includes_parents=true&per_page=100 --jq .[].id"
assert_contains "gh fetched a ruleset by id" "$(cat "$CHECK_GH_LOG")" "api repos/owner/repo/rulesets/24883105"

tl_stub gh 'echo "gh list failed" >&2; exit 1'
run_script --repo owner/repo
assert_eq "a failing ruleset list is a usage error" 2 "$TL_STATUS"
assert_contains "list failure message" "$TL_OUT" "ERROR: cannot list rulesets for owner/repo"

tl_stub gh '
case "$*" in
  *"?includes_parents=true"*) jq -r ".[].id" "$CHECK_GH_FIXTURE" ;;
  *) echo "gh detail failed" >&2; exit 1 ;;
esac
'
run_script --repo owner/repo
assert_eq "a failing ruleset detail fetch is a usage error" 2 "$TL_STATUS"
assert_contains "detail failure names the ruleset" "$TL_OUT" "ERROR: cannot read ruleset 24883105"

rm -f "$TL_BIN/gh"
TL_STATUS=0
TL_OUT="$(PATH="$(tl_path_without gh)" bash "$SCRIPT" --repo owner/repo 2>&1)" || TL_STATUS=$?
assert_eq "missing gh is a usage error" 2 "$TL_STATUS"
assert_contains "missing gh message" "$TL_OUT" "ERROR: gh is required for --repo"

tl_results
