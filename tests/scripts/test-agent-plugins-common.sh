#!/usr/bin/env bash
# Behavior tests for scripts/lib/agent-plugins-common.sh (repo URL resolution,
# commit/push helper, catalog path). git is real but the "remote" is a local bare repo.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

LIB="$TL_REPO_ROOT/scripts/lib/agent-plugins-common.sh"
# shellcheck source=../../scripts/lib/agent-plugins-common.sh
source "$LIB"

# --- agent_plugins_repo_url ---
unset AGENT_PLUGINS_REPO_URL MARKETPLACE_REPO_URL CODEX_MARKETPLACE_REPO_URL
assert_eq "default repo url" "https://github.com/alo-labs/agent-plugins.git" "$(agent_plugins_repo_url)"
export AGENT_PLUGINS_REPO_URL="file:///x/y.git"
assert_eq "env override repo url" "file:///x/y.git" "$(agent_plugins_repo_url)"

# --- legacy url per host ---
export MARKETPLACE_REPO_URL="legacy-claude"
export CODEX_MARKETPLACE_REPO_URL="legacy-codex"
assert_eq "legacy claude" "legacy-claude" "$(agent_plugins_legacy_repo_url claude)"
assert_eq "legacy codex" "legacy-codex" "$(agent_plugins_legacy_repo_url codex)"
assert_eq "legacy unknown host is empty" "" "$(agent_plugins_legacy_repo_url bogus)"

# --- resolve: legacy wins, else unified ---
assert_eq "resolve prefers legacy" "legacy-codex" "$(resolve_agent_plugins_repo_url codex)"
assert_eq "resolve unknown host falls back to unified" "file:///x/y.git" "$(resolve_agent_plugins_repo_url bogus)"
assert_eq "resolve no host falls back to unified" "file:///x/y.git" "$(resolve_agent_plugins_repo_url)"

# --- commit and push helpers (a local bare repository stands in for the remote) ---
BARE="$TL_TMP/remote.git"
git init -q --bare -b main "$BARE"
WORK="$TL_TMP/work"
tl_git_repo "$WORK"
git -C "$WORK" checkout -q main
echo seed >"$WORK/m.json"
echo seed >"$WORK/notes.txt"
git -C "$WORK" add m.json notes.txt
git -C "$WORK" commit -q -m seed
git -C "$WORK" remote add origin "$BARE"
git -C "$WORK" push -q -u origin main

# Nothing to commit: no commit is made.
before="$(git -C "$WORK" rev-parse HEAD)"
rc=0; agent_plugins_commit_paths "$WORK" "noop" m.json || rc=$?
assert_eq "unchanged path: returns 0" "0" "$rc"
assert_eq "unchanged path: no commit" "$before" "$(git -C "$WORK" rev-parse HEAD)"

# Only the named path is committed (R8-19): an unrelated edit, a staged file and an
# untracked file in the marketplace checkout stay out of the bump commit.
echo bumped >"$WORK/m.json"
echo "work in progress" >"$WORK/notes.txt"
echo scratch >"$WORK/scratch-untracked.txt"
echo staged >"$WORK/staged.txt"; git -C "$WORK" add staged.txt
rc=0; agent_plugins_commit_paths "$WORK" "Bump m" m.json || rc=$?
assert_eq "commit of one path returns 0" "0" "$rc"
assert_eq "bump commit message" "Bump m" "$(git -C "$WORK" log -1 --format=%s)"
assert_eq "bump commit touches only the named path" "m.json" "$(git -C "$WORK" show --name-only --format= HEAD)"
assert_eq "unrelated edit left uncommitted" " M notes.txt" "$(git -C "$WORK" status --porcelain -- notes.txt)"
assert_eq "staged file left staged" "A  staged.txt" "$(git -C "$WORK" status --porcelain -- staged.txt)"
assert_eq "untracked file left untracked" "?? scratch-untracked.txt" "$(git -C "$WORK" status --porcelain -- scratch-untracked.txt)"

# A path with uncommitted changes is refused before the sync rewrites and commits it.
rc=0; out="$(agent_plugins_require_clean_path "$WORK" notes.txt 2>&1)" || rc=$?
assert_eq "dirty path refused" "1" "$rc"
assert_contains "dirty path named" "$out" "$WORK/notes.txt has uncommitted changes"
rc=0; agent_plugins_require_clean_path "$WORK" m.json || rc=$?
assert_eq "clean path accepted" "0" "$rc"
git -C "$WORK" checkout -q -- notes.txt; git -C "$WORK" reset -q -- staged.txt; rm -f "$WORK/staged.txt" "$WORK/scratch-untracked.txt"

# A local commit is pushed even though the working tree is clean (R13-01: the per-host
# scripts commit, the release wrapper pushes once at the end), and the remote is checked.
assert_eq "local commit not yet on the remote" 1 "$(git -C "$WORK" rev-list --count origin/main..HEAD)"
rc=0; AGENT_PLUGINS_SKIP_PUSH=1 agent_plugins_push "$WORK" || rc=$?
assert_eq "skip-push returns 0" "0" "$rc"
assert_eq "skip-push leaves the remote behind" "$before" "$(git -C "$BARE" rev-parse main)"
rc=0; out="$(agent_plugins_push "$WORK" 2>&1)" || rc=$?
assert_eq "push of a clean, ahead checkout returns 0" "0" "$rc"
assert_eq "push reaches the remote" "$(git -C "$WORK" rev-parse HEAD)" "$(git -C "$BARE" rev-parse main)"
assert_contains "push reported" "$out" "Pushed 1 commit(s) to origin/main"
rc=0; out="$(agent_plugins_push "$WORK" 2>&1)" || rc=$?
assert_eq "nothing unpushed: returns 0" "0" "$rc"
assert_eq "nothing unpushed: says nothing" "" "$out"

