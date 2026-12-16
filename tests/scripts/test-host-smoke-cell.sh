#!/usr/bin/env bash
# scripts/lib/host-smoke-cell.sh: argument handling, scopes, fresh/upgrade install cells and
# structural-only mode. Runs a byte-identical copy in a staged tree whose installers,
# diagnostics and validators are stubs; no host CLI is ever started.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
# shellcheck source=../lib/k-agents-live-2-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/k-agents-live-2-helpers.sh"

T="$TL_TMP/tree"
k2_stage_smoke_tree "$T"
CELL="$T/scripts/lib/host-smoke-cell.sh"
export STUB_LOG="$TL_TMP/stub.log"

tl_stub codex 'exit 0'
hash -r

cell() { # [env...] -- args  : run the cell, clear the log first
  local envs=()
  while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
  shift
  : >"$STUB_LOG"
  tl_run env "${envs[@]}" bash "$CELL" "$@"
  LOG="$(cat "$STUB_LOG")"
}
install_count() { grep -c '^install codex' <<<"$LOG" || true; }

# ---- argument errors ----
cell X=1 -- --bogus
assert_eq "unknown flag exits 2" 2 "$TL_STATUS"
cell X=1 -- --host codex
assert_eq "missing --mode exits 2" 2 "$TL_STATUS"
cell X=1 -- --mode fresh
assert_eq "missing --host exits 2" 2 "$TL_STATUS"

# ---- fresh codex, rc scope runs the claims audit ----
cell X=1 -- --host codex --mode fresh --scope rc
assert_eq "codex fresh rc exits 0" 0 "$TL_STATUS"
assert_contains "pass line" "$TL_OUT" "PASS: host-smoke-cell codex fresh"
assert_match "codex install ran once under isolated HOME" '^install codex repo='"$T"' tree='"$T"' home=.*/codex' "$(sed -n 1p <<<"$LOG")"
assert_eq "diagnostics second" "diagnostics runtime=codex smoke=1" "$(sed -n 2p <<<"$LOG")"
assert_eq "claims audit last with RTK disabled" "claims rtk=1" "$(sed -n 3p <<<"$LOG")"
assert_eq "three stub calls total" 3 "$(wc -l <<<"$LOG" | tr -d ' ')"

# ---- tri-host scope also audits claims; default scope does not ----
cell X=1 -- --host codex --mode fresh --scope tri-host
assert_contains "tri-host runs claims audit" "$LOG" "claims rtk=1"
cell X=1 -- --host codex --mode fresh
assert_eq "default scope exits 0" 0 "$TL_STATUS"
assert_not_contains "default scope skips claims audit" "$LOG" "claims"

# ---- failures abort the cell; diagnostics must not print green after an install failure ----
cell STUB_FAIL_INSTALL=1 -- --host codex --mode fresh --scope rc
assert_eq "install failure exits 1" 1 "$TL_STATUS"
assert_not_contains "no pass line on install failure" "$TL_OUT" "PASS:"
assert_not_contains "diagnostics green not printed after install failure" "$TL_OUT" "diagnostics: PASS"
assert_contains "install failure FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex fresh (install failed)"
cell STUB_FAIL_DIAG=1 -- --host codex --mode fresh --scope rc
assert_eq "diagnostics failure exits 1" 1 "$TL_STATUS"
assert_not_contains "no pass line on diagnostics failure" "$TL_OUT" "PASS: host-smoke-cell"
cell STUB_FAIL_CLAIMS=1 -- --host codex --mode fresh --scope rc
assert_eq "claims failure exits 1" 1 "$TL_STATUS"
assert_not_contains "no pass line on claims failure" "$TL_OUT" "PASS:"

