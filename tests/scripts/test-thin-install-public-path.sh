#!/usr/bin/env bash
# Thin public-install path: build a bare repo holding ONLY the distributable
# (plugins/silver-bullet, materialised) tagged v0.0.0-test plus a fake
# alo-labs/agent-plugins marketplace pointing at it by file:// URL, ref and
# sha; install through the REAL installers with stub claude/codex CLIs into
# (a) an empty isolated HOME and (b) a stale HOME; assert the pinned sha is
# verified (refuse on mismatch), the expected version lands, every symlink /
# hook command / skill path resolves INSIDE the installed tree, and no local
# checkout fallback is used on the public path.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

FIXTURES="$TL_REPO_ROOT/tests/fixtures/thin-install"
VERSION="0.0.0-test"

# The fixtures must not depend on the host's init.defaultBranch: CI's git
# still defaults to master, so build every fixture under that default.
FIX_GITCFG="$TL_TMP/fixture.gitconfig"
git config -f "$FIX_GITCFG" init.defaultBranch master

# The installers must leave the checkout under test untouched (CI fails a run
# that dirties it); record its generated trees, ignored files included.
checkout_state() { git -C "$TL_REPO_ROOT" status --porcelain --ignored -- agents host-bundles plugins 2>/dev/null; }
CHECKOUT_BEFORE="$(checkout_state)"

# --- thin snapshot + fake marketplace -----------------------------------
read -r SB_BARE TAG PINNED_SHA _ver <<<"$(GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-thin-snapshot.sh" "$TL_REPO_ROOT" "$TL_TMP/thin" "$VERSION")"
assert_eq "thin tag" "v$VERSION" "$TAG"
assert_file_exists "thin bare repo exists" "$SB_BARE"
assert_file_exists "thin package hooks" "$TL_TMP/thin/work/repo/plugins/silver-bullet/hooks/hooks.json"
assert_file_exists "thin package claude skills" "$TL_TMP/thin/work/repo/plugins/silver-bullet/agents/claude/sb/SKILL.md"
assert_file_exists "thin package codex skills" "$TL_TMP/thin/work/repo/plugins/silver-bullet/skill-source/sb/SILVER_SOURCE"
MP_BARE="$(GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-marketplace.sh" "$TL_TMP/thin" "$SB_BARE" "$TAG" "$PINNED_SHA" "$VERSION")"
assert_file_exists "marketplace bare exists" "$MP_BARE"
assert_contains "codex manifest pins sha" "$(<"$TL_TMP/thin/marketplace/.agents/plugins/marketplace.json")" "$PINNED_SHA"
assert_contains "claude manifest pins sha" "$(<"$TL_TMP/thin/marketplace/.claude-plugin/marketplace.json")" "$PINNED_SHA"

