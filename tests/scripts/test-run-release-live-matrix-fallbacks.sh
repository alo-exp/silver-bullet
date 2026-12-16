#!/usr/bin/env bash
# run-release-live-matrix.sh dispatch order (override script, bundled live matrix, none) and
# verify-tests marker restore. The script is staged in a temp tree so the real live suites
# can never run; every launched command is a stub.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

stage() { # <dir>: staged repo with a byte-identical script copy
  local d="$1"
  mkdir -p "$d/scripts" "$d/hooks/lib"
  cp "$TL_REPO_ROOT/scripts/run-release-live-matrix.sh" "$d/scripts/"
  cp "$TL_REPO_ROOT/hooks/lib/runtime-paths.sh" "$d/hooks/lib/"
}
marker() { printf '%s/verify-tests-state' "$SB_RUNTIME_STATE_DIR"; }
write_marker() { printf 'verified_at=x\n' >"$(marker)"; }
run_matrix() { # <staged dir> [env...] [-- <script args...>]
  local d="$1"; shift
  local -a envs=() sargs=()
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "--" ]]; then shift; sargs=("$@"); break; fi
    envs+=("$1"); shift
  done
  if ((${#sargs[@]} > 0)); then
    tl_run env "${envs[@]}" bash "$d/scripts/run-release-live-matrix.sh" "${sargs[@]}"
  else
    tl_run env "${envs[@]}" bash "$d/scripts/run-release-live-matrix.sh"
  fi
}

# 0. a configured command wins over every script and runs from the repo root
S0="$TL_TMP/s0"; stage "$S0"
mkdir -p "$S0/tests/live"
printf '#!/usr/bin/env bash\necho bundled >>"%s"\n' "$TL_TMP/s0.log" >"$S0/tests/live/run-live-tests.sh"; chmod +x "$S0/tests/live/run-live-tests.sh"
write_marker
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='echo configured-ran-in-$PWD'
assert_eq "configured command exits 0" 0 "$TL_STATUS"
assert_contains "configured command announced" "$TL_OUT" "Running configured command: echo configured-ran-in-"
assert_contains "configured command ran from the repo root" "$TL_OUT" "configured-ran-in-$S0"
assert_file_absent "bundled matrix not run when a command is configured" "$TL_TMP/s0.log"
write_marker
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='exit 9'
assert_eq "configured command failure propagates" 9 "$TL_STATUS"
assert_file_exists "marker restored after configured command failure" "$(marker)"

# 1. override script is preferred over the bundled matrix
S1="$TL_TMP/s1"; stage "$S1"
mkdir -p "$S1/tests/live"
cat >"$S1/scripts/release-live-matrix.sh" <<EOS
#!/usr/bin/env bash
echo "override ran in \$PWD args=[\$*]" >>'$TL_TMP/dispatch.log'
rm -f '$(marker)'
exit 0
EOS
chmod +x "$S1/scripts/release-live-matrix.sh"
cat >"$S1/tests/live/run-live-tests.sh" <<EOS
#!/usr/bin/env bash
echo "bundled ran" >>'$TL_TMP/dispatch.log'
EOS
chmod +x "$S1/tests/live/run-live-tests.sh"
write_marker
run_matrix "$S1" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD=
assert_eq "override script exits 0" 0 "$TL_STATUS"
assert_contains "override script announced" "$TL_OUT" "Running repo-local override script: $S1/scripts/release-live-matrix.sh"
assert_contains "only the override ran" "$(cat "$TL_TMP/dispatch.log")" "override ran in $S1"
assert_file_exists "marker restored after override deleted it" "$(marker)"
assert_eq "marker content restored" "verified_at=x" "$(cat "$(marker)")"
# override receives --sha/--results forwarding when given
rm -f "$TL_TMP/dispatch.log"
printf 'x\n' >"$(marker)"
git -C "$S1" init -q 2>/dev/null || true; git -C "$S1" config user.email t@example.com; git -C "$S1" config user.name t; git -C "$S1" add -A >/dev/null 2>&1 || true; git -C "$S1" commit -qm ovrseed >/dev/null 2>&1 || true
_ovr_head="$(git -C "$S1" rev-parse HEAD 2>/dev/null || true)"
run_matrix "$S1" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD= -- --sha "$_ovr_head" --results "$TL_TMP/rel-ovr.json"
assert_eq "P10 override-with-args exits 0" 0 "$TL_STATUS"
assert_contains "P10 override receives sha and results args" "$(cat "$TL_TMP/dispatch.log" 2>/dev/null)" "--sha $_ovr_head"
assert_contains "P10 override receives results arg" "$(cat "$TL_TMP/dispatch.log" 2>/dev/null)" "--results $TL_TMP/rel-ovr.json"




# 2. no override: bundled live matrix runs
rm -f "$S1/scripts/release-live-matrix.sh" "$TL_TMP/dispatch.log"
write_marker
run_matrix "$S1" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD=
assert_eq "bundled matrix exits 0" 0 "$TL_STATUS"
assert_contains "bundled matrix announced" "$TL_OUT" "Running bundled live matrix: $S1/tests/live/run-live-tests.sh"
assert_eq "only bundled ran" "bundled ran" "$(cat "$TL_TMP/dispatch.log")"
# 3. nothing configured: error, exit 1, marker still restored
S2="$TL_TMP/s2"; stage "$S2"
write_marker
run_matrix "$S2" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD=
assert_eq "no command configured exits 1" 1 "$TL_STATUS"
assert_contains "no command message" "$TL_ERR" "No release live matrix command is configured"
assert_file_exists "marker kept after failure" "$(marker)"

# 4. a non-executable override is ignored
printf '#!/usr/bin/env bash\necho nope\n' >"$S2/scripts/release-live-matrix.sh"
run_matrix "$S2" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD=
assert_eq "non-executable override ignored" 1 "$TL_STATUS"
assert_not_contains "non-executable override not run" "$TL_OUT" "nope"

# 5. missing verify-tests marker is refused before anything runs
rm -f "$(marker)"
run_matrix "$S1" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME"
assert_eq "missing marker exits 1" 1 "$TL_STATUS"
assert_contains "missing marker message" "$TL_ERR" "requires a fresh verify-tests marker"


# 6. --sha/--results contract (P10): sha mismatch fails and still records results;
# matching sha forwards to the configured command and writes pass results.
git -C "$S0" init -q 2>/dev/null || true; git -C "$S0" config user.email t@example.com; git -C "$S0" config user.name t; git -C "$S0" add -A >/dev/null 2>&1 || true; git -C "$S0" commit -qm seed >/dev/null 2>&1 || true
HEAD6="$(git -C "$S0" rev-parse HEAD 2>/dev/null || true)"
printf 'verified_at=x\n' >"$(marker)"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='true' -- --sha 0000000000000000000000000000000000000000 --results "$TL_TMP/rel-results.json"
assert_eq "P10 release-live sha mismatch fails" 1 "$TL_STATUS"
assert_file_exists "P10 release-live sha mismatch still writes results" "$TL_TMP/rel-results.json"
printf 'verified_at=x\n' >"$(marker)"
rm -f "$TL_TMP/rel-results.json"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='true' -- --sha "$HEAD6" --results "$TL_TMP/rel-results.json"
assert_eq "P10 release-live sha match passes" 0 "$TL_STATUS"
assert_contains "P10 release-live results record commit" "$(cat "$TL_TMP/rel-results.json")" "$HEAD6"
printf 'verified_at=x\n' >"$(marker)"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='true' -- --bogus
assert_eq "P10 release-live unknown arg exits 2" 2 "$TL_STATUS"
printf 'verified_at=x\n' >"$(marker)"
rm -f "$TL_TMP/rel-results.json"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='true' -- --require-live --sha "$HEAD6" --results "$TL_TMP/rel-results.json"
assert_eq "P10 release-live require-live passes" 0 "$TL_STATUS"
assert_contains "P10 release-live require_live recorded" "$(cat "$TL_TMP/rel-results.json")" '"require_live": true'
printf 'verified_at=x\n' >"$(marker)"
rm -f "$TL_TMP/rel-results.json"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='exit 4' -- --sha "$HEAD6" --results "$TL_TMP/rel-results.json"
assert_eq "P10 release-live failure status propagates" 4 "$TL_STATUS"
assert_contains "P10 release-live failure results recorded" "$(cat "$TL_TMP/rel-results.json")" 'fail' 

printf 'verified_at=x\n' >"$(marker)"
rm -f "$TL_TMP/rel-results.json"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='python3 -c "import json,os; json.dump({chr(99)+chr(101)+chr(108)+chr(108)+chr(115):[{chr(105)+chr(100):chr(120)}],chr(115)+chr(116)+chr(97)+chr(116)+chr(117)+chr(115):chr(112)+chr(97)+chr(115)+chr(115)}, open(os.environ[chr(83)+chr(66)+chr(95)+chr(82)+chr(67)+chr(95)+chr(77)+chr(65)+chr(84)+chr(82)+chr(73)+chr(88)+chr(95)+chr(82)+chr(69)+chr(83)+chr(85)+chr(76)+chr(84)+chr(83)],chr(119)))"' -- --sha "$HEAD6" --results "$TL_TMP/rel-results.json"
assert_eq "P10 child-results run passes" 0 "$TL_STATUS"
assert_contains "P10 child results preserved by wrapper" "$(cat "$TL_TMP/rel-results.json")" '"id": "x"'

# Stale results file from a previous passing run must not mask a fresh
# failing child: the wrapper deletes/truncates the stale file before running
# the child, so child-wins only applies to results written by THIS run.
printf '{"commit":"%s","status":"pass","cells":[{"id":"stale"}]}\n' "$HEAD6" > "$TL_TMP/rel-results.json"
printf 'verified_at=x\n' >"$(marker)"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='true' -- --sha "$HEAD6" --results "$TL_TMP/rel-results.json"
assert_eq "P10 stale pass results overwritten by fresh true child" 0 "$TL_STATUS"
assert_contains "P10 fresh results replace stale cells" "$(cat "$TL_TMP/rel-results.json")" '"status": "pass"'
assert_not_contains "P10 stale cell gone after fresh run" "$(cat "$TL_TMP/rel-results.json")" 'stale'
printf '{"commit":"%s","status":"pass","cells":[{"id":"stale"}]}\n' "$HEAD6" > "$TL_TMP/rel-results.json"
printf 'verified_at=x\n' >"$(marker)"
run_matrix "$S0" HOME="$HOME" SILVER_BULLET_RUNTIME="$SILVER_BULLET_RUNTIME" SB_RELEASE_LIVE_MATRIX_CMD='exit 4' -- --sha "$HEAD6" --results "$TL_TMP/rel-results.json"
assert_eq "P10 stale pass does not mask fresh exit 4" 4 "$TL_STATUS"
assert_contains "P10 fresh failure recorded after stale pass" "$(cat "$TL_TMP/rel-results.json")" '"status": "fail"'
assert_not_contains "P10 stale cell gone after fresh failure" "$(cat "$TL_TMP/rel-results.json")" 'stale'

tl_results
