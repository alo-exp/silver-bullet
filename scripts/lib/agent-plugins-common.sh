#!/usr/bin/env bash
# Shared helpers for the unified alo-labs/agent-plugins marketplace repo.
set -euo pipefail

agent_plugins_repo_url() {
  printf '%s\n' "${AGENT_PLUGINS_REPO_URL:-https://github.com/alo-labs/agent-plugins.git}"
}

agent_plugins_legacy_repo_url() {
  local host="$1"
  case "$host" in
    claude) printf '%s\n' "${MARKETPLACE_REPO_URL:-}" ;;
    codex) printf '%s\n' "${CODEX_MARKETPLACE_REPO_URL:-}" ;;
    *) printf '%s\n' "" ;;
  esac
}

resolve_agent_plugins_repo_url() {
  local host="${1:-}"
  local legacy
  legacy="$(agent_plugins_legacy_repo_url "$host")"
  if [[ -n "$legacy" ]]; then
    printf '%s\n' "$legacy"
    return 0
  fi
  agent_plugins_repo_url
}

# agent_plugins_parse_sync_args ARG...: the per-host sync scripts take [--publish] [version].
# Sets AGENT_PLUGINS_PUBLISH (1 with --publish, else 0) and AGENT_PLUGINS_VERSION.
agent_plugins_parse_sync_args() {
  # shellcheck disable=SC2034  # AGENT_PLUGINS_PUBLISH is read by the scripts that source this file
  AGENT_PLUGINS_PUBLISH=0
  AGENT_PLUGINS_VERSION=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --publish)
        # shellcheck disable=SC2034  # read by the scripts that source this file
        AGENT_PLUGINS_PUBLISH=1
        ;;
      -*)
        echo "ERROR: unknown option: $1" >&2
        return 1
        ;;
      *)
        if [[ -n "$AGENT_PLUGINS_VERSION" ]]; then
          echo "ERROR: unexpected argument: $1" >&2
          return 1
        fi
        AGENT_PLUGINS_VERSION="$1"
        ;;
    esac
    shift
  done
}

# agent_plugins_release_tag_commit REPO_ROOT VERSION: print the commit that the release tag
# vVERSION points at. The unified marketplace is published only after that tag exists.
agent_plugins_release_tag_commit() {
  local repo_root="$1" version="$2" sha
  sha="$(git -C "$repo_root" rev-parse --verify --quiet "refs/tags/v${version}^{commit}" 2>/dev/null || true)"
  if [[ -z "$sha" ]]; then
    echo "ERROR: release tag v${version} does not exist in ${repo_root}. The unified marketplace is published only after the release is tagged and its CI is green (docs/RELEASE.md): run scripts/sync-release-marketplace-versions.sh --publish ${version}" >&2
    return 1
  fi
  printf '%s\n' "$sha"
}

# agent_plugins_tag_commit_if_any REPO_ROOT VERSION: print the commit that tag vVERSION points
# at, or nothing when the tag does not exist yet. The in-repo manifests pin that commit only
# once the release is tagged; before that they pin the tag name alone.
agent_plugins_tag_commit_if_any() {
  git -C "$1" rev-parse --verify --quiet "refs/tags/v${2}^{commit}" 2>/dev/null || true
}

# agent_plugins_require_tag_on_origin REPO_ROOT VERSION: the release tag must also be on the
# repository's origin with the same target, so a standalone --publish cannot advertise a
# version nobody can fetch. Batch runs (AGENT_PLUGINS_SKIP_PUSH=1) are checked by the wrapper.
agent_plugins_require_tag_on_origin() {
  local repo_root="$1" version="$2" local_ref remote_ref
  [[ "${AGENT_PLUGINS_SKIP_PUSH:-0}" != "1" ]] || return 0
  local_ref="$(git -C "$repo_root" rev-parse --verify --quiet "refs/tags/v${version}" 2>/dev/null || true)"
  remote_ref="$(git -C "$repo_root" ls-remote origin "refs/tags/v${version}" 2>/dev/null | awk -v r="refs/tags/v${version}" '$2 == r { print $1 }' || true)"
  if [[ -z "$local_ref" || "$remote_ref" != "$local_ref" ]]; then
    echo "ERROR: release tag v${version} is not on origin (or origin holds a different v${version}); push it first: git push origin v${version}" >&2
    return 1
  fi
}

