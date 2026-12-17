#!/usr/bin/env bash
# One enterprise E2E run per fixture checkout: hosts that share a checkout (hosts.json: Claude names
# ../enterprise-grade-test-app and Codex falls back to it) never switch it under each other. The lock
# lives in the checkout's git dir, so separate worktrees run side by side; a parent run hands it to
# the run it launches (only when the holder is its ancestor); a dead holder or a reused pid is stale;
# a guard directory makes the stale takeover atomic, so racing runs never both take the lock; the kernel
# start time (not ps lstart, which moves when the clock is adjusted) tells a live holder from a reused pid.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/enterprise-e2e-helpers.sh"
tl_init

CORE="$TL_REPO_ROOT/scripts/enterprise-e2e/lib/core.sh"
APP="$TL_TMP/app"
e2e_git_app "$APP"
LOCK="$APP/.git/sb-e2e-run.lock"
ENV=(-u SB_E2E_FIXTURE_RUN_LOCK "SB_TEST_ENTERPRISE_APP_ROOT=$APP")
core() { e2e_script "source '$CORE'; $1" "${ENV[@]}" "${@:2}"; }

core "enterprise_e2e_fixture_run_lock_file"
assert_eq "the lock sits in the checkout's git dir (fixture from the harness)" "$LOCK" "$TL_OUT"
mkdir -p "$TL_TMP/plain"
core "enterprise_e2e_fixture_run_lock_file '$TL_TMP/plain'"
assert_eq "a directory that is not a git checkout has no lock" 1 "$TL_STATUS"
core "enterprise_e2e_acquire_fixture_run_lock '$TL_TMP/plain'; echo ok"
assert_eq "not a git checkout: nothing to lock, the run goes on" "ok" "$TL_OUT"

# acquire: the run's own pid, exported for the runs it launches; release removes only its own lock
core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$ \$SB_E2E_FIXTURE_RUN_LOCK \$(sed -n 1p '$LOCK')\"; sed -n 2p '$LOCK'; LC_ALL=C TZ=UTC ps -o lstart= -p \$\$ | sed 's/^ *//; s/ *\$//'; [[ ! -e '$LOCK.guard' ]] && echo noguard; enterprise_e2e_release_fixture_run_lock; [[ ! -e '$LOCK' ]] && echo released"
read -r me exported holder <<<"$(sed -n 1p <<<"$TL_OUT")"
assert_eq "acquire records the run's pid" "$me" "$holder"
assert_eq "acquire records the run's start time, so a reused pid is not the holder" "$(sed -n 3p <<<"$TL_OUT")" "$(sed -n 2p <<<"$TL_OUT")"
assert_contains "acquire leaves no guard behind" "$TL_OUT" "noguard"
assert_eq "acquire exports the lock path" "$LOCK" "$exported"
assert_contains "release removes the run's own lock" "$TL_OUT" "released"
core "enterprise_e2e_acquire_fixture_run_lock; enterprise_e2e_acquire_fixture_run_lock; echo again"
assert_eq "the holder can take its own lock again" "again" "$TL_OUT"
rm -f "$LOCK"

# a live run of another host holds the checkout: refuse, before any branch check
sleep 300 &
OTHER=$!
printf '%s\n' "$OTHER" >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a second run on the same checkout is refused" 1 "$TL_STATUS"
assert_contains "the refusal names the holder" "$TL_ERR" "is in use by another enterprise E2E run (pid ${OTHER}"
assert_contains "the refusal says how to run side by side" "$TL_ERR" "its own worktree"
assert_eq "the holder's lock is untouched" "$OTHER" "$(cat "$LOCK")"
core "enterprise_e2e_release_fixture_run_lock" "SB_E2E_FIXTURE_RUN_LOCK=$LOCK"
assert_eq "release never removes another run's lock" "$OTHER" "$(cat "$LOCK")"
core "enterprise_e2e_release_fixture_run_lock; echo fine"
assert_eq "release with no lock taken is a no-op" "fine" "$TL_OUT"

