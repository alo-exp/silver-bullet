#!/usr/bin/env bash
# install.sh: install the solution-research skill for Claude Code and Codex, or check for drift.
#
#   install.sh --claude   symlink ~/.claude/skills/solution-research to the skill folder in this repository
#                         (refused if a real file or folder is already there)
#   install.sh --codex    copy the shipped files to ~/.codex/skills/solution-research and write a .content-sha256 stamp
#                         (refused if the skill also exists in ~/.agents/skills, or the target is not an earlier copy)
#   install.sh --all      both of the above
#   install.sh --check    report drift between the repository and the installs; exit 1 on any drift
#                         (alone it checks both; with --claude or --codex it checks only those)
#   install.sh --force    with --codex: replace a target that has no stamp
#
# The skill folder is plugins/solution-research/skills/solution-research in this repository, or $SR_SKILL_DIR when set (tests use it).
# The home folder is $SR_INSTALL_HOME when set, otherwise $HOME. The shipped file set and the content hash come from
# build.sh (--list, --sha256), so the two scripts cannot disagree. Exit codes: 0 ok, 1 refused or drift, 2 usage error.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
NAME="solution-research"
SKILL="${SR_SKILL_DIR:-$ROOT/../../plugins/$NAME/skills/$NAME}"
BUILD="$ROOT/build.sh"
H="${SR_INSTALL_HOME:-${HOME:-}}"
DO_CLAUDE=0
DO_CODEX=0
CHECK=0
FORCE=0

usage() {
  awk 'NR > 1 { if ($0 ~ /^#/) print substr($0, 3); else exit }' "${BASH_SOURCE[0]}"
}

die() { echo "install.sh: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --claude) DO_CLAUDE=1 ;;
    --codex) DO_CODEX=1 ;;
    --all) DO_CLAUDE=1; DO_CODEX=1 ;;
    --check) CHECK=1 ;;
    --force) FORCE=1 ;;
    -h|--help) echo "usage:"; usage; exit 0 ;;
    *) echo "install.sh: unknown option $1" >&2; echo "usage:" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$DO_CLAUDE" = 0 ] && [ "$DO_CODEX" = 0 ] && [ "$CHECK" = 0 ]; then
  echo "usage:" >&2
  usage >&2
  exit 2
fi
[ -n "$H" ] || die "no home folder: set HOME or SR_INSTALL_HOME"
[ -d "$SKILL" ] || die "skill folder not found: $SKILL"
SKILL="$(cd "$SKILL" && pwd -P)"
[ -f "$BUILD" ] || die "build.sh not found next to install.sh"

CLAUDE_DEST="$H/.claude/skills/$NAME"
CODEX_DEST="$H/.codex/skills/$NAME"
AGENTS_DUP="$H/.agents/skills/$NAME"
STAMP=".content-sha256"