# --- stub host CLIs: record argv, materialise like the real hosts --------
# Claude stub: `plugin marketplace add <src>` clones the marketplace bare
# into ~/.claude/plugins/marketplaces/alo-labs; `plugin install` clones the
# silver-bullet bare at its pinned ref into the versioned cache.
CLAUDE_LOG="$TL_TMP/claude.argv.log"
CODEX_LOG="$TL_TMP/codex.argv.log"
: >"$CLAUDE_LOG"; : >"$CODEX_LOG"
tl_stub claude '
printf "claude %s\n" "$*" >>"'"$CLAUDE_LOG"'"
cfg="'"$TL_TMP"'/stubcfg"; mkdir -p "$cfg"
[[ -f "$cfg/claude-fails" ]] && exit 1
case "$1 $2" in
  "plugin marketplace")
    if [[ "$3" == "add" ]]; then
      src="$4"; dest="${HOME}/.claude/plugins/marketplaces/alo-labs"
      mkdir -p "$(dirname "$dest")"
      [[ -d "$dest" ]] || git clone -q "$src" "$dest" 2>/dev/null || exit 1
    elif [[ "$3" == "update" ]]; then
      dest="${HOME}/.claude/plugins/marketplaces/alo-labs"
      [[ -d "$dest/.git" ]] && git -C "$dest" pull -q --ff-only >/dev/null 2>&1 || true
    elif [[ "$3" == "remove" ]]; then
      rm -rf "${HOME}/.claude/plugins/marketplaces/$4" 2>/dev/null || true
    fi
    exit 0 ;;
  "plugin install")
    mkt="${HOME}/.claude/plugins/marketplaces/alo-labs/.claude-plugin/marketplace.json"
    entry="$(jq -c ".plugins[] | select(.name==\"silver-bullet\")" "$mkt")"
    echo "$entry" >"'"$TL_TMP"'/claude-entry.json"
    ref="$(jq -r ".source.ref" <<<"$entry")"; ver="$(jq -r ".version" <<<"$entry")"
    url="$(jq -r ".source.url" <<<"$entry")"; [[ -n "$url" ]] || url="file://'"$SB_BARE"'"
    d="${HOME}/.claude/plugins/cache/alo-labs/silver-bullet/$ver"
    mkdir -p "$(dirname "$d.rclone")"
    git clone -q --branch "$ref" "$url" "$d.rclone" 2>/dev/null || exit 1
    mkdir -p "$d"; rsync -a "$d.rclone/plugins/silver-bullet/" "$d/"; rm -rf "$d.rclone"
    exit 0 ;;
  "plugin list") echo "[]"; exit 0 ;;
  "plugin uninstall") exit 0 ;;
  *) exit 0 ;;
esac'
# Codex stub: `plugin add` clones the silver-bullet bare at the marketplace
# ref into the versioned cache (path plugins/silver-bullet inside it).
tl_stub codex '
printf "codex %s\n" "$*" >>"'"$CODEX_LOG"'"
cfg="'"$TL_TMP"'/stubcfg"; mkdir -p "$cfg"
[[ -f "$cfg/codex-fails" ]] && exit 1
if [[ "$1 $2" == "plugin add" ]]; then
  dest_root="${HOME}/.codex/.tmp/marketplaces/alo-labs-codex"
  mkt="$dest_root/.agents/plugins/marketplace.json"
  [[ -f "$mkt" ]] || exit 1
  entry="$(jq -c ".plugins[] | select(.name==\"silver-bullet\")" "$mkt")"
  echo "$entry" >"'"$TL_TMP"'/codex-entry.json"
  url="$(jq -r ".source.url" <<<"$entry")"; ref="$(jq -r ".source.ref" <<<"$entry")"
  p="$(jq -r ".source.path" <<<"$entry")"; ver="$(jq -r ".version" <<<"$entry")"
  d="${HOME}/.codex/plugins/cache/alo-labs-codex/silver-bullet/$ver"
  mkdir -p "$(dirname "$d.rclone")"
  git clone -q --branch "$ref" "$url" "$d.rclone" 2>/dev/null || exit 1
  mkdir -p "$d"; rsync -a "$d.rclone/$p/" "$d/"; rm -rf "$d.rclone"
elif [[ "$1 $2" == "plugin marketplace" ]]; then
  exit 0
fi
exit 0'
# git is real (file:// clones); sudo/guards come from tl_init.

