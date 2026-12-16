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
# --- review findings F1-F3: CHANGELOG/install scans, prereleases, pinned slug ---
mkdir -p "$TL_TMP/changelog-checkout-unpublished"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/README.md" "$TL_TMP/changelog-checkout-unpublished/"
cp "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/changelog-checkout-unpublished/CHANGELOG.md"
printf '\n- Run `git checkout v0.54.0` to install.\n' >>"$TL_TMP/changelog-checkout-unpublished/CHANGELOG.md"
check "$TL_TMP/changelog-checkout-unpublished" published.txt
assert_eq "changelog git checkout of an unpublished tag fails" 1 "$TL_STATUS"
assert_contains "changelog git checkout failure names CHANGELOG.md" "$TL_OUT" "CHANGELOG.md tells users to install from v0.54.0"
assert_contains "changelog git checkout failure names the tag" "$TL_OUT" "v0.54.0"

mkdir -p "$TL_TMP/changelog-branch-unpublished"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/README.md" "$TL_TMP/changelog-branch-unpublished/"
cp "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/changelog-branch-unpublished/CHANGELOG.md"
printf '\n- Run `git clone --branch v0.54.0 https://github.com/alo-exp/silver-bullet.git` to install.\n' >>"$TL_TMP/changelog-branch-unpublished/CHANGELOG.md"
check "$TL_TMP/changelog-branch-unpublished" published.txt
assert_eq "changelog clone --branch of an unpublished tag fails" 1 "$TL_STATUS"
assert_contains "changelog clone --branch failure names CHANGELOG.md" "$TL_OUT" "CHANGELOG.md tells users to install from v0.54.0"
assert_contains "changelog clone --branch failure names the tag" "$TL_OUT" "v0.54.0"

mkdir -p "$TL_TMP/changelog-clone-b-unpublished"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/README.md" "$TL_TMP/changelog-clone-b-unpublished/"
cp "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/changelog-clone-b-unpublished/CHANGELOG.md"
printf '\n- Run `git clone -b v0.99.0 https://github.com/alo-exp/silver-bullet.git` to install.\n' >>"$TL_TMP/changelog-clone-b-unpublished/CHANGELOG.md"
check "$TL_TMP/changelog-clone-b-unpublished" published.txt
assert_eq "changelog clone -b of an unpublished tag fails" 1 "$TL_STATUS"
assert_contains "changelog clone -b failure names CHANGELOG.md" "$TL_OUT" "CHANGELOG.md tells users to install from v0.99.0"
assert_contains "changelog clone -b failure names the tag" "$TL_OUT" "v0.99.0"

mkdir -p "$TL_TMP/changelog-release-link-unpublished"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/README.md" "$TL_TMP/changelog-release-link-unpublished/"
cp "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/changelog-release-link-unpublished/CHANGELOG.md"
printf '\n- See https://github.com/alo-exp/silver-bullet/releases/tag/v9.9.9 for details.\n' >>"$TL_TMP/changelog-release-link-unpublished/CHANGELOG.md"
check "$TL_TMP/changelog-release-link-unpublished" published.txt
assert_eq "changelog release link to an unpublished tag fails" 1 "$TL_STATUS"
assert_contains "changelog release link failure names CHANGELOG.md" "$TL_OUT" "CHANGELOG.md links releases/tag/v9.9.9"
assert_contains "changelog release link failure names the link" "$TL_OUT" "releases/tag/v9.9.9"

mkdir -p "$TL_TMP/changelog-checkout-published"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/README.md" "$TL_TMP/changelog-checkout-published/"
cp "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/changelog-checkout-published/CHANGELOG.md"
printf '\n- Run `git checkout v0.33.0` to install.\n' >>"$TL_TMP/changelog-checkout-published/CHANGELOG.md"
check "$TL_TMP/changelog-checkout-published" published.txt
assert_eq "changelog git checkout of a published tag passes" 0 "$TL_STATUS"
assert_contains "changelog git checkout of a published tag reports OK" "$TL_OUT" "OK"

