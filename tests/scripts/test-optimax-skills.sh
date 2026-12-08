#!/usr/bin/env bash
# The silver-init and silver-update skills carry the "Ensure Optimax" step, no longer carry the
# five-tool consent flows (removed in 0.55.0), never tell the agent to pass --yes to an Optimax stack command, and the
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
for sec in "### 1.1a Graphify" "### 1.1b agentmemory" "### 1.1e RTK" "### 1.1f Context Mode" "### 1.1g LeanCTX"; do
  assert_not_contains "init no longer has the $sec consent flow" "$init" "$sec"
done
assert_contains "init says the stack support was removed" "$init" "no longer installs, wires or gates Graphify, agentmemory, LeanCTX, RTK or
Context Mode (removed in 0.55.0)"
assert_contains "init points OpenCode and Pi users at the cleanup script" "$init" 'scripts/cleanup-legacy-stack.sh'
assert_contains "init reconciles only the tools SB still manages" "$init" "The opt-in tools Silver Bullet still manages are Alumnium and search-cli"
assert_contains "init detects the host from the runtime, not a claude default" "$init" 'SB_HOST="$SB_RUNTIME_NAME"'
assert_not_contains "init has no claude-default host" "$init" 'SB_HOST="${SILVER_BULLET_RUNTIME:-claude}"
source "${PLUGIN_ROOT}/scripts/lib/optimax.sh"'
assert_contains "init names the real mutating stack commands" "$init" '(`install`, `update`, `wire`, `repair`, `retire`, `migrate`)'
assert_not_contains "init names no apply command" "$init" '(`apply`, `install`, `repair`)'
assert_eq "the step comes before the reconciler" 1 "$([[ "$(grep -n '^### 1.1o' "$INIT" | cut -d: -f1)" -lt "$(grep -n '^### 1.2 Reconcile' "$INIT" | cut -d: -f1)" ]] && echo 1 || echo 0)"

assert_contains "update has the Ensure Optimax step" "$upd" "### Step 8: Ensure Optimax"
assert_contains "update detects through the adapter" "$upd" 'sb_optimax_detect "$SB_HOST"'
assert_contains "update says the stack support was removed" "$upd" "no longer installs, wires or gates Graphify, agentmemory, LeanCTX, RTK or Context Mode (removed in 0.55.0)"
assert_contains "update points OpenCode and Pi users at the cleanup script" "$upd" 'scripts/cleanup-legacy-stack.sh'
assert_contains "update detects the host from the runtime" "$upd" 'SB_HOST="$SB_RUNTIME_NAME"'
assert_contains "update names the real mutating stack commands" "$upd" '(`install`, `update`, `wire`, `repair`, `retire`, `migrate`)'
for step in "### Step 8b" "### Step 8c" "### Step 8d" "### Step 8e" "### Step 8f" "### Step 8g"; do
  assert_not_contains "update has no legacy $step" "$upd" "$step"
done
assert_contains "update never passes --yes to a stack command" "$upd" "Never pass \`--yes\` to an Optimax stack command"
assert_contains "update still reconciles the host snapshot" "$upd" "### Step 8a: Host snapshot reconciliation"

assert_contains "doctor skill lists D23" "$doc" "- D23 Optimax context stack"

# Run the reconcile blocks of both skills against a stub plugin: whatever the Optimax state, each
# block runs the reconciler twice over every tool it still manages, with no --exclude (the reconciler
# no longer knows the tools Optimax owns), even with the legacy keys consented in the project.
skill_block() { # <file> <marker>: the fenced bash block that contains the marker line
  awk -v marker="$2" '
    /^```bash$/ { inblock = 1; buf = ""; hit = 0; next }
    inblock && /^```$/ { if (hit) { printf "%s", buf; exit } inblock = 0; next }
    inblock { buf = buf $0 "\n"; if (index($0, marker)) hit = 1 }' "$1"
}
stub="$TL_TMP/stub-plugin"
mkdir -p "$stub/hooks/lib" "$stub/scripts/lib"
printf 'SB_RUNTIME_NAME="${SILVER_BULLET_RUNTIME:-claude}"\n' >"$stub/hooks/lib/runtime-paths.sh"
printf 'sb_optimax_detect() { printf "{\\"state\\":\\"%%s\\"}\\n" "$STUB_OPTIMAX_STATE"; }\n' >"$stub/scripts/lib/optimax.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$STUB_RECONCILE_LOG"\n' >"$stub/scripts/reconcile-recommended-tools.sh"
proj="$TL_TMP/consented-project"
mkdir -p "$proj"
jq -n '{recommended_tools: {graphify: {enabled_by_user: true}, agentmemory: {enabled_by_user: true},
  rtk: {enabled_by_user: true}, context_mode: {enabled_by_user: true}, leanctx: {enabled_by_user: true},
  alumnium: {enabled_by_user: true}, search_cli: {enabled_by_user: true}}}' \
  >"$proj/.silver-bullet.json"
init_block="$(skill_block "$INIT" 'RECONCILE="${PLUGIN_ROOT}/scripts/reconcile-recommended-tools.sh"')"
upd_block="$(skill_block "$UPD" '--entry-point update')"$'\n'"$(skill_block "$UPD" '--mode verify --scope all')"
assert_contains "the init reconcile block was found" "$init_block" "--entry-point init"
assert_contains "the update reconcile blocks were found" "$upd_block" "--mode verify"
run_skill_block() { # <state> <block>: the reconciler argument lines, one per call
  local log="$TL_TMP/reconcile-$RANDOM.log"
  (cd "$proj" && PLUGIN_ROOT="$stub" SILVER_BULLET_RUNTIME=codex STUB_OPTIMAX_STATE="$1" \
    STUB_RECONCILE_LOG="$log" bash -c "set -euo pipefail; $2") >/dev/null
  cat "$log"
}
for which in init update; do
  if [[ "$which" == init ]]; then block="$init_block"; else block="$upd_block"; fi
  for state in installed missing below_floor unknown unsupported; do
    calls="$(run_skill_block "$state" "$block")"
    assert_eq "$which: Optimax $state reconciles every managed tool twice" 2 "$(grep -c -- '--scope all' <<<"$calls")"
    assert_not_contains "$which: Optimax $state excludes nothing" "$calls" "--exclude"
    assert_contains "$which: Optimax $state takes the host from the runtime" "$calls" "--host codex"
  done
done

for skill in init update; do
  mirror="$(cat "$TL_REPO_ROOT/agents/claude/sb:$skill/SKILL.md")"
  assert_contains "the Claude copy of $skill has the Optimax text" "$mirror" "Optimax"
  codex="$(cat "$TL_REPO_ROOT/host-bundles/codex/sb-$skill/SKILL.md")"
  assert_contains "the Codex copy of $skill has the Optimax text" "$codex" "Optimax"
done

tl_results