# --- resolver: everything referenced resolves inside the install tree ---
resolve_check() {
  local root="$1" host="$2"
  python3 - "$root" "$host" <<'PY'
import json, os, pathlib, re, sys
root = pathlib.Path(sys.argv[1]).resolve(); host = sys.argv[2]
bad = []
def inside(p):
    try: return pathlib.Path(p).resolve().is_relative_to(root)
    except Exception: return False
# symlinks
for p in root.rglob("*"):
    if p.is_symlink():
        t = p.resolve()
        if not t.exists(): bad.append(f"dangling symlink {p.relative_to(root)} -> {os.readlink(p)}")
        elif not inside(t) and str(t) != str(root): bad.append(f"symlink escapes install {p.relative_to(root)} -> {t}")
# plugin manifest paths
for rel in ((".claude-plugin/plugin.json",) if host == "claude" else (".codex-plugin/plugin.json",)):
    f = root / rel
    if f.is_file():
        d = json.loads(f.read_text())
        for k in ("skills", "hooks", "agents"):
            v = d.get(k)
            if isinstance(v, str) and v:
                t = (root / v).resolve()
                if not t.exists(): bad.append(f"{rel} {k}={v} missing")
                elif not inside(t): bad.append(f"{rel} {k} escapes install")
# hooks.json commands
hj = root / "hooks" / "hooks.json"
if hj.is_file():
    data = json.loads(hj.read_text())
    def walk(o):
        if isinstance(o, dict):
            c = o.get("command")
            if isinstance(c, str):
                for m in re.findall(r'"(?:\$\{CLAUDE_PLUGIN_ROOT\}|[^"]*?/hooks/[^"]+?)"', c):
                    prog = m.strip('"').replace("${CLAUDE_PLUGIN_ROOT}", str(root))
                    if "$" not in prog and not pathlib.Path(prog).exists():
                        bad.append(f"hook command missing: {prog}")
                for m in re.findall(r"(?:\$\{CLAUDE_PLUGIN_ROOT\})(/[^\s\"']+)", c):
                    prog = str(root) + m
                    if not pathlib.Path(prog).exists(): bad.append(f"hook command missing: {prog}")
            for v in o.values(): walk(v)
        elif isinstance(o, list):
            for v in o: walk(v)
    walk(data.get("hooks", {}))
# required runtime paths
for rel in ("hooks/hooks.json", "scripts/silver-bullet", "templates/silver-bullet.config.json.default"):
    if not (root / rel).exists(): bad.append(f"required path missing: {rel}")
for line in bad: print(line)
raise SystemExit(1 if bad else 0)
PY
}

run_public_claude() {
  local home="$1"; shift
  tl_run env -u CLAUDE_SB_MARKETPLACE_SOURCE HOME="$home" CLAUDE_BIN="$TL_BIN/claude" \
    CLAUDE_SB_PUBLIC_MARKETPLACE_SOURCE="file://$MP_BARE" \
    bash "$TL_REPO_ROOT/scripts/install-claude.sh" --public-release "$@"
  CLAUDE_STATUS="$TL_STATUS"
}
run_public_codex() {
  local home="$1"; shift
  tl_run env -u SB_CODEX_LOCAL_MARKETPLACE_SOURCE -u SB_CODEX_LEGACY_MARKETPLACE_SNAPSHOT HOME="$home" CODEX_BIN="$TL_BIN/codex" \
    CODEX_MARKETPLACE_SOURCE="file://$MP_BARE" \
    bash "$TL_REPO_ROOT/scripts/install-codex.sh" --public-release "$@"
  CODEX_STATUS="$TL_STATUS"
}

CLAUDE_REAL="$TL_TMP/home-claude-empty"
CODEX_REAL="$TL_TMP/home-codex-empty"
WORKDIR="$TL_TMP/workdir"; mkdir -p "$WORKDIR" "$CLAUDE_REAL" "$CODEX_REAL"

