#!/usr/bin/env bash
# Check that README.md and CHANGELOG.md present only published releases as released.
#
#   check-release-claims.sh [--root DIR] (--repo OWNER/REPO | --published-file FILE) [--slug OWNER/REPO]
#
# The version in package.json is "published" when its vX.Y.Z tag has a published (non-draft,
# non-prerelease) GitHub Release. --repo reads the releases with gh; --published-file reads one
# tag per line. Release links must name the pinned slug: --slug if given, else the --repo value,
# else the github.com/OWNER/REPO parsed from package.json's repository field.
#   published: README's Current Release block reads "- Release: [vX.Y.Z](.../releases/tag/vX.Y.Z)"
#              and the version badge links that release.
#   pending:   the block reads "- Release: pending. Latest published release: [vL](.../releases/tag/vL)"
#              with vL the newest published release, the badge reads "version-vX.Y.Z_pending" and
#              does not link the missing tag, and neither file links the tag or tells users to
#              install from it.
# Every releases/tag link in README.md and CHANGELOG.md must name a published release (and the
# pinned slug); neither file may tell users to install from an unpublished tag (git checkout /
# git clone --branch or -b).
# scripts/set-readme-release.sh writes both README forms. Exit 0 = consistent, 1 = a false or
# stale claim, 2 = usage or read error.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO=""
PUBLISHED_FILE=""
SLUG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --root|--repo|--published-file|--slug)
      [[ $# -ge 2 ]] || { printf 'ERROR: %s requires a value\n' "$1" >&2; exit 2; } ;;
  esac
  case "$1" in
    --root) ROOT="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    --published-file) PUBLISHED_FILE="$2"; shift 2 ;;
    --slug) SLUG="$2"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'ERROR: unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done
if [[ -n "$REPO" && -n "$PUBLISHED_FILE" ]] || [[ -z "$REPO" && -z "$PUBLISHED_FILE" ]]; then
  echo "ERROR: pass exactly one of --repo or --published-file" >&2; exit 2
fi
for f in package.json README.md CHANGELOG.md; do
  [[ -r "$ROOT/$f" ]] || { printf 'ERROR: cannot read %s/%s\n' "$ROOT" "$f" >&2; exit 2; }
done

if [[ -z "$SLUG" && -n "$REPO" ]]; then
  SLUG="$REPO"
fi
if [[ -z "$SLUG" ]]; then
  repo_url="$(python3 -I - "$ROOT/package.json" <<'PY'
import json, re, sys
from pathlib import Path
data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
repo = data.get("repository")
url = repo.get("url") if isinstance(repo, dict) else repo
url = url if isinstance(url, str) else ""
m = re.search(r"github\.com/([^/\s]+)/([^/\s]+?)(?:\.git)?/?\s*$", url)
print(f"{m.group(1)}/{m.group(2)}" if m else "")
PY
)"
  SLUG="$repo_url"
fi
if [[ -z "$SLUG" ]]; then
  echo "ERROR: cannot determine OWNER/REPO: pass --slug" >&2; exit 2
fi

if [[ -n "$PUBLISHED_FILE" ]]; then
  [[ -r "$PUBLISHED_FILE" ]] || { printf 'ERROR: cannot read %s\n' "$PUBLISHED_FILE" >&2; exit 2; }
  published="$(cat "$PUBLISHED_FILE")"
else
  command -v gh >/dev/null 2>&1 || { echo "ERROR: gh is required for --repo" >&2; exit 2; }
  published=""
  page=1
  while :; do
    batch="$(gh api "repos/${REPO}/releases?per_page=100&page=${page}" --jq '.[] | select((.draft or .prerelease) | not) | .tag_name')" \
      || { printf 'ERROR: cannot list releases for %s\n' "$REPO" >&2; exit 2; }
    [[ -n "$batch" ]] || break
    published+="$batch"$'\n'
    page=$((page + 1))
  done
fi

