#!/usr/bin/env bash
# scripts/enable-alumnium.sh: the verification runbook. The script is staged into a
# throwaway "repo" (with the real hooks/lib linked in) so the project files it reads
# are under test control and nothing is installed or fetched: npm/npx are stubs.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

STAGE="$TL_TMP/repo"
mkdir -p "$STAGE/scripts"
ln -s "$TL_REPO_ROOT/hooks" "$STAGE/hooks"
cp "$TL_REPO_ROOT/scripts/enable-alumnium.sh" "$STAGE/scripts/"
ALU="$STAGE/scripts/enable-alumnium.sh"
printf '{}\n' >"$STAGE/.silver-bullet.json"

# ---------------------------------------------------------------- alumnium
HOST_NAME="$SB_RUNTIME_NAME"
ART="$TL_TMP/alumnium-mcp.json"
export SB_ALUMNIUM_MCP_ARTIFACT="$ART"

tl_stub npx 'exit 0'
tl_stub npm 'if [[ "$1" == view ]]; then echo 9.9.9; exit 0; fi; exit 1'
printf '{"mcpServers":{"alumnium":{}}}\n' >"$ART"
tl_run bash "$ALU"
assert_eq "alumnium: all good exits 0" "0" "$TL_STATUS"
assert_contains "alumnium: npm reachable with version" "$TL_OUT" "[x] npm package reachable (alumnium@9.9.9)"
assert_contains "alumnium: MCP wired line names host and artifact" "$TL_OUT" "[x] MCP wired (${HOST_NAME}: ${ART})"
assert_contains "alumnium: summary" "$TL_OUT" "=== Summary: 2 passed, 0 failed ==="

# npx is on PATH (the gate no longer asks the registry) but the version lookup fails -> "unknown"
tl_stub npm 'exit 1'
tl_run bash "$ALU"
assert_contains "alumnium: version falls back to unknown" "$TL_OUT" "alumnium@unknown"

# MCP not wired
rm -f "$ART"
tl_run bash "$ALU"
assert_eq "alumnium: an unwired MCP exits 1" "1" "$TL_STATUS"
assert_contains "alumnium: unwired MCP reported" "$TL_OUT" "[ ] MCP not wired (${HOST_NAME}) — see docs/ALUMNIUM.md"
assert_contains "alumnium: one pass, one failure" "$TL_OUT" "=== Summary: 1 passed, 1 failed ==="

# npx absent altogether
NOPATH="$(tl_path_without npx npm)"
tl_run env PATH="$NOPATH" bash "$ALU"
assert_eq "alumnium: no npx exits 1" "1" "$TL_STATUS"
assert_contains "alumnium: no npx reported" "$TL_OUT" "[ ] alumnium npm package not reachable — npm install -g alumnium or check network"
assert_contains "alumnium: failing summary" "$TL_OUT" "=== Summary: 0 passed, 2 failed ==="

# artifact present but mentioning nothing of alumnium
printf '{"mcpServers":{"other":{}}}\n' >"$ART"
tl_run bash "$ALU"
assert_contains "alumnium: unrelated artifact is not wiring" "$TL_OUT" "MCP not wired"
unset SB_ALUMNIUM_MCP_ARTIFACT TL_MARK

# -------------------------------------------------- degraded helper libraries
# Wrapper libs source the real ones, then drop helpers so the scripts' "|| echo"
# / "|| true" fallbacks run (a host that cannot be resolved falls back to claude).
DEG="$TL_TMP/degraded"
mkdir -p "$DEG/scripts" "$DEG/hooks/lib"
cp "$ALU" "$DEG/scripts/"
printf '{}\n' >"$DEG/.silver-bullet.json"
mk_wrapper() {
  local lib="$1"; shift
  printf 'source "%s/hooks/lib/%s"\nunset -f %s\n' "$TL_REPO_ROOT" "$lib" "$*" >"$DEG/hooks/lib/$lib"
}
mk_wrapper recommended-tools.sh sb_runtime_host
mk_wrapper alumnium-gate.sh sb_runtime_host sb_alumnium_platform_artifact_path
export SILVER_BULLET_RUNTIME=claude
tl_run bash "$DEG/scripts/enable-alumnium.sh"
assert_contains "alumnium degraded: artifact path fallback" "$TL_OUT" "[ ] MCP not wired (claude)"

tl_results