# (a) empty homes ---------------------------------------------------------
pushd "$WORKDIR" >/dev/null; run_public_claude "$CLAUDE_REAL"; popd >/dev/null
assert_eq "claude public: empty home installs" 0 "$CLAUDE_STATUS"
assert_contains "claude public: reports public source" "$TL_OUT" "public source file://$MP_BARE"
CLAUDE_CACHE="$CLAUDE_REAL/.claude/plugins/cache/alo-labs/silver-bullet/$VERSION"
assert_file_exists "claude public: versioned cache at pinned version" "$CLAUDE_CACHE/.claude-plugin/plugin.json"
assert_eq "claude public: installed version is pinned" "$VERSION" "$(jq -r .version "$CLAUDE_CACHE/.claude-plugin/plugin.json" 2>/dev/null)"
assert_eq "claude public: current alias resolves inside cache" "$CLAUDE_CACHE" "$(cd "$CLAUDE_REAL/.claude/plugins/cache/alo-labs/silver-bullet/current" && pwd -P)"
if resolve_check "$CLAUDE_CACHE" claude 2>/dev/null; then tl_pass "claude public: all paths resolve inside install"; else tl_fail "claude public: all paths resolve inside install"; fi
if bash "$TL_REPO_ROOT/scripts/validate-host-install-surface.sh" --cache-root "$CLAUDE_CACHE" --host claude >/dev/null 2>&1; then tl_pass "claude public: install-surface validator accepts cache"; else tl_fail "claude public: install-surface validator accepts cache"; fi
# no local checkout in the install tree, and the stub saw only public args
if grep -rqF "$TL_REPO_ROOT" "$CLAUDE_CACHE" 2>/dev/null; then tl_fail "claude public: no repo checkout path baked into install"; else tl_pass "claude public: no repo checkout path baked into install"; fi
assert_contains "claude public: marketplace add used public source" "$(<"$CLAUDE_LOG")" "plugin marketplace add file://"
assert_not_contains "claude public: no local marketplaces add" "$(<"$CLAUDE_LOG")" "plugin marketplace add $TL_REPO_ROOT"

pushd "$WORKDIR" >/dev/null; run_public_codex "$CODEX_REAL"; popd >/dev/null
assert_eq "codex public: empty home installs" 0 "$CODEX_STATUS"
assert_contains "codex public: reports public source" "$TL_OUT" "published source file://$MP_BARE"
CODEX_CACHE="$CODEX_REAL/.codex/plugins/cache/alo-labs-codex/silver-bullet/$VERSION"
assert_file_exists "codex public: versioned cache at pinned version" "$CODEX_CACHE/.codex-plugin/plugin.json"
assert_file_exists "codex public: current alias" "$CODEX_REAL/.codex/plugins/cache/alo-labs-codex/silver-bullet/current/.codex-plugin/plugin.json"
if resolve_check "$CODEX_CACHE" codex 2>/dev/null; then tl_pass "codex public: all paths resolve inside install"; else tl_fail "codex public: all paths resolve inside install"; fi
if bash "$TL_REPO_ROOT/scripts/validate-host-install-surface.sh" --cache-root "$CODEX_CACHE" --host codex >/dev/null 2>&1; then tl_pass "codex public: install-surface validator accepts cache"; else tl_fail "codex public: install-surface validator accepts cache"; fi
if grep -rqF "$TL_REPO_ROOT" "$CODEX_CACHE" 2>/dev/null; then tl_fail "codex public: no repo checkout path baked into install"; else tl_pass "codex public: no repo checkout path baked into install"; fi
assert_not_contains "codex public: never invoked plugin add against checkout" "$(<"$CODEX_LOG")" "$TL_REPO_ROOT"

# (b) stale homes: older cached copy must be replaced ---------------------
mkdir -p "$CLAUDE_REAL/.claude/plugins/cache/alo-labs/silver-bullet/0.0.0-old/hooks"
printf 'stale\n' >"$CLAUDE_REAL/.claude/plugins/cache/alo-labs/silver-bullet/0.0.0-old/hooks/session-start"
pushd "$WORKDIR" >/dev/null; run_public_claude "$CLAUDE_REAL"; popd >/dev/null
assert_eq "claude public: stale home reinstalls" 0 "$CLAUDE_STATUS"
assert_file_exists "claude public: stale home gets pinned version" "$CLAUDE_CACHE/.claude-plugin/plugin.json"
assert_eq "claude public: stale home version is pinned" "$VERSION" "$(jq -r .version "$CLAUDE_CACHE/.claude-plugin/plugin.json" 2>/dev/null)"

mkdir -p "$CODEX_REAL/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.0.0-old/skill-source/sb"
printf 'stale\n' >"$CODEX_REAL/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.0.0-old/skill-source/sb/SILVER_SOURCE"
pushd "$WORKDIR" >/dev/null; run_public_codex "$CODEX_REAL"; popd >/dev/null
assert_eq "codex public: stale home reinstalls" 0 "$CODEX_STATUS"
assert_file_exists "codex public: stale home gets pinned version" "$CODEX_CACHE/.codex-plugin/plugin.json"
assert_eq "codex public: stale resolved version" "$VERSION" "$(jq -r .version "$CODEX_REAL/.codex/plugins/cache/alo-labs-codex/silver-bullet/current/.codex-plugin/plugin.json" 2>/dev/null)"

