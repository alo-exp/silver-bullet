#!/usr/bin/env bash
# sync-marketplace-version.sh against the real manifests, run from a disposable
# snapshot of the checkout (the script rewrites the in-repo marketplace.json, so
# it must never run from the repository under test).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
# shellcheck source=tests/lib/repo-snapshot.sh
source "$TL_REPO_ROOT/tests/lib/repo-snapshot.sh"
SNAP="$(sb_repo_snapshot --git "$TL_REPO_ROOT" "$TL_TMP/repo")"
SCRIPT="$SNAP/scripts/sync-marketplace-version.sh"
# CI is green for the tagged commit (the real gate queries GitHub).
printf '#!/usr/bin/env bash\nexit 0\n' >"$SNAP/scripts/verify-release-commit-ci.sh"
# P7: the marketplace remote is the canonical AP checkout, and a stub gh answers the
# public-release lookup. The remote here is a local bare repo, so AGENT_PLUGINS_REPO_URL
# names it as the expected canonical URL for the policy checks.
cat >"$TL_TMP/gh" <<'GHSTUB'
#!/usr/bin/env bash
if [[ "${GH_STUB_NOT_FOUND:-0}" == "1" ]]; then
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
tag=""
for a in "$@"; do tag="$a"; done
printf '{"tag_name":"%s","target_commitish":"%s","draft":%s,"prerelease":%s}\n' \
  "${tag##*/}" "${GH_STUB_TARGET:-}" "${GH_STUB_DRAFT:-false}" "${GH_STUB_PRERELEASE:-false}"
GHSTUB
chmod +x "$TL_TMP/gh"
export PATH="$TL_TMP:$PATH"
cd "$TL_TMP"

sb_version() { jq -r '.plugins[] | select(.name=="silver-bullet") | .version' "$1"; }
stale() {
  jq '(.plugins[] | select(.name=="silver-bullet") | .version) = "0.0.1"' "$1" >"$TL_TMP/stale.json"
  cp "$TL_TMP/stale.json" "$1"
}

REMOTE="$TL_TMP/remote.git"
# The central policy treats AGENT_PLUGINS_REPO_URL as the canonical destination
# URL; the fixture remote stands in for alo-labs/agent-plugins.
export AGENT_PLUGINS_REPO_URL="$REMOTE"
MARKETPLACE="$TL_TMP/marketplace"
mkdir -p "$MARKETPLACE/.claude-plugin"
cp "$SNAP/.claude-plugin/marketplace.json" "$MARKETPLACE/.claude-plugin/marketplace.json"
stale "$MARKETPLACE/.claude-plugin/marketplace.json"
# The in-repo manifest is stale too: the sync must repair the snapshot's copy.
stale "$SNAP/.claude-plugin/marketplace.json"

git -C "$MARKETPLACE" init -q
git -C "$MARKETPLACE" checkout -q -b main
git -C "$MARKETPLACE" config user.email "tests@example.invalid"
git -C "$MARKETPLACE" config user.name "Tests"
git -C "$MARKETPLACE" add .
git -C "$MARKETPLACE" commit -q -m "seed stale marketplace"
git -C "$TL_TMP" init --bare -q "$REMOTE"
git -C "$MARKETPLACE" remote add origin "$REMOTE"
git -C "$MARKETPLACE" push -q -u origin HEAD:main

REAL_BEFORE="$(git -C "$TL_REPO_ROOT" status --porcelain --untracked-files=all -- .claude-plugin)"
plugin_v="$(jq -r '.version' "$SNAP/.claude-plugin/plugin.json")"
snap_git() { git -C "$SNAP" -c user.name=Tests -c user.email=tests@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }

# Release step 1: align this repository's manifest; nothing is published yet.
remote_seed="$(git -C "$REMOTE" rev-parse main)"
tl_run env AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" timeout 60 bash "$SCRIPT" "$plugin_v"
assert_eq "in-repo sync exits 0" 0 "$TL_STATUS"
assert_eq "snapshot Claude marketplace version matches plugin.json" "$plugin_v" "$(sb_version "$SNAP/.claude-plugin/marketplace.json")"
assert_eq "in-repo sync publishes nothing" "$remote_seed" "$(git -C "$REMOTE" rev-parse main)"