# ---- absent host CLI fails in release scope; only diagnostics-only may report unavailable ----
cell PATH="$(tl_path_without claude)" -- --host claude --mode fresh --scope rc
assert_eq "claude without cli in rc scope exits 1" 1 "$TL_STATUS"
assert_contains "claude unavailable FAIL line in rc scope" "$TL_OUT" "FAIL: host-smoke-cell claude fresh (host CLI unavailable: claude)"
assert_not_contains "no pass line for unavailable claude in rc scope" "$TL_OUT" "PASS:"
assert_eq "claude unavailable runs nothing" "" "$LOG"
cell PATH="$(tl_path_without codex)" -- --host codex --mode fresh --scope rc
assert_eq "codex without cli in rc scope exits 1" 1 "$TL_STATUS"
assert_contains "codex unavailable FAIL line in rc scope" "$TL_OUT" "FAIL: host-smoke-cell codex fresh (host CLI unavailable: codex)"
cell PATH="$(tl_path_without claude codex)" -- --host claude --mode fresh --scope diagnostics-only
assert_eq "diagnostics-only unavailable exits 0" 0 "$TL_STATUS"
assert_contains "diagnostics-only unavailable reported" "$TL_OUT" "SKIP: host-smoke-cell claude fresh (host CLI unavailable)"
assert_not_contains "diagnostics-only unavailable never prints PASS" "$TL_OUT" "PASS: host-smoke-cell"
# ... with a stub claude CLI the install cell runs
tl_stub claude 'exit 0'
hash -r
cell X=1 -- --host claude --mode fresh --scope rc
assert_eq "claude with cli exits 0" 0 "$TL_STATUS"
assert_contains "claude installed" "$LOG" "install claude"
assert_contains "claude diagnostics runtime" "$LOG" "diagnostics runtime=claude"
rm -f "$TL_BIN/claude"; hash -r

# ---- upgrade: prior tag seeded first, versions/paths verified, reinstall is mandatory ----
printf '{"version":"1.0.0"}\n' >"$T/package.json"
git -C "$T" init -q -b main
git -C "$T" config user.email t@example.com; git -C "$T" config user.name T; git -C "$T" config commit.gpgsign false
git -C "$T" config gc.auto 0
git -C "$T" add -A; git -C "$T" commit -q -m one; git -C "$T" tag v1.0.0
# Prior payload must report the PRIOR version (1.0.1), never the current tree's.
sed -i.bak 's/"version":"1.0.0"/"version":"1.0.1"/' "$T/package.json"; rm -f "$T/package.json.bak"
git -C "$T" add -A; git -C "$T" commit -q -m prior; git -C "$T" tag v1.0.1
printf '{"version":"2.0.0"}\n' >"$T/package.json"
echo two >"$T/two.txt"; git -C "$T" add -A; git -C "$T" commit -q -m two; git -C "$T" tag v2.0.0

cell X=1 -- --host codex --mode upgrade --scope rc
assert_eq "upgrade exits 0" 0 "$TL_STATUS"
assert_contains "upgrade pass line" "$TL_OUT" "PASS: host-smoke-cell codex upgrade"
assert_eq "upgrade installs: seed, install, re-install" 3 "$(install_count)"
assert_match "seed install runs against the prior tag checkout" '^install codex repo=.*/prior-tag ' "$(sed -n 1p <<<"$LOG")"
assert_match "second install uses the current tree" '^install codex repo='"$T"' ' "$(sed -n 2p <<<"$LOG")"
assert_contains "upgrade reports prior payload version" "$TL_OUT" "prior version=1.0.1"
assert_contains "upgrade reports new payload version" "$TL_OUT" "new version=2.0.0"
prior_path="$(sed -n 's/.*prior version=1.0.1 path=\([^ ]*\).*/\1/p' <<<"$TL_OUT")"
new_path="$(sed -n 's/.*new version=2.0.0 path=\([^ ]*\).*/\1/p' <<<"$TL_OUT")"
assert_eq "prior payload lives at its versioned cache path" "yes" "$([[ "$prior_path" == *"/1.0.1/scripts/silver-bullet" ]] && echo yes || echo no)"
assert_eq "new payload lives at its versioned cache path" "yes" "$([[ "$new_path" == *"/2.0.0/scripts/silver-bullet" ]] && echo yes || echo no)"
assert_eq "prior and new executable paths are distinct" "yes" "$([[ -n "$prior_path" && -n "$new_path" && "$prior_path" != "$new_path" ]] && echo yes || echo no)"

# A failing re-install after a successful install FAILS the cell (inverted expectation).
cell STUB_FAIL_ON_CALL=3 -- --host codex --mode upgrade --scope rc
assert_eq "failing re-install fails the cell" 1 "$TL_STATUS"
assert_contains "re-install failure FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (re-install failed)"
assert_not_contains "no pass line on re-install failure" "$TL_OUT" "PASS: host-smoke-cell"
assert_contains "third install was attempted" "$LOG" "install codex"
assert_eq "re-install failure attempted three installs" 3 "$(install_count)"
# A failing upgrade install and a failing seed install likewise fail.
cell STUB_FAIL_ON_CALL=2 -- --host codex --mode upgrade --scope rc
assert_eq "failing upgrade install fails the cell" 1 "$TL_STATUS"
assert_contains "upgrade install failure FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (install failed)"
cell STUB_FAIL_ON_CALL=1 -- --host codex --mode upgrade --scope rc
assert_eq "failing seed install fails the cell" 1 "$TL_STATUS"
assert_contains "seed failure FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (seed install failed)"
# Seeding from the current tree (same version) is detected and fails.
printf '{"version":"9.9.9"}\n' >"$TL_TMP/wrong-version.json"
cell STUB_VERSION_FROM_FILE="$TL_TMP/wrong-version.json" -- --host codex --mode upgrade --scope rc
assert_eq "current-tree seed (wrong reported version) fails the cell" 1 "$TL_STATUS"
assert_contains "prior version mismatch FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (prior payload version mismatch"