# A push that does not land (a remote hook rejects it) fails loudly.
cat >"$BARE/hooks/pre-receive" <<'HOOK'
#!/usr/bin/env bash
echo "rejected by test hook" >&2
exit 1
HOOK
chmod +x "$BARE/hooks/pre-receive"
echo rejected >"$WORK/m.json"; agent_plugins_commit_paths "$WORK" "Bump again" m.json
rc=0; out="$(bash -c 'set -euo pipefail; source "$1"; agent_plugins_push "$2"' _ "$LIB" "$WORK" 2>&1)" || rc=$?
assert_eq "rejected push fails" "1" "$rc"
assert_contains "remote rejection surfaced" "$out" "rejected by test hook"
rm -f "$BARE/hooks/pre-receive"

# A push reported as successful but not visible on the remote branch fails the check.
# (Subshell: the stub git must not shadow the real one for the rest of this file.)
REAL_GIT="$(command -v git)"
rm -f "$TL_BIN/git"; hash -r
mkdir -p "$TL_TMP/silent-bin"
printf '#!/usr/bin/env bash\nif [[ "$*" == *" push "* ]]; then exit 0; fi\nexec %s "$@"\n' "$REAL_GIT" >"$TL_TMP/silent-bin/git"
chmod +x "$TL_TMP/silent-bin/git"
rc=0; out="$(bash -c 'source "$1"; PATH="$3:$PATH"; hash -r; agent_plugins_push "$2"' _ "$LIB" "$WORK" "$TL_TMP/silent-bin" 2>&1)" || rc=$?
assert_eq "push that did not land fails" "1" "$rc"


# Publishable: an upstream to push to and no unpushed commits of anyone else's.
rc=0; out="$(agent_plugins_check_publishable "$WORK" 2>&1)" || rc=$?
assert_eq "unpushed commit refused" "1" "$rc"
assert_contains "unpushed commit explained" "$out" "$WORK has 1 unpushed commit(s) on top of origin/main"
git -C "$WORK" push -q origin main
rc=0; agent_plugins_check_publishable "$WORK" || rc=$?
assert_eq "pushed checkout is publishable" "0" "$rc"

# A remote that cannot be fetched is an error, not a silent comparison with a stale ref.
git -C "$WORK" remote set-url origin "$TL_TMP/does-not-exist.git"
rc=0; out="$(agent_plugins_check_publishable "$WORK" 2>&1)" || rc=$?
assert_eq "unreachable remote: not publishable" "1" "$rc"
assert_contains "unreachable remote explained" "$out" "could not fetch origin/main"
git -C "$WORK" remote set-url origin "$BARE"

# The release tag must be on origin too, unless a batch wrapper already checked it.
TAGSRC="$TL_TMP/tagsrc"; tl_git_repo "$TAGSRC"
TAGORIGIN="$TL_TMP/tagorigin.git"; git init -q --bare "$TAGORIGIN"
git -C "$TAGSRC" remote add origin "$TAGORIGIN"
git -C "$TAGSRC" tag -a v3.0.0 -m r
rc=0; out="$(agent_plugins_require_tag_on_origin "$TAGSRC" 3.0.0 2>&1)" || rc=$?
assert_eq "tag only local: refused" "1" "$rc"
assert_contains "tag only local explained" "$out" "release tag v3.0.0 is not on origin"
rc=0; AGENT_PLUGINS_SKIP_PUSH=1 agent_plugins_require_tag_on_origin "$TAGSRC" 3.0.0 || rc=$?
assert_eq "batch mode leaves the origin check to the wrapper" "0" "$rc"
rc=0; out="$(agent_plugins_require_tag_on_origin "$TAGSRC" 9.9.9 2>&1)" || rc=$?
assert_eq "tag missing everywhere: refused" "1" "$rc"
NOORIGIN="$TL_TMP/noorigin"; tl_git_repo "$NOORIGIN"; git -C "$NOORIGIN" tag -a v3.0.0 -m r
rc=0; out="$(agent_plugins_require_tag_on_origin "$NOORIGIN" 3.0.0 2>&1)" || rc=$?
assert_eq "no origin at all: refused" "1" "$rc"
git -C "$TAGSRC" push -q origin v3.0.0
rc=0; agent_plugins_require_tag_on_origin "$TAGSRC" 3.0.0 || rc=$?
assert_eq "tag on origin: accepted" "0" "$rc"

# A checkout behind its remote is fast-forwarded; a diverged one is refused (nothing is
# committed on top of a stale base that the push would then reject).
git -C "$WORK" push -q origin main
BEHIND="$TL_TMP/behind"; git clone -q "$BARE" "$BEHIND"
ADV="$TL_TMP/adv"; git clone -q "$BARE" "$ADV"
git -C "$ADV" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m advance
git -C "$ADV" push -q origin main
rc=0; agent_plugins_check_publishable "$BEHIND" || rc=$?
assert_eq "behind checkout is publishable after a fast-forward" "0" "$rc"
assert_eq "behind checkout now at the remote head" "$(git -C "$ADV" rev-parse HEAD)" "$(git -C "$BEHIND" rev-parse HEAD)"
git -C "$ADV" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m advance2
git -C "$ADV" push -q origin main
git -C "$BEHIND" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m local-only
rc=0; out="$(agent_plugins_check_publishable "$BEHIND" 2>&1)" || rc=$?
assert_eq "diverged checkout refused" "1" "$rc"
assert_contains "diverged checkout explained" "$out" "is behind origin/main and cannot be fast-forwarded"