# Release step 2, after the release commit is tagged: publish.
snap_git commit -q --allow-empty -am "chore(release): $plugin_v"
snap_git tag -a "v$plugin_v" -m "Release $plugin_v"

# The release tag must exist on origin too: a local-only tag is refused, then pushed to a fake origin.
FAKE_ORIGIN="$TL_TMP/release-origin.git"
git init -q --bare "$FAKE_ORIGIN"
snap_git remote remove origin 2>/dev/null || true
snap_git remote add origin "$FAKE_ORIGIN"
tl_run env AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" timeout 120 bash "$SCRIPT" --publish "$plugin_v"
assert_eq "publish with a local-only tag exits 1" 1 "$TL_STATUS"
assert_contains "local-only tag explained" "$TL_ERR" "is not on origin"
snap_git push -q origin "v$plugin_v"
GH_STUB_TARGET="$(snap_git rev-parse "v$plugin_v^{commit}")"; export GH_STUB_TARGET
tl_run env AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" timeout 60 bash "$SCRIPT" --publish "$plugin_v"
assert_eq "publish exits 0" 0 "$TL_STATUS"
assert_eq "remote Claude marketplace version bumped" "$plugin_v" "$(sb_version "$MARKETPLACE/.claude-plugin/marketplace.json")"
assert_eq "bump pushed to the remote" "$plugin_v" "$(git -C "$REMOTE" show main:.claude-plugin/marketplace.json | jq -r '.plugins[] | select(.name=="silver-bullet") | .version')"
assert_eq "the real checkout is untouched" "$REAL_BEFORE" "$(git -C "$TL_REPO_ROOT" status --porcelain --untracked-files=all -- .claude-plugin)"

# P7: an entry that already has the right version/ref but a dead sha is repaired, not a no-op.
release_commit="$(snap_git rev-parse "v$plugin_v^{commit}")"
export GH_STUB_TARGET="$release_commit"
dead="1111111111111111111111111111111111111111"
jq --arg dead "$dead" '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $dead' \
  "$MARKETPLACE/.claude-plugin/marketplace.json" > "$TL_TMP/dead.json"
cp "$TL_TMP/dead.json" "$MARKETPLACE/.claude-plugin/marketplace.json"
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid add .claude-plugin/marketplace.json
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid commit -q -m "dead sha row"
git -C "$MARKETPLACE" push -q origin HEAD:main
tl_run env AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" timeout 60 bash "$SCRIPT" --publish "$plugin_v"
assert_eq "dead-sha equal row is repaired, not a no-op" "$release_commit" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha' "$MARKETPLACE/.claude-plugin/marketplace.json")"
assert_eq "repair pushed" "$release_commit" \
  "$(git -C "$REMOTE" show main:.claude-plugin/marketplace.json | jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha')"

# A tag with no public GitHub Release is refused by the central policy.
jq --arg dead "$dead" '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $dead' \
  "$MARKETPLACE/.claude-plugin/marketplace.json" > "$TL_TMP/dead2.json"
cp "$TL_TMP/dead2.json" "$MARKETPLACE/.claude-plugin/marketplace.json"
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid add .claude-plugin/marketplace.json
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid commit -q -m "dead sha row again"
git -C "$MARKETPLACE" push -q origin HEAD:main
remote_before="$(git -C "$REMOTE" rev-parse main)"
tl_run env GH_STUB_NOT_FOUND=1 AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" timeout 60 bash "$SCRIPT" --publish "$plugin_v"
assert_eq "tag without a public Release exits 1" 1 "$TL_STATUS"
assert_contains "no Release explained" "$TL_ERR" "no public GitHub Release"
assert_eq "no Release: dead sha untouched" "$dead" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha' "$MARKETPLACE/.claude-plugin/marketplace.json")"
assert_eq "no Release: nothing pushed" "$remote_before" "$(git -C "$REMOTE" rev-parse main)"

tl_results
