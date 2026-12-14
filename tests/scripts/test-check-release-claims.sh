#!/usr/bin/env bash
# scripts/check-release-claims.sh — the README and CHANGELOG must not present a version as
# released (install claims, release links, the version badge) before its GitHub Release is
# published (P1 of the release-process repair plan). While package.json names a version
# that has no published release, README's Current Release block says "pending" and links
# the latest published release instead. The release skill's Step 5b turns that pending
# block into the published form.
set -euo pipefail

# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

SCRIPT="$TL_REPO_ROOT/scripts/check-release-claims.sh"
FIX="$TL_REPO_ROOT/tests/fixtures/release-claims"
SKILL="$TL_REPO_ROOT/skills/silver-create-release/SKILL.md"

check() {  # check <fixture dir> <published list>
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" --root "$1" --published-file "$FIX/$2" 2>&1)" || TL_STATUS=$?
}

echo "[check-release-claims]"

assert_file_exists "checker script exists" "$SCRIPT"

check "$FIX/pending-ok" published.txt
assert_eq "pending version marked pending passes" 0 "$TL_STATUS"
assert_contains "reports OK" "$TL_OUT" "OK"

check "$FIX/pending-stale-links" published.txt
assert_eq "an unpublished version shown as released fails" 1 "$TL_STATUS"
assert_contains "names the unpublished release link" "$TL_OUT" "releases/tag/v0.54.0"
assert_contains "names the Current Release block" "$TL_OUT" "Current Release"

check "$FIX/pending-changelog-claim" published.txt
assert_eq "a changelog install claim for an unpublished tag fails" 1 "$TL_STATUS"
assert_contains "names the changelog claim" "$TL_OUT" "CHANGELOG.md"

check "$FIX/published-ok" published-with-054.txt
assert_eq "a published version shown as released passes" 0 "$TL_STATUS"

check "$FIX/published-still-pending" published-with-054.txt
assert_eq "a published version still marked pending fails" 1 "$TL_STATUS"
assert_contains "asks for the published form" "$TL_OUT" "Release: [v0.54.0]"

check "$FIX/pending-ok" published-with-054.txt
assert_eq "the pending form is wrong once the release exists" 1 "$TL_STATUS"

# scripts/set-readme-release.sh writes both forms; the release skill's Step 5b runs it.
SETTER="$TL_REPO_ROOT/scripts/set-readme-release.sh"
assert_file_exists "README setter exists" "$SETTER"
assert_contains "Step 5b runs the README setter" "$(sed -n '/^## Step 5b/,/^---$/p' "$SKILL")" "scripts/set-readme-release.sh published"

mkdir -p "$TL_TMP/after"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/CHANGELOG.md" "$FIX/pending-ok/README.md" "$TL_TMP/after/"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/after/README.md" published v0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter writes the published form" 0 "$TL_STATUS"
check "$TL_TMP/after" published-with-054.txt
assert_eq "published form passes once v0.54.0 is published" 0 "$TL_STATUS"

mkdir -p "$TL_TMP/back"
cp "$FIX/published-ok/package.json" "$FIX/published-ok/CHANGELOG.md" "$FIX/published-ok/README.md" "$TL_TMP/back/"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/back/README.md" pending 0.54.0 v0.33.0 2>&1)" || TL_STATUS=$?
assert_eq "setter writes the pending form" 0 "$TL_STATUS"
check "$TL_TMP/back" published.txt
assert_eq "pending form passes while only v0.33.0 is published" 0 "$TL_STATUS"
assert_eq "pending form matches the fixture" "$(cat "$FIX/pending-ok/README.md")" "$(cat "$TL_TMP/back/README.md")"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --published-file "$TL_TMP/absent.txt" 2>&1)" || TL_STATUS=$?
assert_eq "an unreadable published list is a usage error" 2 "$TL_STATUS"

tl_results