# CI gate: green lets the publish through, red names the version and refuses.
CIREPO="$TL_TMP/cirepo"; tl_git_repo "$CIREPO"; git -C "$CIREPO" tag -a v4.0.0 -m r
rc=0; AGENT_PLUGINS_SKIP_PUSH=1 agent_plugins_require_green_ci "$CIREPO" 4.0.0 || rc=$?
assert_eq "batch mode leaves CI to the wrapper" "0" "$rc"
rc=0; out="$(agent_plugins_require_green_ci "$CIREPO" 9.9.9 2>&1)" || rc=$?
assert_eq "no tag: CI check refused" "1" "$rc"

NOUP="$TL_TMP/noup"
tl_git_repo "$NOUP"
rc=0; out="$(agent_plugins_check_publishable "$NOUP" 2>&1)" || rc=$?
assert_eq "no upstream: not publishable" "1" "$rc"
assert_contains "no upstream explained" "$out" "$NOUP does not track an upstream branch"
rc=0; out="$(agent_plugins_push "$NOUP" 2>&1)" || rc=$?
assert_eq "no upstream: push refused" "1" "$rc"

# --- JSON rewrite: atomic, in place, mode kept (R13-28) ---
JSONF="$TL_TMP/json/m.json"
mkdir -p "$TL_TMP/json"
printf '{"v": 1}\n' >"$JSONF"
chmod 644 "$JSONF"
rc=0; agent_plugins_json_rewrite "$JSONF" --arg v 2 '.v = ($v | tonumber)' || rc=$?
assert_eq "rewrite returns 0" "0" "$rc"
assert_eq "rewrite applied" "2" "$(jq -r .v "$JSONF")"
assert_eq "rewrite keeps mode 644" "644" "$(stat -c %a "$JSONF" 2>/dev/null || stat -f %Lp "$JSONF")"
chmod 640 "$JSONF"
agent_plugins_json_rewrite "$JSONF" '.w = true'
assert_eq "rewrite keeps mode 640" "640" "$(stat -c %a "$JSONF" 2>/dev/null || stat -f %Lp "$JSONF")"
assert_eq "no temporary file left" "m.json" "$(ls -A "$TL_TMP/json")"
before_json="$(<"$JSONF")"
rc=0; agent_plugins_json_rewrite "$JSONF" '.v |= error("boom")' 2>/dev/null || rc=$?
assert_eq "failing filter returns 1" "1" "$rc"
assert_eq "failing filter leaves the file byte-identical" "$before_json" "$(<"$JSONF")"
assert_eq "failing filter leaves no temporary file" "m.json" "$(ls -A "$TL_TMP/json")"

# --- argument parsing shared by the per-host sync scripts ---
agent_plugins_parse_sync_args
assert_eq "no args: in-repo mode" "0" "$AGENT_PLUGINS_PUBLISH"
assert_eq "no args: no version" "" "$AGENT_PLUGINS_VERSION"
agent_plugins_parse_sync_args --publish v2.0.0
assert_eq "--publish sets publish mode" "1" "$AGENT_PLUGINS_PUBLISH"
assert_eq "--publish keeps the version" "v2.0.0" "$AGENT_PLUGINS_VERSION"
agent_plugins_parse_sync_args 2.0.0
assert_eq "version alone: in-repo mode" "0" "$AGENT_PLUGINS_PUBLISH"
rc=0; out="$(agent_plugins_parse_sync_args --bogus 2>&1)" || rc=$?
assert_eq "unknown option refused" "1" "$rc"
assert_contains "unknown option named" "$out" "unknown option: --bogus"
rc=0; out="$(agent_plugins_parse_sync_args 1.0.0 2.0.0 2>&1)" || rc=$?
assert_eq "second version refused" "1" "$rc"
assert_contains "extra argument named" "$out" "unexpected argument: 2.0.0"

# --- release tag lookup ---
TAGREPO="$TL_TMP/tagrepo"
tl_git_repo "$TAGREPO"
rc=0; out="$(agent_plugins_release_tag_commit "$TAGREPO" 2.0.0 2>&1)" || rc=$?
assert_eq "missing tag refused" "1" "$rc"
assert_contains "missing tag explains the release order" "$out" "release tag v2.0.0 does not exist in $TAGREPO"
assert_contains "missing tag names the publish step" "$out" "sync-release-marketplace-versions.sh --publish 2.0.0"
git -C "$TAGREPO" tag -a v2.0.0 -m release
assert_eq "annotated tag resolves to its commit" "$(git -C "$TAGREPO" rev-parse HEAD)" "$(agent_plugins_release_tag_commit "$TAGREPO" 2.0.0)"
git -C "$TAGREPO" tag v3.0.0 "$(git -C "$TAGREPO" rev-parse 'HEAD^{tree}')"
rc=0; agent_plugins_release_tag_commit "$TAGREPO" 3.0.0 >/dev/null 2>&1 || rc=$?
assert_eq "a tag that is not a commit is refused" "1" "$rc"