SLUG="$SLUG" PUBLISHED="$published" python3 -I - "$ROOT" <<'PY'
import json, os, re, sys
from pathlib import Path

root = Path(sys.argv[1])
pkg = json.loads((root / "package.json").read_text(encoding="utf-8"))
version = pkg["version"]
tag = f"v{version}"
slug = os.environ.get("SLUG", "")
published = {t.strip() for t in os.environ.get("PUBLISHED", "").splitlines() if t.strip()}

def key(t):
    return tuple(int(n) if n.isdigit() else 0 for n in re.split(r"[.\-]", t.lstrip("v")))

readme = (root / "README.md").read_text(encoding="utf-8")
changelog = (root / "CHANGELOG.md").read_text(encoding="utf-8")
problems = []

block = re.search(r"^## Current Release\n(.*?)(?=^## |\Z)", readme, re.S | re.M)
block = block.group(1) if block else ""
release_line = next((l for l in block.splitlines() if l.startswith("- Release:")), "")
badge = next((l for l in readme.splitlines() if "img.shields.io/badge/version-" in l), "")
link = r"\(https://github\.com/" + re.escape(slug) + r"/releases/tag/{}\)"
tagpat = r"v[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.\-]*"

for fname, text in (("README.md", readme), ("CHANGELOG.md", changelog)):
    for owner, repo, linked in sorted(set(re.findall(r"github\.com/([^/\s]+)/([^/\s]+)/releases/tag/(" + tagpat + r")", text))):
        if f"{owner}/{repo}" != slug:
            problems.append(f"{fname} links another repository's release {owner}/{repo}/releases/tag/{linked}")
        elif linked not in published:
            problems.append(f"{fname} links releases/tag/{linked}, which has no published GitHub Release")
    install = sorted(set(re.findall(r"git[ \t]+checkout[ \t]+(?:" + tagpat + r")|git[ \t]+clone[^`\n]*?(?:--branch|-b)[ \t]+(?:" + tagpat + r")", text)))
    for found in install:
        # findall with non-capturing groups returns whole match; extract the tag
        m = re.search(tagpat, found)
        if m and m.group(0) not in published:
            problems.append(f"{fname} tells users to install from {m.group(0)}, which has no published GitHub Release")

if tag in published:
    if not re.fullmatch(r"- Release: \[" + re.escape(tag) + r"\]" + link.format(re.escape(tag)), release_line):
        problems.append(f"README.md Current Release must read '- Release: [{tag}](.../releases/tag/{tag})' "
                        f"now that {tag} is published (found: {release_line or 'no Release line'})")
    if f"version-{tag}-" not in badge or not re.search(link.format(re.escape(tag)), badge):
        problems.append(f"README.md version badge must show {tag} and link its release")
else:
    stable = [t for t in published if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", t)]
    latest = max(stable, key=key) if stable else None
    if latest is None:
        problems.append("no published release found to name as the latest")
    elif not re.fullmatch(r"- Release: pending\. Latest published release: \[" + re.escape(latest) + r"\]"
                          + link.format(re.escape(latest)), release_line):
        problems.append(f"README.md Current Release must read '- Release: pending. Latest published release: "
                        f"[{latest}](.../releases/tag/{latest})' while {tag} is unpublished "
                        f"(found: {release_line or 'no Release line'})")
    if f"version-{tag}_pending-" not in badge:
        problems.append(f"README.md version badge must read version-{tag}_pending while {tag} is unpublished")
    for needle in (f"`{tag}` tag", f"releases/tag/{tag}"):
        if needle in changelog:
            problems.append(f"CHANGELOG.md says '{needle}', but {tag} has no published GitHub Release")

if problems:
    print("Release claims are inconsistent with the published releases:")
    for prob in problems:
        print(f"  - {prob}")
    sys.exit(1)
state = "published" if tag in published else "pending"
print(f"OK: README.md and CHANGELOG.md present {tag} as {state}.")
PY