# agent_plugins_require_green_ci REPO_ROOT VERSION: CI must be green for the release tag's
# commit before anything is published. Batch runs are checked by the wrapper.
agent_plugins_require_green_ci() {
  local repo_root="$1" version="$2" commit ci_script
  [[ "${AGENT_PLUGINS_SKIP_PUSH:-0}" != "1" ]] || return 0
  commit="$(agent_plugins_release_tag_commit "$repo_root" "$version")" || return 1
  ci_script="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/verify-release-commit-ci.sh"
  if ! bash "$ci_script" "$commit"; then
    echo "ERROR: CI is not green for v${version} (${commit}); nothing was published" >&2
    return 1
  fi
}

# agent_plugins_json_rewrite FILE JQ_ARG...: replace FILE with `jq JQ_ARG... FILE`. The output
# goes to a temporary file in FILE's directory that already carries FILE's mode (mktemp
# alone creates 0600) and is then renamed over FILE, so the rewrite is atomic and keeps the
# permissions. When jq fails, FILE is untouched and no temporary file remains.
agent_plugins_json_rewrite() {
  local file="$1" tmp
  shift
  tmp="$(mktemp "${file}.XXXXXX")"
  if cp -p -- "$file" "$tmp" && jq "$@" "$file" >"$tmp"; then
    mv -f -- "$tmp" "$file"
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

# agent_plugins_upstream ROOT: print the REMOTE/BRANCH that ROOT's current branch tracks.
agent_plugins_upstream() {
  local root="$1" upstream
  upstream="$(git -C "$root" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
  if [[ "$upstream" != */* ]]; then
    echo "ERROR: $root does not track an upstream branch; set one with: git -C $root branch --set-upstream-to=origin/<branch>" >&2
    return 1
  fi
  printf '%s\n' "$upstream"
}

# agent_plugins_check_publishable ROOT: a marketplace checkout about to be pushed must track
# an upstream branch and hold no unpushed commits, so the push publishes this sync only.
agent_plugins_check_publishable() {
  local root="$1" upstream ahead
  upstream="$(agent_plugins_upstream "$root")" || return 1
  # Compare against the remote's current state, not a stale tracking ref.
  git -C "$root" fetch -q "${upstream%%/*}" "${upstream#*/}" 2>/dev/null || {
    echo "ERROR: could not fetch ${upstream} for $root; check the network and the remote before publishing" >&2
    return 1
  }
  # A checkout behind its remote is fast-forwarded before anything is committed on top of it.
  if [[ "$(git -C "$root" rev-list --count "HEAD..${upstream}")" != "0" ]]; then
    git -C "$root" merge -q --ff-only "$upstream" >/dev/null 2>&1 || {
      echo "ERROR: $root is behind $upstream and cannot be fast-forwarded (diverged or local changes in the way); update it first" >&2
      return 1
    }
  fi
  ahead="$(git -C "$root" rev-list --count "${upstream}..HEAD")"
  if [[ "$ahead" != "0" ]]; then
    echo "ERROR: $root has $ahead unpushed commit(s) on top of $upstream; push or drop them first, or the marketplace sync would publish them" >&2
    return 1
  fi
}

# agent_plugins_require_clean_path ROOT PATH: refuse to rewrite, and so commit, a file that
# already holds uncommitted changes (someone's work in progress in a shared checkout).
agent_plugins_require_clean_path() {
  local root="$1" path="$2"
  if [[ -n "$(git -C "$root" status --porcelain -- "$path")" ]]; then
    echo "ERROR: $root/$path has uncommitted changes; commit or discard them before the marketplace sync" >&2
    return 1
  fi
}

# agent_plugins_commit_paths ROOT MESSAGE PATH...: commit PATH... and nothing else. Other
# modified, staged or untracked files in ROOT stay out of the commit.
agent_plugins_commit_paths() {
  local root="$1" message="$2"
  shift 2
  git -C "$root" add -- "$@"
  if git -C "$root" diff --cached --quiet -- "$@" 2>/dev/null; then
    return 0
  elif [[ $? -ne 1 ]]; then
    return 1
  fi
  git -C "$root" commit -q -m "$message" -- "$@"
}

# agent_plugins_push ROOT [EXPECTED_PARENT]: push ROOT's unpushed commits to its upstream
# branch, then confirm that the remote branch points at HEAD. Nothing happens when nothing
# is unpushed. AGENT_PLUGINS_SKIP_PUSH=1 keeps the commits local; the release wrapper pushes
# them once. When EXPECTED_PARENT is given it is the destination parent recorded by
# agent_plugins_validate_release_target: the remote is re-checked against it before pushing
# (a moved remote is refused, never pushed over). A push that exits non-zero is uncertain --
# it may have landed anyway -- so the remote is re-read: if it already holds HEAD the push
# is reported as landed; if it holds anything else the function fails and never retries
# blindly, so the caller can revalidate and republish deliberately.
agent_plugins_push() {
  local root="$1" expected_parent="${2:-}" upstream remote branch ahead head remote_head push_rc=0
  [[ "${AGENT_PLUGINS_SKIP_PUSH:-0}" != "1" ]] || return 0
  upstream="$(agent_plugins_upstream "$root")" || return 1
  remote="${upstream%%/*}"
  branch="${upstream#*/}"
  ahead="$(git -C "$root" rev-list --count "${upstream}..HEAD")"
  [[ "$ahead" != "0" ]] || return 0
  head="$(git -C "$root" rev-parse HEAD)"
  # Verify the remote still sits on the recorded parent before pushing anything.
  if [[ -n "$expected_parent" ]]; then
    remote_head="$(git -C "$root" ls-remote "$remote" "refs/heads/${branch}" 2>/dev/null | cut -f1)"
    if [[ "$remote_head" != "$expected_parent" ]]; then
      echo "ERROR: destination parent ${expected_parent} no longer matches ${remote}/${branch} (${remote_head:-<missing>}); refusing to push over a moved remote -- revalidate and republish" >&2
      return 1
    fi
  fi
  git -C "$root" push "$remote" "HEAD:refs/heads/${branch}" || push_rc=$?
  remote_head="$(git -C "$root" ls-remote "$remote" "refs/heads/${branch}" 2>/dev/null | cut -f1)"
  if [[ "$push_rc" -ne 0 ]]; then
    if [[ "$remote_head" == "$head" ]]; then
      echo "✓ Push reported an error but ${remote}/${branch} already holds ${head}; treating the push as landed"
      return 0
    fi
    echo "ERROR: uncertain push to ${remote}/${branch}: git push exited ${push_rc} and the remote branch is at ${remote_head:-<missing>}, expected ${head}; not retrying blindly -- re-fetch, revalidate and republish deliberately" >&2
    return 1
  fi
  if [[ "$remote_head" != "$head" ]]; then
    echo "ERROR: the push to $remote/$branch did not land: the remote branch is at ${remote_head:-<missing>}, expected $head" >&2
    return 1
  fi
  echo "✓ Pushed $ahead commit(s) to $remote/$branch"
}

agent_plugins_catalog_path() {
  local repo_root="${1:-}"
  if [[ -n "$repo_root" && -f "${repo_root}/scripts/lib/agent-plugins-catalog.json" ]]; then
    printf '%s\n' "${repo_root}/scripts/lib/agent-plugins-catalog.json"
    return 0
  fi
  printf '%s\n' "${AGENT_PLUGINS_CATALOG:-scripts/lib/agent-plugins-catalog.json}"
}

# --- Release-target policy (P7): one gate for every marketplace publisher --------------------------
# agent_plugins_validate_release_target SOURCE_ROOT VERSION APPROVED_SHA DEST_ROOT MANIFEST_REL...
# refuses unless all of the following hold, and records the verified values for the caller
# in AGENT_PLUGINS_TARGET_COMMIT (the tag commit M) and AGENT_PLUGINS_DEST_PARENT (the
# destination's recorded parent, origin/main at validation time):
#   * the tag vVERSION exists on the source repo and peels to the approved commit M;
#   * M is reachable from the source repo's main;
#   * a PUBLIC GitHub Release exists for the tag (gh api repos/<slug>/releases/tags/<tag>);
#     draft releases are refused, prereleases need SB_ALLOW_PRERELEASE_RELEASE=1, and the
#     release's target_commitish must be M -- a tag without a Release publishes nothing;
#   * the destination checkout is the canonical agent-plugins repo (its origin URL matches
#     AGENT_PLUGINS_REPO_URL, or the catalog's marketplaceRepo) on its marketplace branch
#     (catalog marketplaceBranch, default main), clean, with no unpushed commits, and its
#     HEAD still equals the fetched origin/<branch>: a moved remote is a "stale destination
#     parent" and the caller must revalidate, never push blindly;
#   * every listed destination manifest parses, holds no duplicate plugin names, and its
#     silver-bullet entry is not NEWER than VERSION (forward-only: equal version with an
#     equal live sha is a no-op the caller may skip; equal version with a different or
#     dead sha is a repair, never a no-op).
# Exit codes are the shared contract: 0 accepted; 1 refused (message on stderr).
# Nothing here writes to either repository.
agent_plugins_validate_release_target() {
  local source_root="$1" version="$2" approved="$3" dest_root="$4"
  shift 4
  local tag="v${version}" dest_branch expected_url actual_url branch upstream remote ahead
  local tag_commit release_json draft prerelease target slug manifest current_version
  local dest_parent

  if [[ "$approved" != "$(git -C "$source_root" rev-parse --verify --quiet "${approved}^{commit}" 2>/dev/null || true)" ]]; then
    echo "ERROR: approved source commit ${approved} does not exist in ${source_root}" >&2
    return 1
  fi
  tag_commit="$(agent_plugins_release_tag_commit "$source_root" "$version")" || return 1
  if [[ "$tag_commit" != "$approved" ]]; then
    echo "ERROR: approved source commit ${approved} is not the commit of release tag ${tag} (${tag_commit}); refusing to publish a different commit than the one that was approved" >&2
    return 1
  fi
  if ! git -C "$source_root" merge-base --is-ancestor "$approved" refs/heads/main 2>/dev/null; then
    echo "ERROR: release commit ${approved} is not reachable from ${source_root} main; the marketplace must only advertise commits on the source main branch" >&2
    return 1
  fi

  slug="$(agent_plugins_source_slug "$source_root")" || return 1
  if ! command -v gh >/dev/null 2>&1; then
    echo "ERROR: gh is required to confirm the public GitHub Release for ${version} (gh api repos/${slug}/releases/tags/${tag}); install it or run from a shell that has it" >&2
    return 1
  fi
  release_json="$(gh api "repos/${slug}/releases/tags/${tag}" 2>/dev/null)" || {
    echo "ERROR: no public GitHub Release exists for ${tag} in ${slug} (gh api repos/${slug}/releases/tags/${tag} failed); create the Release first: gh release create ${tag} --verify-tag" >&2
    return 1
  }
  draft="$(printf '%s' "$release_json" | jq -r '.draft // false' 2>/dev/null || true)"
  prerelease="$(printf '%s' "$release_json" | jq -r '.prerelease // false' 2>/dev/null || true)"
  target="$(printf '%s' "$release_json" | jq -r '.target_commitish // ""' 2>/dev/null || true)"
  if [[ "$draft" == "true" ]]; then
    echo "ERROR: the GitHub Release for ${tag} in ${slug} is a draft; publish it before the marketplace sync" >&2
    return 1
  fi
  if [[ "$prerelease" == "true" && "${SB_ALLOW_PRERELEASE_RELEASE:-0}" != "1" ]]; then
    echo "ERROR: the GitHub Release for ${tag} in ${slug} is a prerelease; refusing (set SB_ALLOW_PRERELEASE_RELEASE=1 to publish a prerelease deliberately)" >&2
    return 1
  fi
  if [[ "$target" != "$approved" ]]; then
    echo "ERROR: the GitHub Release for ${tag} in ${slug} has target_commitish ${target:-<empty>}, expected the approved commit ${approved}" >&2
    return 1
  fi

  [[ -d "$dest_root/.git" ]] || {
    echo "ERROR: marketplace repo root is not a git repository: $dest_root" >&2
    return 1
  }
  expected_url="$(agent_plugins_expected_ap_url "$source_root")"
  actual_url="$(git -C "$dest_root" remote get-url origin 2>/dev/null || true)"
  if [[ -z "$actual_url" || "$(agent_plugins_normalise_repo_url "$actual_url")" != "$(agent_plugins_normalise_repo_url "$expected_url")" ]]; then
    echo "ERROR: destination checkout $dest_root is not the canonical agent-plugins repo (origin is ${actual_url:-<unset>}, expected ${expected_url}); update it or point AGENT_PLUGINS_REPO_ROOT at the canonical checkout" >&2
    return 1
  fi
  dest_branch="$(agent_plugins_catalog_value "$source_root" '.marketplaceBranch // "main"')"
  branch="$(git -C "$dest_root" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [[ "$branch" != "$dest_branch" ]]; then
    echo "ERROR: destination checkout $dest_root is not on branch ${dest_branch} (it is on ${branch:-<detached>}); switch it to ${dest_branch} before publishing" >&2
    return 1
  fi
  upstream="$(agent_plugins_upstream "$dest_root")" || return 1
  remote="${upstream%%/*}"
  if ! git -C "$dest_root" fetch -q "$remote" "${upstream#*/}" 2>/dev/null; then
    echo "ERROR: could not fetch ${upstream} for $dest_root; check the network and the remote before publishing" >&2
    return 1
  fi
  dest_parent="$(git -C "$dest_root" rev-parse --verify --quiet "${upstream}^{commit}" 2>/dev/null || true)"
  if [[ "$(git -C "$dest_root" rev-parse HEAD)" != "$dest_parent" ]]; then
    ahead="$(git -C "$dest_root" rev-list --count "${upstream}..HEAD" 2>/dev/null || echo "?")"
    echo "ERROR: stale destination parent for $dest_root: HEAD is $(git -C "$dest_root" rev-parse HEAD), fetched ${upstream} is ${dest_parent:-<missing>} (${ahead} unpushed commit(s) on top of ${upstream}); re-run from a checkout that matches the fetched ${upstream}" >&2
    return 1
  fi

  local manifest_rel manifest
  for manifest_rel in "$@"; do
    manifest="$dest_root/$manifest_rel"
    [[ -f "$manifest" ]] || {
      echo "ERROR: marketplace manifest not found in destination checkout: $manifest" >&2
      return 1
    }
    if ! jq -e . "$manifest" >/dev/null 2>&1; then
      echo "ERROR: $manifest is not valid JSON" >&2
      return 1
    fi
    if ! jq -e '[.plugins[]? | select(.name=="silver-bullet")] | length > 0' "$manifest" >/dev/null 2>&1; then
      echo "ERROR: $manifest has no silver-bullet entry to sync" >&2
      return 1
    fi
    agent_plugins_require_unique_entries "$manifest" || return 1
    current_version="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version // ""' "$manifest" | head -n 1)"
    if [[ "$(agent_plugins_version_compare "$current_version" "$version")" == "gt" ]]; then
      echo "ERROR: $manifest already offers silver-bullet ${current_version}, newer than ${version}; marketplace updates are forward-only, refusing to downgrade" >&2
      return 1
    fi
  done

  # shellcheck disable=SC2034  # recorded for the caller (the batch publisher reads it)
  AGENT_PLUGINS_TARGET_COMMIT="$approved"
  # shellcheck disable=SC2034  # recorded for the caller (the batch publisher reads it)
  AGENT_PLUGINS_DEST_PARENT="$dest_parent"
}

# agent_plugins_catalog_value SOURCE_ROOT JQ_FILTER: the first source.path value of
# FILTER against the source tree's catalog (scripts/lib/agent-plugins-catalog.json in
# SOURCE_ROOT, falling back to AGENT_PLUGINS_CATALOG); empty when the catalog or the
# value is absent. Never fails: policy callers apply their own defaults.
agent_plugins_catalog_value() {
  local source_root="$1" filter="$2" catalog
  catalog="$(agent_plugins_catalog_path "$source_root")"
  [[ -f "$catalog" ]] || return 0
  jq -r "$filter" "$catalog" 2>/dev/null | head -n 1 || true
}

# agent_plugins_expected_ap_url SOURCE_ROOT: the canonical agent-plugins URL a
# destination checkout must match. AGENT_PLUGINS_REPO_URL (a clone/publish target
# override, used by the tests' local remotes) wins; otherwise the catalog's
# marketplaceRepo; otherwise the built-in canonical URL.
agent_plugins_expected_ap_url() {
  local source_root="$1" repo
  if [[ -n "${AGENT_PLUGINS_REPO_URL:-}" ]]; then
    printf '%s\n' "$AGENT_PLUGINS_REPO_URL"
    return 0
  fi
  repo="$(agent_plugins_catalog_value "$source_root" '.marketplaceRepo // empty')"
  if [[ -n "$repo" ]]; then
    case "$repo" in
      *://*|*@*:*) printf '%s\n' "$repo" ;;
      *) printf '%s\n' "https://github.com/${repo}" ;;
    esac
    return 0
  fi
  agent_plugins_repo_url
}