realpath_of() { python3 -B -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
shipped_in() { bash "$BUILD" --list "$1"; }
sha_in() { bash "$BUILD" --sha256 "$1"; }
exists_any() { [ -e "$1" ] || [ -L "$1" ]; }

install_claude() {
  if [ -L "$CLAUDE_DEST" ]; then
    rm "$CLAUDE_DEST"
  elif exists_any "$CLAUDE_DEST"; then
    die "claude: $CLAUDE_DEST exists and is not a symlink: refusing to replace it (move it away first)"
  fi
  mkdir -p "$(dirname "$CLAUDE_DEST")"
  ln -s "$SKILL" "$CLAUDE_DEST"
  echo "claude: $CLAUDE_DEST -> $SKILL"
}

install_codex() {
  if exists_any "$AGENTS_DUP"; then
    die "codex: $AGENTS_DUP exists: the skill must live in one place, remove that copy first"
  fi
  if [ -L "$CODEX_DEST" ]; then
    [ "$FORCE" = 1 ] || die "codex: $CODEX_DEST is a symlink, not a copy: refusing (use --force to replace it)"
    rm "$CODEX_DEST"
  elif [ -e "$CODEX_DEST" ]; then
    if [ ! -f "$CODEX_DEST/$STAMP" ] && [ "$FORCE" != 1 ]; then
      die "codex: $CODEX_DEST exists without a $STAMP stamp, so it is not an earlier copy: refusing (use --force to replace it)"
    fi
  fi
  local files sha tmp rel count=0
  files="$(shipped_in "$SKILL")"
  sha="$(sha_in "$SKILL")"
  mkdir -p "$(dirname "$CODEX_DEST")"
  tmp="$(dirname "$CODEX_DEST")/.$NAME.tmp.$$"
  rm -rf "$tmp"
  mkdir "$tmp"
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    mkdir -p "$tmp/$(dirname "$rel")"
    cp -p "$SKILL/$rel" "$tmp/$rel"
    count=$((count + 1))
  done <<EOF
$files
EOF
  printf '%s\n' "$sha" > "$tmp/$STAMP"
  if [ "$(sha_in "$tmp")" != "$sha" ]; then
    rm -rf "$tmp"
    die "codex: the copy does not hash like the source: nothing installed"
  fi
  rm -rf "$CODEX_DEST"
  mv "$tmp" "$CODEX_DEST"
  echo "codex: copied $count files to $CODEX_DEST (sha256 $sha)"
}

DRIFT=0
drift() { echo "$1"; DRIFT=1; }

check_claude() {
  if [ -L "$CLAUDE_DEST" ]; then
    local want got
    want="$(realpath_of "$SKILL")"
    got="$(realpath_of "$CLAUDE_DEST")"
    if [ ! -e "$CLAUDE_DEST" ]; then
      drift "claude: DRIFT $CLAUDE_DEST is a dangling symlink"
    elif [ "$got" != "$want" ]; then
      drift "claude: DRIFT $CLAUDE_DEST points to $got, not $want"
    else
      echo "claude: ok ($CLAUDE_DEST -> $want)"
    fi
  elif exists_any "$CLAUDE_DEST"; then
    drift "claude: DRIFT $CLAUDE_DEST is not a symlink (a real folder or file)"
  else
    drift "claude: DRIFT not installed ($CLAUDE_DEST)"
  fi
}

check_codex() {
  local before=$DRIFT
  if exists_any "$AGENTS_DUP"; then
    drift "codex: DRIFT the skill also exists in $AGENTS_DUP: it must live in one place"
  fi
  if [ -L "$CODEX_DEST" ]; then
    drift "codex: DRIFT $CODEX_DEST is a symlink, expected a copy"
  elif [ ! -d "$CODEX_DEST" ]; then
    drift "codex: DRIFT not installed ($CODEX_DEST)"
  elif [ ! -f "$CODEX_DEST/$STAMP" ]; then
    drift "codex: DRIFT $CODEX_DEST has no $STAMP stamp"
  else
    local recorded repo actual
    recorded="$(tr -d '[:space:]' < "$CODEX_DEST/$STAMP")"
    repo="$(sha_in "$SKILL")"
    actual="$(sha_in "$CODEX_DEST")"
    if [ "$actual" != "$recorded" ]; then
      drift "codex: DRIFT modified since install: the files do not match the stamp ($CODEX_DEST)"
    fi
    if [ "$recorded" != "$repo" ]; then
      drift "codex: DRIFT stale: the repository changed since install (stamp $recorded, repository $repo)"
    fi
    if [ "$actual" != "$repo" ]; then
      local a b rel
      a="$(shipped_in "$SKILL")"
      b="$(shipped_in "$CODEX_DEST")"
      while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        if [ ! -f "$CODEX_DEST/$rel" ]; then
          echo "codex:   missing from the copy: $rel"
        elif ! cmp -s "$SKILL/$rel" "$CODEX_DEST/$rel"; then
          echo "codex:   differs from the repository: $rel"
        fi
      done <<EOF
$a
EOF
      while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        [ -f "$SKILL/$rel" ] || echo "codex:   not in the repository: $rel"
      done <<EOF
$b
EOF
    fi
  fi
  if [ "$DRIFT" = "$before" ]; then
    echo "codex: ok ($CODEX_DEST matches the repository, sha256 $(sha_in "$SKILL"))"
  fi
}

if [ "$CHECK" = 1 ]; then
  if [ "$DO_CLAUDE" = 0 ] && [ "$DO_CODEX" = 0 ]; then DO_CLAUDE=1; DO_CODEX=1; fi
  [ "$DO_CLAUDE" = 1 ] && check_claude
  [ "$DO_CODEX" = 1 ] && check_codex
  if [ "$DRIFT" = 1 ]; then
    echo "check: drift found"
    exit 1
  fi
  echo "check: no drift"
  exit 0
fi

[ "$DO_CLAUDE" = 1 ] && install_claude
[ "$DO_CODEX" = 1 ] && install_codex
exit 0
