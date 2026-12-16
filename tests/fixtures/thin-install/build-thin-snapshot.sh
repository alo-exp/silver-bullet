#!/usr/bin/env bash
# build-thin-snapshot.sh <repo-root> <dest-dir> <version> [sha]
# Builds a "thin" distributable: ONLY what plugins/silver-bullet holds in git
# (git archive of plugins/silver-bullet), materialised (symlinks resolved),
# version-stamped, committed in a fresh bare repo tagged v<version>.
# Prints: <bare-path> <tag> <sha> <version>
# If <sha> is given, the printed sha is that value instead of the real commit
# (forged-pin fixtures: a manifest claiming a sha the remote does not hold).
set -euo pipefail

repo_root="${1:?repo-root}"
dest="${2:?dest-dir}"
version="${3:?version}"
forge_sha="${4:-}"

mkdir -p "$dest"
work="$dest/work"
mkdir -p "$work" "$work/src"

# git archive keeps the committed symlinks (plugins/silver-bullet/{hooks,scripts,
# docs,...} -> ../../...). Materialise with rsync -L so the snapshot is
# self-contained: that is exactly what the marketplace installs.
# Archive the whole HEAD tree (not just plugins/silver-bullet): the package's
# committed symlinks (hooks -> ../../hooks, scripts -> ../../scripts, ...) only
# resolve inside a full tree. Materialise the package from that tree so the
# snapshot is self-contained — exactly what the marketplace installs.
git -C "$repo_root" archive HEAD | tar -x -C "$work/src"
rsync -aL "$work/src/plugins/silver-bullet/" "$work/pkg/"
rsync -aL "$work/src/.claude-plugin/" "$work/pkg/.claude-plugin-src/"
rm -rf "$work/src" "$work/plugins"
mkdir -p "$work/pkg/.codex-plugin" "$work/pkg/.claude-plugin" "$work/src/agents"
cp -p "$work/pkg/.claude-plugin-src/plugin.json" "$work/pkg/.claude-plugin/plugin.json" 2>/dev/null || true
rm -rf "$work/pkg/.claude-plugin-src"
# Stamp the test version into both manifests (the real release does this via
# sync-codex-marketplace-version.sh / sync-marketplace-version.sh).
python3 - "$work/pkg" "$version" <<'PY'
import json, pathlib, sys
pkg = pathlib.Path(sys.argv[1]); ver = sys.argv[2]
p = pkg / ".codex-plugin" / "plugin.json"
d = json.loads(p.read_text()); d["version"] = ver; d["config_version"] = ver
p.write_text(json.dumps(d, indent=2) + "\n")
# Claude manifest: the plugin root is the repo root in the real layout, so the
# thin package carries .claude-plugin/plugin.json pointing at ./agents/claude.
# agents/claude is a generated bundle; render it from skills/ via the snapshot
# if present, else copy the checkout's bundle.
c = pkg / ".claude-plugin" / "plugin.json"
c.write_text(json.dumps({
    "name": "silver-bullet",
    "version": ver,
    "skills": "./agents/claude",
}, indent=2) + "\n")
PY
skills_src="${repo_root}/agents/claude"
if [[ -d "$skills_src" ]]; then
  mkdir -p "$work/pkg/agents/claude"
  rsync -a "$skills_src/" "$work/pkg/agents/claude/"
fi
# Optional broken-package variants for fail-closed installer tests:
# SB_THIN_OMIT_SKILL_SOURCE=1 drops skill-source/; SB_THIN_ESCAPING_LINK=1
# plants a symlink that escapes the installed tree.
if [[ "${SB_THIN_OMIT_SKILL_SOURCE:-0}" == "1" ]]; then
  rm -rf "$work/pkg/skill-source"
fi
if [[ "${SB_THIN_ESCAPING_LINK:-0}" == "1" ]]; then
  ln -s /etc/hosts "$work/pkg/hooks/escape-link"
fi
# A stale, obviously-wrong version dir must never be reused: drop any leftover.
rm -rf "$work/pkg/0.0.0-test"

export GIT_AUTHOR_NAME="SB Test" GIT_AUTHOR_EMAIL="sb-test@example.invalid"
export GIT_COMMITTER_NAME="SB Test" GIT_COMMITTER_EMAIL="sb-test@example.invalid"
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
# The bare repo must mirror the real distributable layout
# (plugins/silver-bullet/...), not a flattened package root: both marketplace
# manifests address the package by that subpath.
mkdir -p "$work/repo/plugins"
mv "$work/pkg" "$work/repo/plugins/silver-bullet"
git -C "$work/repo" init -q -b main
git -C "$work/repo" config gc.auto 0
git -C "$work/repo" config maintenance.auto false
git -C "$work/repo" add -A
git -C "$work/repo" -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "thin snapshot v$version"
git -C "$work/repo" -c commit.gpgsign=false tag -m "v$version" "v$version"
sha="$(git -C "$work/repo" rev-parse HEAD)"
bare="$dest/silver-bullet.git"
git init --bare -q -b main "$bare"
git -C "$work/repo" push -q "$bare" HEAD:main "v$version"
out_sha="${forge_sha:-$sha}"
printf '%s %s %s %s\n' "$bare" "v$version" "$out_sha" "$version"