# the hand-over variable alone never takes a live lock from a run that is not an ancestor
core "enterprise_e2e_acquire_fixture_run_lock" "SB_E2E_FIXTURE_RUN_LOCK=$LOCK"
assert_eq "an inherited lock variable does not take an unrelated run's lock" 1 "$TL_STATUS"
assert_eq "the unrelated holder keeps its lock" "$OTHER" "$(cat "$LOCK")"

# a parent run hands the lock to the run it launches
core "printf '%s\\n' \"\$\$\" >'$LOCK'; bash -c \"source '$CORE'; enterprise_e2e_acquire_fixture_run_lock && echo took \\\$\\\$\"" "SB_E2E_FIXTURE_RUN_LOCK=$LOCK"
assert_contains "a launched run takes its parent's lock over" "$TL_OUT" "took"
assert_eq "the launched run now holds the lock" "${TL_OUT##* }" "$(sed -n 1p "$LOCK")"
printf '%s\n' "$OTHER" >"$LOCK"

# a separate worktree of the same repository is a separate checkout
git -C "$APP" worktree add -q -b enterprise-e2e/round-9-codex "$TL_TMP/app-codex" >/dev/null 2>&1
printf '%s\n' "$OTHER" >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock '$TL_TMP/app-codex'"
assert_eq "a separate worktree runs while the shared checkout is busy" 0 "$TL_STATUS"
kill "$OTHER" 2>/dev/null || true
wait "$OTHER" 2>/dev/null || true

# a dead holder is stale
core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$\""
assert_eq "a dead holder's lock is replaced" "$TL_OUT" "$(sed -n 1p "$LOCK")"
: >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "an empty lock file is stale" 0 "$TL_STATUS"

# a reused pid: the pid is alive but started at another time than the holder recorded
sleep 300 &
REUSED=$!
printf '%s\n%s\n' "$REUSED" "Thu Jan  1 00:00:00 1970" >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$\""
assert_eq "a reused pid is not the holder: the lock is stale" "$TL_OUT" "$(sed -n 1p "$LOCK")"
# the same live pid with its real start time is the holder
printf '%s\n%s\n' "$REUSED" "$(LC_ALL=C TZ=UTC ps -o lstart= -p "$REUSED" | sed 's/^ *//; s/ *$//')" >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a live holder with a matching start time is respected" 1 "$TL_STATUS"
core "TZ=Asia/Kolkata; export TZ; enterprise_e2e_acquire_fixture_run_lock"
assert_eq "the holder's start time matches whatever TZ the second run uses" 1 "$TL_STATUS"
kill "$REUSED" 2>/dev/null || true
wait "$REUSED" 2>/dev/null || true

# liveness: ps sees a process of another user; without ps, EPERM from kill -0 still means alive
core "_enterprise_e2e_pid_alive 1 && echo alive"
assert_eq "a process ps can see is alive (another user's included)" "alive" "$TL_OUT"
core "ps() { return 1; }; kill() { echo 'kill: (1) - Operation not permitted' >&2; return 1; }; _enterprise_e2e_pid_alive 1 && echo alive"
assert_eq "without ps, EPERM from kill -0 means the holder is alive" "alive" "$TL_OUT"
core "ps() { return 1; }; kill() { echo 'kill: (1) - No such process' >&2; return 1; }; _enterprise_e2e_pid_alive 1 || echo dead"
assert_eq "without ps, ESRCH from kill -0 means the holder is dead" "dead" "$TL_OUT"
core "ps() { return 1; }; _enterprise_e2e_pid_alive \$\$ && echo alive"
assert_eq "without ps, a pid kill -0 reaches is alive" "alive" "$TL_OUT"
core "_enterprise_e2e_pid_is_ancestor \$PPID && echo yes"
assert_eq "the parent is an ancestor" "yes" "$TL_OUT"
core "_enterprise_e2e_pid_is_ancestor 99999999 || echo no"
assert_eq "a pid outside the chain is not an ancestor" "no" "$TL_OUT"
core "_enterprise_e2e_pid_alive x || echo dead"
assert_eq "a pid that is not a number is never alive" "dead" "$TL_OUT"
core "_enterprise_e2e_pid_is_ancestor x || echo no"
assert_eq "a non-numeric ancestor never matches" "no" "$TL_OUT"