# tag_commit_if_any: the commit when the tag exists, nothing (and success) when it does not.
assert_eq "tag_commit_if_any resolves an existing tag" "$(git -C "$TAGREPO" rev-parse HEAD)" "$(agent_plugins_tag_commit_if_any "$TAGREPO" 2.0.0)"
rc=0; out="$(agent_plugins_tag_commit_if_any "$TAGREPO" 9.9.9)" || rc=$?
assert_eq "tag_commit_if_any succeeds without the tag" "0" "$rc"
assert_eq "tag_commit_if_any prints nothing without the tag" "" "$out"
assert_eq "tag_commit_if_any ignores a tag that is not a commit" "" "$(agent_plugins_tag_commit_if_any "$TAGREPO" 3.0.0)"

# --- catalog path ---
REPO="$TL_TMP/repo"
mkdir -p "$REPO/scripts/lib"
echo '{}' >"$REPO/scripts/lib/agent-plugins-catalog.json"
assert_eq "catalog in repo root" "$REPO/scripts/lib/agent-plugins-catalog.json" "$(agent_plugins_catalog_path "$REPO")"
unset AGENT_PLUGINS_CATALOG
assert_eq "catalog default when repo lacks file" "scripts/lib/agent-plugins-catalog.json" "$(agent_plugins_catalog_path "$TL_TMP/empty")"
assert_eq "catalog default when no arg" "scripts/lib/agent-plugins-catalog.json" "$(agent_plugins_catalog_path)"
export AGENT_PLUGINS_CATALOG="/custom/cat.json"
assert_eq "catalog env override" "/custom/cat.json" "$(agent_plugins_catalog_path "$TL_TMP/empty")"

# --- release target policy: agent_plugins_validate_release_target and friends (P7) ---
# A stub gh answers `gh api repos/<slug>/releases/tags/<tag>` from GH_STUB_* env vars;
# the release target defaults to the tag commit in GH_STUB_REPO.
cat >"$TL_BIN/gh" <<'GHSTUB'
#!/usr/bin/env bash
if [[ "${GH_STUB_NOT_FOUND:-0}" == "1" ]]; then
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
tag=""
for a in "$@"; do tag="$a"; done
target="${GH_STUB_TARGET:-}"
if [[ -z "$target" ]]; then
  target="$(git -C "${GH_STUB_REPO:?GH_STUB_REPO unset}" rev-parse "${tag##*/}^{commit}" 2>/dev/null)"
fi
jq -cn --arg tag "${tag##*/}" --arg target "$target" \
  --argjson draft "${GH_STUB_DRAFT:-false}" --argjson prerelease "${GH_STUB_PRERELEASE:-false}" \
  '{tag_name: $tag, target_commitish: $target, draft: $draft, prerelease: $prerelease}'
GHSTUB
chmod +x "$TL_BIN/gh"

# Source repo: main containing the release commit, tag v2.0.0 on it, both pushed to origin.
PT_SRC="$TL_TMP/pt-src"
tl_git_repo "$PT_SRC"
git -C "$PT_SRC" checkout -q main
echo release >"$PT_SRC/release.txt"
git -C "$PT_SRC" add release.txt
git -C "$PT_SRC" commit -q -m "release 2.0.0"
git -C "$PT_SRC" tag -a v2.0.0 -m "Release 2.0.0"
PT_M="$(git -C "$PT_SRC" rev-parse 'v2.0.0^{commit}')"
PT_SRC_BARE="$TL_TMP/pt-src.git"
git init -q --bare -b main "$PT_SRC_BARE"
git -C "$PT_SRC" remote add origin "$PT_SRC_BARE"
git -C "$PT_SRC" push -q -u origin main v2.0.0
export GH_STUB_REPO="$PT_SRC"

# Catalog for the source tree: canonical AP repo + the silver-bullet slug source.
mkdir -p "$PT_SRC/scripts/lib"
jq -n '{marketplaceRepo: "alo-labs/agent-plugins", marketplaceBranch: "main",
        plugins: [{name: "silver-bullet", repo: "alo-exp/silver-bullet"}]}' \
  >"$PT_SRC/scripts/lib/agent-plugins-catalog.json"

# AP checkout: bare remote plus a work clone on main holding both manifests.
pt_manifest() {
  local file="$1" ver="$2" sha="$3"
  mkdir -p "$(dirname "$file")"
  jq -n --arg v "$ver" --arg sha "$sha" \
    '{name: "m", plugins: [{name: "silver-bullet", version: $v,
        source: ({source: "github", repo: "alo-exp/silver-bullet", ref: ("v" + $v)}
                 + (if $sha == "" then {} else {sha: $sha} end))}]}' >"$file"
}
PT_AP_BARE="$TL_TMP/pt-ap.git"
git init -q --bare -b main "$PT_AP_BARE"
PT_AP="$TL_TMP/pt-ap"
git init -q -b main "$PT_AP"
git -C "$PT_AP" config user.email "test@example.com"
git -C "$PT_AP" config user.name "Test"
git -C "$PT_AP" config commit.gpgsign false
pt_manifest "$PT_AP/.claude-plugin/marketplace.json" 0.0.1 ""
pt_manifest "$PT_AP/.agents/plugins/marketplace.json" 0.0.1 ""
git -C "$PT_AP" add -A
git -C "$PT_AP" commit -q -m seed
git -C "$PT_AP" remote add origin "$PT_AP_BARE"
git -C "$PT_AP" push -q -u origin main
export AGENT_PLUGINS_REPO_URL="$PT_AP_BARE" PT_AP PT_AP_BARE
PT_PARENT="$(git -C "$PT_AP" rev-parse HEAD)"

