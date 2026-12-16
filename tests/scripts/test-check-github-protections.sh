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
  *"api repos/owner/repo --jq .default_branch"*)
    printf "main\n" ;;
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
assert_contains "gh read the default branch" "$(cat "$CHECK_GH_LOG")" "api repos/owner/repo --jq .default_branch"
assert_contains "gh listed the rulesets" "$(cat "$CHECK_GH_LOG")" "api repos/owner/repo/rulesets?includes_parents=true&per_page=100 --jq .[].id"
assert_contains "gh fetched a ruleset by id" "$(cat "$CHECK_GH_LOG")" "api repos/owner/repo/rulesets/24883105"

tl_stub gh '
case "$*" in
  *"api repos/owner/repo --jq .default_branch"*) printf "main\n" ;;
  *"?includes_parents=true"*) echo "gh list failed" >&2; exit 1 ;;
  *) echo "unexpected gh args: $*" >&2; exit 1 ;;
esac
'
run_script --repo owner/repo
assert_eq "a failing ruleset list is a usage error" 2 "$TL_STATUS"
assert_contains "list failure message" "$TL_OUT" "ERROR: cannot list rulesets for owner/repo"

tl_stub gh '
case "$*" in
  *"api repos/owner/repo --jq .default_branch"*) printf "main\n" ;;
  *"?includes_parents=true"*) jq -r ".[].id" "$CHECK_GH_FIXTURE" ;;
  *) echo "gh detail failed" >&2; exit 1 ;;
esac
'
run_script --repo owner/repo
assert_eq "a failing ruleset detail fetch is a usage error" 2 "$TL_STATUS"
assert_contains "detail failure names the ruleset" "$TL_OUT" "ERROR: cannot read ruleset 24883105"

tl_stub gh '
case "$*" in
  *"api repos/owner/repo --jq .default_branch"*) echo "gh default branch failed" >&2; exit 1 ;;
  *) echo "unexpected gh args: $*" >&2; exit 1 ;;
esac
'
run_script --repo owner/repo
assert_eq "a failing default-branch read is a usage error" 2 "$TL_STATUS"
assert_contains "default-branch failure message" "$TL_OUT" "ERROR: cannot read the default branch of owner/repo"

rm -f "$TL_BIN/gh"
TL_STATUS=0
TL_OUT="$(PATH="$(tl_path_without gh)" bash "$SCRIPT" --repo owner/repo 2>&1)" || TL_STATUS=$?
assert_eq "missing gh is a usage error" 2 "$TL_STATUS"
assert_contains "missing gh message" "$TL_OUT" "ERROR: gh is required for --repo"

# ---- review findings F1-F5, F7 (RED: pin the gaps before fixing) -------------
# Each bad case is a small jq mutation of desired.json written to $TL_TMP.

run_mut() {
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" --rulesets-file "$TL_TMP/$1" 2>&1)" || TL_STATUS=$?
}

# F1: exclude is ignored. A ruleset whose ref_name.exclude carves out the
# protected ref must not count.
jq '.[] |= if .name == "Main: pull request and required checks" then .conditions.ref_name.exclude = ["refs/heads/main"] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f1-main-exclude.json"
run_mut f1-main-exclude.json
assert_eq "F1: main ruleset excluding refs/heads/main fails" 1 "$TL_STATUS"
assert_contains "F1: names the excluding main ruleset" "$TL_OUT" 'main: ruleset "Main: pull request and required checks" excludes the default branch'

jq '.[] |= if .name == "Main: pull request and required checks" then .conditions.ref_name.exclude = ["~DEFAULT_BRANCH"] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f1-main-exclude-default.json"
run_mut f1-main-exclude-default.json
assert_eq "F1: main ruleset excluding ~DEFAULT_BRANCH fails" 1 "$TL_STATUS"
assert_contains "F1: names the ~DEFAULT_BRANCH-excluding ruleset" "$TL_OUT" 'main: ruleset "Main: pull request and required checks" excludes the default branch'

jq '.[] |= if .name == "Release tags: immutable" then .conditions.ref_name.exclude = ["refs/tags/v0.54.0"] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f1-tag-exclude.json"
run_mut f1-tag-exclude.json
assert_eq "F1: tag immutability ruleset with an exclude fails" 1 "$TL_STATUS"
assert_contains "F1: names the excluding tag ruleset" "$TL_OUT" 'tags: ruleset "Release tags: immutable" excludes refs (refs/tags/v0.54.0); release-tag rulesets must not exclude any ref'

jq '.[] |= if .name == "Release tags: immutable" then .conditions.ref_name.include = ["~ALL"] | .conditions.ref_name.exclude = ["refs/tags/v*"] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f1-tag-all-exclude.json"
run_mut f1-tag-all-exclude.json
assert_eq "F1: ~ALL tag ruleset excluding refs/tags/v* fails" 1 "$TL_STATUS"
assert_contains "F1: names the ~ALL-and-exclude tag ruleset" "$TL_OUT" 'tags: ruleset "Release tags: immutable" excludes refs (refs/tags/v*); release-tag rulesets must not exclude any ref'

# F2: bypass actors are ignored for pull_request and required_status_checks.
jq '.[] |= if .name == "Main: pull request and required checks" then .bypass_actors = [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f2-main-bypass.json"
run_mut f2-main-bypass.json
assert_eq "F2: bypassable main ruleset fails" 1 "$TL_STATUS"
assert_contains "F2: names the pull_request bypass" "$TL_OUT" "main: pull_request rule has bypass actors (no one may skip it)"
assert_contains "F2: names the required_status_checks bypass" "$TL_OUT" "main: required_status_checks rule has bypass actors (no one may skip it)"