mkdir -p "$TL_TMP/readme-checkout-unpublished"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/readme-checkout-unpublished/"
cp "$FIX/pending-ok/README.md" "$TL_TMP/readme-checkout-unpublished/README.md"
printf '\nInstall with `git checkout v0.54.0`.\n' >>"$TL_TMP/readme-checkout-unpublished/README.md"
check "$TL_TMP/readme-checkout-unpublished" published.txt
assert_eq "readme git checkout of an unpublished tag fails" 1 "$TL_STATUS"
assert_contains "readme git checkout failure names README.md" "$TL_OUT" "README.md tells users to install from v0.54.0"
assert_contains "readme git checkout failure names the tag" "$TL_OUT" "v0.54.0"

check "$FIX/pending-ok" published-with-prerelease.txt
assert_eq "a prerelease newer than the latest stable does not become the latest" 0 "$TL_STATUS"
assert_contains "a newer prerelease still reports OK for the stable latest" "$TL_OUT" "OK"

check "$FIX/pending-ok" published-prerelease-only.txt
assert_eq "only prereleases published reports no latest published release" 1 "$TL_STATUS"
assert_contains "only prereleases published names the missing latest" "$TL_OUT" "no published release found to name as the latest"

mkdir -p "$TL_TMP/pending-fork"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/pending-fork/"
cp "$FIX/pending-ok/README.md" "$TL_TMP/pending-fork/README.md"
tl_sed_i 's|https://github.com/alo-exp/silver-bullet|https://github.com/someone-else/fork|g' "$TL_TMP/pending-fork/README.md"
check "$TL_TMP/pending-fork" published.txt
assert_eq "a release link to another repository fails" 1 "$TL_STATUS"
assert_contains "another repository link is reported" "$TL_OUT" "links another repository's release"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --published-file "$FIX/published.txt" --slug someone-else/fork 2>&1)" || TL_STATUS=$?
assert_eq "checker: --slug with a non-matching slug fails" 1 "$TL_STATUS"
assert_contains "checker: --slug non-matching is reported as another repository" "$TL_OUT" "links another repository's release"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --published-file "$FIX/published.txt" --slug alo-exp/silver-bullet 2>&1)" || TL_STATUS=$?
assert_eq "checker: --slug matching the release links passes" 0 "$TL_STATUS"
assert_contains "checker: --slug matching reports OK" "$TL_OUT" "OK"

mkdir -p "$TL_TMP/no-repository"
cp "$FIX/pending-ok/README.md" "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/no-repository/"
printf '{"version":"0.54.0"}\n' >"$TL_TMP/no-repository/package.json"
TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$TL_TMP/no-repository" --published-file "$FIX/published.txt" 2>&1)" || TL_STATUS=$?
assert_eq "checker: missing repository without --slug exits 2" 2 "$TL_STATUS"
assert_contains "checker: missing repository without --slug is reported" "$TL_OUT" "ERROR: cannot determine OWNER/REPO: pass --slug"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$TL_TMP/no-repository" --published-file "$FIX/published.txt" --slug alo-exp/silver-bullet 2>&1)" || TL_STATUS=$?
assert_eq "checker: --slug supplies the slug when repository is missing" 0 "$TL_STATUS"

mkdir -p "$TL_TMP/repo-string"
cp "$FIX/pending-ok/README.md" "$FIX/pending-ok/CHANGELOG.md" "$TL_TMP/repo-string/"
printf '{"version":"0.54.0","repository":"https://github.com/alo-exp/silver-bullet.git"}\n' >"$TL_TMP/repo-string/package.json"
check "$TL_TMP/repo-string" published.txt
assert_eq "checker: slug derives from a string repository" 0 "$TL_STATUS"

check "$FIX/pending-ok" published.txt
assert_eq "checker: slug derives from an object repository url" 0 "$TL_STATUS"

# scripts/set-readme-release.sh writes both forms; the release skill's Step 5b runs it.
SETTER="$TL_REPO_ROOT/scripts/set-readme-release.sh"
assert_file_exists "README setter exists" "$SETTER"
assert_contains "Step 5b runs the README setter" "$(sed -n '/^## Step 5b/,/^---$/p' "$SKILL")" "scripts/set-readme-release.sh published"

mkdir -p "$TL_TMP/after"
cp "$FIX/pending-ok/package.json" "$FIX/pending-ok/CHANGELOG.md" "$FIX/pending-ok/README.md" "$TL_TMP/after/"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/after/README.md" published v0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter writes the published form" 0 "$TL_STATUS"
assert_not_contains "setter: published write prints no pending note" "$TL_OUT" "was not checked against GitHub Releases"
check "$TL_TMP/after" published-with-054.txt
assert_eq "published form passes once v0.54.0 is published" 0 "$TL_STATUS"