pt_validate() {
  local out_file="$TL_TMP/pt.out" err_file="$TL_TMP/pt.err"
  local saved_target="${GH_STUB_TARGET:-}" saved_draft="${GH_STUB_DRAFT:-}" saved_pre="${GH_STUB_PRERELEASE:-}"
  if [[ -n "$saved_target" ]]; then GH_STUB_TARGET="$saved_target"; else unset GH_STUB_TARGET; fi
  if [[ -n "$saved_draft" ]]; then GH_STUB_DRAFT="$saved_draft"; else unset GH_STUB_DRAFT; fi
  if [[ -n "$saved_pre" ]]; then GH_STUB_PRERELEASE="$saved_pre"; else unset GH_STUB_PRERELEASE; fi
  PT_RC=0
  agent_plugins_validate_release_target "$@" >"$out_file" 2>"$err_file" || PT_RC=$?
  # shellcheck disable=SC2034  # PT_OUT is read by the assertions below
  PT_OUT="$(cat "$out_file")"
  PT_ERR="$(cat "$err_file")"
}
PT_CLAUDE=.claude-plugin/marketplace.json
PT_CODEX=.agents/plugins/marketplace.json

pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE" "$PT_CODEX"
assert_eq "policy: happy path accepted" "0" "$PT_RC"
assert_eq "policy: target commit recorded" "$PT_M" "${AGENT_PLUGINS_TARGET_COMMIT:-<unset>}"
assert_eq "policy: destination parent recorded" "$PT_PARENT" "${AGENT_PLUGINS_DEST_PARENT:-<unset>}"

# No GitHub Release for the tag: refused, however green the commit.
GH_STUB_NOT_FOUND=1 pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: existing tag without a Release refused" "1" "$PT_RC"
assert_contains "policy: missing Release explained" "$PT_ERR" "no public GitHub Release"
GH_STUB_DRAFT=true pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: draft Release refused" "1" "$PT_RC"
assert_contains "policy: draft explained" "$PT_ERR" "draft"
GH_STUB_PRERELEASE=true pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: prerelease Release refused by default" "1" "$PT_RC"
assert_contains "policy: prerelease explained" "$PT_ERR" "prerelease"
rc=0; SB_ALLOW_PRERELEASE_RELEASE=1 agent_plugins_validate_release_target "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE" >/dev/null 2>&1 || rc=$?
assert_eq "policy: prerelease accepted when explicitly allowed" "0" "$rc"
GH_STUB_TARGET="1111111111111111111111111111111111111111" pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: Release targeting another commit refused" "1" "$PT_RC"
assert_contains "policy: wrong release target explained" "$PT_ERR" "target_commitish"

# The approved commit must be the tag commit, and must be reachable from source main.
PT_OTHER="$(git -C "$PT_SRC" rev-parse HEAD~1)"
pt_validate "$PT_SRC" 2.0.0 "$PT_OTHER" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: approved commit differing from the tag refused" "1" "$PT_RC"
assert_contains "policy: approved mismatch explained" "$PT_ERR" "approved"
PT_SRC2="$TL_TMP/pt-src2"
tl_git_repo "$PT_SRC2"
git -C "$PT_SRC2" checkout -q main
PT_ORPHAN="$(git -C "$PT_SRC2" commit-tree "$(git -C "$PT_SRC2" rev-parse 'HEAD^{tree}')" -m orphan)"
git -C "$PT_SRC2" tag -a v2.0.0 -m orphan "$PT_ORPHAN"
PT_SRC2_BARE="$TL_TMP/pt-src2.git"
git init -q --bare -b main "$PT_SRC2_BARE"
git -C "$PT_SRC2" remote add origin "$PT_SRC2_BARE"
git -C "$PT_SRC2" push -q -u origin main v2.0.0
GH_STUB_REPO="$PT_SRC2" GH_STUB_TARGET="$PT_ORPHAN" pt_validate "$PT_SRC2" 2.0.0 "$PT_ORPHAN" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: tag commit unreachable from main refused" "1" "$PT_RC"
assert_contains "policy: unreachable explained" "$PT_ERR" "not reachable from"

# Destination: canonical checkout, on main, parent equal to fetched origin/main.
PT_OTHER_BARE="$TL_TMP/pt-other.git"
git init -q --bare -b main "$PT_OTHER_BARE"
git -C "$PT_AP" remote set-url origin "$PT_OTHER_BARE"
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: non-canonical checkout refused" "1" "$PT_RC"
assert_contains "policy: non-canonical explained" "$PT_ERR" "not the canonical"
git -C "$PT_AP" remote set-url origin "$PT_AP_BARE"
git -C "$PT_AP" checkout -q -b feature/pt
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: checkout off main refused" "1" "$PT_RC"
assert_contains "policy: wrong branch explained" "$PT_ERR" "not on branch main"
git -C "$PT_AP" checkout -q main
git -C "$PT_AP" branch -q -D feature/pt
PT_ADV="$TL_TMP/pt-adv"
git clone -q "$PT_AP_BARE" "$PT_ADV"
git -C "$PT_ADV" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m advance
git -C "$PT_ADV" push -q origin main
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: stale destination parent refused" "1" "$PT_RC"
assert_contains "policy: stale parent explained" "$PT_ERR" "stale destination parent"
git -C "$PT_AP" fetch -q origin main
git -C "$PT_AP" reset -q --hard origin/main
git -C "$PT_AP" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m local-only
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: unpushed destination commit refused" "1" "$PT_RC"
assert_contains "policy: unpushed explained" "$PT_ERR" "unpushed commit(s) on top of origin/main"
git -C "$PT_AP" reset -q --hard origin/main
PT_PARENT="$(git -C "$PT_AP" rev-parse HEAD)"