# Explicit previous tag works; an unknown tag FAILS (no silent fallback) — inverted expectations.
cell SB_RC_PREVIOUS_TAG=v1.0.0 -- --host codex --mode upgrade
assert_eq "upgrade with explicit tag exits 0" 0 "$TL_STATUS"
assert_contains "explicit tag prior version reported" "$TL_OUT" "prior version=1.0.0"
cell SB_RC_PREVIOUS_TAG=no-such-tag -- --host codex --mode upgrade
assert_eq "upgrade with unknown tag exits 1" 1 "$TL_STATUS"
assert_contains "unknown tag FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (previous tag unresolvable: no-such-tag)"
assert_eq "unknown tag: no install at all" 0 "$(install_count)"
# Missing checkout/history also fails instead of seeding from the current tree.
rm -rf "$T/.git"
cell X=1 -- --host codex --mode upgrade
assert_eq "upgrade without git history exits 1" 1 "$TL_STATUS"
assert_contains "missing history FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (previous tag unresolvable"
assert_eq "missing history: no install at all" 0 "$(install_count)"
cell STUB_FAIL_INSTALL=1 -- --host codex --mode upgrade
assert_eq "upgrade without history still fails before install" 1 "$TL_STATUS"

# ---- linked worktree: .git is a file; history resolves via --git-common-dir ----
WT="$TL_TMP/wt-tree"
k2_stage_smoke_tree "$WT"
printf '{"version":"2.0.0"}\n' >"$WT/package.json"
git -C "$WT" init -q -b main
git -C "$WT" config user.email t@example.com; git -C "$WT" config user.name T; git -C "$WT" config commit.gpgsign false
git -C "$WT" config gc.auto 0
git -C "$WT" add -A; git -C "$WT" commit -q -m one; git -C "$WT" tag v1.0.0
sed -i.bak 's/"version":"2.0.0"/"version":"1.0.1"/' "$WT/package.json"; rm -f "$WT/package.json.bak"
git -C "$WT" add -A; git -C "$WT" commit -q -m prior; git -C "$WT" tag v1.0.1
printf '{"version":"2.0.0"}\n' >"$WT/package.json"
echo wt >"$WT/wt.txt"; git -C "$WT" add -A; git -C "$WT" commit -q -m two; git -C "$WT" tag v2.0.0
git -C "$WT" worktree add -q -b feature-wt "$TL_TMP/wt-link" HEAD >/dev/null 2>&1
assert_eq "worktree .git is a file" "file" "$([[ -f "$TL_TMP/wt-link/.git" ]] && echo file || echo other)"
# Run the worktree's own cell copy (a linked worktree of the staged tree):
: >"$STUB_LOG"
tl_run env X=1 bash "$TL_TMP/wt-link/scripts/lib/host-smoke-cell.sh" --host codex --mode upgrade --scope rc
LOG="$(cat "$STUB_LOG")"
assert_eq "linked worktree upgrade exits 0" 0 "$TL_STATUS"
assert_contains "worktree upgrade pass line" "$TL_OUT" "PASS: host-smoke-cell codex upgrade"
assert_contains "worktree prior version" "$TL_OUT" "prior version=1.0.1"