mkdir -p "$TL_TMP/back"
cp "$FIX/published-ok/package.json" "$FIX/published-ok/CHANGELOG.md" "$FIX/published-ok/README.md" "$TL_TMP/back/"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/back/README.md" pending 0.54.0 v0.33.0 2>&1)" || TL_STATUS=$?
assert_eq "setter writes the pending form" 0 "$TL_STATUS"
assert_eq "setter: pending write notes the unverified latest on stderr" "NOTE: v0.33.0 was not checked against GitHub Releases; run scripts/check-release-claims.sh next." "$TL_OUT"
check "$TL_TMP/back" published.txt
assert_eq "pending form passes while only v0.33.0 is published" 0 "$TL_STATUS"
assert_eq "pending form matches the fixture" "$(cat "$FIX/pending-ok/README.md")" "$(cat "$TL_TMP/back/README.md")"
mkdir -p "$TL_TMP/note-normalised"
cp "$FIX/published-ok/README.md" "$TL_TMP/note-normalised/README.md"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/note-normalised/README.md" pending 0.54.0 0.33.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: pending note normalises the latest tag" "NOTE: v0.33.0 was not checked against GitHub Releases; run scripts/check-release-claims.sh next." "$TL_OUT"
assert_eq "setter: pending note write exits 0" 0 "$TL_STATUS"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --published-file "$TL_TMP/absent.txt" 2>&1)" || TL_STATUS=$?
assert_eq "an unreadable published list is a usage error" 2 "$TL_STATUS"

# --- check-release-claims.sh usage errors -----------------------------------
for opt in --root --repo --published-file --slug; do
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" "$opt" 2>&1)" || TL_STATUS=$?
  assert_eq "checker: $opt without a value exits 2" 2 "$TL_STATUS"
  assert_contains "checker: $opt without a value is reported" "$TL_OUT" "ERROR: $opt requires a value"
done

for opt in --help -h; do
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" "$opt" 2>&1)" || TL_STATUS=$?
  assert_eq "checker: $opt exits 0" 0 "$TL_STATUS"
  assert_contains "checker: $opt prints the usage header" "$TL_OUT" "check-release-claims.sh [--root DIR] (--repo OWNER/REPO | --published-file FILE) [--slug OWNER/REPO]"
  assert_contains "checker: $opt documents the exit codes" "$TL_OUT" "Exit 0 = consistent, 1 = a false or"
done

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --help 2>&1)" || TL_STATUS=$?
assert_eq "checker: --help with --slug documentation exits 0" 0 "$TL_STATUS"
assert_contains "checker: --help documents --slug" "$TL_OUT" "--slug OWNER/REPO"
for arg in --bogus frobnicate; do
  TL_STATUS=0
  TL_OUT="$(bash "$SCRIPT" "$arg" 2>&1)" || TL_STATUS=$?
  assert_eq "checker: unknown argument $arg exits 2" 2 "$TL_STATUS"
  assert_contains "checker: unknown argument $arg is reported" "$TL_OUT" "ERROR: unknown argument: $arg"
done

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" 2>&1)" || TL_STATUS=$?
assert_eq "checker: neither --repo nor --published-file exits 2" 2 "$TL_STATUS"
assert_contains "checker: neither source is reported" "$TL_OUT" "ERROR: pass exactly one of --repo or --published-file"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --repo alo-exp/silver-bullet --published-file "$FIX/published.txt" 2>&1)" || TL_STATUS=$?
assert_eq "checker: both --repo and --published-file exits 2" 2 "$TL_STATUS"
assert_contains "checker: both sources are reported" "$TL_OUT" "ERROR: pass exactly one of --repo or --published-file"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$TL_TMP/no-such-root" --published-file "$FIX/published.txt" 2>&1)" || TL_STATUS=$?
assert_eq "checker: an unreadable root file exits 2" 2 "$TL_STATUS"
assert_contains "checker: an unreadable root file is reported" "$TL_OUT" "ERROR: cannot read $TL_TMP/no-such-root/package.json"