# (c) pinned-sha refusal: forged sha must fail closed, never fall back -----
read -r SB_BARE2 TAG2 FORGED_SHA _v2 <<<"$(GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-thin-snapshot.sh" "$TL_REPO_ROOT" "$TL_TMP/thin-forged" "$VERSION" "0000000000000000000000000000000000000001")"
MP_BARE2="$(GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-marketplace.sh" "$TL_TMP/thin-forged" "$SB_BARE2" "$TAG2" "$FORGED_SHA" "$VERSION")"
FORGED_HOME="$TL_TMP/home-forged"; mkdir -p "$FORGED_HOME"
tl_run env HOME="$FORGED_HOME" CLAUDE_BIN="$TL_BIN/claude" CLAUDE_SB_PUBLIC_MARKETPLACE_SOURCE="file://$MP_BARE2" \
  bash "$TL_REPO_ROOT/scripts/install-claude.sh" --public-release
assert_eq "claude public: forged sha refused (non-zero)" 1 "$TL_STATUS"
assert_contains "claude public: forged sha refusal names the pin" "$TL_ERR$TL_OUT" "sha"
assert_file_absent "claude public: forged sha leaves no cache" "$FORGED_HOME/.claude/plugins/cache/alo-labs/silver-bullet/$VERSION/.claude-plugin/plugin.json"

FORGED_HOME2="$TL_TMP/home-forged-codex"; mkdir -p "$FORGED_HOME2"
tl_run env HOME="$FORGED_HOME2" CODEX_BIN="$TL_BIN/codex" CODEX_MARKETPLACE_SOURCE="file://$MP_BARE2" \
  bash "$TL_REPO_ROOT/scripts/install-codex.sh" --public-release
assert_eq "codex public: forged sha refused (non-zero)" 1 "$TL_STATUS"
assert_file_absent "codex public: forged sha leaves no versioned cache entry" "$FORGED_HOME2/.codex/plugins/cache/alo-labs-codex/silver-bullet/$VERSION/.codex-plugin/plugin.json"

# (d) public Claude install must not leave an escaping-link cache behind ----
# The snapshot carries a symlink escaping the tree; the public path must
# fail closed (non-zero) instead of keeping the invalid cache.
read -r SB_BARE3 TAG3 SHA3 _v3 <<<"$(SB_THIN_ESCAPING_LINK=1 GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-thin-snapshot.sh" "$TL_REPO_ROOT" "$TL_TMP/thin-escape" "$VERSION")"
MP_BARE3="$(GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-marketplace.sh" "$TL_TMP/thin-escape" "$SB_BARE3" "$TAG3" "$SHA3" "$VERSION")"
# The forged snapshot must actually carry the escaping link (guard against
# a fixture-builder regression silently making this case vacuous).
if [[ -L "$TL_TMP/thin-escape/work/repo/plugins/silver-bullet/hooks/escape-link" ]]; \
   then tl_pass "claude public: escaping-link fixture carries the link"; \
   else tl_fail "claude public: escaping-link fixture carries the link"; fi
ESCAPE_HOME="$TL_TMP/home-escape-claude"; mkdir -p "$ESCAPE_HOME"
pushd "$WORKDIR" >/dev/null
tl_run env HOME="$ESCAPE_HOME" CLAUDE_BIN="$TL_BIN/claude" CLAUDE_SB_PUBLIC_MARKETPLACE_SOURCE="file://$MP_BARE3" \
  bash "$TL_REPO_ROOT/scripts/install-claude.sh" --public-release
popd >/dev/null
assert_not_contains "claude public: escaping-link install fails closed" "$TL_STATUS" "0"
assert_file_absent "claude public: escaping-link leaves no versioned cache" "$ESCAPE_HOME/.claude/plugins/cache/alo-labs/silver-bullet/$VERSION/.claude-plugin/plugin.json"

