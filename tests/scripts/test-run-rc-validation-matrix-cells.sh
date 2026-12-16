#!/usr/bin/env bash
# scripts/run-rc-validation-matrix.sh in a temp tree: stub host-smoke cell, stub live helpers.
# No agent CLI, network or real host home is touched.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

R="$TL_REPO_ROOT"
T="$TL_TMP/tree"
mkdir -p "$T/scripts/lib" "$T/tests/live/lib" "$T/tests/scripts/lib"
cp "$R/scripts/run-rc-validation-matrix.sh" "$T/scripts/"
cp "$R/scripts/lib/pre-release-host-isolation.sh" "$R/scripts/lib/release-bypass-audit.sh" "$T/scripts/lib/"
mkdir -p "$T/hooks/lib"; cp "$R/hooks/lib/runtime-paths.sh" "$T/hooks/lib/"
M="$T/scripts/run-rc-validation-matrix.sh"
LOG="$TL_TMP/calls.log"
MK="$SB_RUNTIME_STATE_DIR/rc-validation"

# Stub the host smoke cell: records args, fails for hosts listed in CELL_FAIL.
cat >"$T/scripts/lib/host-smoke-cell.sh" <<EOS
#!/usr/bin/env bash
echo "cell \$*" >>"$LOG"
host=""; while [[ \$# -gt 0 ]]; do [[ "\$1" == --host ]] && host="\$2"; shift; done
[[ " \${CELL_FAIL:-} " == *" \$host "* ]] && exit 1
exit 0
EOS
# Stub live helper libraries; behaviour switched by environment variables.
cat >"$T/tests/live/lib/rc-delegate-smoke.sh" <<EOS
rc_delegate_smoke_run() { echo "delegate \$1 wd=\$2 log=\$3" >>"$LOG"; [[ " \${DELEGATE_FAIL:-} " == *" \$1 "* ]] && return 1; if [[ "\${DELEGATE_SECRET:-0}" == 1 ]]; then printf 'token=supersecrettokenvalue\\nANTHROPIC_API_KEY=sk-ant-supersecretkeyvalue\\nRC_SMOKE_OK\\n' >"\$3"; elif [[ "\${DELEGATE_EMPTYLOG:-0}" == 1 ]]; then : >"\$3"; elif [[ "\${DELEGATE_NOLOG:-0}" == 1 ]]; then rm -f "\$3"; else printf 'RC_SMOKE_OK\\n' >"\$3"; fi; return 0; }
rc_delegate_five_tool_scenarios() { echo "fivetool \$1" >>"$LOG"; [[ "\${FIVETOOL_FAIL:-}" == 1 ]] && return 1; return 0; }
EOS
cat >"$T/tests/scripts/lib/five-tool-prerelease.sh" <<EOS
five_tool_leanctx_opted_in() { [[ "\${LEANCTX:-0}" == 1 ]]; }
five_tool_claude_cli_path() { [[ "\${CLAUDE_LIVE:-0}" == 1 ]] && echo /fake/claude; }
five_tool_claude_cli_authenticated() { [[ "\${CLAUDE_AUTH:-0}" == 1 ]]; }
EOS

mrun() { local -a envs=(); while [[ $# -gt 0 && "$1" == *=* ]]; do envs+=("$1"); shift; done
         : >"$LOG"; rm -rf "$MK"; tl_run env -u GITHUB_ACTIONS -u SB_RC_CI_MODE -u SB_RC_MATRIX_REQUIRE_LIVE "${envs[@]}" bash "$M" "$@"; }
marker() { cat "$MK/$1" 2>/dev/null || echo MISSING; }
status_of() { sed -n 's/^status=//p' "$MK/$1" 2>/dev/null || true; }
artifact_of() { sed -n 's/^artifact=//p' "$MK/$1" 2>/dev/null || true; }

# --- skip / args ----------------------------------------------------------------------------------
mrun SB_SKIP_RC_MATRIX=1
assert_eq "skip exits 0" 0 "$TL_STATUS"; assert_contains "skip message" "$TL_OUT" "SKIP: SB_SKIP_RC_MATRIX=1"
assert_eq "skip runs nothing" "" "$(cat "$LOG")"
assert_contains "R13-20: the bypass is announced" "$TL_ERR" "AUDIT: release gate bypass SB_SKIP_RC_MATRIX=1"
assert_contains "R13-20: the bypass is logged" "$(cat "$SB_RUNTIME_STATE_DIR/release-bypass-log.jsonl")" '"switch":"SB_SKIP_RC_MATRIX"'
assert_eq "R13-20: a skip writes no markers, so the release gate still blocks" "MISSING" "$(marker claude-fresh)"
mrun --bogus
assert_eq "unknown argument -> 2" 2 "$TL_STATUS"

# --- dry run ------------------------------------------------------------------------------------------
mrun --dry-run
assert_eq "dry-run ok" 0 "$TL_STATUS"
assert_contains "dry-run totals" "$TL_OUT" "RC matrix: 0 passed, 0 failed, 4 skipped"
for h in codex claude; do for m in fresh upgrade; do
  assert_eq "dry-run marker $h-$m is a dry-run, not a pass (R13-09)" dry-run "$(status_of "$h-$m")"
  assert_eq "dry-run artifact $h-$m" dry-run "$(artifact_of "$h-$m")"
done; done
assert_eq "dry-run runs no cell" "" "$(cat "$LOG")"

# --- filters ---------------------------------------------------------------------------------------------------
mrun --dry-run --host codex
assert_contains "host filter totals" "$TL_OUT" "RC matrix: 0 passed, 0 failed, 2 skipped"
assert_eq "host filter: only codex markers" "codex-fresh codex-upgrade" "$(ls "$MK" | tr '\n' ' ' | sed 's/ $//')"
mrun --dry-run --mode upgrade
assert_contains "mode filter totals" "$TL_OUT" "RC matrix: 0 passed, 0 failed, 2 skipped"
assert_eq "mode filter: only upgrade markers" "claude-upgrade codex-upgrade" "$(ls "$MK" | tr '\n' ' ' | sed 's/ $//')"
mrun --dry-run --host claude --mode fresh
assert_contains "host+mode filter" "$TL_OUT" "RC matrix: 0 passed, 0 failed, 1 skipped"
mrun --dry-run --host nosuch
assert_contains "no cell selected" "$TL_OUT" "RC matrix: 0 passed, 0 failed, 0 skipped (structural 0)"
assert_eq "no cell selected exits 0" 0 "$TL_STATUS"

# --- not live: structural install only ------------------------------------------------------------------------------
mrun --host codex --mode fresh
assert_eq "no live cli: ok" 0 "$TL_STATUS"
assert_eq "no live cli marker is structural (distinct word, never live)" structural "$(status_of codex-fresh)"
assert_eq "no live cli artifact" no-live-cli "$(artifact_of codex-fresh)"
assert_contains "no live cli totals" "$TL_OUT" "0 passed, 0 failed, 1 skipped"
assert_contains "cell invoked with rc scope" "$(cat "$LOG")" "cell --host codex --mode fresh --scope rc"
mrun CELL_FAIL=codex --host codex --mode fresh
assert_eq "no live cli + cell failure -> 1" 1 "$TL_STATUS"
assert_eq "cell failure marker" fail "$(status_of codex-fresh)"
assert_eq "cell failure artifact" install "$(artifact_of codex-fresh)"
assert_contains "failure totals" "$TL_OUT" "0 passed, 1 failed, 0 skipped"
mrun --host claude --mode fresh --require-live
assert_eq "--require-live without cli -> 1" 1 "$TL_STATUS"
assert_eq "require-live marker" unavailable "$(artifact_of claude-fresh)"
assert_eq "require-live runs no cell" "" "$(cat "$LOG")"
mrun SB_RC_MATRIX_REQUIRE_LIVE=1 --host claude --mode fresh
assert_eq "require-live via env" unavailable "$(artifact_of claude-fresh)"
# a CLI that is present but unauthenticated is not live
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=0 --host claude --mode fresh
assert_eq "claude unauthenticated -> structural" structural "$(status_of claude-fresh)"

# --- CI mode ---------------------------------------------------------------------------------------------------------------------
mrun SB_RC_CI_MODE=1 --host claude --mode upgrade
assert_eq "ci mode: structural only" ci-no-first-party-keys "$(artifact_of claude-upgrade)"
assert_eq "ci mode: structural status (distinct word, never live)" structural "$(status_of claude-upgrade)"
mrun GITHUB_ACTIONS=true --host codex --mode fresh
assert_eq "GITHUB_ACTIONS implies ci mode" ci-no-first-party-keys "$(artifact_of codex-fresh)"
mrun GITHUB_ACTIONS=true CELL_FAIL=codex --host codex --mode fresh
assert_eq "ci mode: cell failure" install "$(artifact_of codex-fresh)"
assert_eq "ci mode: failure exit" 1 "$TL_STATUS"

# --- live host (stubbed CLIs) ---------------------------------------------------------------------------------------------------------
tl_stub codex 'exit 0'
mrun --host codex --mode fresh
assert_eq "live codex ok" 0 "$TL_STATUS"
assert_eq "live codex pass marker" pass "$(status_of codex-fresh)"
assert_match "live codex artifact is rc.log under the smoke root" '/sb-rc\.[A-Za-z0-9]+/codex/rc\.log$' "$(artifact_of codex-fresh)"
assert_contains "delegate smoke invoked" "$(cat "$LOG")" "delegate codex wd="
assert_contains "live totals" "$TL_OUT" "1 passed, 0 failed, 0 skipped"
mrun CELL_FAIL=codex --host codex --mode fresh
assert_eq "live host-smoke failure marker" host-smoke "$(artifact_of codex-fresh)"
assert_eq "live host-smoke failure exit" 1 "$TL_STATUS"
# several live cells with a private TMPDIR: no per-cell smoke root may be left behind
PT="$TL_TMP/private-tmp"; rm -rf "$PT"; mkdir -p "$PT"
mrun TMPDIR="$PT" --host codex
assert_eq "two live codex cells pass" 0 "$TL_STATUS"
assert_contains "two live cells totals" "$TL_OUT" "2 passed, 0 failed, 0 skipped"
assert_eq "no sb-rc.* smoke roots remain" "" "$(find "$PT" -maxdepth 1 -name 'sb-rc.*' | tr '\n' ' ')"
mrun DELEGATE_FAIL=codex --host codex --mode fresh
assert_eq "live delegate failure -> fail marker" fail "$(status_of codex-fresh)"
assert_match "live delegate failure artifact is the log" 'rc\.log$' "$(artifact_of codex-fresh)"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --host claude --mode upgrade
assert_eq "live claude pass" pass "$(status_of claude-upgrade)"
# runtime-paths present in the repo root is sourced
mkdir -p "$T/hooks/lib"; cp "$R/hooks/lib/runtime-paths.sh" "$T/hooks/lib/"
mrun SB_RUNTIME_PRESERVE_STATE_DIR=1 --dry-run --host codex --mode fresh
assert_eq "runtime-paths sourced: still ok" 0 "$TL_STATUS"

# --- require-live acceptance contract (P10) -----------------------------------------------------
# Results-file helpers: default --results path is ${SB_RUNTIME_STATE_DIR}/rc-validation-results.json
RES="$SB_RUNTIME_STATE_DIR/rc-validation-results.json"
res_json() { cat "$RES" 2>/dev/null || echo MISSING; }
res_cell_count() { python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["cells"]))' "$RES" 2>/dev/null || echo 0; }
res_cell() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); c=[x for x in d["cells"] if x["id"]==sys.argv[2]][0]; v=c.get(sys.argv[3],"NA"); print(str(v).lower() if isinstance(v,bool) else v)' "$RES" "$1" "$2" 2>/dev/null || echo NA; }
res_top() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; print(str(v).lower() if isinstance(v,bool) else v)' "$RES" "$1" 2>/dev/null || echo NA; }


# mrun_clean: run with the stub bin dir removed from PATH (no host CLI visible).
mrun_clean() { local -a envs=(); while [[ $# -gt 0 && "$1" == *=* ]]; do envs+=("$1"); shift; done
         : >"$LOG"; rm -rf "$MK"; tl_run env -u GITHUB_ACTIONS -u SB_RC_CI_MODE -u SB_RC_MATRIX_REQUIRE_LIVE -u SB_RC_WRAPPER_CLAUDE -u SB_RC_WRAPPER_CODEX "${envs[@]}" PATH="$(tl_path_without codex)" bash "$M" "$@"; }

# git identity for the staged tree (the template has no .git; HEAD falls back to M)
mkdir -p "$T/.git" 2>/dev/null || true
git -C "$T" init -q 2>/dev/null || true
git -C "$T" config user.email t@example.com; git -C "$T" config user.name t
git -C "$T" add -A >/dev/null 2>&1 || true
git -C "$T" commit -qm seed >/dev/null 2>&1 || true
HEADSHA="$(git -C "$T" rev-parse HEAD 2>/dev/null || echo)"

WRONG="$TL_TMP/wrong-wrapper.sh"; printf '#!/usr/bin/env bash\nexit 0\n' >"$WRONG"; chmod +x "$WRONG"

# --pass records 1-4; inline proof out of order loses acceptance (SB_RC_INLINE_AT seam)
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --pass 3 --host claude --mode fresh
assert_eq "P10 --pass 3 recorded" "3" "$(res_cell claude-fresh pass)"
assert_eq "P10 --pass 3 acceptance true" true "$(res_top acceptance)"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 SB_RC_INLINE_AT=1 --require-live --host claude --mode fresh
assert_eq "P10 inline out-of-order fails live" 1 "$TL_STATUS"
assert_eq "P10 inline out-of-order recorded" out-of-order "$(res_cell claude-fresh inline)"
assert_eq "P10 inline out-of-order acceptance false" false "$(res_top acceptance)"
# codex wrong wrapper (SB_RC_WRAPPER_CODEX seam; codex stub already on PATH)
mrun SB_RC_WRAPPER_CODEX="$WRONG" --require-live --host codex --mode fresh
assert_eq "P10 codex wrong wrapper fails" 1 "$TL_STATUS"
assert_eq "P10 codex wrong wrapper status" wrong-wrapper "$(res_cell codex-fresh status)"


# 0. structural diagnostics keep a distinct status word in non-live mode
mrun --host nosuchhostx
assert_eq "P10 no-cells non-live exits 0" 0 "$TL_STATUS"
assert_contains "P10 no-cells structural word" "$TL_OUT" "structural"
assert_eq "P10 no-cells results has 0 cells" 0 "$(res_cell_count)"

mrun_clean --host codex --mode fresh
assert_eq "P10 non-live exit 0" 0 "$TL_STATUS"
assert_eq "P10 non-live cell is structural not skip" structural "$(res_cell codex-fresh status)"
assert_eq "P10 non-live marker is structural" structural "$(status_of codex-fresh)"
assert_eq "P10 non-live results commit is HEAD" "$HEADSHA" "$(res_top commit)"
assert_eq "P10 non-live require_live recorded false" false "$(res_top require_live)"
assert_eq "P10 non-live acceptance is false" false "$(res_top acceptance)"

# CI mode structural
mrun SB_RC_CI_MODE=1 --host claude --mode upgrade
assert_eq "P10 CI cell is structural in results" structural "$(res_cell claude-upgrade status)"
assert_eq "P10 CI marker is structural" structural "$(status_of claude-upgrade)"
assert_eq "P10 CI acceptance false" false "$(res_top acceptance)"

# dry-run
mrun --dry-run --host codex --mode fresh
assert_eq "P10 dry-run cell status dry-run" dry-run "$(res_cell codex-fresh status)"
assert_eq "P10 dry-run acceptance false" false "$(res_top acceptance)"

# 1. require-live: GitHub mode with no CLI fails (both hosts)
mrun_clean --require-live --host codex --mode fresh
assert_eq "P10 require-live missing codex CLI fails" 1 "$TL_STATUS"
assert_eq "P10 require-live missing CLI status" unavailable "$(res_cell codex-fresh status)"
assert_eq "P10 require-live missing CLI acceptance false" false "$(res_top acceptance)"
# claude unauthenticated
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=0 --require-live --host claude --mode fresh
assert_eq "P10 require-live unauthenticated fails" 1 "$TL_STATUS"
assert_eq "P10 require-live unauth status" unavailable "$(res_cell claude-fresh status)"
# CI mode + require-live: structural cannot count as live
mrun SB_RC_CI_MODE=1 --require-live --host claude --mode fresh
assert_eq "P10 require-live CI-mode fails" 1 "$TL_STATUS"
assert_eq "P10 require-live CI-mode cell structural" structural "$(res_cell claude-fresh status)"
assert_eq "P10 require-live CI-mode acceptance false" false "$(res_top acceptance)"
# zero cells in require-live fails
mrun --require-live --host nosuchhostx
assert_eq "P10 require-live zero cells fails" 1 "$TL_STATUS"
assert_contains "P10 require-live zero cells message" "$TL_OUT" "structural"
# skip path (SB_SKIP_RC_MATRIX) in require-live still exits 0 but writes no acceptance; verify separately
mrun SB_SKIP_RC_MATRIX=1 --require-live
assert_eq "P10 skip bypass exits 0" 0 "$TL_STATUS"
assert_contains "P10 skip bypass message" "$TL_OUT" "SKIP: SB_SKIP_RC_MATRIX=1"

# 2. wrong wrapper: approved wrapper comes from config; compare exactly
# Config: .silver-bullet.json release.rc_approved_wrappers {codex, claude} in staged tree root.
# Default (no config key) approved names: agent-codex-delegate.sh / agent-claude-delegate.sh
WRONG="$TL_TMP/wrong-wrapper.sh"; printf '#!/usr/bin/env bash\nexit 0\n' >"$WRONG"; chmod +x "$WRONG"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 SB_RC_WRAPPER_CLAUDE="$WRONG" --require-live --host claude --mode fresh
assert_eq "P10 wrong wrapper fails live acceptance" 1 "$TL_STATUS"
assert_eq "P10 wrong wrapper cell status" wrong-wrapper "$(res_cell claude-fresh status)"
assert_eq "P10 wrong wrapper acceptance false" false "$(res_top acceptance)"
# also non-live wrong wrapper is recorded but structural still exits 0? In live mode only fail; check non-live records wrong-wrapper too
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 SB_RC_WRAPPER_CLAUDE="$WRONG" --host claude --mode fresh
assert_contains "P10 wrong wrapper non-live recorded" "$(res_cell claude-fresh wrapper)" "wrong-wrapper"
# correct wrapper via SB_RC_WRAPPER_CLAUDE pointing at approved name passes (stub delegate still returns 0)
APPROVED_CLAUDE="$TL_TMP/agent-claude-delegate.sh"; printf '#!/usr/bin/env bash\nexit 0\n' >"$APPROVED_CLAUDE"; chmod +x "$APPROVED_CLAUDE"
python3 -c 'import json,sys; p=sys.argv[1]; d={"release":{"rc_approved_wrapper_claude":sys.argv[2]}}; json.dump(d, open(p,"w"))' "$T/.silver-bullet.json" "$APPROVED_CLAUDE"
# delegate stub ignores wrapper env; acceptance checks the resolved wrapper string only
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 SB_RC_WRAPPER_CLAUDE="$APPROVED_CLAUDE" --require-live --host claude --mode fresh
assert_eq "P10 approved wrapper passes" 0 "$TL_STATUS"
assert_eq "P10 approved wrapper cell pass" pass "$(res_cell claude-fresh status)"
assert_eq "P10 approved wrapper acceptance true" true "$(res_top acceptance)"
rm -f "$T/.silver-bullet.json"

# 3. missing log fails live acceptance (delegate succeeds but writes no log file content)
# Stub delegate is patched per-run via DELEGATE_NOLOG=1 in the stub below (see stub def at top rewritten)
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 DELEGATE_NOLOG=1 --require-live --host claude --mode fresh
assert_eq "P10 missing log fails live" 1 "$TL_STATUS"
assert_eq "P10 missing log status" missing-log "$(res_cell claude-fresh status)"

# 4. sha mismatch fails; sha match passes and is recorded
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --host claude --mode fresh --sha 0000000000000000000000000000000000000000
assert_eq "P10 sha mismatch fails" 1 "$TL_STATUS"
assert_eq "P10 sha mismatch acceptance false" false "$(res_top acceptance)"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --host claude --mode fresh --sha "$HEADSHA"
assert_eq "P10 sha match passes" 0 "$TL_STATUS"
assert_eq "P10 sha recorded as commit M" "$HEADSHA" "$(res_top commit)"
# --results writes to the exact path given
CUSTOM_RES="$TL_TMP/custom-results.json"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --host claude --mode fresh --results "$CUSTOM_RES"
assert_eq "P10 custom results path passes" 0 "$TL_STATUS"
assert_file_exists "P10 custom results file exists" "$CUSTOM_RES"

# 5. sanitised excerpts: secret-shaped log content never reaches the results file
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 DELEGATE_SECRET=1 --require-live --host claude --mode fresh
assert_eq "P10 secret log run still passes (redacted)" 0 "$TL_STATUS"
assert_not_contains "P10 results file has no token value" "$(cat "$RES")" "supersecrettokenvalue"
assert_not_contains "P10 results file has no api key value" "$(cat "$RES")" "sk-ant-supersecretkeyvalue"
assert_contains "P10 results file shows redaction" "$(cat "$RES")" "[REDACTED]"

# 6. pass number recorded (1-4): default pass is 1
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --host claude --mode fresh
assert_eq "P10 default pass number is 1" "1" "$(res_cell claude-fresh pass)"
assert_eq "P10 host recorded" claude "$(res_cell claude-fresh host)"
assert_eq "P10 cell id recorded" claude-fresh "$(res_cell claude-fresh id)"

# --- P10 second-round contract (RED until GREEN) -------------------------------------------------
# empty log file is a missing log, not a pass
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 DELEGATE_EMPTYLOG=1 --require-live --host claude --mode fresh
assert_eq "P10 empty log fails live" 1 "$TL_STATUS"
assert_eq "P10 empty log status missing-log" missing-log "$(res_cell claude-fresh status)"
# pass number is validated 1-4
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --pass 5 --host claude --mode fresh
assert_eq "P10 --pass 5 rejected" 2 "$TL_STATUS"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --pass 0 --host claude --mode fresh
assert_eq "P10 --pass 0 rejected" 2 "$TL_STATUS"
# sha mismatch fails even without --require-live (exact commit M always binds)
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --host claude --mode fresh --sha 0000000000000000000000000000000000000000
assert_eq "P10 non-live sha mismatch fails" 1 "$TL_STATUS"
assert_contains "P10 non-live sha mismatch message" "$TL_ERR$TL_OUT" "sha mismatch"
assert_eq "P10 non-live sha mismatch acceptance false" false "$(res_top acceptance)"
# structural cells record inline=none (inline proof only exists for live cells)
mrun SB_RC_CI_MODE=1 --host claude --mode fresh
assert_eq "P10 structural inline is none" none "$(res_cell claude-fresh inline)"
# dry-run under require-live fails acceptance
mrun --dry-run --require-live --host claude --mode fresh
assert_eq "P10 dry-run require-live fails" 1 "$TL_STATUS"
assert_eq "P10 dry-run require-live acceptance false" false "$(res_top acceptance)"

# --- P10 stale-results handling (resume round) -------------------------------------------------
# A stale results file from a previous failing run must never mask this run:
# a fresh require-live pass overwrites it and acceptance reflects THIS run.
printf '{"commit":"stale","sha":"stale","status":"fail","acceptance":false,"cells":[]}\n' > "$RES"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 --require-live --host claude --mode fresh
assert_eq "P10 stale results overwritten by fresh pass" 0 "$TL_STATUS"
assert_eq "P10 fresh pass acceptance true after stale" true "$(res_top acceptance)"
assert_eq "P10 fresh pass commit is HEAD after stale" "$HEADSHA" "$(res_top commit)"
# Inverse: a stale passing results file must not mask a fresh failure.
printf '{"commit":"%s","acceptance":true,"cells":[{"id":"claude-fresh","status":"pass","inline":"ok"}]}\n' "$HEADSHA" > "$RES"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=0 --require-live --host claude --mode fresh
assert_eq "P10 stale pass does not mask fresh failure" 1 "$TL_STATUS"
assert_eq "P10 fresh failure acceptance false after stale pass" false "$(res_top acceptance)"
# Collector stale output: a collected.json left by a failing run is excluded
# from input on the next collect (see 22row test); here the per-run results
# file itself must be truncated/replaced even when the run fails early
# (wrong wrapper) so no stale pass cells survive.
printf '{"commit":"%s","acceptance":true,"cells":[{"id":"claude-fresh","status":"pass","inline":"ok"}]}\n' "$HEADSHA" > "$RES"
mrun CLAUDE_LIVE=1 CLAUDE_AUTH=1 SB_RC_WRAPPER_CLAUDE="$WRONG" --require-live --host claude --mode fresh
assert_eq "P10 wrong-wrapper overwrites stale pass" 1 "$TL_STATUS"
assert_eq "P10 wrong-wrapper status after stale pass" wrong-wrapper "$(res_cell claude-fresh status)"

tl_results
