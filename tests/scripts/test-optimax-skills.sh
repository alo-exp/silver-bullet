#!/usr/bin/env bash
# The silver-init and silver-update skills carry the "Ensure Optimax" step, mark the old five-tool
# consent flows superseded, never tell the agent to pass --yes to an Optimax stack command, and the
# generated Claude/Codex copies match the sources. (Written after the skill text: retrospective
# regression protection for prose that agents execute.)
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

INIT="$TL_REPO_ROOT/skills/silver-init/SKILL.md"
UPD="$TL_REPO_ROOT/skills/silver-update/SKILL.md"
DOC="$TL_REPO_ROOT/skills/silver-doctor/SKILL.md"
init="$(cat "$INIT")"; upd="$(cat "$UPD")"; doc="$(cat "$DOC")"

assert_contains "init has the Ensure Optimax step" "$init" "### 1.1o Ensure Optimax (context stack)"
assert_contains "init detects through the adapter" "$init" 'sb_optimax_detect "$SB_HOST"'
assert_contains "init names the Claude stack skill" "$init" "/optimax:context-stack"
assert_contains "init names the Codex stack skill" "$init" '$context-stack'
assert_contains "init asks the user before installing" "$init" "Install it now?"
assert_contains "init never passes --yes to a stack command" "$init" "never pass \`--yes\` to an Optimax stack command"
assert_contains "init covers every state" "$init" "| \`unsupported\` |"
assert_contains "init marks 1.1a superseded" "$init" "> **Superseded by Optimax** when Optimax is installed (see §1.1o): skip this section and §1.1b–§1.1g."
assert_contains "init marks 1.2 superseded" "$init" "> **Superseded by Optimax** when Optimax is installed (see §1.1o): skip this section."
assert_eq "the step comes before the legacy flows" 1 "$([[ "$(grep -n '^### 1.1o' "$INIT" | cut -d: -f1)" -lt "$(grep -n '^### 1.1a' "$INIT" | cut -d: -f1)" ]] && echo 1 || echo 0)"

assert_contains "update has the Ensure Optimax step" "$upd" "### Step 8: Ensure Optimax"
assert_contains "update detects through the adapter" "$upd" 'sb_optimax_detect "$SB_HOST"'
assert_contains "update supersedes the legacy steps" "$upd" "skip Step 8a through Step 8f"
assert_contains "update keeps the legacy steps under their new names" "$upd" "### Step 8a: Recommended-tools consent and install retry (project-level)"
assert_contains "update never passes --yes to a stack command" "$upd" "Never pass \`--yes\` to an Optimax stack command"
assert_contains "update still reconciles the host snapshot" "$upd" "### Step 8g: Host snapshot reconciliation"

assert_contains "doctor skill lists D23" "$doc" "- D23 Optimax context stack"

for skill in init update; do
  mirror="$(cat "$TL_REPO_ROOT/agents/claude/sb:$skill/SKILL.md")"
  assert_contains "the Claude copy of $skill has the Optimax text" "$mirror" "Optimax"
  codex="$(cat "$TL_REPO_ROOT/host-bundles/codex/sb-$skill/SKILL.md")"
  assert_contains "the Codex copy of $skill has the Optimax text" "$codex" "Optimax"
done

tl_results