# (e) Codex public install of a broken package (no skill-source) fails closed
read -r SB_BARE4 TAG4 SHA4 _v4 <<<"$(SB_THIN_OMIT_SKILL_SOURCE=1 GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-thin-snapshot.sh" "$TL_REPO_ROOT" "$TL_TMP/thin-broken" "$VERSION")"
MP_BARE4="$(GIT_CONFIG_GLOBAL="$FIX_GITCFG" bash "$FIXTURES/build-marketplace.sh" "$TL_TMP/thin-broken" "$SB_BARE4" "$TAG4" "$SHA4" "$VERSION")"
BROKEN_HOME="$TL_TMP/home-broken-codex"; mkdir -p "$BROKEN_HOME"
pushd "$WORKDIR" >/dev/null
tl_run env HOME="$BROKEN_HOME" CODEX_BIN="$TL_BIN/codex" CODEX_MARKETPLACE_SOURCE="file://$MP_BARE4" \
  bash "$TL_REPO_ROOT/scripts/install-codex.sh" --public-release
popd >/dev/null
assert_not_contains "codex public: broken package refused (non-zero)" "$TL_STATUS" "0"
assert_contains "codex public: broken package names skill-source" "$TL_ERR$TL_OUT" "skill-source"

# (f) Codex thin LOCAL source: agents/* pruned, links materialised -----------
# A marketplace manifest with source_type=local must get the same prune +
# materialise treatment as the url path; otherwise agents/claude (and any
# future agents/*) bleeds into the Codex cache and committed symlinks dangle.
LOCAL_MP="$TL_TMP/thin-local/marketplace"
mkdir -p "$LOCAL_MP/.agents/plugins" "$LOCAL_MP/plugins"
rsync -aL "$TL_TMP/thin/work/repo/plugins/silver-bullet/" "$LOCAL_MP/plugins/silver-bullet/"
jq -n --arg v "$VERSION" '{name: "alo-labs-codex", plugins: [{name: "silver-bullet", source: {source: "local", path: "plugins/silver-bullet"}, version: $v, policy: {installation: "AVAILABLE", authentication: "ON_INSTALL"}}]}' >"$LOCAL_MP/.agents/plugins/marketplace.json"
LOCAL_HOME="$TL_TMP/home-local-codex"; mkdir -p "$LOCAL_HOME"
mkdir -p "$LOCAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex"
rsync -a "$LOCAL_MP/" "$LOCAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/"
pushd "$WORKDIR" >/dev/null
# The non-public installer re-renders the package it runs from, so run it from
# a disposable copy, never from the checkout under test.
source "$TL_REPO_ROOT/tests/lib/repo-snapshot.sh"
LOCAL_SNAP="$(sb_repo_snapshot "$TL_REPO_ROOT" "$TL_TMP/repo-local-codex")"
tl_run env HOME="$LOCAL_HOME" CODEX_BIN="$TL_BIN/codex" SB_CODEX_LOCAL_MARKETPLACE_SOURCE="$LOCAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex" bash "$LOCAL_SNAP/scripts/install-codex.sh"
popd >/dev/null
assert_eq "codex local thin: installs" 0 "$TL_STATUS"
LOCAL_CACHE="$LOCAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/current"
assert_file_absent "codex local thin: no agents/ bleed" "$LOCAL_CACHE/agents/claude"
assert_file_absent "codex local thin: no host-bundles bleed" "$LOCAL_CACHE/host-bundles"
if [[ -n "$LOCAL_CACHE" && -d "$LOCAL_CACHE" ]]; then
  if resolve_check "$LOCAL_CACHE" codex 2>/dev/null; then tl_pass "codex local thin: all paths resolve inside install"; else tl_fail "codex local thin: all paths resolve inside install"; fi
fi

assert_eq "the checkout under test is left unchanged" "$CHECKOUT_BEFORE" "$(checkout_state)"

tl_results
