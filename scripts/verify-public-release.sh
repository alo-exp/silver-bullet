#!/usr/bin/env bash
# Verify what a Silver Bullet release actually published, read-only.
#
# Usage:
#   verify-public-release.sh --version X.Y.Z [--repo OWNER/NAME]
#       [--marketplace OWNER/NAME] [--site-url URL] [--pending-grace MIN]
#       [--now EPOCH]
#     Live: capture the public state into a temporary directory, then verify it.
#   verify-public-release.sh --version X.Y.Z --snapshot DIR [...]
#     Verify inputs already saved in DIR.
#   verify-public-release.sh --version X.Y.Z --capture DIR [...]
#     Save the public state into DIR, then verify it.
#
# Capture uses GET requests only (gh api, curl -fsSL). An endpoint that fails
# writes no file; verify then reports the missing input as an incident. In
# --snapshot mode a missing repo, marketplace or site input is an input error.
#
# Snapshot layout (vX = v<version>):
#   repo.json                repos/<repo>
#   tag-ref.json             repos/<repo>/git/ref/tags/vX
#   tag-object.json          repos/<repo>/git/tags/<tag-object-sha>
#   release.json             repos/<repo>/releases/tags/vX
#   latest.json              repos/<repo>/releases/latest
#   commit-<sha>.json        repos/<repo>/commits/<sha>, one per sha checked
#   marketplace-claude.json  <marketplace>/.claude-plugin/marketplace.json, decoded
#   marketplace-codex.json   <marketplace>/.agents/plugins/marketplace.json, decoded
#   marketplace-tree.json    repos/<marketplace>/git/trees/HEAD?recursive=1
#   site.html                the product site
#
# Checks: the repo is public; vX is an annotated tag that peels to an existing
# commit; the vX release is published, not a draft or prerelease, and is the
# latest release; its notes pass validate-github-release-notes.sh; each
# marketplace manifest has exactly one silver-bullet entry pinned to X.Y.Z, vX
# and the peeled commit from the canonical repo; the marketplace has no
# .cursor-plugin/ surface; the site's version pill reads X.Y.Z.
#
# Exit codes: 0 consistent; 1 incident (FAIL: lines); 2 usage or input error;
# 3 pending: the tag and release are good, only the marketplace or site lag,
# and the release was published less than --pending-grace minutes ago
# (PENDING: lines). A dead or missing marketplace sha, a missing or duplicate
# entry, or a wrong source path or origin is always an incident.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NOTES_VALIDATOR="$ROOT/scripts/validate-github-release-notes.sh"

usage() {
  cat <<'USAGE'
Usage:
  verify-public-release.sh --version X.Y.Z [--snapshot DIR | --capture DIR]
      [--repo OWNER/NAME] [--marketplace OWNER/NAME] [--site-url URL]
      [--pending-grace MIN] [--now EPOCH]
USAGE
}

die_usage() {
  echo "ERROR: $1" >&2
  usage >&2
  exit 2
}

version=""
repo="alo-exp/silver-bullet"
marketplace="alo-labs/agent-plugins"
site_url="https://sb.alolabs.dev/"
grace=120
now=""
snapshot=""
capture=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version|--repo|--marketplace|--site-url|--pending-grace|--now|--snapshot|--capture)
      [[ $# -ge 2 ]] || die_usage "$1 requires a value"
      case "$1" in
        --version) version="$2" ;;
        --repo) repo="$2" ;;
        --marketplace) marketplace="$2" ;;
        --site-url) site_url="$2" ;;
        --pending-grace) grace="$2" ;;
        --now) now="$2" ;;
        --snapshot) snapshot="$2" ;;
        --capture) capture="$2" ;;
      esac
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die_usage "unknown argument: $1"
      ;;
  esac