# race NAME [SETUP]: 8 runs race for one stale lock and print how many took it, or 2 if the hang
# guard trips. A run that takes it stays alive (polling for the release file; no wall-clock cap of
# its own) until this parent sees all 8 runs have tried and releases it, so a slow starter on a busy
# machine can never find the winner gone and rightly take a lock that really is stale by then. The
# parent's generous poll budget is only a hang guard: tripping it releases and stops the contenders
# and fails loudly (prints 2), never a silent second winner. RACE_HANG_POLLS shrinks it for the
# hang case. (grep -c prints 0 and exits 1 on no match, hence `|| var=0` with no second echo.)
race() {
  local out="$TL_TMP/race-$1" setup="${2:-:}" release="$TL_TMP/race-$1.release" _
  local hang_polls="${RACE_HANG_POLLS:-6000}" tried_n=0 polls=0 winners=0
  local -a race_pids=()
  local contender="source '$CORE'; echo \$\$ >'$out.pid.'\$RACE_I; $setup; won=; enterprise_e2e_acquire_fixture_run_lock 2>/dev/null && won=1; echo tried >>'$out.tried'
         if [[ -n \$won ]]; then echo won >>'$out.won'; until [[ -e '$release' ]]; do sleep 0.1; done; fi"
  printf '99999999\n' >"$LOCK"
  rm -f "$out.won" "$out.tried" "$out.pid".* "$release"
  for _ in 1 2 3 4 5 6 7 8; do
    # RACE_NO_EXEC=1 adds a command after bash -c, so the subshell cannot exec it: the layout a
    # coverage-traced shell always has, and the one where killing the subshell leaves bash -c alive.
    if [[ -n "${RACE_NO_EXEC:-}" ]]; then
      ( env -u SB_E2E_FIXTURE_RUN_LOCK RACE_I="$_" RACE_RELEASE="$release" SB_TEST_ENTERPRISE_APP_ROOT="$APP" bash -c "$contender"; : ) &
    else
      ( env -u SB_E2E_FIXTURE_RUN_LOCK RACE_I="$_" RACE_RELEASE="$release" SB_TEST_ENTERPRISE_APP_ROOT="$APP" bash -c "$contender" ) &
    fi
    race_pids+=("$!")
  done
  until (( tried_n >= 8 )); do
    tried_n="$(grep -c . "$out.tried" 2>/dev/null)" || tried_n=0
    if (( tried_n >= 8 )); then break; fi
    polls=$((polls + 1))
    if (( polls >= hang_polls )); then
      echo "race $1: hang guard tripped after ${polls} polls with ${tried_n}/8 contenders tried ($out.tried); releasing and stopping the contenders so the suite fails loudly here, not by hanging" >&2
      touch "$release"
      kill "${race_pids[@]}" 2>/dev/null || true
      wait
      echo 2
      return 2
    fi
    sleep 0.05
  done
  touch "$release"
  wait
  winners="$(grep -c won "$out.won" 2>/dev/null)" || winners=0
  printf '%s\n' "$winners"
}

# race_survivors NAME: how many of race NAME's contenders are still alive after a grace period
# (each wrote its pid when it started; a released winner needs up to 0.1 s to notice, and one that
# was never stopped sleeps far longer than the grace). It stops any it finds, so a failing check
# cannot leave one to take the lock later.
race_survivors() {
  local n=0 f pid _
  for f in "$TL_TMP/race-$1.pid".*; do
    read -r pid <"$f"
    for _ in $(seq 1 30); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then n=$((n + 1)); kill "$pid" 2>/dev/null || true; fi
  done
  printf '%s\n' "$n"
}

# racing runs that find the same stale lock: exactly one takes it
assert_eq "racing runs on one stale lock: exactly one wins" 1 "$(race plain)"
assert_file_absent "the race leaves no guard behind" "$LOCK.guard"