# ---- settings preservation: a user setting survives upgrade and reinstall ----
OP="$TL_TMP/operator-home"; mkdir -p "$OP/.codex" "$OP/.claude"
printf '[model]\nname = "operator-keep"\n' >"$OP/.codex/config.toml"
printf '{"theme":"operator-keep"}\n' >"$OP/.claude/settings.json"
printf 'sentinel-operator\n' >"$OP/sentinel.txt"
OP_BEFORE="$(cd "$OP" && find . -type f -exec sh -c 'for f; do printf "%s " "$f"; cat "$f"; done' _ {} + | sort)"
: >"$STUB_LOG"
tl_run env SMOKE_KEEP="$TL_TMP/keep" HOME="$OP" CODEX_HOME_ROOT="$OP" CLAUDE_HOME="$OP/.claude" CLAUDE_CONFIG_DIR="$OP/.claude" CODEX_HOME="$OP/.codex" bash "$TL_TMP/wt-link/scripts/lib/host-smoke-cell.sh" --host codex --mode upgrade --scope rc
LOG="$(cat "$STUB_LOG")"
assert_eq "upgrade with operator HOME set exits 0" 0 "$TL_STATUS"
OP_AFTER="$(cd "$OP" && find . -type f -exec sh -c 'for f; do printf "%s " "$f"; cat "$f"; done' _ {} + | sort)"
assert_eq "operator HOME byte-identical after hosted cell" "$OP_BEFORE" "$OP_AFTER"
KEPT="$TL_TMP/keep"
assert_contains "settings setting survived upgrade/reinstall (in isolated home)" "$(cat "$KEPT/codex/.codex/config.toml" 2>/dev/null || true)" "operator-keep"
# clobbering installer must fail the cell
: >"$STUB_LOG"
tl_run env SMOKE_KEEP="$TL_TMP/keep2" STUB_CLOBBER_CONFIG=1 bash "$TL_TMP/wt-link/scripts/lib/host-smoke-cell.sh" --host codex --mode upgrade --scope rc
LOG="$(cat "$STUB_LOG")"
assert_eq "config-clobbering install fails the cell" 1 "$TL_STATUS"
assert_contains "settings preservation FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex upgrade (settings not preserved)"

# ---- stale cache: a cached older plugin left current by install fails fresh ----
cell STUB_STALE_BEFORE_INSTALL=0.1.0 STUB_PAYLOAD_MODE=bare -- --host codex --mode fresh --scope rc
assert_eq "stale cache fails the fresh cell" 1 "$TL_STATUS"
assert_contains "stale cache FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex fresh (installed payload is stale"

# ---- structural-only runs the three validators with --repo-root ----
# Restore a git repo so earlier cases do not matter; structural-only needs no git.
cell X=1 -- --host codex --mode structural-only
assert_eq "structural-only exits 0" 0 "$TL_STATUS"
assert_eq "validators called in order" "validate-host-agnostic-core args=--repo-root $T
validate-host-install-surface args=--repo-root $T
validate-host-skill-surface args=--repo-root $T" "$LOG"
assert_contains "structural-only pass line" "$TL_OUT" "PASS: host-smoke-cell codex structural-only"
cell STUB_FAIL_validate_host_install_surface=1 -- --host codex --mode structural-only
assert_eq "failing validator stops the cell" 1 "$TL_STATUS"

# unknown mode falls through without running anything but still reports
cell X=1 -- --host codex --mode bogus
assert_eq "unknown mode runs nothing" "" "$LOG"
assert_eq "unknown mode exits 1" 1 "$TL_STATUS"
assert_contains "unknown mode FAIL line" "$TL_OUT" "FAIL: host-smoke-cell codex bogus (unknown mode)"

# ---- coverage: untestable-in-place branches via per-call stub behaviours ----
# (the CLAUDE_BIN absolute-path gate is exercised by the next two cases)
cell CLAUDE_BIN="$TL_TMP/nope-claude-bin" -- --host claude --mode fresh --scope rc
assert_eq "absolute-path CLAUDE_BIN missing fails the cell" 1 "$TL_STATUS"
assert_contains "absolute-path CLAUDE_BIN FAIL line" "$TL_OUT" "host CLI unavailable: claude"
tl_stub claude 'exit 0'; hash -r
cell CLAUDE_BIN="$(command -v claude)" -- --host claude --mode fresh --scope rc
assert_eq "absolute-path CLAUDE_BIN present runs the cell" 0 "$TL_STATUS"
rm -f "$TL_BIN/claude"; hash -r
# Upgrade branches whose only trigger is the nth install call (T is the
# staged tree; restage it with git history because .git was removed above).

