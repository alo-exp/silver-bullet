#!/usr/bin/env bash
# Behavior tests for scripts/sb-prerequisite-repair.sh and the error paths of scripts/sb-bootstrap.sh. Scripts that resolve their repo
# root from their own location run from a staged copy so nothing touches the checkout.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
source "$TL_REPO_ROOT/tests/lib/consent-helpers.sh"
cd "$TL_TMP"
unset CI

# ---------- sb-prerequisite-repair.sh (report-only: R2-12, R8-07) ----------
PR="$TL_REPO_ROOT/scripts/sb-prerequisite-repair.sh"
LOG="$TL_TMP/pkg.log"
: >"$LOG"

tl_run bash "$PR" "$TL_TMP"
assert_eq "jq present exits 0" "0" "$TL_STATUS"

# jq missing: exit 1 with the install command printed; no package manager is ever run
PATH_SAVE="$PATH"
tl_stub brew 'echo "brew $*" >>"'"$LOG"'"; exit 0'
tl_stub apt-get 'echo "apt-get $*" >>"'"$LOG"'"; exit 0'
tl_stub sudo 'echo "sudo $*" >>"'"$LOG"'"; exit 0'
NOJQ_PM="$(tl_path_without jq)"
PATH="$NOJQ_PM" tl_run bash "$PR" "$TL_TMP"
assert_eq "no jq exits 1" "1" "$TL_STATUS"
assert_contains "install hint printed for the user" "$TL_ERR" "brew install jq"
assert_eq "no package manager invoked" "" "$(cat "$LOG")"
rm -f "$TL_BIN/brew" "$TL_BIN/apt-get" "$TL_BIN/sudo"
PATH="$PATH_SAVE"

# the cache alias is refreshed through the cache helpers; project files are never copied
SD="$TL_TMP/prstage/scripts"
mkdir -p "$SD/lib" "$TL_TMP/home/.claude/plugins/cache/alo-labs/silver-bullet"
ln -s "$PR" "$SD/sb-prerequisite-repair.sh"   # a symlink, so coverage is attributed to the real script
cat >"$SD/lib/plugin-cache-version.sh" <<STUB
source "$TL_REPO_ROOT/scripts/lib/plugin-cache-version.sh"
sb_plugin_cache_prune_orphaned_dirs() { echo "prune \$1" >>"$LOG"; }
sb_plugin_cache_refresh_current_alias() { echo "refresh \$1" >>"$LOG"; }
sb_claude_ensure_plugin_cache_ready() { echo "ensure \$1" >>"$LOG"; }
STUB
: >"$LOG"
tl_run bash "$SD/sb-prerequisite-repair.sh" "/some/repo"
assert_eq "cache alias repair exits 0" "0" "$TL_STATUS"
assert_contains "cache alias refreshed" "$(cat "$LOG")" "refresh $TL_TMP/home/.claude/plugins/cache/alo-labs/silver-bullet"
assert_not_contains "project root never passed to the cache repair" "$(cat "$LOG")" "ensure"
# cache helpers that fail never fail the repair
mkdir -p "$TL_TMP/home/.claude/plugins/cache/alo-labs/silver-bullet"
cat >"$SD/lib/plugin-cache-version.sh" <<STUB
source "$TL_REPO_ROOT/scripts/lib/plugin-cache-version.sh"
sb_plugin_cache_prune_orphaned_dirs() { echo "prune" >>"$LOG"; return 1; }
sb_plugin_cache_refresh_current_alias() { echo "refresh" >>"$LOG"; return 1; }
STUB
: >"$LOG"
tl_run bash "$SD/sb-prerequisite-repair.sh" "/some/repo"
assert_eq "failing cache helpers are tolerated" "0" "$TL_STATUS"
assert_eq "both helpers were attempted" "prune refresh" "$(tr '\n' ' ' <"$LOG" | sed 's/ $//')"
rm -rf "$TL_TMP/home/.claude/plugins/cache"
: >"$LOG"
tl_run bash "$SD/sb-prerequisite-repair.sh" "/some/repo"
assert_eq "no cache dir is tolerated" "0" "$TL_STATUS"
assert_eq "no cache dir means no repair call" "" "$(cat "$LOG")"

# ---------- sb-bootstrap.sh ----------
BS="$TL_REPO_ROOT/scripts/sb-bootstrap.sh"
PATH="$(tl_path_without jq)" tl_run bash "$BS" "$TL_TMP"
assert_eq "bootstrap without jq exits 1" "1" "$TL_STATUS"
assert_contains "bootstrap jq failure message" "$TL_OUT" "FAIL: jq is required."
assert_contains "bootstrap macOS hint" "$TL_OUT" "brew install jq"
assert_not_contains "bootstrap stops before diagnostics" "$TL_OUT" "PASS: jq installed"

# staged bootstrap: diagnostics script missing / failing, project initialized or not
BD="$TL_TMP/bs/scripts"
mkdir -p "$BD"
cp "$BS" "$BD/"
TGT="$TL_TMP/target"; mkdir -p "$TGT"
tl_run bash "$BD/sb-bootstrap.sh" "$TGT"
assert_eq "bootstrap without diagnostics exits 0" "0" "$TL_STATUS"
assert_contains "diagnostics missing warning" "$TL_OUT" "WARN: sb-diagnostics.sh not found"
assert_contains "uninitialized project guidance" "$TL_OUT" "Project: not initialized"
assert_contains "init step" "$TL_OUT" "In this repo, run: /sb:init"
assert_contains "context stack hint points at Optimax" "$TL_OUT" "comes from Optimax; /sb:init offers it (docs/OPTIMAX.md)"
assert_not_contains "no graphify install hint" "$TL_OUT" "uv tool install graphifyy"

printf '#!/usr/bin/env bash\necho DIAG-RAN; exit 3\n' >"$BD/sb-diagnostics.sh"; chmod +x "$BD/sb-diagnostics.sh"
printf '{}\n' >"$TGT/.silver-bullet.json"
sb_test_consent_reset_mirror "$TGT/.silver-bullet.json" install,wire,enforce
tl_run bash "$BD/sb-bootstrap.sh" "$TGT"
assert_eq "failing diagnostics tolerated" "0" "$TL_STATUS"
assert_contains "diagnostics ran" "$TL_OUT" "DIAG-RAN"
assert_contains "initialized project message" "$TL_OUT" "Silver Bullet already initialized in $TGT"
assert_contains "next step" "$TL_OUT" "run /sb in your coding agent"
assert_not_contains "no init guidance when initialized" "$TL_OUT" "Project: not initialized"

(cd "$TGT" && bash "$BD/sb-bootstrap.sh") >"$TL_TMP/o.txt" 2>&1
assert_contains "target defaults to PWD" "$(cat "$TL_TMP/o.txt")" "already initialized in $TGT"

tl_results