# a starter delayed long past any former winner wait: the winner stays alive until every contender
# has tried (the parent releases it), so the slow starter meets a live holder and exactly one wins.
# Under the old capped wait this starter rightly took a second lock once the winner exited.
assert_eq "racing runs with a starter delayed past the old winner wait: exactly one wins" 1 "$(race slow '[[ $RACE_I == 8 ]] && sleep 2')"
assert_file_absent "the slow-starter race leaves no guard behind" "$LOCK.guard"

# a contender that never tries trips the hang guard: the race fails loudly (2), never a silent
# second winner; the winner is released, so the suite does not hang. The stuck contender waits for
# the release file (RACE_RELEASE) and exits before trying, so it can never take the lock once the
# race is over, whether or not the kill reaches it.
assert_eq "a race with a contender that never tries fails loudly via the hang guard" 2 "$(RACE_HANG_POLLS=20 race stuck '[[ $RACE_I == 8 ]] && { until [[ -e $RACE_RELEASE ]]; do sleep 0.1; done; exit 0; }')"
assert_file_absent "the hang-guard race leaves no guard behind" "$LOCK.guard"
assert_eq "the hang-guard race leaves no contender alive" 0 "$(race_survivors stuck)"

# the same with a subshell that cannot exec its bash: killing the subshell does not reach the
# contender, so the case must stop the stuck contender itself, not rely on kill.
# (output goes to a file: a contender that outlives the race would hold a command substitution's pipe open)
RACE_NO_EXEC=1 RACE_HANG_POLLS=20 race stuck2 '[[ $RACE_I == 8 ]] && { until [[ -e $RACE_RELEASE ]]; do sleep 0.1; done; exit 0; }' >"$TL_TMP/race-stuck2.out" 2>/dev/null || true
assert_eq "a hang-guard race with a non-exec wrapper still fails loudly" 2 "$(<"$TL_TMP/race-stuck2.out")"
assert_eq "a hang-guard race with a non-exec wrapper leaves no contender alive" 0 "$(race_survivors stuck2)"

# `ps -o lstart=` is not a fixed identity on Linux: procps adds the process's start (in ticks since
# boot) to /proc/stat's whole-second btime, and btime moves by a second when the wall clock is
# adjusted (time sync on CI runners). The lock must still know its live holder when that happens.
# DRIFT makes ps report a different start time for every live pid but the caller's own.
DRIFT='ps() { local out; out="$(command ps "$@")" || return; if [[ -n "$out" && "$*" == *lstart=* && " $* " != *" $$ "* ]]; then echo "1s off: $out"; else printf "%s\n" "$out"; fi; }'
if [[ -r /proc/self/stat ]]; then
  rm -f "$LOCK"
  core "enterprise_e2e_acquire_fixture_run_lock; sed -n 3p '$LOCK'; cut -d')' -f2- /proc/\$\$/stat | awk '{print \$20}'; enterprise_e2e_release_fixture_run_lock"
  assert_eq "the lock records the holder's kernel start time (ticks since boot)" "$(sed -n 2p <<<"$TL_OUT")" "$(sed -n 1p <<<"$TL_OUT")"
  sleep 300 &
  HOLDER=$!
  core "printf '%s\\n%s\\n%s\\n' '$HOLDER' \"\$(_enterprise_e2e_pid_start '$HOLDER')\" \"\$(_enterprise_e2e_pid_ticks '$HOLDER')\" >'$LOCK'; $DRIFT; enterprise_e2e_acquire_fixture_run_lock"
  assert_eq "a live holder whose ps start time drifted by a clock adjustment is still the holder" 1 "$TL_STATUS"
  assert_eq "the drifted holder keeps its lock" "$HOLDER" "$(sed -n 1p "$LOCK")"
  printf '%s\n%s\n%s\n' "$HOLDER" "$(LC_ALL=C TZ=UTC ps -o lstart= -p "$HOLDER" | sed 's/^ *//; s/ *$//')" 1 >"$LOCK"
  core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$\""
  assert_eq "a live pid whose kernel start time differs from the record is a reused pid: stale" "$TL_OUT" "$(sed -n 1p "$LOCK")"
  kill "$HOLDER" 2>/dev/null || true
  wait "$HOLDER" 2>/dev/null || true
  # a process name holding ") " cannot shift the field the kernel start time is read from
  bash -c 'printf "x) (y" >/proc/self/comm; while :; do sleep 1; done' &
  ODD=$!
  sleep 0.3
  core "_enterprise_e2e_pid_ticks '$ODD'"
  assert_eq "the kernel start time is read after the last ')' of the process name" \
    "$(python3 -c 'import sys; s=open("/proc/%s/stat" % sys.argv[1]).read(); print(s[s.rindex(")") + 2:].split()[19])' "$ODD")" "$TL_OUT"
  core "_enterprise_e2e_pid_ticks 99999999; echo \"[\$?]\""
  assert_eq "a pid with no /proc entry has no kernel start time" "[0]" "$TL_OUT"
  kill "$ODD" 2>/dev/null || true
  wait "$ODD" 2>/dev/null || true

  # the same race, with every racer's ps drifting: the kernel start time still decides
  assert_eq "racing runs on one stale lock while the clock drifts: exactly one wins" 1 "$(race drift "$DRIFT")"
  assert_file_absent "the drifting race leaves no guard behind" "$LOCK.guard"