# agent_plugins_normalise_repo_url URL: print URL in one comparable form (https,
# host/repo, no trailing .git or slash). Plain local paths pass through unchanged:
# a test remote is its own identity and must match exactly.
agent_plugins_normalise_repo_url() {
  local url="$1"
  case "$url" in
    git@github.com:*)
      url="https://github.com/${url#git@github.com:}"
      ;;
    ssh://git@github.com/*)
      url="https://github.com/${url#ssh://git@github.com/}"
      ;;
    https://github.com/*|http://github.com/*)
      url="https://github.com/${url#*://github.com/}"
      ;;
    *)
      printf '%s\n' "$url"
      return 0
      ;;
  esac
  url="${url%.git}"
  printf '%s\n' "${url%/}"
}

# agent_plugins_source_slug SOURCE_ROOT: the owner/repo slug for gh api calls: the
# catalog's silver-bullet repo when present, else the source origin URL.
agent_plugins_source_slug() {
  local source_root="$1" slug url
  slug="$(agent_plugins_catalog_value "$source_root" '.plugins[] | select(.name=="silver-bullet") | .repo // empty')"
  [[ -n "$slug" ]] && { printf '%s\n' "$slug"; return 0; }
  url="$(git -C "$source_root" remote get-url origin 2>/dev/null || true)"
  url="$(agent_plugins_normalise_repo_url "$url")"
  slug="${url#https://github.com/}"
  slug="${slug#http://github.com/}"
  if [[ "$slug" == "$url" || -z "$slug" ]]; then
    # A bare/local origin carries no slug; look beside the source tree instead.
    slug="$(agent_plugins_catalog_value "$(dirname "$source_root")" '.plugins[] | select(.name=="silver-bullet") | .repo // empty' 2>/dev/null || true)"
  fi
  if [[ "$slug" == "$url" || -z "$slug" ]]; then
    echo "ERROR: cannot determine the GitHub slug of ${source_root} (no catalog repo and no github.com origin); set the catalog repo or the origin URL" >&2
    return 1
  fi
  printf '%s\n' "$slug"
}

