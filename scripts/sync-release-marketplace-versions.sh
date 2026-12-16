#!/usr/bin/env bash
# Release marketplace sync, in the two steps of docs/RELEASE.md:
#
#   scripts/sync-release-marketplace-versions.sh <version>
#       Before the release commit: run the local pre-release gate, then align this
#       repository's Claude and Codex manifests with <version>. Nothing leaves the
#       machine; commit the result as part of the release commit.
#   scripts/sync-release-marketplace-versions.sh --publish <version>
#       After the release tag v<version> is pushed, its public GitHub Release exists and
#       CI is green for its commit: publish <version> to the unified
#       alo-labs/agent-plugins marketplace (AGENT_PLUGINS_REPO_URL, or the checkout in
#       AGENT_PLUGINS_REPO_ROOT), pinned to the tag. Both hosts' manifests are prepared in
#       one checkout, validated together, and committed as ONE signed commit; the push is
#       a separate explicit step and never happens when preparation, validation or
#       signing fails. The run fails unless the push reaches the remote (an uncertain
#       push is reported and classified, never retried blindly).
set -euo pipefail
trap 'exit 1' ERR

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib/agent-plugins-common.sh
source "${repo_root}/scripts/lib/agent-plugins-common.sh"

usage() {
  echo "ERROR: usage: scripts/sync-release-marketplace-versions.sh [--publish] <version>" >&2
  exit 1
}

agent_plugins_parse_sync_args "$@" || usage
[[ -n "$AGENT_PLUGINS_VERSION" ]] || usage
release_version="${AGENT_PLUGINS_VERSION#v}"
if [[ -z "$release_version" ]]; then
  echo "ERROR: release version cannot be empty" >&2
  exit 1
fi
tag="v${release_version}"

claude_sync_script="${SB_SYNC_MARKETPLACE_VERSION_SCRIPT:-${SCRIPT_DIR}/sync-marketplace-version.sh}"
codex_sync_script="${SB_SYNC_CODEX_MARKETPLACE_VERSION_SCRIPT:-${SCRIPT_DIR}/sync-codex-marketplace-version.sh}"

if [[ "$AGENT_PLUGINS_PUBLISH" != "1" ]]; then
  if [[ "${SB_SKIP_PRE_RELEASE_GATE:-0}" != "1" ]]; then
    bash "${SCRIPT_DIR}/pre-release-gate.sh"
  else
    # shellcheck source=scripts/lib/release-bypass-audit.sh
    source "${SCRIPT_DIR}/lib/release-bypass-audit.sh"
    sb_release_bypass_audit SB_SKIP_PRE_RELEASE_GATE "$repo_root"
  fi
  bash "$claude_sync_script" "$release_version"
  bash "$codex_sync_script" "$release_version"
  cat <<EOF

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  In-repo marketplace manifests aligned with v$release_version
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Nothing was published. Next, in order (docs/RELEASE.md):
  1. Commit these manifests with the release and push the release commit.
  2. Wait for green CI: bash scripts/verify-release-commit-ci.sh
  3. Tag the release commit and push the tag: git tag -a $tag && git push origin $tag
  4. Publish the unified marketplace:
     bash scripts/sync-release-marketplace-versions.sh --publish $release_version
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
  exit 0
fi

# --publish: only a tagged, publicly released, CI-green release reaches the marketplace.
# The shared policy (agent_plugins_validate_release_target) refuses unless the tag peels
# to the approved commit on source main, a public GitHub Release exists for it, the
# destination is the canonical checkout on its recorded parent, and the version is
# forward-only. Both manifests are then prepared in the working tree, validated, and
# committed as ONE signed commit; publication is the separate push at the end, which
# re-verifies the recorded parent (an uncertain push is reported, never retried blindly).
tag_commit="$(agent_plugins_release_tag_commit "$repo_root" "$release_version")"
approved_sha="$tag_commit"
if [[ -z "${AGENT_PLUGINS_APPROVED_SHA:-}" ]]; then
  # shellcheck disable=SC2034  # read by the per-host scripts this run invokes
  AGENT_PLUGINS_APPROVED_SHA="$tag_commit"
  export AGENT_PLUGINS_APPROVED_SHA
else
  approved_sha="$AGENT_PLUGINS_APPROVED_SHA"
fi
local_tag_ref="$(git -C "$repo_root" rev-parse "refs/tags/${tag}")"
remote_tag_ref="$(git -C "$repo_root" ls-remote origin "refs/tags/${tag}" 2>/dev/null | awk -v r="refs/tags/${tag}" '$2 == r { print $1 }' || true)"
if [[ "$remote_tag_ref" != "$local_tag_ref" ]]; then
  echo "ERROR: release tag $tag is not on origin (or origin holds a different $tag); push it first: git push origin $tag" >&2
  exit 1