# Forward-only: a newer AP version is refused; equal version is a repair, not a refusal.
pt_manifest "$PT_AP/.claude-plugin/marketplace.json" 9.9.9 ""
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: newer AP version refused" "1" "$PT_RC"
assert_contains "policy: newer version explained" "$PT_ERR" "9.9.9, newer than 2.0.0"
git -C "$PT_AP" checkout -q -- "$PT_CLAUDE"
jq '.plugins += [.plugins[0]]' "$PT_AP/.claude-plugin/marketplace.json" >"$TL_TMP/pt-dup.json"
cp "$TL_TMP/pt-dup.json" "$PT_AP/.claude-plugin/marketplace.json"
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE"
assert_eq "policy: duplicate entries refused" "1" "$PT_RC"
assert_contains "policy: duplicate explained" "$PT_ERR" "duplicate marketplace entries"
git -C "$PT_AP" checkout -q -- "$PT_CLAUDE"
pt_validate "$PT_SRC" 2.0.0 "$PT_M" "$PT_AP" "$PT_CLAUDE" "$PT_CODEX"
assert_eq "policy: clean checkout accepted again" "0" "$PT_RC"

# Entry comparison: ref, version AND sha (and path when given); a dead sha is a repair.
PT_DEAD="1111111111111111111111111111111111111111"
pt_manifest "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M"
rc=0; agent_plugins_entry_needs_repair "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M" "$PT_SRC" || rc=$?
assert_eq "repair check: equal row with live sha is current" "0" "$rc"
pt_manifest "$TL_TMP/pt-entry.json" 2.0.0 "$PT_DEAD"
rc=0; agent_plugins_entry_needs_repair "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M" "$PT_SRC" || rc=$?
assert_eq "repair check: dead sha on an equal row needs repair" "1" "$rc"
pt_manifest "$TL_TMP/pt-entry.json" 2.0.0 ""
rc=0; agent_plugins_entry_needs_repair "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M" "$PT_SRC" || rc=$?
assert_eq "repair check: missing sha needs repair" "1" "$rc"
pt_manifest "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M"
jq '.plugins[0].source.ref = "v0.0.1"' "$TL_TMP/pt-entry.json" >"$TL_TMP/pt-entry2.json" && cp "$TL_TMP/pt-entry2.json" "$TL_TMP/pt-entry.json"
rc=0; agent_plugins_entry_needs_repair "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M" "$PT_SRC" || rc=$?
assert_eq "repair check: wrong ref needs repair" "1" "$rc"
pt_manifest "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M"
jq '.plugins[0].source.path = "plugins/wrong"' "$TL_TMP/pt-entry.json" >"$TL_TMP/pt-entry2.json" && cp "$TL_TMP/pt-entry2.json" "$TL_TMP/pt-entry.json"
rc=0; agent_plugins_entry_needs_repair "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M" "$PT_SRC" "plugins/silver-bullet" || rc=$?
assert_eq "repair check: wrong path needs repair" "1" "$rc"
rc=0; agent_plugins_entry_needs_repair "$TL_TMP/pt-entry.json" 2.0.0 "$PT_M" "$PT_SRC" || rc=$?
assert_eq "repair check: path ignored when not expected" "0" "$rc"
rc=0; agent_plugins_commit_exists "$PT_SRC" "$PT_M" || rc=$?
assert_eq "commit exists: release commit found" "0" "$rc"
rc=0; agent_plugins_commit_exists "$PT_SRC" "$PT_DEAD" || rc=$?
assert_eq "commit exists: dead sha not found" "1" "$rc"

# Version comparison and URL normalisation.
assert_eq "version compare: equal" "eq" "$(agent_plugins_version_compare 2.0.0 2.0.0)"
assert_eq "version compare: newer" "gt" "$(agent_plugins_version_compare 9.9.9 2.0.0)"
assert_eq "version compare: older" "lt" "$(agent_plugins_version_compare 0.0.1 2.0.0)"
assert_eq "version compare: minor newer" "gt" "$(agent_plugins_version_compare 2.1.0 2.0.9)"
assert_eq "normalise: https without .git" "https://github.com/alo-labs/agent-plugins" \
  "$(agent_plugins_normalise_repo_url https://github.com/alo-labs/agent-plugins)"
assert_eq "normalise: https with .git" "https://github.com/alo-labs/agent-plugins" \
  "$(agent_plugins_normalise_repo_url https://github.com/alo-labs/agent-plugins.git)"
assert_eq "normalise: ssh form" "https://github.com/alo-labs/agent-plugins" \
  "$(agent_plugins_normalise_repo_url git@github.com:alo-labs/agent-plugins.git)"
assert_eq "normalise: ssh url form" "https://github.com/alo-labs/agent-plugins" \
  "$(agent_plugins_normalise_repo_url ssh://git@github.com/alo-labs/agent-plugins.git)"
assert_eq "normalise: plain path unchanged" "$PT_AP_BARE" \
  "$(agent_plugins_normalise_repo_url "$PT_AP_BARE")"
