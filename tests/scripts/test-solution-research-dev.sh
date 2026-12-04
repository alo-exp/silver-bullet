#!/usr/bin/env bash
# plugins/solution-research/dev: the development suite of the solution-research skill (unittest, stdlib only).
# The skill ships from plugins/solution-research/skills/solution-research; the suite, build.sh, install.sh and
# DESIGN.md stay beside it in dev/ and are not part of the skill.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

DEV="$TL_REPO_ROOT/plugins/solution-research/dev"
SKILL="$TL_REPO_ROOT/plugins/solution-research/skills/solution-research"

assert_file_exists "the skill's SKILL.md exists" "$SKILL/SKILL.md"
assert_file_exists "dev/build.sh exists" "$DEV/build.sh"
assert_file_exists "dev/install.sh exists" "$DEV/install.sh"

# dev/ must not leak into the skill folder.
leaked="$(find "$SKILL" \( -name tests -o -name DESIGN.md -o -name build.sh -o -name install.sh \) -print | head -3)"
assert_eq "no dev files inside the shipped skill folder" "" "$leaked"

# build.sh must find the skill without help: the shipped file list starts with the skill's SKILL.md.
tl_run bash "$DEV/build.sh" --list
assert_eq "build.sh --list exits 0" 0 "$TL_STATUS"
assert_contains "build.sh --list names SKILL.md" "$TL_OUT" "SKILL.md"

# The whole unittest suite.
if command -v python3 >/dev/null 2>&1; then
  tl_run env PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest discover -s "$DEV/tests"
  assert_eq "solution-research dev unittest suite passes" 0 "$TL_STATUS"
  assert_match "unittest ran a real number of tests" 'Ran [0-9]{3,} tests' "$TL_ERR"
else
  tl_fail "python3 is required for the solution-research dev suite"
fi

tl_results
