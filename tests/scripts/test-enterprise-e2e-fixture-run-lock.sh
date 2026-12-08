#!/usr/bin/env bash
# One enterprise E2E run per fixture checkout: hosts that share a checkout (hosts.json: Claude names
# ../enterprise-grade-test-app and Codex falls back to it) never switch it under each other. The lock
# lives in the checkout's git dir, so separate worktrees run side by side; a parent run hands it to
# the run it launches; a dead holder is stale.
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
core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$ \$SB_E2E_FIXTURE_RUN_LOCK \$(cat '$LOCK')\"; enterprise_e2e_release_fixture_run_lock; [[ ! -e '$LOCK' ]] && echo released"
read -r me exported holder <<<"$(head -1 <<<"$TL_OUT")"
assert_eq "acquire records the run's pid" "$me" "$holder"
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

# a parent run hands the lock to the run it launches
core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$\"" "SB_E2E_FIXTURE_RUN_LOCK=$LOCK"
assert_eq "a launched run takes the lock over" "$TL_OUT" "$(cat "$LOCK")"

# a separate worktree of the same repository is a separate checkout
git -C "$APP" worktree add -q -b enterprise-e2e/round-9-codex "$TL_TMP/app-codex" >/dev/null 2>&1
printf '%s\n' "$OTHER" >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock '$TL_TMP/app-codex'"
assert_eq "a separate worktree runs while the shared checkout is busy" 0 "$TL_STATUS"
kill "$OTHER" 2>/dev/null || true
wait "$OTHER" 2>/dev/null || true

# a dead holder is stale
core "enterprise_e2e_acquire_fixture_run_lock; echo \"\$\$\""
assert_eq "a dead holder's lock is replaced" "$TL_OUT" "$(cat "$LOCK")"
: >"$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "an empty lock file is stale" 0 "$TL_STATUS"

# losing the race to another run that creates the lock first
rm -f "$LOCK"
mkdir "$LOCK"
core "enterprise_e2e_acquire_fixture_run_lock"
assert_eq "a lock that cannot be created is refused" 1 "$TL_STATUS"
assert_contains "the refusal says another run locked it" "$TL_ERR" "was locked by another enterprise E2E run just now"
rmdir "$LOCK"

tl_results
