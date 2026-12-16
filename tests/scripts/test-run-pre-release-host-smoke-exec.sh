#!/usr/bin/env bash
# Execute scripts/run-pre-release-host-smoke.sh from a staged tree. Installers, diagnostics,
# validators and the invoke-skill adapter are stubs; no host CLI runs.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
# shellcheck source=../lib/k-agents-live-2-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/k-agents-live-2-helpers.sh"

T="$TL_TMP/tree"
k2_stage_smoke_tree "$T"
SMOKE="$T/scripts/run-pre-release-host-smoke.sh"
export STUB_LOG="$TL_TMP/stub.log"
tl_stub claude 'exit 0'   # present so the claude host is exercised unless a case hides it
tl_stub codex 'exit 0'    # the runner hides host CLIs from PATH; absent codex now FAILS (see below)

smoke() { # [env...] -- args
  local envs=()
  while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
  shift
  : >"$STUB_LOG"
  rm -rf "$TL_TMP/keep"
  tl_run env "${envs[@]}" SMOKE_KEEP="$TL_TMP/keep" bash "$SMOKE" "$@"
  LOG="$(cat "$STUB_LOG")"
}

# ---- all hosts, everything passes ----
smoke X=1 --
assert_eq "all hosts pass exits 0" 0 "$TL_STATUS"
assert_contains "summary counts" "$TL_OUT" "Pre-release host smoke: 9 passed, 0 failed, 0 skipped (9 checks)"
for c in "structural: validate-host-agnostic-core.sh" "structural: validate-host-install-surface.sh" \
  "structural: validate-host-skill-surface.sh" "codex: invoke-skill routes sb:verify" "codex: install-codex.sh" \
  "codex: sb-diagnostics.sh" \
  "claude: invoke-skill routes sb:verify" "claude: install-claude.sh" "claude: sb-diagnostics.sh"; do
  assert_contains "reports PASS $c" "$TL_OUT" "PASS: $c"
done
assert_contains "adapter invoked for the codex bundle" "$LOG" "adapter invoke-skill sb:verify roots=$T/host-bundles/codex plugin=$T/plugins/silver-bullet"
assert_contains "adapter invoked for the claude bundle" "$LOG" "adapter invoke-skill sb:verify roots=$T/agents/claude"
assert_contains "validators receive repo root" "$LOG" "validate-host-skill-surface args=--repo-root $T"
assert_contains "marker announced" "$TL_OUT" "Wrote isolated marker "
assert_contains "marker copied to the final runtime state dir" "$TL_OUT" "Copied marker to "
MARK="$TL_TMP/keep/codex/.silver-bullet/pre-release-host-smoke"
assert_file_exists "isolated marker kept" "$MARK"
assert_contains "marker lists hosts" "$(cat "$MARK")" "hosts=codex,claude"
assert_not_contains "marker has no Cursor isolation line" "$(cat "$MARK")" "cursor"
# R8-29: the evidence outlives the removed smoke root, at the state dir resolved before isolation
assert_file_exists "marker persisted to the operator's runtime state dir" "$SB_RUNTIME_STATE_DIR/pre-release-host-smoke"
assert_eq "persisted marker is the isolated marker" "$(cat "$MARK")" "$(cat "$SB_RUNTIME_STATE_DIR/pre-release-host-smoke")"
assert_file_absent "smoke root removed on exit" "$(sed -n 's/^SB_PRE_RELEASE_SMOKE_ROOT=//p' <<<"$TL_OUT")"
# R8-12: every invoke-skill receipt is written under isolation, never to the operator's HOME/state
for host in codex claude; do
  assert_match "$host route check ran in the isolated HOME" "adapter-env home=[^ ]*/sb-pre-release-smoke\\.[A-Za-z0-9]+/$host(/fake-home)? " "$LOG"
done
assert_not_contains "no route check ran with the operator HOME" "$LOG" "adapter-env home=$HOME "
assert_not_contains "no route check used the operator state dir" "$LOG" "state=$SB_RUNTIME_STATE_DIR"

# ---- single host runs: marker is already at the destination ----
smoke X=1 -- --host codex
assert_eq "codex only exits 0" 0 "$TL_STATUS"
assert_contains "codex only: summary" "$TL_OUT" "6 passed, 0 failed, 0 skipped"
assert_contains "codex only: marker persisted" "$TL_OUT" "Copied marker to $SB_RUNTIME_STATE_DIR/pre-release-host-smoke"
smoke X=1 -- cursor
assert_eq "the retired cursor host is rejected" 2 "$TL_STATUS"
assert_contains "cursor is no longer a smoke host" "$TL_ERR" "Unknown host: cursor"
smoke X=1 -- claude
assert_eq "claude only exits 0" 0 "$TL_STATUS"
assert_contains "claude only section" "$TL_OUT" "=== Claude host smoke (isolated) ==="

