#!/usr/bin/env bash
# Write README.md's release state: the version badge and the Current Release "- Release:" line.
#
#   set-readme-release.sh [--readme FILE] [--repo-url URL] published <version>
#   set-readme-release.sh [--readme FILE] [--repo-url URL] pending <version> <latest published>
#
# published: badge "version-vX.Y.Z-blue" linking the release; "- Release: [vX.Y.Z](URL/releases/tag/vX.Y.Z)".
# pending:   badge "version-vX.Y.Z_pending-orange" linking CHANGELOG.md;
#            "- Release: pending. Latest published release: [vL](URL/releases/tag/vL)".
# Versions may be given with or without the leading v. A pending write prints a NOTE to stderr
# that the latest version was not checked against GitHub Releases. scripts/check-release-claims.sh
# checks the result against the published GitHub Releases.
set -euo pipefail

README="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/README.md"
REPO_URL="https://github.com/alo-exp/silver-bullet"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --readme|--repo-url) [[ $# -ge 2 ]] || { printf 'ERROR: %s requires a value\n' "$1" >&2; exit 2; } ;;
  esac
  case "$1" in
    --readme) README="$2"; shift 2 ;;
    --repo-url) REPO_URL="${2%/}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) break ;;
  esac
done

mode="${1:-}"
semver='^v?[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$'
case "$mode" in
  published) [[ $# -eq 2 && "$2" =~ $semver ]] || { echo "usage: $0 published <version>" >&2; exit 2; } ;;
  pending) [[ $# -eq 3 && "$2" =~ $semver && "$3" =~ $semver ]] \
             || { echo "usage: $0 pending <version> <latest published>" >&2; exit 2; } ;;
  *) echo "usage: $0 [--readme FILE] published <version> | pending <version> <latest published>" >&2; exit 2 ;;
esac
[[ -f "$README" && ! -L "$README" ]] || { printf 'ERROR: %s is not a regular file\n' "$README" >&2; exit 2; }

ver="v${2#v}"
if [[ "$mode" == "published" ]]; then
  badge="[![version](https://img.shields.io/badge/version-${ver}-blue)](${REPO_URL}/releases/tag/${ver})"
  release="- Release: [${ver}](${REPO_URL}/releases/tag/${ver})"
else
  latest="v${3#v}"
  badge="[![version](https://img.shields.io/badge/version-${ver}_pending-orange)](CHANGELOG.md)"
  release="- Release: pending. Latest published release: [${latest}](${REPO_URL}/releases/tag/${latest})"
fi

tmp="$(mktemp "${README}.XXXXXX")"
trap 'rm -f -- "$tmp"' EXIT
awk -v badge="$badge" -v release="$release" '
  /^\[!\[version\]\(https:\/\/img\.shields\.io\/badge\/version-/ { print badge; b = 1; next }
  /^## Current Release$/ { in_block = 1; print; next }
  in_block && /^## / { in_block = 0 }
  in_block && /^- Release: / { print release; r = 1; next }
  { print }
  END { if (!b || !r) exit 3 }
' "$README" > "$tmp" || { printf 'ERROR: %s has no version badge or Current Release "- Release:" line\n' "$README" >&2; exit 1; }
mv -- "$tmp" "$README"
trap - EXIT
if [[ "$mode" == "pending" ]]; then
  printf 'NOTE: %s was not checked against GitHub Releases; run scripts/check-release-claims.sh next.\n' "$latest" >&2
fi