fi
package_version="$(jq -r '.version' "$repo_root/package.json")"
if [[ "$package_version" != "$release_version" ]]; then
  echo "ERROR: package.json is $package_version, not $release_version; publish from the release checkout" >&2
  exit 1
fi
echo "Checking CI for $tag ($tag_commit)..."
if ! bash "${SCRIPT_DIR}/verify-release-commit-ci.sh" "$tag_commit"; then
  echo "ERROR: CI is not green for $tag ($tag_commit); nothing was published" >&2
  exit 1
fi

batch_root="${AGENT_PLUGINS_REPO_ROOT:-}"
batch_tmp=""
# Remove the temporary clone on every exit, including a failing host sync.
trap '[[ -n "$batch_tmp" ]] && rm -rf -- "$batch_tmp"' EXIT
if [[ -z "$batch_root" ]]; then
  batch_tmp=$(mktemp -d "${TMPDIR:-/tmp}/sb-agent-plugins-release.XXXXXX")
  batch_root="$batch_tmp"
  if ! git clone -q "$(agent_plugins_repo_url)" "$batch_root" 2>/dev/null; then
    echo "ERROR: could not clone $(agent_plugins_repo_url); nothing was published" >&2
    exit 1
  fi
fi

# The central policy: canonical destination, recorded parent, forward-only, public
# Release, approved commit. Runs before any manifest is touched.
claude_rel=.claude-plugin/marketplace.json
codex_rel=.agents/plugins/marketplace.json
agent_plugins_validate_release_target "$repo_root" "$release_version" "$approved_sha" "$batch_root" "$claude_rel" "$codex_rel"
recorded_parent="$AGENT_PLUGINS_DEST_PARENT"
target_commit="$AGENT_PLUGINS_TARGET_COMMIT"

# Prepare both manifests in the working tree (no commits, no pushes from the hosts),
# then validate the prepared pair as one destination state.
export AGENT_PLUGINS_REPO_ROOT="$batch_root"
export AGENT_PLUGINS_SKIP_PUSH=1
export AGENT_PLUGINS_PREPARE_ONLY=1
pre_head="$(git -C "$batch_root" rev-parse HEAD)"
reset_prepared() {
  git -C "$batch_root" reset -q "$pre_head" -- "$claude_rel" "$codex_rel" 2>/dev/null || true
  git -C "$batch_root" checkout -q -- "$claude_rel" "$codex_rel" 2>/dev/null || true
}
if ! bash "$claude_sync_script" --publish "$release_version"; then
  reset_prepared
  echo "ERROR: the Claude marketplace preparation failed; both manifests were left unchanged and nothing was published" >&2
  exit 1
fi
if ! bash "$codex_sync_script" --publish "$release_version"; then
  reset_prepared
  echo "ERROR: the Codex marketplace preparation failed; both manifests were left unchanged (the Claude edit was rolled back) and nothing was published" >&2
  exit 1
fi
unset AGENT_PLUGINS_PREPARE_ONLY

# Validate the prepared state: both manifests valid JSON with unique entries, and both
# sha fields equal to the approved release commit. (The destination parent check inside
# the policy compares HEAD with the fetched remote, which is exactly the recorded
# parent here; prepared working-tree edits do not move HEAD.)
batch_ok=1
for rel in "$claude_rel" "$codex_rel"; do
  if ! jq -e . "$batch_root/$rel" >/dev/null 2>&1; then
    echo "ERROR: prepared $rel is not valid JSON; both manifests were left unchanged and nothing was published" >&2
    batch_ok=0
  fi
  agent_plugins_require_unique_entries "$batch_root/$rel" || batch_ok=0
done
if [[ "$batch_ok" == "1" ]]; then
  for rel in "$claude_rel" "$codex_rel"; do
    rel_sha="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha // ""' "$batch_root/$rel" | head -n 1)"
    if [[ "$rel_sha" != "$target_commit" ]]; then
      echo "ERROR: prepared $rel carries sha ${rel_sha:-<missing>}, expected the release commit ${target_commit}; both manifests were left unchanged and nothing was published" >&2
      batch_ok=0
    fi
  done
fi
if [[ "$batch_ok" != "1" ]]; then
  reset_prepared
  exit 1
fi

# ONE signed commit for both hosts. A signing failure aborts and leaves the tree clean.
if ! agent_plugins_commit_signed_paths "$batch_root" "Bump silver-bullet marketplace manifests to $release_version" "$claude_rel" "$codex_rel"; then
  echo "ERROR: could not create the signed marketplace commit; both manifests were left unchanged and nothing was published" >&2
  exit 1
fi
unset AGENT_PLUGINS_SKIP_PUSH

# Publication is a separate, explicit step: verify the remote still equals the recorded
# parent, then push once and confirm (an uncertain push is classified, never retried).
agent_plugins_push "$batch_root" "$recorded_parent"

cat <<EOF

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Release marketplace publish complete
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
The unified agent-plugins marketplace offers silver-bullet v$release_version ($tag).
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