assert_eq "expected AP url: env override wins" "$PT_AP_BARE" "$(agent_plugins_expected_ap_url "$PT_SRC")"
assert_eq "expected AP url: catalog fallback" "https://github.com/alo-labs/agent-plugins" \
  "$(AGENT_PLUGINS_REPO_URL='' agent_plugins_expected_ap_url "$PT_SRC")"
assert_eq "source slug from catalog" "alo-exp/silver-bullet" "$(agent_plugins_source_slug "$PT_SRC")"
git -C "$PT_SRC" remote set-url origin "git@github.com:o/sb.git"
mv "$PT_SRC/scripts/lib/agent-plugins-catalog.json" "$TL_TMP/good-catalog.json"
rc=0; out="$(agent_plugins_source_slug "$PT_SRC")" || rc=$?
assert_eq "source slug falls back to origin" "o/sb" "$out"
assert_eq "source slug fallback returns 0" "0" "$rc"
mv "$TL_TMP/good-catalog.json" "$PT_SRC/scripts/lib/agent-plugins-catalog.json"
git -C "$PT_SRC" remote set-url origin "$PT_SRC_BARE"

# Unique entries helper, directly.
rc=0; out="$(agent_plugins_require_unique_entries "$PT_AP/$PT_CLAUDE" 2>&1)" || rc=$?
assert_eq "unique entries: clean manifest accepted" "0" "$rc"
cp "$TL_TMP/pt-dup.json" "$TL_TMP/pt-dup2.json"
rc=0; out="$(agent_plugins_require_unique_entries "$TL_TMP/pt-dup2.json" 2>&1)" || rc=$?
assert_eq "unique entries: duplicate refused" "1" "$rc"
assert_contains "unique entries: duplicate named" "$out" "duplicate marketplace entries"

# Signed destination commit: success signs both paths at once; failure resets the tree.
PT_SIGN="$TL_TMP/pt-sign"
tl_git_repo "$PT_SIGN"
git -C "$PT_SIGN" checkout -q main
echo one >"$PT_SIGN/a.txt"; echo two >"$PT_SIGN/b.txt"
git -C "$PT_SIGN" add a.txt b.txt
git -C "$PT_SIGN" commit -q -m seed
cat >"$TL_TMP/fake-gpg" <<'FAKEGPG'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "-----BEGIN PGP SIGNATURE-----" "" "ZmFrZQ==" "-----END PGP SIGNATURE-----"
printf '[GNUPG:] SIG_CREATED D 1 8 00 1700000000 AAAABBBB\n' >&2
FAKEGPG
cat >"$TL_TMP/fail-gpg" <<'FAILGPG'
#!/usr/bin/env bash
cat >/dev/null
echo "fake gpg: no key" >&2
exit 1
FAILGPG
chmod +x "$TL_TMP/fake-gpg" "$TL_TMP/fail-gpg"
git -C "$PT_SIGN" config gpg.program "$TL_TMP/fake-gpg"
git -C "$PT_SIGN" config user.signingkey "T"
echo one2 >"$PT_SIGN/a.txt"; echo two2 >"$PT_SIGN/b.txt"
rc=0; agent_plugins_commit_signed_paths "$PT_SIGN" "Bump both" a.txt b.txt 2>"$TL_TMP/pt-sign.err" || rc=$?
assert_eq "signed commit: returns 0" "0" "$rc"
assert_eq "signed commit: subject" "Bump both" "$(git -C "$PT_SIGN" log -1 --format=%s)"
assert_contains "signed commit: signature present" "$(git -C "$PT_SIGN" cat-file commit HEAD)" "gpgsig -----BEGIN PGP SIGNATURE-----"
assert_eq "signed commit: both paths in one commit" "$(printf 'a.txt\nb.txt')" "$(git -C "$PT_SIGN" show --name-only --format= HEAD)"
assert_eq "signed commit: tree clean" "" "$(git -C "$PT_SIGN" status --porcelain)"
SIGN_HEAD="$(git -C "$PT_SIGN" rev-parse HEAD)"
git -C "$PT_SIGN" config gpg.program "$TL_TMP/fail-gpg"
echo one3 >"$PT_SIGN/a.txt"; echo two3 >"$PT_SIGN/b.txt"
rc=0; out="$(agent_plugins_commit_signed_paths "$PT_SIGN" "Never" a.txt b.txt 2>&1)" || rc=$?
assert_eq "failed signing: returns 1" "1" "$rc"
assert_contains "failed signing: explained" "$out" "signing failed"
assert_eq "failed signing: no commit made" "$SIGN_HEAD" "$(git -C "$PT_SIGN" rev-parse HEAD)"
assert_eq "failed signing: tree left clean" "" "$(git -C "$PT_SIGN" status --porcelain)"
assert_eq "failed signing: files restored" "one2" "$(cat "$PT_SIGN/a.txt")"
rc=0; agent_plugins_commit_signed_paths "$PT_SIGN" "noop" a.txt b.txt || rc=$?
assert_eq "signed commit: nothing staged returns 0" "0" "$rc"
assert_eq "signed commit: noop makes no commit" "$SIGN_HEAD" "$(git -C "$PT_SIGN" rev-parse HEAD)"