WT2="$TL_TMP/wt2-tree"
k2_stage_smoke_tree "$WT2"
printf '{"version":"1.0.0"}\n' >"$WT2/package.json"
git -C "$WT2" init -q -b main
git -C "$WT2" config user.email t@example.com; git -C "$WT2" config user.name T; git -C "$WT2" config commit.gpgsign false
git -C "$WT2" config gc.auto 0
git -C "$WT2" add -A; git -C "$WT2" commit -q -m one; git -C "$WT2" tag v1.0.0
sed -i.bak 's/"version":"1.0.0"/"version":"1.0.1"/' "$WT2/package.json"; rm -f "$WT2/package.json.bak"
git -C "$WT2" add -A; git -C "$WT2" commit -q -m prior; git -C "$WT2" tag v1.0.1
printf '{"version":"2.0.0"}\n' >"$WT2/package.json"
echo two >"$WT2/two.txt"; git -C "$WT2" add -A; git -C "$WT2" commit -q -m two; git -C "$WT2" tag v2.0.0
CELL2="$WT2/scripts/lib/host-smoke-cell.sh"
cell2() {
  local envs=()
  while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
  shift
  : >"$STUB_LOG"
  tl_run env "${envs[@]}" bash "$CELL2" "$@"
  LOG="$(cat "$STUB_LOG")"
}
# explicit tag whose checkout cannot be produced names the tag as unresolvable
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_SKIP_INSTALL_WRITE_ON_CALL=1 -- --host codex --mode upgrade --scope rc
assert_eq "seed payload missing fails the cell" 1 "$TL_STATUS"
assert_contains "prior payload missing FAIL line" "$TL_OUT" "prior payload missing after seed install"
assert_not_contains "seed payload missing: no upgrade attempted silently" "$TL_OUT" "PASS: host-smoke-cell"
cell2 SB_RC_PREVIOUS_TAG=v1.0.1 STUB_KEEP_STALE_CURRENT=1 -- --host codex --mode upgrade --scope rc
assert_eq "upgrade that leaves the prior payload current fails as stale" 1 "$TL_STATUS"
assert_contains "stale-after-upgrade FAIL line" "$TL_OUT" "installed payload is stale (expected 2.0.0, got 1.0.1)"
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_CLOBBER_ON_CALL=2 -- --host codex --mode upgrade --scope rc
assert_eq "config clobbered by the upgrade install fails" 1 "$TL_STATUS"
assert_contains "settings lost on upgrade FAIL line" "$TL_OUT" "(settings not preserved)"
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_WRONG_VERSION=1.0.1 -- --host codex --mode upgrade --scope rc
assert_eq "seed reporting the prior version twice is a prior mismatch" 1 "$TL_STATUS"
assert_contains "prior mismatch FAIL line" "$TL_OUT" "prior payload version mismatch"
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_PAYLOAD_MODE=bare -- --host codex --mode fresh --scope rc
assert_eq "fresh cell with no registry and stale current fails stale" 1 "$TL_STATUS"
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_SKIP_INSTALL_WRITE_ON_CALL=2 -- --host codex --mode upgrade --scope rc
assert_eq "upgrade install writing nothing fails" 1 "$TL_STATUS"
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_SKIP_INSTALL_WRITE_ON_CALL=3 -- --host codex --mode upgrade --scope rc
assert_eq "re-install writing nothing fails" 1 "$TL_STATUS"
assert_contains "re-install payload FAIL line" "$TL_OUT" "new payload version mismatch after re-install"
cell2 SB_RC_PREVIOUS_TAG=v1.0.0 STUB_CLOBBER_ON_CALL=3 -- --host codex --mode upgrade --scope rc
assert_eq "config clobbered by the re-install fails" 1 "$TL_STATUS"
# claude upgrade exercises the claude seed-install arm and plugin.json version read
tl_stub claude 'exit 0'; hash -r
mkdir -p "$WT2/.claude-plugin"
printf '{"version":"1.0.1"}\n' >"$WT2/package.json"
printf '{"version":"1.0.1"}\n' >"$WT2/.claude-plugin/plugin.json"
git -C "$WT2" add -A; git -C "$WT2" commit -q -m pluginprior; git -C "$WT2" tag -a v1.0.2 -m v1.0.2
printf '{"version":"2.0.0"}\n' >"$WT2/package.json"
printf '{"version":"2.0.0"}\n' >"$WT2/.claude-plugin/plugin.json"
git -C "$WT2" add -A; git -C "$WT2" commit -q -m plugintwo
cell2 SB_RC_PREVIOUS_TAG=v1.0.2 -- --host claude --mode upgrade --scope rc
assert_eq "claude upgrade with plugin.json versions exits 0" 0 "$TL_STATUS"
assert_contains "claude upgrade prior version from plugin.json" "$TL_OUT" "prior version=1.0.1"
rm -f "$TL_BIN/claude"; hash -r
# fresh cell whose install writes nothing fails as stale (none installed)
cell2 STUB_SKIP_INSTALL_WRITE_ON_CALL=1 -- --host codex --mode fresh --scope rc
assert_eq "fresh install writing nothing fails" 1 "$TL_STATUS"
assert_contains "fresh no-payload FAIL line" "$TL_OUT" "installed payload is stale (none installed)"
# an upgrade whose new version cannot be read fails before trusting payloads
mv "$WT2/package.json" "$WT2/package.json.hold"
printf '{"name":"x"}\n' >"$WT2/package.json"
cell2 SB_RC_PREVIOUS_TAG=v1.0.1 -- --host codex --mode upgrade --scope rc
assert_eq "unreadable new version fails the upgrade cell" 1 "$TL_STATUS"
assert_contains "new version unknown FAIL line" "$TL_OUT" "new payload version unknown"
mv "$WT2/package.json.hold" "$WT2/package.json"
# the same-version upgrade (prior == new) keeps the distinct-path guard inert
cell2 SB_RC_PREVIOUS_TAG=v2.0.0 -- --host codex --mode upgrade --scope rc
assert_eq "same-version upgrade exits 0" 0 "$TL_STATUS"
# clobbered config on a fresh cell fails settings preservation
cell2 STUB_CLOBBER_CONFIG=1 -- --host codex --mode fresh --scope rc
assert_eq "fresh config clobber fails" 1 "$TL_STATUS"
assert_contains "fresh settings FAIL line" "$TL_OUT" "(settings not preserved)"
# a prior tag whose tree has no readable version fails before seeding
printf '{"name":"x"}\n' >"$WT2/package.json"
git -C "$WT2" add -A; git -C "$WT2" commit -q -m badprior; git -C "$WT2" tag v0.0.1
cell2 SB_RC_PREVIOUS_TAG=v0.0.1 -- --host codex --mode upgrade --scope rc
assert_eq "prior tree without a version fails the cell" 1 "$TL_STATUS"
assert_contains "prior version unknown FAIL line" "$TL_OUT" "(prior payload version unknown: v0.0.1)"
# claude seed failure exits non-zero and fails the cell
tl_stub claude 'exit 0'; hash -r
cell2 SB_RC_PREVIOUS_TAG=v1.0.1 STUB_FAIL_ON_CALL=1 -- --host claude --mode upgrade --scope rc
assert_eq "claude seed failure fails the cell" 1 "$TL_STATUS"
assert_contains "claude seed failure FAIL line" "$TL_OUT" "(seed install failed)"
rm -f "$TL_BIN/claude"; hash -r
# both version files unreadable in the prior tree: repo_version falls through
rm -f "$WT2/package.json" "$WT2/.claude-plugin/plugin.json"
git -C "$WT2" add -A; git -C "$WT2" commit -q -m noversion; git -C "$WT2" tag v0.0.2
cell2 SB_RC_PREVIOUS_TAG=v0.0.2 -- --host codex --mode upgrade --scope rc
assert_eq "no version files anywhere fails the cell" 1 "$TL_STATUS"
assert_contains "no-version FAIL line" "$TL_OUT" "(prior payload version unknown: v0.0.2)"
printf '{"version":"2.0.0"}\n' >"$WT2/package.json"
mkdir -p "$WT2/.claude-plugin"; printf '{"version":"2.0.0"}\n' >"$WT2/.claude-plugin/plugin.json"
git -C "$WT2" add -A; git -C "$WT2" commit -q -m restore-version
# an upgrade whose payload vanishes before verification fails as missing
cell2 SB_RC_PREVIOUS_TAG=v1.0.1 STUB_REMOVE_PAYLOAD_ON_CALL=2 -- --host codex --mode upgrade --scope rc
assert_eq "vanishing upgrade payload fails the cell" 1 "$TL_STATUS"
assert_contains "missing upgrade payload FAIL line" "$TL_OUT" "(new payload missing after upgrade install)"
# a reinstall payload that reports the prior path fails the distinct-path guard
cell2 SB_RC_PREVIOUS_TAG=v1.0.1 STUB_SAME_PATH_AS_PRIOR=1 -- --host codex --mode upgrade --scope rc
assert_eq "non-distinct upgrade path fails the cell" 1 "$TL_STATUS"
assert_contains "distinct path FAIL line" "$TL_OUT" "(new payload path is not distinct from prior payload path)"

tl_results
