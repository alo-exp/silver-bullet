#!/usr/bin/env bash
# build-marketplace.sh <dest-dir> <sb-bare> <tag> <sha> <version>
# Builds a fake alo-labs/agent-plugins marketplace repo in <dest-dir>:
#   .claude-plugin/marketplace.json   (github-shaped source: ref+sha+path)
#   .agents/plugins/marketplace.json  (url source: url+ref+sha+path)
# Prints the bare marketplace path.
set -euo pipefail

dest="${1:?dest-dir}"; sb_bare="${2:?sb-bare}"; tag="${3:?tag}"; sha="${4:?sha}"; version="${5:?version}"
mkdir -p "$dest/marketplace/.claude-plugin" "$dest/marketplace/.agents/plugins"

jq -n --arg v "$version" --arg ref "$tag" --arg sha "$sha" --arg url "file://$sb_bare" '{
  name: "alo-labs", plugins: [{
    name: "silver-bullet",
    source: {source: "git", url: $url, ref: $ref, sha: $sha, path: "plugins/silver-bullet"},
    version: $v
  }]
}' >"$dest/marketplace/.claude-plugin/marketplace.json"

jq -n --arg v "$version" --arg ref "$tag" --arg sha "$sha" --arg url "file://$sb_bare" '{
  name: "alo-labs-codex", plugins: [{
    name: "silver-bullet",
    source: {source: "url", url: $url, ref: $ref, sha: $sha, path: "plugins/silver-bullet"},
    version: $v,
    policy: {installation: "AVAILABLE", authentication: "ON_INSTALL"}
  }]
}' >"$dest/marketplace/.agents/plugins/marketplace.json"

export GIT_AUTHOR_NAME="SB Test" GIT_AUTHOR_EMAIL="sb-test@example.invalid"
export GIT_COMMITTER_NAME="SB Test" GIT_COMMITTER_EMAIL="sb-test@example.invalid"
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
git -C "$dest/marketplace" init -q -b main
git -C "$dest/marketplace" config gc.auto 0
git -C "$dest/marketplace" config maintenance.auto false
git -C "$dest/marketplace" add -A
git -C "$dest/marketplace" -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "fake marketplace v$version"
bare="$dest/agent-plugins.git"
git init --bare -q -b main "$bare"
git -C "$dest/marketplace" push -q "$bare" HEAD:main
printf '%s\n' "$bare"