# Push with a recorded parent: drift refused before pushing; an uncertain push that
# landed is a success, one that landed elsewhere (or nowhere) is a failure.
git -C "$PT_AP" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m bump
rc=0; out="$(agent_plugins_push "$PT_AP" "$PT_PARENT" 2>&1)" || rc=$?
assert_eq "push with parent: recorded parent pushes" "0" "$rc"
assert_eq "push with parent: remote at HEAD" "$(git -C "$PT_AP" rev-parse HEAD)" "$(git -C "$PT_AP_BARE" rev-parse main)"
PT_PARENT="$(git -C "$PT_AP" rev-parse HEAD)"
git -C "$PT_ADV" fetch -q origin
git -C "$PT_ADV" reset -q --hard origin/main
git -C "$PT_ADV" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m drift
git -C "$PT_ADV" push -q origin main
git -C "$PT_AP" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m mine
rc=0; out="$(agent_plugins_push "$PT_AP" "$PT_PARENT" 2>&1)" || rc=$?
assert_eq "push with parent: drifted parent refused" "1" "$rc"
assert_contains "push with parent: drift explained" "$out" "no longer matches"
assert_eq "push with parent: drifted remote untouched" "$(git -C "$PT_ADV" rev-parse HEAD)" "$(git -C "$PT_AP_BARE" rev-parse main)"
git -C "$PT_AP" fetch -q origin main
git -C "$PT_AP" reset -q --hard origin/main
PT_PARENT="$(git -C "$PT_AP" rev-parse HEAD)"

REAL_GIT="$(command -v git)"
# the git stubs below run in a child shell: everything they use must be exported
export REAL_GIT PT_ADV
hash -r; tl_stub git 'if [[ "$*" == *" push origin HEAD:refs/heads/main" ]]; then "$REAL_GIT" -C "$PT_AP" push -q "$PT_AP_BARE" "HEAD:refs/heads/main" >/dev/null 2>&1; exit 1; fi; exec "$REAL_GIT" "$@"'; hash -r
git -C "$PT_AP" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m landed-later
rc=0; out="$(agent_plugins_push "$PT_AP" "$PT_PARENT" 2>&1)" || rc=$?
assert_eq "uncertain push that landed: reported success" "0" "$rc"
assert_contains "uncertain push that landed: explained" "$out" "already holds"
assert_eq "uncertain push that landed: remote at HEAD" "$(git -C "$PT_AP" rev-parse HEAD)" "$(git -C "$PT_AP_BARE" rev-parse main)"
rm -f "$TL_BIN/git"; hash -r
PT_PARENT="$(git -C "$PT_AP" rev-parse HEAD)"

hash -r; tl_stub git 'if [[ "$*" == *" push origin HEAD:refs/heads/main" ]]; then exit 1; fi; exec "$REAL_GIT" "$@"'; hash -r
git -C "$PT_AP" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m nowhere
rc=0; out="$(agent_plugins_push "$PT_AP" "$PT_PARENT" 2>&1)" || rc=$?
assert_eq "uncertain push that did not land: fails" "1" "$rc"
assert_contains "uncertain push that did not land: explained" "$out" "uncertain"
assert_eq "uncertain push that did not land: remote unchanged" "$PT_PARENT" "$(git -C "$PT_AP_BARE" rev-parse main)"
rm -f "$TL_BIN/git"; hash -r
git -C "$PT_AP" fetch -q origin main
git -C "$PT_AP" reset -q --hard origin/main
git -C "$PT_ADV" fetch -q origin main
git -C "$PT_ADV" reset -q --hard origin/main
PT_PARENT="$(git -C "$PT_AP" rev-parse HEAD)"

PT_ADV_BEFORE="$(git -C "$PT_ADV" rev-parse HEAD)"
PT_CWD_HEAD_BEFORE="$(git rev-parse -q --verify HEAD 2>/dev/null || true)"
hash -r; tl_stub git 'if [[ "$*" == *" push origin HEAD:refs/heads/main" ]]; then "$REAL_GIT" -C "$PT_ADV" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m elsewhere >/dev/null 2>&1; "$REAL_GIT" -C "$PT_ADV" push -q "$PT_AP_BARE" main >/dev/null 2>&1; exit 1; fi; exec "$REAL_GIT" "$@"'; hash -r
git -C "$PT_AP" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m mine-elsewhere
rc=0; out="$(agent_plugins_push "$PT_AP" "$PT_PARENT" 2>&1)" || rc=$?
assert_eq "uncertain push landed elsewhere: fails" "1" "$rc"
assert_contains "uncertain push landed elsewhere: explained" "$out" "uncertain push"
assert_eq "uncertain push landed elsewhere: remote is the other commit" "$(git -C "$PT_ADV" rev-parse HEAD)" "$(git -C "$PT_AP_BARE" rev-parse main)"
if [[ "$(git -C "$PT_ADV" rev-parse HEAD)" != "$PT_ADV_BEFORE" ]]; then pt_adv_moved=moved; else pt_adv_moved=unmoved; fi
assert_eq "uncertain push landed elsewhere: the other commit was made in the advancing clone" "moved" "$pt_adv_moved"
assert_eq "uncertain push landed elsewhere: the working directory's HEAD is untouched" "$PT_CWD_HEAD_BEFORE" "$(git rev-parse -q --verify HEAD 2>/dev/null || true)"
rm -f "$TL_BIN/git"; hash -r
git -C "$PT_AP" fetch -q origin main
git -C "$PT_AP" reset -q --hard origin/main
unset AGENT_PLUGINS_REPO_URL GH_STUB_REPO GH_STUB_TARGET GH_STUB_DRAFT GH_STUB_PRERELEASE GH_STUB_NOT_FOUND


tl_results
