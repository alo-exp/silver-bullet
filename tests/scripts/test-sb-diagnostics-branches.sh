#!/usr/bin/env bash
# Branch tests for scripts/sb-diagnostics.sh (jq, hook config, package version, capability tier,
# state root) from a staged repo with the real runtime-paths.sh. The Graphify, agentmemory, RTK,
# Context Mode and stack-optimization checks went with the five-tool stack in 0.55.0.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
source "$(dirname "${BASH_SOURCE[0]}")/../lib/h-recommended-helpers.sh"
cd "$TL_TMP"
unset CI SB_DIAG_SMOKE SB_DIAG_FORMAT

ST="$TL_TMP/stage"
mkdir -p "$ST/scripts" "$ST/hooks/lib"
cp "$TL_REPO_ROOT/scripts/sb-diagnostics.sh" "$ST/scripts/"
cp "$TL_REPO_ROOT/hooks/lib/runtime-paths.sh" "$ST/hooks/lib/"
printf '{"version":"9.9.9"}\n' >"$ST/package.json"
printf '{}\n' >"$ST/.silver-bullet.json"
D="$ST/scripts/sb-diagnostics.sh"
# project-scoped checks read the audited project (R8-21); here the staged tree doubles as the project
export SB_DIAG_PROJECT_ROOT="$ST"

# run_diag VAR=val ...: run the staged script with the given environment
run_diag() { tl_run env "$@" bash "$D"; }

# ---------- baseline: nothing configured ----------
run_diag SILVER_BULLET_RUNTIME=claude
assert_eq "baseline exits 0" "0" "$TL_STATUS"
assert_contains "jq passes" "$TL_OUT" "PASS: jq — installed (jq-"
assert_contains "no hook config warns" "$TL_OUT" "WARN: hooks — no SB hook config in Claude settings.json"
for t in graphify agentmemory rtk context-mode optimize; do
  assert_not_contains "no $t check (Optimax owns the stack)" "$TL_OUT" "$t"
done
assert_contains "version unknown" "$TL_OUT" "PASS: package-version — unknown"
assert_contains "state tier without hooks" "$TL_OUT" "PASS: runtime-capability-tier — state-tracked (claude; see docs/RUNTIME-COMPATIBILITY.md)"
assert_contains "state root present" "$TL_OUT" "PASS: state-root — $HOME/.claude/.silver-bullet"
assert_contains "summary line" "$TL_OUT" "Results: 4 passed, 0 failed, 1 warnings"

# ---------- runtime hook detection and capability tiers ----------
mkdir -p "$HOME/.claude"; echo '{"hooks":"silver-bullet"}' >"$HOME/.claude/settings.json"
run_diag SILVER_BULLET_RUNTIME=claude
assert_contains "claude hooks referenced" "$TL_OUT" "PASS: hooks — Silver Bullet hooks referenced in $HOME/.claude/settings.json"
assert_contains "hook-enforced tier" "$TL_OUT" "PASS: runtime-capability-tier — hook-enforced (claude"
echo '{}' >"$HOME/.claude/settings.json"
run_diag SILVER_BULLET_RUNTIME=claude
assert_contains "settings without silver-bullet warns" "$TL_OUT" "WARN: hooks — no SB hook config in Claude settings.json"

mkdir -p "$HOME/.codex/.silver-bullet"
run_diag SILVER_BULLET_RUNTIME=codex
assert_contains "codex without config warns" "$TL_OUT" "WARN: hooks — no SB hook config in Codex config.toml"
assert_contains "codex state-tracked" "$TL_OUT" "PASS: runtime-capability-tier — state-tracked (codex"
echo 'hooks = "silver-bullet"' >"$HOME/.codex/config.toml"
run_diag SILVER_BULLET_RUNTIME=codex
assert_contains "codex hooks referenced" "$TL_OUT" "PASS: hooks — Silver Bullet hooks referenced in $HOME/.codex/config.toml"
assert_contains "codex hook-enforced" "$TL_OUT" "PASS: runtime-capability-tier — hook-enforced (codex"

# no state dir at all: guidance-only
run_diag SILVER_BULLET_RUNTIME=goose
assert_contains "guidance-only tier" "$TL_OUT" "PASS: runtime-capability-tier — guidance-only (goose"
assert_contains "state root missing warns" "$TL_OUT" "WARN: state-root — $HOME/.config/goose/.silver-bullet not found yet"

