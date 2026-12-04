#!/usr/bin/env bash
# dev/solution-research: the development suite of the solution-research skill (unittest, stdlib only).
# The skill ships from plugins/solution-research/skills/solution-research; the suite, build.sh, install.sh and
# DESIGN.md live in dev/solution-research at the repository root, outside the plugin root, so a plugin install
# never carries them.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

DEV="$TL_REPO_ROOT/dev/solution-research"
PLUGIN="$TL_REPO_ROOT/plugins/solution-research"
SKILL="$PLUGIN/skills/solution-research"

assert_file_exists "the skill's SKILL.md exists" "$SKILL/SKILL.md"
assert_file_exists "dev/solution-research/build.sh exists" "$DEV/build.sh"
assert_file_exists "dev/solution-research/install.sh exists" "$DEV/install.sh"
assert_file_absent "nothing named dev sits inside the plugin root" "$PLUGIN/dev"

# Dev files must not leak into the skill folder: no file there may share a basename with a file under dev/,
# and the skill has no dist/ or .gitignore.
dev_names="$TL_TMP/dev-names"
find "$DEV" -type f -not -path '*/__pycache__/*' -exec basename {} \; | sort -u >"$dev_names"
leaked=""
while IFS= read -r f; do
  if grep -qxF -- "$(basename "$f")" "$dev_names"; then leaked="$leaked ${f#"$SKILL"/}"; fi
done < <(find "$SKILL" -type f -not -path '*/__pycache__/*')
assert_eq "no file in the skill folder shares a name with a dev file" "" "$leaked"
assert_file_absent "the skill folder has no dist/" "$SKILL/dist"
assert_file_absent "the skill folder has no .gitignore" "$SKILL/.gitignore"

# build.sh must find the skill without help: the shipped file list holds the skill's SKILL.md.
tl_run bash "$DEV/build.sh" --list
assert_eq "build.sh --list exits 0" 0 "$TL_STATUS"
assert_contains "build.sh --list names SKILL.md" "$TL_OUT" "SKILL.md"

# install.sh must resolve the same default skill folder, wherever it is started from.
skill_real="$(cd "$SKILL" && pwd -P)"
home="$TL_TMP/install-home"
mkdir -p "$home/.claude/skills" "$TL_TMP/elsewhere"
ln -s "$skill_real" "$home/.claude/skills/solution-research"
tl_run env -u SR_SKILL_DIR SR_INSTALL_HOME="$home" bash -c "cd '$TL_TMP/elsewhere' && bash '$DEV/install.sh' --check --claude"
assert_eq "install.sh --check finds the skill by its default path" 0 "$TL_STATUS"
assert_contains "install.sh --check names the repository's skill folder" "$TL_OUT" "-> $skill_real"

# The whole unittest suite.
if command -v python3 >/dev/null 2>&1; then
  tl_run env PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest discover -s "$DEV/tests"
  assert_eq "solution-research dev unittest suite passes" 0 "$TL_STATUS"
  assert_match "unittest ran a real number of tests" 'Ran [0-9]{3,} tests' "$TL_ERR"
else
  tl_fail "python3 is required for the solution-research dev suite"
fi

tl_results