jq '
  (map(select(.name == "Main: pull request and required checks"))[0]) as $main
  | ($main | .name = "Main: PR only" | .rules = [.rules[] | select(.type == "pull_request")]) as $pronly
  | ($main | .name = "Main: checks (bypassable)" | .bypass_actors = [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}] | .rules = [.rules[] | select(.type == "required_status_checks")]) as $checks
  | map(select(.name != "Main: pull request and required checks")) + [$pronly, $checks]
' "$FIX/desired.json" >"$TL_TMP/f2-split.json"
run_mut f2-split.json
assert_eq "F2: split form with bypassable checks fails" 1 "$TL_STATUS"
assert_contains "F2 split: names the required_status_checks bypass" "$TL_OUT" "main: required_status_checks rule has bypass actors (no one may skip it)"

# F3: strictness is checked across all rules at once. A context only in a
# non-strict rule must fail even when another rule is strict.
jq '
  (map(select(.name == "Main: pull request and required checks"))[0]) as $main
  | ($main | .name = "Main: all checks non-strict" | .rules = [.rules[] | if .type == "required_status_checks" then .parameters.strict_required_status_checks_policy = false else . end]) as $nonstrict
  | ($main | .name = "Main: strict validate only" | .rules = [.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks = [.parameters.required_status_checks[] | select(.context == "validate")]]) as $strict
  | map(select(.name != "Main: pull request and required checks")) + [$nonstrict, $strict]
' "$FIX/desired.json" >"$TL_TMP/f3-strict-split.json"
run_mut f3-strict-split.json
assert_eq "F3: contexts outside the strict rule fail" 1 "$TL_STATUS"
assert_contains "F3: names test (claude) as non-strict" "$TL_OUT" "main: required check test (claude) is not in a strict rule (branch must be up to date before merging)"
assert_contains "F3: names test (codex) as non-strict" "$TL_OUT" "main: required check test (codex) is not in a strict rule (branch must be up to date before merging)"
assert_contains "F3: names test-macos as non-strict" "$TL_OUT" "main: required check test-macos is not in a strict rule (branch must be up to date before merging)"
assert_contains "F3: names coverage as non-strict" "$TL_OUT" "main: required check coverage is not in a strict rule (branch must be up to date before merging)"
assert_contains "F3: names gitleaks as non-strict" "$TL_OUT" "main: required check gitleaks is not in a strict rule (branch must be up to date before merging)"

# F4: tag creation restriction must be limited to repository admins.
jq '.[] |= if .name == "Release tags: creation by admins only" then .bypass_actors = [{"actor_id": 999, "actor_type": "RepositoryRole", "bypass_mode": "always"}] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f4-actor999.json"
run_mut f4-actor999.json
assert_eq "F4: non-admin creation actor fails" 1 "$TL_STATUS"
assert_contains "F4: names the creation restriction" "$TL_OUT" 'tags: refs/tags/v* creation must be limited to repository admins (bypass actors: [{"actor_id":999,"actor_type":"RepositoryRole","bypass_mode":"always"}])'

jq '.[] |= if .name == "Release tags: creation by admins only" then .bypass_actors = [] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f4-empty.json"
run_mut f4-empty.json
assert_eq "F4: empty creation bypass list fails" 1 "$TL_STATUS"
assert_contains "F4: empty bypass list is named" "$TL_OUT" "tags: refs/tags/v* creation must be limited to repository admins (bypass actors: [])"

jq '.[] |= if .name == "Release tags: creation by admins only" then .bypass_actors = [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}, {"actor_id": 999, "actor_type": "RepositoryRole", "bypass_mode": "always"}] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f4-admin-plus.json"
run_mut f4-admin-plus.json
assert_eq "F4: admin plus another actor fails" 1 "$TL_STATUS"
assert_contains "F4: extra creation actor is named" "$TL_OUT" "tags: refs/tags/v* creation must be limited to repository admins"

# F5: an explicit refs/heads/<default> include must be recognised.
jq '.[] |= if .name == "Main: pull request and required checks" then .conditions.ref_name.include = ["refs/heads/main"] else . end' \
  "$FIX/desired.json" >"$TL_TMP/f5-explicit.json"
run_mut f5-explicit.json
assert_eq "F5: explicit refs/heads/main include passes" 0 "$TL_STATUS"
assert_contains "F5: explicit include reports OK" "$TL_OUT" "OK"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --rulesets-file "$TL_TMP/f5-explicit.json" --default-branch trunk 2>&1)" || TL_STATUS=$?
assert_eq "F5: explicit main include fails when the default branch is trunk" 1 "$TL_STATUS"
assert_contains "F5: trunk mismatch names the pull request rule" "$TL_OUT" "pull_request"

run_script --default-branch
assert_eq "F5: --default-branch without a value is a usage error" 2 "$TL_STATUS"
assert_contains "F5: --default-branch missing value message" "$TL_OUT" "ERROR: --default-branch requires a value"

# F7: a missing bypass_actors key means the token cannot administer rulesets;
# it must not read as "no bypass".
jq '.[] |= if .name == "Main: pull request and required checks" then del(.bypass_actors) else . end' \
  "$FIX/desired.json" >"$TL_TMP/f7-missing-bypass.json"
run_mut f7-missing-bypass.json
assert_eq "F7: a ruleset missing bypass_actors is a read error" 2 "$TL_STATUS"
assert_contains "F7: names the ruleset and the admin requirement" "$TL_OUT" 'ERROR: ruleset "Main: pull request and required checks" has no bypass_actors field; the token needs admin access to read rulesets'


tl_results