else
  echo "SKIP: no /proc here; ps lstart is the holder's identity (fixed on macOS)"
fi

# the guard: another run is mid-acquire (live maker) or died there (dead maker)
rm -f "$LOCK"
sleep 300 &
MAKER=$!
mkdir "$LOCK.guard"
printf '%s\n' "$MAKER" >"$LOCK.guard/holder"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a guard held by a live run is refused" 1 "$TL_STATUS"
assert_contains "the refusal says another run locked it" "$TL_ERR" "was locked by another enterprise E2E run just now"
if [[ -r /proc/self/stat ]]; then
  core "printf '%s\\n%s\\n%s\\n' '$MAKER' 'Thu Jan  1 00:00:01 1970' \"\$(_enterprise_e2e_pid_ticks '$MAKER')\" >'$LOCK.guard/holder'; enterprise_e2e_acquire_fixture_run_lock"
  assert_contains "a live guard maker whose ps start time drifted is still mid-acquire, not dead" "$TL_ERR" "was locked by another enterprise E2E run just now"
fi
kill "$MAKER" 2>/dev/null || true
wait "$MAKER" 2>/dev/null || true
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a guard left by a dead run is refused, never removed automatically" 1 "$TL_STATUS"
assert_contains "the refusal names the guard to remove" "$TL_ERR" "left ${LOCK}.guard behind (pid ${MAKER})"
assert_eq "the dead run's guard is left in place" "$MAKER" "$(sed -n 1p "$LOCK.guard/holder")"
rm -rf "$LOCK.guard"

# a guard that has no holder record yet (its maker is between mkdir and the write) is busy
mkdir "$LOCK.guard"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a guard without a holder record is refused" 1 "$TL_STATUS"
assert_contains "the refusal says another run locked it" "$TL_ERR" "was locked by another enterprise E2E run just now"
assert_contains "the refusal says how to recover from a run that died mid-acquire" "$TL_ERR" "remove ${LOCK}.guard and retry"
rmdir "$LOCK.guard"

# the lock file cannot be written: the run refuses and leaves neither a temporary file nor a guard
core "mv() { return 1; }; enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a lock that cannot be written is refused" 1 "$TL_STATUS"
assert_contains "the refusal names the lock" "$TL_ERR" "could not write the fixture lock ${LOCK}"
assert_eq "no temporary lock file is left" "" "$(find "$APP/.git" -maxdepth 1 -name 'sb-e2e-run.lock.*')"
assert_file_absent "no lock is taken" "$LOCK"

# a lock path that is not a regular file is refused
mkdir "$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a lock path that is a directory is refused" 1 "$TL_STATUS"
assert_contains "the refusal says the lock is not a file" "$TL_ERR" "is not a regular file"
assert_file_absent "a refused lock leaves no guard behind" "$LOCK.guard"
rmdir "$LOCK"
ln -s "$TL_TMP/elsewhere" "$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a lock path that is a symlink is refused" 1 "$TL_STATUS"
rm -f "$LOCK"


tl_results