# agent_plugins_version_compare A B: print eq/gt/lt comparing dotted-numeric version
# A against B (missing components count as 0). Equal is exactly eq; nothing else here
# is orderable, and a non-numeric side compares as empty (older), never newer.
agent_plugins_version_compare() {
  local a="$1" b="$2" i x y n
  local -a aparts bparts
  IFS='.' read -r -a aparts <<<"$a"
  IFS='.' read -r -a bparts <<<"$b"
  n=${#aparts[@]}
  [[ ${#bparts[@]} -gt $n ]] && n=${#bparts[@]}
  for ((i = 0; i < n; i++)); do
    x="${aparts[i]:-0}"
    y="${bparts[i]:-0}"
    [[ "$x" =~ ^[0-9]+$ ]] || x=0
    [[ "$y" =~ ^[0-9]+$ ]] || y=0
    if [[ $((10#$x)) -gt $((10#$y)) ]]; then
      printf '%s\n' gt
      return 0
    fi
    if [[ $((10#$x)) -lt $((10#$y)) ]]; then
      printf '%s\n' lt
      return 0
    fi
  done
  printf '%s\n' eq
}

# agent_plugins_require_unique_entries MANIFEST: refuse when two plugins share a name.
# A duplicate silver-bullet entry would make every later `.plugins[] | select(...)`
# rewrite or read both rows, so the publish would be ambiguous by construction.
agent_plugins_require_unique_entries() {
  local manifest="$1" dup
  dup="$(jq -r '[.plugins[]?.name] | group_by(.) | map(select(length > 1) | .[0]) | .[]' "$manifest" 2>/dev/null || true)"
  if [[ -n "$dup" ]]; then
    echo "ERROR: $manifest holds duplicate marketplace entries for plugin(s): $(printf '%s' "$dup" | tr '\n' ' '); remove the duplicates before publishing" >&2
    return 1
  fi
}

# agent_plugins_commit_exists SOURCE_ROOT SHA: true when SHA is a commit object the
# source repo knows. This is the dead-sha test: a row whose sha cannot be found here
# (well-formed or not) is never a no-op.
agent_plugins_commit_exists() {
  local source_root="$1" sha="$2"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || return 1
  if git -C "$source_root" cat-file -e "${sha}^{commit}" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

# agent_plugins_entry_needs_repair MANIFEST VERSION SHA SOURCE_ROOT [EXPECTED_PATH]:
# true (exit 1) when the silver-bullet row is not already exactly version=VERSION,
# source.ref=vVERSION, source.sha=SHA (a live commit in SOURCE_ROOT), and — when
# EXPECTED_PATH is given — source.path=EXPECTED_PATH. Equal version with a dead or
# different sha is a repair, never a no-op; equal version with the right live sha is
# the only no-op.
agent_plugins_entry_needs_repair() {
  local manifest="$1" version="$2" sha="$3" source_root="$4" expected_path="${5:-}"
  local row_version row_ref row_sha row_path
  row_version="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version // ""' "$manifest" 2>/dev/null | head -n 1)"
  row_ref="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.ref // ""' "$manifest" 2>/dev/null | head -n 1)"
  row_sha="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.sha // ""' "$manifest" 2>/dev/null | head -n 1)"
  row_path="$(jq -r '.plugins[] | select(.name=="silver-bullet") | .source.path // ""' "$manifest" 2>/dev/null | head -n 1)"
  [[ "$row_version" == "$version" ]] || return 1
  [[ "$row_ref" == "v${version}" ]] || return 1
  [[ "$row_sha" == "$sha" ]] || return 1
  agent_plugins_commit_exists "$source_root" "$row_sha" || return 1
  [[ -z "$expected_path" || "$row_path" == "$expected_path" ]] || return 1
  return 0
}

# agent_plugins_commit_signed_paths ROOT MESSAGE PATH...: commit PATH... in ONE commit
# signed with `git commit -S`. When signing fails (or the commit does not land), the
# staged paths are reset to HEAD and the working tree is left clean, exactly as it was
# before the call, and the function returns 1: a failed signature must never leave a
# half-prepared destination behind. Nothing staged is a successful no-op.
agent_plugins_commit_signed_paths() {
  local root="$1" message="$2"
  shift 2
  git -C "$root" add -- "$@" || return 1
  if git -C "$root" diff --cached --quiet -- "$@" 2>/dev/null; then
    return 0
  elif [[ $? -ne 1 ]]; then
    return 1
  fi
  if ! git -C "$root" commit -q -S -m "$message" -- "$@" 2>/dev/null; then
    git -C "$root" reset -q HEAD -- "$@" 2>/dev/null || true
    git -C "$root" checkout -q -- "$@" 2>/dev/null || true
    echo "ERROR: signing failed for the ${message} commit in ${root}; the destination tree was left clean and nothing was published" >&2
    return 1
  fi
}