# runtime-paths.sh missing: the codex home is assumed and the state dir derived from it
mv "$ST/hooks/lib/runtime-paths.sh" "$ST/hooks/lib/runtime-paths.off"
mkdir -p "$HOME/.codex/.silver-bullet"
tl_run env -u SB_RUNTIME_HOME_ROOT -u SB_RUNTIME_STATE_DIR -u SB_RUNTIME_NAME -u SILVER_BULLET_RUNTIME bash "$D"
assert_contains "no runtime-paths: claude fallback hooks check" "$TL_OUT" "WARN: hooks — no SB hook config in Claude settings.json"
assert_contains "no runtime-paths: state root under .codex" "$TL_OUT" "PASS: state-root — $HOME/.codex/.silver-bullet"
assert_contains "no runtime-paths: runtime unknown" "$TL_OUT" "state-tracked (unknown;"
mv "$ST/hooks/lib/runtime-paths.off" "$ST/hooks/lib/runtime-paths.sh"

C='SILVER_BULLET_RUNTIME=claude'
# ---------- package version ----------
run_diag $C
mkdir -p "$ST/.codex-plugin" "$ST/plugins/silver-bullet/.codex-plugin"
echo '{"version":"2.0.0"}' >"$ST/plugins/silver-bullet/.codex-plugin/plugin.json"
run_diag $C
assert_contains "nested codex plugin version" "$TL_OUT" "PASS: package-version — 2.0.0"
echo '{"version":"3.1.4"}' >"$ST/.codex-plugin/plugin.json"
run_diag $C
assert_contains "root codex plugin version" "$TL_OUT" "PASS: package-version — 3.1.4"
echo '{}' >"$ST/.codex-plugin/plugin.json"
run_diag $C
assert_contains "plugin.json without version" "$TL_OUT" "PASS: package-version — unknown"
echo 'not json' >"$ST/.codex-plugin/plugin.json"
run_diag $C
assert_contains "invalid plugin.json" "$TL_OUT" "PASS: package-version — unknown"
rm -rf "$ST/.codex-plugin"; echo 'not json' >"$ST/plugins/silver-bullet/.codex-plugin/plugin.json"
run_diag $C
assert_contains "invalid nested plugin.json" "$TL_OUT" "PASS: package-version — unknown"

# ---------- JSON format ----------
run_diag $C SB_DIAG_FORMAT=json
assert_eq "json exits 0" "0" "$TL_STATUS"
assert_eq "json is a single document with a tier" "state-tracked" "$(jq -r '.capability_tier' <<<"$TL_OUT")"
assert_eq "json counts" "4,0" "$(jq -r '"\(.passed),\(.failures)"' <<<"$TL_OUT")"
assert_eq "json runtime home" "$HOME/.claude" "$(jq -r '.runtime_home' <<<"$TL_OUT")"
assert_not_contains "json suppresses check lines" "$TL_OUT" "PASS:"

# jq missing: reported as a failure and the text summary replaces JSON
NJ="$(hr_path_without jq)"
tl_run env PATH="$NJ" SILVER_BULLET_RUNTIME=claude SB_DIAG_FORMAT=json bash "$D"
assert_eq "no jq exits 1" "1" "$TL_STATUS"
assert_not_contains "no jq output is text, not json" "$TL_OUT" "capability_tier"
tl_run env PATH="$NJ" SILVER_BULLET_RUNTIME=claude bash "$D"
assert_contains "jq missing failure" "$TL_OUT" "FAIL: jq — missing — SB hooks fail-open without jq"
assert_contains "text summary without jq" "$TL_OUT" "Results: "

# A non-existent RELATIVE project path used to loop forever (dirname walk ended at ".").
tl_run env SILVER_BULLET_RUNTIME=claude timeout 20 bash "$D" no/such/relative/project
assert_eq "relative nonexistent project path terminates (not a timeout)" "ok" "$([[ "$TL_STATUS" == 124 ]] && echo timeout || echo ok)"
assert_contains "relative nonexistent project path still reports" "$TL_OUT" "Results: "

tl_results