TL_STATUS=0
TL_OUT="$(env PATH="$(tl_path_without gh)" bash "$SCRIPT" --root "$FIX/pending-ok" --repo alo-exp/silver-bullet 2>&1)" || TL_STATUS=$?
assert_eq "checker: --repo without gh exits 2" 2 "$TL_STATUS"
assert_contains "checker: --repo without gh is reported" "$TL_OUT" "ERROR: gh is required for --repo"

: >"$TL_TMP/gh.calls"
tl_stub gh '
  printf "%s\n" "$*" >>"'"$TL_TMP"'/gh.calls"
  case "$2" in
    *page=1) printf "v0.32.4\n" ;;
    *page=2) printf "v0.33.0\n" ;;
  esac
'
TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --repo alo-exp/silver-bullet 2>&1)" || TL_STATUS=$?
assert_eq "checker: --repo lists releases through gh and passes" 0 "$TL_STATUS"
assert_contains "checker: --repo reports OK" "$TL_OUT" "OK: README.md and CHANGELOG.md present v0.54.0 as pending."
assert_contains "checker: gh is asked for page 1 of the repo releases" "$(cat "$TL_TMP/gh.calls")" "api repos/alo-exp/silver-bullet/releases?per_page=100&page=1 --jq"
assert_contains "checker: gh is asked for page 2 of the repo releases" "$(cat "$TL_TMP/gh.calls")" "api repos/alo-exp/silver-bullet/releases?per_page=100&page=2 --jq"
assert_contains "checker: gh paging stops on an empty page" "$(cat "$TL_TMP/gh.calls")" "api repos/alo-exp/silver-bullet/releases?per_page=100&page=3 --jq"
assert_contains "checker: gh jq filter excludes drafts and prereleases" "$(cat "$TL_TMP/gh.calls")" ".[] | select((.draft or .prerelease) | not) | .tag_name"

TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --repo alo-exp/silver-bullet --slug someone-else/fork 2>&1)" || TL_STATUS=$?
assert_eq "checker: --slug overrides the --repo slug for link pinning" 1 "$TL_STATUS"
assert_contains "checker: --slug override reports another repository" "$TL_OUT" "links another repository's release"
tl_stub gh 'printf "%s\n" "$*" >>"'"$TL_TMP"'/gh.calls"; echo "gh: boom" >&2; exit 1'
TL_STATUS=0
TL_OUT="$(bash "$SCRIPT" --root "$FIX/pending-ok" --repo alo-exp/silver-bullet 2>&1)" || TL_STATUS=$?
assert_eq "checker: a failing gh exits 2" 2 "$TL_STATUS"
assert_contains "checker: a failing gh is reported" "$TL_OUT" "ERROR: cannot list releases for alo-exp/silver-bullet"
rm -f "$TL_BIN/gh"

# --- set-readme-release.sh usage errors -------------------------------------
for opt in --readme --repo-url; do
  TL_STATUS=0
  TL_OUT="$(bash "$SETTER" "$opt" 2>&1)" || TL_STATUS=$?
  assert_eq "setter: $opt without a value exits 2" 2 "$TL_STATUS"
  assert_contains "setter: $opt without a value is reported" "$TL_OUT" "ERROR: $opt requires a value"
done

for opt in --help -h; do
  TL_STATUS=0
  TL_OUT="$(bash "$SETTER" "$opt" 2>&1)" || TL_STATUS=$?
  assert_eq "setter: $opt exits 0" 0 "$TL_STATUS"
  assert_contains "setter: $opt prints the usage header" "$TL_OUT" "set-readme-release.sh [--readme FILE] [--repo-url URL] published <version>"
  assert_contains "setter: $opt prints the pending form" "$TL_OUT" "pending <version> <latest published>"
done