# ---- unknown host ----
smoke X=1 -- bogus
assert_eq "unknown host exits 2" 2 "$TL_STATUS"
assert_contains "unknown host message" "$TL_ERR" "Unknown host: bogus (use all|codex|claude)"

# ---- claude CLI absent: FAILS in release scope (inverted expectation: was a tolerated skip) ----
smoke PATH="$(tl_path_without claude)" -- claude
assert_eq "claude CLI absent fails the release smoke" 1 "$TL_STATUS"
assert_contains "claude absent FAIL line" "$TL_OUT" "FAIL: claude: CLI not available — install claude CLI or set CLAUDE_BIN"
assert_contains "failure counted, no green summary" "$TL_OUT" "4 passed, 1 failed, 0 skipped (5 checks)"
assert_not_contains "no marker on CLI-absent failure" "$TL_OUT" "Copied marker to "
# CLAUDE_BIN override pointing at a non-executable file also fails
printf 'x' >"$TL_TMP/notexec"
smoke CLAUDE_BIN="$TL_TMP/notexec" -- claude
assert_eq "non-executable CLAUDE_BIN fails" 1 "$TL_STATUS"
assert_contains "non-executable CLAUDE_BIN FAIL line" "$TL_OUT" "FAIL: claude: CLI not available — install claude CLI or set CLAUDE_BIN"
# diagnostics-only mode reports unavailable and never satisfies release acceptance
smoke PATH="$(tl_path_without claude)" SB_DIAGNOSTICS_ONLY=1 -- claude
assert_eq "diagnostics-only absent claude exits 0" 0 "$TL_STATUS"
assert_contains "diagnostics-only skip line" "$TL_OUT" "SKIP: claude: CLI not available"
smoke PATH="$(tl_path_without codex)" SB_DIAGNOSTICS_ONLY=1 -- codex
assert_eq "diagnostics-only absent codex exits 0" 0 "$TL_STATUS"
assert_contains "diagnostics-only codex skip line" "$TL_OUT" "SKIP: codex: CLI not available"
assert_contains "diagnostics-only codex writes no persistent marker" "$TL_OUT" "No marker written:"
smoke PATH="$(tl_path_without codex)" -- codex
assert_eq "codex CLI absent fails the release smoke" 1 "$TL_STATUS"
assert_contains "codex absent FAIL line" "$TL_OUT" "FAIL: codex: CLI not available — install codex CLI or set CODEX_BIN"

# ---- failures ----
smoke STUB_FAIL_validate_host_agnostic_core=1 -- codex
assert_eq "structural failure exits 1" 1 "$TL_STATUS"
assert_contains "structural failure reported" "$TL_OUT" "FAIL: structural: validate-host-agnostic-core.sh"
assert_file_absent "no marker on failure" "$TL_TMP/keep/codex/.silver-bullet/pre-release-host-smoke"
smoke STUB_FAIL_validate_host_install_surface=1 -- codex
assert_contains "install-surface failure reported" "$TL_OUT" "FAIL: structural: validate-host-install-surface.sh"
smoke STUB_FAIL_validate_host_skill_surface=1 -- codex
assert_contains "skill-surface failure reported" "$TL_OUT" "FAIL: structural: validate-host-skill-surface.sh"
smoke STUB_FAIL_INSTALL=1 -- codex
assert_contains "codex install failure reported" "$TL_OUT" "FAIL: codex: install-codex.sh"
assert_not_contains "codex diagnostics skipped after install failure" "$TL_OUT" "codex: sb-diagnostics.sh"
assert_not_contains "no green diagnostics line after install failure" "$TL_OUT" "diagnostics: PASS"
assert_not_contains "no marker on install failure" "$TL_OUT" "Copied marker to "
smoke STUB_FAIL_DIAG=1 -- codex
assert_contains "codex diagnostics failure reported" "$TL_OUT" "FAIL: codex: sb-diagnostics.sh"
smoke STUB_FAIL_INSTALL=1 -- claude
assert_contains "claude install failure reported" "$TL_OUT" "FAIL: claude: install-claude.sh"
smoke STUB_FAIL_DIAG=1 -- claude
assert_contains "claude diagnostics failure reported" "$TL_OUT" "FAIL: claude: sb-diagnostics.sh"

