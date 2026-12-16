#!/usr/bin/env bash
# sync-release-marketplace-versions.sh with the real per-host sync scripts against local git
# remotes; only the package syncs, the pre-release gate and the CI check are stubbed.
#   <version>            pre-release gate, then this repository's manifests only (no clone)
#   --publish <version>  only after the release tag is on origin and its commit is green:
#                        one clone, the three hosts commit, one push that must land
# Also: argument validation, refusal of a checkout holding someone else's commits, host
# failures, clone failure (R13-19) and temp-dir hygiene.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
# shellcheck source=tests/lib/j-install-sync-helpers.sh
source "$TL_REPO_ROOT/tests/lib/j-install-sync-helpers.sh"
# shellcheck source=tests/lib/offline-tools.sh
source "$TL_REPO_ROOT/tests/lib/offline-tools.sh"
sb_offline_tools_install "$TL_TMP/offline-bin"
j_git_identity
cd "$TL_TMP"

# P7: a stub gh answers the central policy's public-release lookup from GH_STUB_*
# env vars (throwaway bare remotes stand in for GitHub); GH_STUB_TARGET is exported by
# prepared_tree/release_tree with the fixture tree's tag commit.
mkdir -p "$TL_TMP/bin2"
cat >"$TL_TMP/bin2/gh" <<'GHSTUB'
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
chmod +x "$TL_TMP/bin2/gh"
cat >"$TL_TMP/bin2/fake-gpg" <<'PREFAKEGPG'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "-----BEGIN PGP SIGNATURE-----" "" "ZmFrZQ==" "-----END PGP SIGNATURE-----"
printf '[GNUPG:] SIG_CREATED D 1 8 00 1700000000 AAAABBBB\n' >&2
PREFAKEGPG
chmod +x "$TL_TMP/bin2/fake-gpg"
# The batch clones the destination itself, so repo-local signer config cannot be seeded
# there; carry the fake signer via env config slot 2 (j_git_identity set slots 0 and 1).
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_2=gpg.program GIT_CONFIG_VALUE_2="$TL_TMP/bin2/fake-gpg"
# make_plain_clone: like j_clone_remote but the clone inherits the working fake signer
# via repo-local config (the batch's signed commit), without any user.key.
make_plain_clone() { j_clone_remote "$1"; sb_sign "$1" fake-gpg; }
export PATH="$TL_TMP/bin2:$PATH"
# sb_sign: point a checkout at a (fake) signer.
sb_sign() { git -C "$1" config gpg.program "$TL_TMP/bin2/$2"; git -C "$1" config user.signingkey T; }
T="$TL_TMP/tree"
ORIGIN="$TL_TMP/sb-origin.git"
LOG="$TL_TMP/calls.log"
mkdir -p "$TL_TMP/tmpdir"
CLAUDE_MF=.claude-plugin/marketplace.json
CODEX_MF=.agents/plugins/marketplace.json
CODEX_PJ=plugins/silver-bullet/.codex-plugin/plugin.json
# new_tree: a Silver Bullet repository at 2.0.0 with stale marketplace manifests, pushed to
# its own origin, holding the real sync scripts and stub package syncs, gate and CI check.
new_tree() {
  rm -rf "$T" "$ORIGIN"
  mkdir -p "$T/scripts/lib" "$T/.claude-plugin" \
    "$T/plugins/silver-bullet/.codex-plugin"
  local s
  for s in sync-release-marketplace-versions.sh sync-marketplace-version.sh \
    sync-codex-marketplace-version.sh; do
    cp "$TL_REPO_ROOT/scripts/$s" "$T/scripts/"
  done
  cp "$TL_REPO_ROOT/scripts/lib/agent-plugins-common.sh" "$TL_REPO_ROOT/scripts/lib/release-bypass-audit.sh" "$TL_REPO_ROOT/scripts/lib/agent-plugins-catalog.json" "$T/scripts/lib/"
  mkdir -p "$T/hooks/lib"; cp "$TL_REPO_ROOT/hooks/lib/runtime-paths.sh" "$T/hooks/lib/"
  jq -n '{version: "2.0.0"}' >"$T/package.json"
  jq -n '{name: "silver-bullet", version: "2.0.0"}' >"$T/.claude-plugin/plugin.json"
  jq -n '{name: "silver-bullet", version: "1.0.0", config_version: "1.0.0"}' >"$T/$CODEX_PJ"
  j_marketplace_json '{"source":"github","repo":"o/sb"}' >"$T/$CLAUDE_MF"
  cat >"$T/scripts/sync-codex-package.sh" <<STUB
#!/usr/bin/env bash
echo "codex-package" >>"$LOG"
STUB
  cat >"$T/scripts/pre-release-gate.sh" <<GATE
#!/usr/bin/env bash
echo "gate" >>"$LOG"
exit "\${GATE_RC:-0}"
GATE
  cat >"$T/scripts/verify-release-commit-ci.sh" <<CI
#!/usr/bin/env bash
echo "ci \$*" >>"$LOG"
exit "\${CI_RC:-0}"
CI
  chmod +x "$T"/scripts/*.sh
  git init -q -b main "$T"
  git -C "$T" add -A
  git -C "$T" commit -q -m "release commit"
  git init -q --bare -b main "$ORIGIN"
  git -C "$T" remote add origin "$ORIGIN"
  git -C "$T" push -q -u origin main
  : >"$LOG"
}
# release_tree: new_tree with the in-repo manifests aligned, committed, tagged v2.0.0 and pushed.
release_tree() {
  new_tree
  run_release env SB_SKIP_PRE_RELEASE_GATE=1 bash "$SCRIPT" 2.0.0 >/dev/null
  git -C "$T" add -A
  git -C "$T" commit -q -m "chore(release): 2.0.0"
  git -C "$T" tag -a v2.0.0 -m "Release 2.0.0"
  git -C "$T" push -q origin main v2.0.0
  GH_STUB_TARGET="$(git -C "$T" rev-parse 'v2.0.0^{commit}')"; export GH_STUB_TARGET
  : >"$LOG"
}
SCRIPT="$T/scripts/sync-release-marketplace-versions.sh"
run_release() {
  tl_run env -u AGENT_PLUGINS_REPO_ROOT \
    -u MARKETPLACE_REPO_URL -u CODEX_MARKETPLACE_REPO_URL \
    "AGENT_PLUGINS_REPO_URL=${J_REMOTE:-}" \
    TMPDIR="$TL_TMP/tmpdir" timeout 60 "$@"
}
remote_sb() { git -C "$J_REMOTE" show "main:$1" | jq -r --arg k "$2" '.plugins[] | select(.name=="silver-bullet") | getpath($k | split("."))'; }

# --- arguments ---------------------------------------------------------------------
new_tree
run_release bash "$SCRIPT"
assert_eq "missing version exits 1" 1 "$TL_STATUS"
assert_contains "usage printed" "$TL_ERR" "usage: scripts/sync-release-marketplace-versions.sh [--publish] <version>"
run_release bash "$SCRIPT" v
assert_eq "bare v exits 1" 1 "$TL_STATUS"
assert_contains "empty version explained" "$TL_ERR" "release version cannot be empty"
run_release bash "$SCRIPT" --bogus 2.0.0
assert_eq "unknown option exits 1" 1 "$TL_STATUS"
assert_contains "unknown option named" "$TL_ERR" "unknown option: --bogus"
run_release bash "$SCRIPT" 2.0.0 3.0.0
assert_eq "second version exits 1" 1 "$TL_STATUS"
assert_contains "extra argument named" "$TL_ERR" "unexpected argument: 3.0.0"
assert_eq "nothing ran for bad arguments" "" "$(<"$LOG")"

# --- prepare: pre-release gate, then this repository only ------------------------------------
new_tree
run_release env GATE_RC=3 bash "$SCRIPT" 2.0.0
assert_eq "failing gate stops the release sync" 1 "$TL_STATUS"
assert_eq "only the gate ran" "gate" "$(<"$LOG")"
assert_eq "failing gate: nothing written" "" "$(git -C "$T" status --porcelain)"

j_make_remote "$TL_TMP/mk"
remote_head="$(git -C "$J_REMOTE" rev-parse main)"
: >"$LOG"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" v2.0.0
assert_eq "prepare exits 0" 0 "$TL_STATUS"
assert_eq "gate ran first, then the Codex package sync" "gate
codex-package" "$(<"$LOG")"
assert_eq "Claude in-repo manifest aligned" "2.0.0" "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version' "$T/$CLAUDE_MF")"
assert_eq "Codex plugin manifest aligned" "2.0.0/2.0.0" "$(jq -r '"\(.version)/\(.config_version)"' "$T/$CODEX_PJ")"
assert_contains "next steps name the publish step" "$TL_OUT" "bash scripts/sync-release-marketplace-versions.sh --publish 2.0.0"
assert_contains "next steps put CI before publishing" "$TL_OUT" "verify-release-commit-ci.sh"
assert_not_contains "prepare does not claim the marketplace was updated" "$TL_OUT" "unified agent-plugins marketplace was updated"
assert_eq "prepare publishes nothing (R13-07)" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"
assert_eq "prepare leaves no temporary clone" "" "$(ls -A "$TL_TMP/tmpdir")"
: >"$LOG"
run_release env SB_SKIP_PRE_RELEASE_GATE=1 GATE_RC=3 bash "$SCRIPT" 2.0.0
assert_eq "skipped gate: prepare still succeeds" 0 "$TL_STATUS"
assert_not_contains "gate skipped on request" "$(<"$LOG")" "gate"
assert_contains "R13-20: the skipped gate is announced" "$TL_ERR" "AUDIT: release gate bypass SB_SKIP_PRE_RELEASE_GATE=1"
assert_contains "R13-20: the skipped gate is logged" "$(cat "$SB_RUNTIME_STATE_DIR/release-bypass-log.jsonl")" '"switch":"SB_SKIP_PRE_RELEASE_GATE"'

# --- publish preconditions (R13-07) -----------------------------------------------------------
new_tree
run_release env SB_SKIP_PRE_RELEASE_GATE=1 bash "$SCRIPT" 2.0.0 >/dev/null
git -C "$T" commit -q -am "chore(release): 2.0.0"
: >"$LOG"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "publish before tagging exits 1" 1 "$TL_STATUS"
assert_contains "missing tag explained" "$TL_ERR" "release tag v2.0.0 does not exist"
assert_eq "publish before tagging: no CI check, no gate" "" "$(<"$LOG")"
assert_eq "publish before tagging: nothing published" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"

git -C "$T" tag -a v2.0.0 -m "Release 2.0.0"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "tag not pushed: publish exits 1" 1 "$TL_STATUS"
assert_contains "unpushed tag explained" "$TL_ERR" "release tag v2.0.0 is not on origin"
assert_eq "unpushed tag: nothing published" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"

git -C "$T" push -q origin main v2.0.0
TAGC="$(git -C "$T" rev-parse 'v2.0.0^{commit}')"
run_release env CI_RC=1 AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "red CI: publish exits 1" 1 "$TL_STATUS"
assert_eq "CI checked for the tagged commit" "ci $TAGC" "$(<"$LOG")"
assert_contains "red CI explained" "$TL_ERR" "CI is not green for v2.0.0 ($TAGC); nothing was published"
assert_eq "red CI: nothing published" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"
assert_eq "red CI: no temporary clone left" "" "$(ls -A "$TL_TMP/tmpdir")"

jq '.version = "2.0.1"' "$T/package.json" >"$TL_TMP/p.json" && cp "$TL_TMP/p.json" "$T/package.json"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "package.json at another version: publish exits 1" 1 "$TL_STATUS"
assert_contains "package.json mismatch explained" "$TL_ERR" "package.json is 2.0.1, not 2.0.0"
git -C "$T" checkout -q -- package.json

# A tag that moved after it was pushed is not the published release.
git -C "$T" tag -d v2.0.0 >/dev/null; git -C "$T" tag -a v2.0.0 -m "moved" HEAD~1
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "local tag differing from origin: publish exits 1" 1 "$TL_STATUS"
assert_contains "differing tag explained" "$TL_ERR" "release tag v2.0.0 is not on origin"

# Without a reachable origin the tag cannot be confirmed: refused with the same explanation.
git -C "$T" remote remove origin
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "no origin: publish exits 1" 1 "$TL_STATUS"
assert_contains "no origin explained" "$TL_ERR" "release tag v2.0.0 is not on origin"
assert_eq "no origin: nothing published" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"

# --- publish: one clone, two commits, one push that lands (R13-01) --------------------------------
release_tree
TAGC="$(git -C "$T" rev-parse 'v2.0.0^{commit}')"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish v2.0.0
assert_eq "publish exits 0" 0 "$TL_STATUS"
assert_eq "CI checked once for the tagged commit, no pre-release gate" "ci $TAGC" "$(<"$LOG")"
assert_contains "the push is reported" "$TL_OUT" "Pushed 1 commit(s) to origin/main"
assert_contains "completion banner" "$TL_OUT" "The unified agent-plugins marketplace offers silver-bullet v2.0.0"
assert_not_contains "no per-host banner before the push lands" "$TL_OUT" "manifest now offers silver-bullet"
assert_contains "hosts report their preparation as pending the single commit" "$TL_OUT" "prepared in the shared checkout"
assert_eq "remote Claude entry at 2.0.0" "2.0.0" "$(remote_sb "$CLAUDE_MF" version)"
assert_eq "remote Codex entry at 2.0.0" "2.0.0" "$(remote_sb "$CODEX_MF" version)"
assert_eq "remote Codex ref is the tag" "v2.0.0" "$(remote_sb "$CODEX_MF" source.ref)"
assert_eq "one destination commit for both hosts (P7)" "Bump silver-bullet marketplace manifests to 2.0.0" \
  "$(git -C "$J_REMOTE" log -1 --format=%s main)"
assert_eq "the one commit holds both manifests" "$(printf '.agents/plugins/marketplace.json\n.claude-plugin/marketplace.json')" \
  "$(git -C "$J_REMOTE" show --name-only --format= main | sort)"
assert_eq "temporary clone removed" "" "$(ls -A "$TL_TMP/tmpdir")"
assert_eq "publish leaves this repository untouched" "" "$(git -C "$T" status --porcelain)"

# Re-run: nothing changes, nothing is pushed.
before="$(git -C "$J_REMOTE" rev-parse main)"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "re-run exits 0" 0 "$TL_STATUS"
assert_contains "re-run reports the hosts as current" "$TL_OUT" "Codex marketplace manifest already at silver-bullet 2.0.0"
assert_not_contains "re-run pushes nothing" "$TL_OUT" "Pushed"
assert_eq "re-run leaves the remote alone" "$before" "$(git -C "$J_REMOTE" rev-parse main)"

# --- a caller-owned marketplace checkout ---------------------------------------------------------
j_make_remote "$TL_TMP/mk2"
make_plain_clone "$TL_TMP/work"
echo note >"$TL_TMP/work/notes.txt"; git -C "$TL_TMP/work" add notes.txt; git -C "$TL_TMP/work" commit -q -m "local work"
remote_head="$(git -C "$J_REMOTE" rev-parse main)"
: >"$LOG"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/work" bash "$SCRIPT" --publish 2.0.0
assert_eq "checkout with unpushed commits refused" 1 "$TL_STATUS"
assert_contains "unpushed commits explained" "$TL_ERR" "stale destination parent"
assert_eq "refused before any host ran" "" "$(git -C "$TL_TMP/work" status --porcelain)"
assert_eq "unpushed commits not published" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"

git -C "$TL_TMP/work" reset -q --hard origin/main
echo "maintainer scratch" >"$TL_TMP/work/scratch.txt"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/work" bash "$SCRIPT" --publish 2.0.0
assert_eq "caller-owned checkout: publish exits 0" 0 "$TL_STATUS"
assert_eq "caller-owned checkout: pushed" "$(git -C "$TL_TMP/work" rev-parse HEAD)" "$(git -C "$J_REMOTE" rev-parse main)"
assert_eq "caller-owned checkout kept with its untracked file" "?? scratch.txt" "$(git -C "$TL_TMP/work" status --porcelain)"

# --- a host failure publishes nothing ----------------------------------------------------------------
j_make_remote "$TL_TMP/mk3"
printf '%s' '{"plugins": [' >"$J_SEED/$CODEX_MF"
git -C "$J_SEED" commit -q -am "corrupt codex manifest" && git -C "$J_SEED" push -q origin main
remote_head="$(git -C "$J_REMOTE" rev-parse main)"
run_release env AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "host failure fails the publish" 1 "$TL_STATUS"
assert_contains "failing host named" "$TL_ERR" "$CODEX_MF is not valid JSON"
assert_eq "nothing pushed after a host failure (no destination commit)" "$remote_head" "$(git -C "$J_REMOTE" rev-parse main)"
assert_eq "temporary clone removed after a host failure" "" "$(ls -A "$TL_TMP/tmpdir")"

# --- clone failure: nothing is published or changed (R13-19) -------------------------------------------
release_tree
run_release env AGENT_PLUGINS_REPO_URL="$TL_TMP/does-not-exist" bash "$SCRIPT" --publish 2.0.0
assert_eq "clone failure exits 1" 1 "$TL_STATUS"
assert_contains "clone failure explained" "$TL_ERR" "could not clone $TL_TMP/does-not-exist; nothing was published"
assert_not_contains "no in-repo fallback is promised" "$TL_ERR" "in-repo manifests only"
assert_eq "clone failure leaves this repository untouched" "" "$(git -C "$T" status --porcelain)"
assert_eq "no temporary clone directory left behind" "" "$(ls -A "$TL_TMP/tmpdir")"

# --- P7: one verified destination commit, centralised policy, no blind push -----------------------
# A stub gh (GitHub Release lookup) and a fake gpg.program (signing) stand in for the two
# things a real release run needs; the source and AP remotes are local bare repos.
mkdir -p "$TL_TMP/bin2"
cat >"$TL_TMP/bin2/gh" <<'GHSTUB'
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
cat >"$TL_TMP/bin2/fake-gpg" <<'FAKEGPG'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "-----BEGIN PGP SIGNATURE-----" "" "ZmFrZQ==" "-----END PGP SIGNATURE-----"
printf '[GNUPG:] SIG_CREATED D 1 8 00 1700000000 AAAABBBB\n' >&2
FAKEGPG
cat >"$TL_TMP/bin2/fail-gpg" <<'FAILGPG'
#!/usr/bin/env bash
cat >/dev/null
echo "fake gpg: no key" >&2
exit 1
FAILGPG
chmod +x "$TL_TMP/bin2/fake-gpg" "$TL_TMP/bin2/fail-gpg"

# sb_release_tree: release_tree plus the inputs the central policy needs: the catalog file
# (the script tree carries scripts/lib only via new_tree's copy), a stub gh whose target is
# the tag commit, and a working fake signer.
sb_release_tree() {
  release_tree
  cp "$TL_REPO_ROOT/scripts/lib/agent-plugins-catalog.json" "$T/scripts/lib/"
  GH_STUB_TARGET="$(git -C "$T" rev-parse 'v2.0.0^{commit}')"
  export GH_STUB_TARGET
  : >"$LOG"
}
# sb_sign: point a checkout's signer at the working (or failing) stub.
sb_sign() { git -C "$1" config gpg.program "$TL_TMP/bin2/$2"; git -C "$1" config user.signingkey T; }
sb_manifests() { printf '%s\n%s' "$(git -C "$1" rev-parse HEAD)" "$(git -C "$1" status --porcelain)"; }

# One signed commit carrying both manifests, and nothing else; the batch does not push.
j_make_remote "$TL_TMP/p7mk"
j_clone_remote "$TL_TMP/p7work"
sb_sign "$TL_TMP/p7work" fake-gpg
sb_release_tree
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 publish exits 0" 0 "$TL_STATUS"
assert_contains "P7 publish is a single commit" "$TL_OUT" "Pushed 1 commit(s) to origin/main"
assert_eq "P7 one destination commit" "Bump silver-bullet marketplace manifests to 2.0.0" \
  "$(git -C "$J_REMOTE" log -1 --format=%s main)"
assert_eq "P7 one commit holds both manifests" "$(printf '.agents/plugins/marketplace.json\n.claude-plugin/marketplace.json')" \
  "$(git -C "$J_REMOTE" show --name-only --format= main | sort)"
assert_contains "P7 destination commit is signed" "$(git -C "$J_REMOTE" cat-file commit main)" \
  "gpgsig -----BEGIN PGP SIGNATURE-----"
assert_eq "P7 both sha fields are the release commit" \
  "$(git -C "$T" rev-parse 'v2.0.0^{commit}') $(git -C "$T" rev-parse 'v2.0.0^{commit}')" \
  "$(remote_sb "$CLAUDE_MF" source.sha) $(remote_sb "$CODEX_MF" source.sha)"
assert_eq "P7 CI checked once" "ci $(git -C "$T" rev-parse 'v2.0.0^{commit}')" "$(<"$LOG")"
assert_eq "P7 checkout clean after publish" "" "$(git -C "$TL_TMP/p7work" status --porcelain)"

# Re-run: both rows already equal, so there is nothing to commit and nothing to push.
before="$(git -C "$J_REMOTE" rev-parse main)"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 re-run exits 0" 0 "$TL_STATUS"
assert_contains "P7 re-run reports both hosts current" "$TL_OUT" "already at silver-bullet 2.0.0"
assert_not_contains "P7 re-run pushes nothing" "$TL_OUT" "Pushed"
assert_eq "P7 re-run leaves the remote alone" "$before" "$(git -C "$J_REMOTE" rev-parse main)"

# Failed signature: no commit, both manifests restored byte-identical, nothing pushed.
j_make_remote "$TL_TMP/p7mk2"
j_clone_remote "$TL_TMP/p7work2"
# The failing case pins a failing repo-local signer; drop the env-level working
# signer so it cannot rescue the commit (repo-local config would win, but be explicit).
unset GIT_CONFIG_KEY_2 GIT_CONFIG_VALUE_2; export GIT_CONFIG_COUNT=2
sb_sign "$TL_TMP/p7work2" fail-gpg
sb_release_tree
p7_pre="$(sb_manifests "$TL_TMP/p7work2")"
p7_c="$(cat "$TL_TMP/p7work2/$CLAUDE_MF")"
p7_x="$(cat "$TL_TMP/p7work2/$CODEX_MF")"
p7_remote="$(git -C "$J_REMOTE" rev-parse main)"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work2" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 failed signature exits 1" 1 "$TL_STATUS"
assert_contains "P7 failed signature explained" "$TL_ERR" "signing failed"
assert_eq "P7 failed signature: no new commit" "$(echo "$p7_pre" | head -1)" "$(git -C "$TL_TMP/p7work2" rev-parse HEAD)"
assert_eq "P7 failed signature: tree clean" "" "$(git -C "$TL_TMP/p7work2" status --porcelain)"
assert_eq "P7 failed signature: Claude manifest restored" "$p7_c" "$(cat "$TL_TMP/p7work2/$CLAUDE_MF")"
assert_eq "P7 failed signature: Codex manifest restored" "$p7_x" "$(cat "$TL_TMP/p7work2/$CODEX_MF")"
assert_eq "P7 failed signature: remote untouched" "$p7_remote" "$(git -C "$J_REMOTE" rev-parse main)"

# Existing tag without a public GitHub Release: refused before anything is prepared.
j_make_remote "$TL_TMP/p7mk3"
j_clone_remote "$TL_TMP/p7work3"
sb_release_tree
p7_remote="$(git -C "$J_REMOTE" rev-parse main)"
run_release env GH_STUB_NOT_FOUND=1 AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work3" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 tag without Release exits 1" 1 "$TL_STATUS"
assert_contains "P7 tag without Release explained" "$TL_ERR" "no public GitHub Release"
assert_eq "P7 tag without Release: checkout untouched" "" "$(git -C "$TL_TMP/p7work3" status --porcelain)"
assert_eq "P7 tag without Release: remote untouched" "$p7_remote" "$(git -C "$J_REMOTE" rev-parse main)"

# A different (non-canonical) checkout is refused.
sb_release_tree
git -C "$TL_TMP/p7work3" remote set-url origin "$TL_TMP/does-not-exist.git"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work3" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 different checkout exits 1" 1 "$TL_STATUS"
assert_contains "P7 different checkout explained" "$TL_ERR" "not the canonical"
git -C "$TL_TMP/p7work3" remote set-url origin "$J_REMOTE"

# Stale destination parent: the remote moved after the checkout was taken.
sb_release_tree
p7_adv="$TL_TMP/p7adv"
git clone -q "$J_REMOTE" "$p7_adv"
git -C "$p7_adv" -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m advance
git -C "$p7_adv" push -q origin main
p7_remote="$(git -C "$J_REMOTE" rev-parse main)"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work3" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 stale destination parent exits 1" 1 "$TL_STATUS"
assert_contains "P7 stale destination parent explained" "$TL_ERR" "stale destination parent"
assert_eq "P7 stale parent: checkout untouched" "" "$(git -C "$TL_TMP/p7work3" status --porcelain)"
assert_eq "P7 stale parent: remote untouched" "$p7_remote" "$(git -C "$J_REMOTE" rev-parse main)"

# Newer AP version: forward-only refuses even though the tag and release are valid.
j_make_remote "$TL_TMP/p7mk4"
jq '(.plugins[] | select(.name=="silver-bullet") | .version) = "9.9.9"' \
  "$J_SEED/$CLAUDE_MF" >"$TL_TMP/newer.json" && cp "$TL_TMP/newer.json" "$J_SEED/$CLAUDE_MF"
git -C "$J_SEED" commit -q -am "bump AP ahead" && git -C "$J_SEED" push -q origin main
j_clone_remote "$TL_TMP/p7work4"
sb_release_tree
p7_remote="$(git -C "$J_REMOTE" rev-parse main)"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work4" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 newer AP version exits 1" 1 "$TL_STATUS"
assert_contains "P7 newer AP version explained" "$TL_ERR" "forward-only"
assert_eq "P7 newer AP version: checkout untouched" "" "$(git -C "$TL_TMP/p7work4" status --porcelain)"
assert_eq "P7 newer AP version: remote untouched" "$p7_remote" "$(git -C "$J_REMOTE" rev-parse main)"

# Second-host failure: the Codex manifest is corrupt, so neither host is published.
j_make_remote "$TL_TMP/p7mk5"
printf '%s' '{"plugins": [' >"$J_SEED/$CODEX_MF"
git -C "$J_SEED" commit -q -am "corrupt codex manifest" && git -C "$J_SEED" push -q origin main
j_clone_remote "$TL_TMP/p7work5"
sb_release_tree
p7_remote="$(git -C "$J_REMOTE" rev-parse main)"
p7_x="$(cat "$TL_TMP/p7work5/$CODEX_MF")"
run_release env AGENT_PLUGINS_REPO_ROOT="$TL_TMP/p7work5" AGENT_PLUGINS_REPO_URL="$J_REMOTE" bash "$SCRIPT" --publish 2.0.0
assert_eq "P7 second-host failure exits 1" 1 "$TL_STATUS"
assert_contains "P7 second-host failure named" "$TL_ERR" "$CODEX_MF is not valid JSON"
assert_eq "P7 second-host failure: no commit" "$(git -C "$J_REMOTE" rev-parse main)" "$p7_remote"
assert_eq "P7 second-host failure: checkout clean (Claude edit rolled back)" "" \
  "$(git -C "$TL_TMP/p7work5" status --porcelain)"
assert_eq "P7 second-host failure: Codex manifest byte-identical" "$p7_x" "$(cat "$TL_TMP/p7work5/$CODEX_MF")"
assert_eq "P7 second-host failure: Claude manifest byte-identical" "0.0.1" \
  "$(jq -r '.plugins[] | select(.name=="silver-bullet") | .version' "$TL_TMP/p7work5/$CLAUDE_MF")"


tl_results