mkdir -p "$TL_TMP/repo-url"
cp "$FIX/pending-ok/README.md" "$TL_TMP/repo-url/README.md"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/repo-url/README.md" --repo-url "https://example.test/alo-exp/silver-bullet/" published 0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: --repo-url writes the published form" 0 "$TL_STATUS"
assert_contains "setter: --repo-url badge links the given repo" "$(cat "$TL_TMP/repo-url/README.md")" "version-v0.54.0-blue)](https://example.test/alo-exp/silver-bullet/releases/tag/v0.54.0)"
assert_contains "setter: --repo-url release line links the given repo" "$(cat "$TL_TMP/repo-url/README.md")" "- Release: [v0.54.0](https://example.test/alo-exp/silver-bullet/releases/tag/v0.54.0)"
assert_not_contains "setter: --repo-url trailing slash is trimmed" "$(cat "$TL_TMP/repo-url/README.md")" "silver-bullet//releases"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" published 2>&1)" || TL_STATUS=$?
assert_eq "setter: published without a version exits 2" 2 "$TL_STATUS"
assert_contains "setter: published without a version is reported" "$TL_OUT" "usage: $SETTER published <version>"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" published not-a-version 2>&1)" || TL_STATUS=$?
assert_eq "setter: published with a bad version exits 2" 2 "$TL_STATUS"
assert_contains "setter: published with a bad version is reported" "$TL_OUT" "usage: $SETTER published <version>"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" pending 0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: pending without the latest published version exits 2" 2 "$TL_STATUS"
assert_contains "setter: pending without the latest published version is reported" "$TL_OUT" "usage: $SETTER pending <version> <latest published>"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" pending 0.54.0 not-a-version 2>&1)" || TL_STATUS=$?
assert_eq "setter: pending with a bad latest version exits 2" 2 "$TL_STATUS"
assert_contains "setter: pending with a bad latest version is reported" "$TL_OUT" "usage: $SETTER pending <version> <latest published>"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" 2>&1)" || TL_STATUS=$?
assert_eq "setter: no mode exits 2" 2 "$TL_STATUS"
assert_contains "setter: no mode is reported" "$TL_OUT" "usage: $SETTER [--readme FILE] published <version> | pending <version> <latest published>"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" frobnicate v0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: an unknown mode exits 2" 2 "$TL_STATUS"
assert_contains "setter: an unknown mode is reported" "$TL_OUT" "usage: $SETTER [--readme FILE] published <version> | pending <version> <latest published>"

TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/no-such-readme.md" published v0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: a missing README exits 2" 2 "$TL_STATUS"
assert_contains "setter: a missing README is reported" "$TL_OUT" "ERROR: $TL_TMP/no-such-readme.md is not a regular file"

mkdir -p "$TL_TMP/readme-dir"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/readme-dir" published v0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: a directory README exits 2" 2 "$TL_STATUS"
assert_contains "setter: a directory README is reported" "$TL_OUT" "ERROR: $TL_TMP/readme-dir is not a regular file"

ln -s "$FIX/pending-ok/README.md" "$TL_TMP/readme-link.md"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/readme-link.md" pending 0.54.0 v0.33.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: a symlinked README exits 2" 2 "$TL_STATUS"
assert_contains "setter: a symlinked README is reported" "$TL_OUT" "ERROR: $TL_TMP/readme-link.md is not a regular file"
assert_eq "setter: a symlinked README target is untouched" "$(cat "$FIX/pending-ok/README.md")" "$(cat "$TL_TMP/readme-link.md")"

mkdir -p "$TL_TMP/no-badge" "$TL_TMP/no-release-line"
grep -v 'img.shields.io/badge/version-' "$FIX/pending-ok/README.md" >"$TL_TMP/no-badge/README.md"
before="$(cat "$TL_TMP/no-badge/README.md")"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/no-badge/README.md" published v0.54.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: a README without a badge exits 1" 1 "$TL_STATUS"
assert_contains "setter: a README without a badge is reported" "$TL_OUT" "has no version badge or Current Release \"- Release:\" line"
assert_eq "setter: a README without a badge is unchanged" "$before" "$(cat "$TL_TMP/no-badge/README.md")"

grep -v '^- Release: ' "$FIX/pending-ok/README.md" >"$TL_TMP/no-release-line/README.md"
before="$(cat "$TL_TMP/no-release-line/README.md")"
TL_STATUS=0
TL_OUT="$(bash "$SETTER" --readme "$TL_TMP/no-release-line/README.md" pending 0.54.0 v0.33.0 2>&1)" || TL_STATUS=$?
assert_eq "setter: a README without a Release line exits 1" 1 "$TL_STATUS"
assert_contains "setter: a README without a Release line is reported" "$TL_OUT" "has no version badge or Current Release \"- Release:\" line"
assert_eq "setter: a README without a Release line is unchanged" "$before" "$(cat "$TL_TMP/no-release-line/README.md")"

tl_results
