#!/usr/bin/env bash
set -euo pipefail

PASS=0
FAIL=0

assert_file_exists() {
  local desc="$1" path="$2"
  if [[ -f "$path" ]]; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — missing: $path"
    (( FAIL++ )) || true
  fi
}

assert_file_absent() {
  local desc="$1" path="$2"
  if [[ ! -e "$path" && ! -L "$path" ]]; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — should be absent: $path"
    (( FAIL++ )) || true
  fi
}

assert_equal() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — expected $expected, got $actual"
    (( FAIL++ )) || true
  fi
}

SOURCE_REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# sync-codex-package.sh (run below) regenerates package trees inside the
# checkout it runs from: work on a snapshot so the repository is never written.
# shellcheck source=tests/lib/repo-snapshot.sh
source "$SOURCE_REPO_ROOT/tests/lib/repo-snapshot.sh"
REPO_ROOT="$(sb_repo_snapshot --git "$SOURCE_REPO_ROOT" "$TMP/repo")"
SCRIPT="$REPO_ROOT/scripts/sync-codex-marketplace-version.sh"
# CI is green for the tagged commit (the real gate queries GitHub).
printf '#!/usr/bin/env bash\nexit 0\n' >"$REPO_ROOT/scripts/verify-release-commit-ci.sh"
# P7: the marketplace remote is the canonical AP checkout, and a stub gh answers the
# public-release lookup. The remote here is a local bare repo, so AGENT_PLUGINS_REPO_URL
# names it as the expected canonical URL for the policy checks.
cat >"$TMP/gh" <<'GHSTUB'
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
chmod +x "$TMP/gh"
export PATH="$TMP:$PATH"

MARKETPLACE="$TMP/marketplace"
REMOTE="$TMP/remote.git"
# The central policy treats AGENT_PLUGINS_REPO_URL as the canonical destination
# URL; the fixture remote stands in for alo-labs/agent-plugins.
export AGENT_PLUGINS_REPO_URL="$REMOTE"
mkdir -p "$MARKETPLACE/.agents/plugins"

cp "$REPO_ROOT/.agents/plugins/marketplace.json" \
  "$MARKETPLACE/.agents/plugins/marketplace.json"
jq '.plugins[] |= if .name == "silver-bullet" then .version = "0.0.1" | .source.ref = "v0.0.1" else . end' \
  "$MARKETPLACE/.agents/plugins/marketplace.json" > "$TMP/marketplace.json"
mv "$TMP/marketplace.json" "$MARKETPLACE/.agents/plugins/marketplace.json"

git -C "$MARKETPLACE" init -q
git -C "$MARKETPLACE" config user.email "tests@example.invalid"
git -C "$MARKETPLACE" config user.name "Tests"
git -C "$MARKETPLACE" add .
git -C "$MARKETPLACE" commit -q -m "seed stale thin marketplace"
git -C "$MARKETPLACE" branch -M main
git -C "$TMP" init --bare -q "$REMOTE"
git -C "$MARKETPLACE" remote add origin "$REMOTE"
git -C "$MARKETPLACE" push -q -u origin HEAD:main

bash "$REPO_ROOT/scripts/sync-codex-package.sh" >/dev/null
plugin_v="$(jq -r '.version' "$REPO_ROOT/package.json")"
snap_git() { git -C "$REPO_ROOT" -c user.name=Tests -c user.email=tests@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }

# Release step 1 (this repository only), then step 2 once the release commit is tagged.
AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" bash "$SCRIPT" >/dev/null
assert_equal "in-repo sync publishes nothing" "0.0.1" \
  "$(git -C "$REMOTE" show main:.agents/plugins/marketplace.json | jq -r '.plugins[] | select(.name=="silver-bullet") | .version')"
snap_git add -A
snap_git commit -q --allow-empty -m "chore(release): $plugin_v"
snap_git tag -a "v$plugin_v" -m "Release $plugin_v"

# The release tag must exist on origin too: a local-only tag is refused, then pushed to a fake origin.
FAKE_ORIGIN="$TMP/release-origin.git"
git init -q --bare "$FAKE_ORIGIN"
snap_git remote remove origin 2>/dev/null || true
snap_git remote add origin "$FAKE_ORIGIN"
local_only_rc=0
AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" bash "$SCRIPT" --publish >/dev/null 2>&1 || local_only_rc=$?
assert_equal "publish with a local-only tag is refused" "1" "$local_only_rc"
snap_git push -q origin "v$plugin_v"
GH_STUB_TARGET="$(snap_git rev-parse "v$plugin_v^{commit}")"; export GH_STUB_TARGET
AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" bash "$SCRIPT" --publish >/dev/null

# P7 (the regression named in the plan row): an entry that already has the right ref and
# version but a dead sha is repaired, not treated as a no-op.
release_commit="$(snap_git rev-parse "v$plugin_v^{commit}")"
export GH_STUB_TARGET="$release_commit"
dead="1111111111111111111111111111111111111111"
jq --arg dead "$dead" '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $dead' \
  "$MARKETPLACE/.agents/plugins/marketplace.json" > "$TMP/dead.json"
cp "$TMP/dead.json" "$MARKETPLACE/.agents/plugins/marketplace.json"
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid add .agents/plugins/marketplace.json
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid commit -q -m "dead sha row"
git -C "$MARKETPLACE" push -q origin HEAD:main
AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" bash "$SCRIPT" --publish >/dev/null
assert_equal "dead-sha equal row is repaired, not a no-op" "$release_commit" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha' "$MARKETPLACE/.agents/plugins/marketplace.json")"

# A tag with no public GitHub Release is refused by the central policy, leaving the
# dead sha and the remote untouched.
jq --arg dead "$dead" '(.plugins[] | select(.name=="silver-bullet") | .source.sha) = $dead' \
  "$MARKETPLACE/.agents/plugins/marketplace.json" > "$TMP/dead2.json"
cp "$TMP/dead2.json" "$MARKETPLACE/.agents/plugins/marketplace.json"
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid add .agents/plugins/marketplace.json
git -C "$MARKETPLACE" -c user.name=Tests -c user.email=tests@example.invalid commit -q -m "dead sha row again"
git -C "$MARKETPLACE" push -q origin HEAD:main
remote_before="$(git -C "$REMOTE" rev-parse main)"
rc=0
GH_STUB_NOT_FOUND=1 AGENT_PLUGINS_REPO_ROOT="$MARKETPLACE" bash "$SCRIPT" --publish 2>/dev/null || rc=$?
assert_equal "tag without a public Release exits 1" "1" "$rc"
assert_equal "no Release: dead sha untouched" "$dead" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha' "$MARKETPLACE/.agents/plugins/marketplace.json")"
assert_equal "no Release: nothing pushed" "$remote_before" "$(git -C "$REMOTE" rev-parse main)"

manifest_v="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version' "$MARKETPLACE/.agents/plugins/marketplace.json")"
manifest_ref="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.ref' "$MARKETPLACE/.agents/plugins/marketplace.json")"
codex_plugin_v="$(jq -r '.version' "$REPO_ROOT/plugins/silver-bullet/.codex-plugin/plugin.json")"

assert_file_absent "thin marketplace does not vendor plugins/silver-bullet tree" "$MARKETPLACE/plugins/silver-bullet"
assert_equal "thin marketplace manifest version bumped" "$plugin_v" "$manifest_v"
assert_equal "thin marketplace manifest ref pinned to release tag" "v${plugin_v}" "$manifest_ref"
assert_equal "in-repo Codex plugin manifest version matches release" "$plugin_v" "$codex_plugin_v"

echo
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