done

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die_usage "--version must be X.Y.Z"
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die_usage "--repo must be OWNER/NAME"
[[ "$marketplace" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die_usage "--marketplace must be OWNER/NAME"
[[ "$grace" =~ ^[0-9]+$ ]] || die_usage "--pending-grace must be a whole number of minutes"
[[ -z "$now" || "$now" =~ ^[0-9]+$ ]] || die_usage "--now must be a Unix epoch"
[[ -z "$snapshot" || -z "$capture" ]] || die_usage "--snapshot and --capture are exclusive"
[[ -z "$snapshot" || -d "$snapshot" ]] || die_usage "snapshot directory not found: $snapshot"
[[ -n "$now" ]] || now="$(date +%s)"

tag="v$version"

# ---- capture ----------------------------------------------------------------

# fetch_api ENDPOINT FILE: save one GET response; write nothing on failure.
fetch_api() {
  local out="$2"
  if gh api "$1" >"$out.part" 2>/dev/null && jq empty "$out.part" >/dev/null 2>&1; then
    mv "$out.part" "$out"
  else
    rm -f "$out.part"
  fi
}

# fetch_manifest PATH FILE: save a marketplace file's decoded contents.
fetch_manifest() {
  local out="$2"
  fetch_api "repos/$marketplace/contents/$1" "$out.raw"
  if [[ -f "$out.raw" ]] \
    && jq -r '.content | gsub("\\s"; "") | @base64d' "$out.raw" >"$out.part" 2>/dev/null \
    && jq empty "$out.part" >/dev/null 2>&1; then
    mv "$out.part" "$out"
  else
    rm -f "$out.part"
  fi
  rm -f "$out.raw"
}

capture_into() {
  local dir="$1" sha
  mkdir -p "$dir"
  fetch_api "repos/$repo" "$dir/repo.json"
  fetch_api "repos/$repo/git/ref/tags/$tag" "$dir/tag-ref.json"
  if [[ -f "$dir/tag-ref.json" ]] && [[ "$(jq -r '.object.type // ""' "$dir/tag-ref.json")" == "tag" ]]; then
    fetch_api "repos/$repo/git/tags/$(jq -r '.object.sha' "$dir/tag-ref.json")" "$dir/tag-object.json"
  fi
  fetch_api "repos/$repo/releases/tags/$tag" "$dir/release.json"
  fetch_api "repos/$repo/releases/latest" "$dir/latest.json"
  fetch_manifest ".claude-plugin/marketplace.json" "$dir/marketplace-claude.json"
  fetch_manifest ".agents/plugins/marketplace.json" "$dir/marketplace-codex.json"
  fetch_api "repos/$marketplace/git/trees/HEAD?recursive=1" "$dir/marketplace-tree.json"
  if curl -fsSL "$site_url" >"$dir/site.html.part" 2>/dev/null; then
    mv "$dir/site.html.part" "$dir/site.html"
  else
    rm -f "$dir/site.html.part"
  fi
  # One commit record per sha the checks name: the peeled tag and each manifest.
  {
    [[ -f "$dir/tag-object.json" ]] && jq -r '.object.sha // empty' "$dir/tag-object.json"
    for f in "$dir/marketplace-claude.json" "$dir/marketplace-codex.json"; do
      [[ -f "$f" ]] && jq -r '.plugins[]? | select(.name == "silver-bullet") | .source.sha // empty' "$f"
    done
    true
  } | sort -u | while IFS= read -r sha; do
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] && fetch_api "repos/$repo/commits/$sha" "$dir/commit-$sha.json"
    true
  done
}

# ---- verify -----------------------------------------------------------------

early=()  # checks 1-4: repo, tag, release, notes
hard=()   # marketplace faults that are never a sync lag
soft=()   # marketplace or site lag that may still be syncing

verify_dir() {
  local dir="$1" strict="$2" f
  # Unparseable JSON is an input error in every mode.
  for f in "$dir"/*.json; do
    [[ -e "$f" ]] || continue
    jq empty "$f" >/dev/null 2>&1 || { echo "ERROR: not valid JSON: $f" >&2; exit 2; }
  done
  if [[ "$strict" == 1 ]]; then
    for f in repo.json marketplace-claude.json marketplace-codex.json marketplace-tree.json site.html; do
      [[ -f "$dir/$f" ]] || { echo "ERROR: snapshot input missing: $dir/$f" >&2; exit 2; }
    done
  fi

  # 1. Public repo.
  if [[ ! -f "$dir/repo.json" ]]; then
    early+=("repo $repo could not be read")
  elif ! jq -e '.private == false and ((.visibility // "public") == "public")' "$dir/repo.json" >/dev/null; then
    early+=("repo $repo is not public")
  fi

  # 2. Annotated tag peeling to an existing commit.
  local peeled=""
  if [[ ! -f "$dir/tag-ref.json" ]]; then
    early+=("tag $tag does not exist in $repo")
  elif [[ "$(jq -r '.object.type // ""' "$dir/tag-ref.json")" != "tag" ]]; then
    early+=("tag $tag is not an annotated tag")
  elif [[ ! -f "$dir/tag-object.json" ]]; then
    early+=("tag $tag: tag object could not be read")
  elif [[ "$(jq -r '.object.type // ""' "$dir/tag-object.json")" != "commit" ]]; then
    early+=("tag $tag does not peel to a commit")
  else
    peeled="$(jq -r '.object.sha // ""' "$dir/tag-object.json")"
    if [[ ! -f "$dir/commit-$peeled.json" ]]; then
      early+=("tag $tag peels to $peeled, which is not a commit in $repo")
      peeled=""
    fi
  fi

  # 3. Published, final, latest release.
  if [[ ! -f "$dir/release.json" ]]; then
    early+=("release $tag does not exist")
  else
    jq -e --arg t "$tag" '.tag_name == $t' "$dir/release.json" >/dev/null \
      || early+=("release $tag: the release record names another tag")
    jq -e '.draft == false' "$dir/release.json" >/dev/null || early+=("release $tag is a draft")
    jq -e '.prerelease == false' "$dir/release.json" >/dev/null || early+=("release $tag is a prerelease")
    # 4. Release notes meet the release-notes rules.
    local notes notes_out
    notes="$(mktemp)"
    jq -r '.body // ""' "$dir/release.json" >"$notes"
    if ! notes_out="$(bash "$NOTES_VALIDATOR" --file "$notes" 2>&1)"; then
      early+=("release $tag notes fail validate-github-release-notes.sh: ${notes_out//$'\n'/ }")
    fi
    rm -f "$notes"
  fi
  if [[ ! -f "$dir/latest.json" ]]; then
    early+=("the latest release of $repo could not be read")
  else
    local latest
    latest="$(jq -r '.tag_name // ""' "$dir/latest.json")"
    [[ "$latest" == "$tag" ]] || early+=("latest release is ${latest:-unset}, not $tag")
  fi

  # 5. One pinned silver-bullet entry per marketplace manifest.
  check_manifest "$dir" claude '.source.repo' "$repo" "$peeled"
  check_manifest "$dir" codex '.source.url' "https://github.com/$repo.git" "$peeled"

  # 6. No stale Cursor surface in the marketplace.
  if [[ ! -f "$dir/marketplace-tree.json" ]]; then
    soft+=("marketplace-tree: the $marketplace tree could not be read")
  elif jq -e 'any(.tree[]?; .path == ".cursor-plugin" or (.path | startswith(".cursor-plugin/")))' \
    "$dir/marketplace-tree.json" >/dev/null; then
    soft+=("marketplace-tree: $marketplace still has a .cursor-plugin/ surface")
  fi

  # 7. Site version pill.
  if [[ ! -f "$dir/site.html" ]]; then
    soft+=("site: $site_url could not be read")
  elif ! grep -qF "data-version=\"$version\"" "$dir/site.html"; then
    soft+=("site: $site_url does not show data-version=\"$version\"")
  fi
}

# check_manifest DIR HOST ORIGIN_FIELD ORIGIN PEELED
check_manifest() {
  local dir="$1" label="marketplace-$2" field="$3" origin="$4" peeled="$5"
  local file="$dir/$label.json" entry count value sha
  if [[ ! -f "$file" ]]; then
    hard+=("$label: the manifest could not be read")
    return
  fi
  count="$(jq '[.plugins[]? | select(.name == "silver-bullet")] | length' "$file")"
  if [[ "$count" != 1 ]]; then
    hard+=("$label: expected one silver-bullet entry, found $count")
    return
  fi
  entry="$(jq -c '.plugins[] | select(.name == "silver-bullet")' "$file")"
  sha="$(jq -r '.source.sha // ""' <<<"$entry")"
  if [[ -z "$sha" ]]; then
    hard+=("$label: silver-bullet has no source.sha")
  elif [[ ! -f "$dir/commit-$sha.json" ]]; then
    hard+=("$label: source.sha $sha is not a commit in $repo")
  elif [[ -n "$peeled" && "$sha" != "$peeled" ]]; then
    soft+=("$label: source.sha $sha is not $tag ($peeled)")
  fi
  value="$(jq -r '.version // ""' <<<"$entry")"
  [[ "$value" == "$version" ]] || soft+=("$label: version is ${value:-unset}, not $version")
  value="$(jq -r '.source.ref // ""' <<<"$entry")"
  [[ "$value" == "$tag" ]] || soft+=("$label: source.ref is ${value:-unset}, not $tag")
  value="$(jq -r '.source.path // ""' <<<"$entry")"
  [[ "$value" == "plugins/silver-bullet" ]] || hard+=("$label: source.path is ${value:-unset}, not plugins/silver-bullet")
  value="$(jq -r "$field // \"\"" <<<"$entry")"
  [[ "$value" == "$origin" ]] || hard+=("$label: ${field#.} is ${value:-unset}, not $origin")
}

if [[ -n "$snapshot" ]]; then
  verify_dir "$snapshot" 1
else
  if [[ -n "$capture" ]]; then
    work="$capture"
  else
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
  fi
  capture_into "$work"
  verify_dir "$work" 0
fi

if [[ ${#early[@]} -eq 0 && ${#hard[@]} -eq 0 && ${#soft[@]} -eq 0 ]]; then
  echo "OK: $tag is publicly released and consistent."
  exit 0
fi

if [[ ${#early[@]} -eq 0 && ${#hard[@]} -eq 0 ]]; then
  published="$(jq -r '(.published_at // "") | if . == "" then "" else fromdateiso8601 end' \
    "${snapshot:-$work}/release.json" 2>/dev/null || true)"
  # A clock up to five minutes behind GitHub still counts as inside the window.
  if [[ -n "$published" ]] && (( now - published >= -300 && now - published < grace * 60 )); then
    for line in "${soft[@]}"; do echo "PENDING: $line"; done
    echo "PENDING: $tag was published $(( (now - published) / 60 )) minute(s) ago; grace is $grace."
    exit 3
  fi
fi

for line in ${early[@]+"${early[@]}"} ${hard[@]+"${hard[@]}"} ${soft[@]+"${soft[@]}"}; do
  echo "FAIL: $line"
done
exit 1