# adapter that does not route the skill: FAIL with a snippet
smoke STUB_ADAPTER_MODE=bad -- codex
assert_contains "unrouted skill reported" "$TL_OUT" "FAIL: codex: invoke-skill routes sb:verify"
assert_contains "snippet of adapter output shown" "$TL_OUT" "snippet: no skill here"
# adapter that exits non-zero is tolerated (output still judged)
smoke STUB_ADAPTER_MODE=fail -- codex
assert_contains "failing adapter reported as unrouted" "$TL_OUT" "FAIL: codex: invoke-skill routes sb:verify"
assert_contains "failing adapter output shown" "$TL_OUT" "snippet: adapter failed"
# missing bundle directory
rmdir "$T/host-bundles/codex"
smoke X=1 -- codex
assert_contains "missing bundle reported" "$TL_OUT" "FAIL: codex: missing agent bundle at $T/host-bundles/codex"
mkdir "$T/host-bundles/codex"

# ---- no runtime-paths helper in the tree: marker stays in the isolated root ----
rm "$T/hooks/lib/runtime-paths.sh"
smoke X=1 -- codex
assert_eq "no runtime-paths exits 0" 0 "$TL_STATUS"
assert_not_contains "no copy step without runtime-paths" "$TL_OUT" "Copied marker"
rm -f "$SB_RUNTIME_STATE_DIR/pre-release-host-smoke"
assert_file_exists "marker still written" "$TL_TMP/keep/codex/.silver-bullet/pre-release-host-smoke"

# a fully passing diagnostics-only run never writes the persistent marker
smoke SB_DIAGNOSTICS_ONLY=1 --
assert_eq "diagnostics-only full pass exits 0" 0 "$TL_STATUS"
assert_contains "diagnostics-only full pass reports no persistent marker" "$TL_OUT" "persistent marker not written"
assert_not_contains "diagnostics-only full pass copies no marker" "$TL_OUT" "Copied marker to "
assert_file_exists "diagnostics-only isolated marker still written" "$TL_TMP/keep/codex/.silver-bullet/pre-release-host-smoke"

# ---- operator HOME snapshot: a full run touches only isolated homes ----
OP="$TL_TMP/operator-home"; mkdir -p "$OP/.codex" "$OP/.claude"
printf '[model]\nname = "operator-keep"\n' >"$OP/.codex/config.toml"
printf '{"theme":"operator-keep"}\n' >"$OP/.claude/settings.json"
printf 'sentinel\n' >"$OP/sentinel.txt"
OP_BEFORE="$(cd "$OP" && find . -type f -exec sh -c 'for f; do printf "%s " "$f"; cat "$f"; shasum -a 256 "$f"; done' _ {} + | sort)"
smoke HOME="$OP" CODEX_HOME_ROOT="$OP" CLAUDE_HOME="$OP/.claude" CLAUDE_CONFIG_DIR="$OP/.claude" CODEX_HOME="$OP/.codex" --
assert_eq "operator-HOME smoke runs exits 0" 0 "$TL_STATUS"
OP_AFTER="$(cd "$OP" && find . -type f -exec sh -c 'for f; do printf "%s " "$f"; cat "$f"; shasum -a 256 "$f"; done' _ {} + | sort)"
# The marker copy to the operator state dir is the script's one declared write; it
# lands under SB_RUNTIME_STATE_DIR (inside the sandbox HOME in tests), never in OP.
assert_eq "operator HOME byte-identical afterwards" "$OP_BEFORE" "$OP_AFTER"

# with no inherited state dir the marker copy resolves it from runtime-paths
restore_rp="$T/hooks/lib/runtime-paths.sh"
if [[ ! -f "$restore_rp" ]]; then cp "$TL_REPO_ROOT/hooks/lib/runtime-paths.sh" "$restore_rp"; fi
# the expected dir follows the active runtime (CI runs this file as claude and as codex)
RESOLVED_STATE_DIR="$(env -u SB_RUNTIME_STATE_DIR bash -c 'source "$1" >/dev/null 2>&1; printf "%s" "$SB_RUNTIME_STATE_DIR"' _ "$restore_rp")"
assert_contains "resolved state dir is under the sandbox HOME" "$RESOLVED_STATE_DIR" "${HOME}/."
smoke env -u SB_RUNTIME_STATE_DIR X=1 --
assert_eq "resolved state dir run exits 0" 0 "$TL_STATUS"
assert_contains "marker copied to the resolved state dir" "$TL_OUT" "Copied marker to ${RESOLVED_STATE_DIR}/pre-release-host-smoke"
assert_file_exists "resolved marker persisted" "${RESOLVED_STATE_DIR}/pre-release-host-smoke"

tl_results
