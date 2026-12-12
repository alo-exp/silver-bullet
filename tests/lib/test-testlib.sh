#!/usr/bin/env bash
# Self-tests for tests/lib/testlib.sh.
set -euo pipefail
# shellcheck source=testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/testlib.sh"

real_home="$HOME"
tl_init codex

assert_eq "HOME is sandboxed" "$TL_TMP/home" "$HOME"
assert_eq "runtime home root follows the sandbox" "$HOME/.codex" "$SB_RUNTIME_HOME_ROOT"
assert_file_exists "runtime state dir created" "$SB_RUNTIME_STATE_DIR"
if [[ "$SB_RUNTIME_HOME_ROOT" != "$real_home"* ]]; then
  tl_pass "runtime root is outside the real home"
else
  tl_fail "runtime root is outside the real home ($SB_RUNTIME_HOME_ROOT)"
fi

# Privilege escalation and system package managers are guarded: a test that reaches one (for
# example a hook's prerequisite repair running `sudo apt-get install`) must never run it.
for guarded in sudo apt-get apt dnf yum snap; do
  assert_eq "$guarded resolves to the sandbox guard" "$TL_BIN/$guarded" "$(command -v "$guarded")"
  tl_run "$guarded" install -y jq
  assert_eq "$guarded guard fails" "1" "$TL_STATUS"
done
assert_contains "guard records the attempted command" "$(cat "$TL_TMP/guarded-commands.log")" "sudo install -y jq"
# The guards stay on a PATH that hides other commands, and a test can still replace one.
assert_eq "guard survives tl_path_without" "$(PATH="$(tl_path_without jq)" command -v sudo)" "$(PATH="$(tl_path_without jq)" command -v sudo | grep -F "$TL_TMP")"
tl_stub apt-get 'echo custom-apt'
tl_run apt-get
assert_eq "a test can still stub a guarded command" "custom-apt" "$TL_OUT"

tl_stub fakecmd 'echo "fake:$*"; exit 3'
tl_run fakecmd a b
assert_eq "stub output captured" "fake:a b" "$TL_OUT"
assert_eq "stub status captured" "3" "$TL_STATUS"

tl_run_stdin "hello" cat
assert_eq "stdin passed through" "hello" "$TL_OUT"
tl_run_stdin $'a\nb' cat
assert_eq "stdin passed byte for byte (no added newline)" "$(printf 'a\nb' | od -c)" "$(printf '%s' "$TL_OUT" | od -c)"
# A command that exits without reading its input must report its own status,
# not SIGPIPE (141) from the writer; input larger than a pipe buffer makes the
# race deterministic.
tl_run_stdin "$(head -c 200000 /dev/zero | tr '\0' a)" bash -c 'exit 3'
assert_eq "status is the command's even when it ignores stdin" "3" "$TL_STATUS"
tl_run_stdin "$(head -c 200000 /dev/zero | tr '\0' a)" true
assert_eq "early exit without reading stdin is status 0" "0" "$TL_STATUS"

tl_run bash -c 'echo err >&2; exit 1'
assert_eq "stderr captured" "err" "$TL_ERR"

no_jq="$(tl_path_without jq)"
if PATH="$no_jq" command -v jq >/dev/null 2>&1; then
  tl_fail "tl_path_without hides jq"
else
  tl_pass "tl_path_without hides jq"
fi
if PATH="$no_jq" command -v bash >/dev/null 2>&1; then
  tl_pass "tl_path_without keeps other commands"
else
  tl_fail "tl_path_without keeps other commands"
fi

json="$(tl_hook_json PreToolUse Bash 'git push')"
assert_eq "hook json tool name" "Bash" "$(jq -r .tool_name <<<"$json")"
assert_eq "hook json command" "git push" "$(jq -r .tool_input.command <<<"$json")"
json="$(tl_hook_json PostToolUse Edit src/app.js '{"old_string":"a"}')"
assert_eq "hook json file path" "src/app.js" "$(jq -r .tool_input.file_path <<<"$json")"
assert_eq "hook json extra fields merged" "a" "$(jq -r .tool_input.old_string <<<"$json")"

tl_git_repo "$TL_TMP/repo"
assert_eq "git repo on feature branch" "feature/test" "$(git -C "$TL_TMP/repo" branch --show-current)"

assert_match "assert_match works" '^v[0-9]+$' "v12"

# Failure reporting: a sub-shell with a failing assertion must make tl_results fail.
rc=0
(
  # shellcheck disable=SC2034  # counters read by tl_results in the sourced testlib.sh
  TL_PASS=0 TL_FAIL=0
  assert_eq "deliberate mismatch" a b >/dev/null
  tl_results >/dev/null
) || rc=$?
assert_eq "tl_results fails when an assertion failed" "1" "$rc"

# Portable userland helpers (GNU and BSD alike).
tf="$TL_TMP/portable.txt"; printf 'alpha beta\n' >"$tf"
tl_touch_d @1700000000 "$tf"
assert_eq "tl_touch_d @EPOCH" "1700000000" "$(tl_stat %Y "$tf")"
tl_touch_d '2026-01-02 03:04:05 UTC' "$tf"
assert_eq "tl_touch_d a UTC date" "1767323045" "$(tl_stat %Y "$tf")"
tl_touch_d '3 days ago' "$tf"
age=$(( $(date +%s) - $(tl_stat %Y "$tf") ))
if (( age >= 259190 && age <= 259210 )); then tl_pass "tl_touch_d N days ago"; else tl_fail "tl_touch_d N days ago ($age)"; fi
tl_touch_d '+1 minute' "$tf"
ahead=$(( $(tl_stat %Y "$tf") - $(date +%s) ))
if (( ahead >= 50 && ahead <= 61 )); then tl_pass "tl_touch_d +N minute"; else tl_fail "tl_touch_d +N minute ($ahead)"; fi
tl_touch_d '-1 minute' "$tf"
behind=$(( $(date +%s) - $(tl_stat %Y "$tf") ))
if (( behind >= 59 && behind <= 70 )); then tl_pass "tl_touch_d -N minute"; else tl_fail "tl_touch_d -N minute ($behind)"; fi
tl_touch_d @5000 "$TL_TMP/portable-new.txt"
assert_eq "tl_touch_d creates a missing file" "5000" "$(tl_stat %Y "$TL_TMP/portable-new.txt")"
rc=0; tl_touch_d 'next tuesday' "$tf" 2>/dev/null || rc=$?
assert_eq "tl_touch_d refuses a form it does not know" "1" "$rc"
chmod 640 "$tf"
assert_eq "tl_stat %a" "640" "$(tl_stat %a "$tf")"
mkdir -p "$TL_TMP/sticky"; chmod 1777 "$TL_TMP/sticky"
assert_eq "tl_stat %a keeps the sticky bit" "1777" "$(tl_stat %a "$TL_TMP/sticky")"
assert_eq "tl_stat %s and a literal" "11 %" "$(tl_stat '%s %%' "$tf")"
assert_match "tl_stat %d:%i" '^[0-9]+:[0-9]+$' "$(tl_stat '%d:%i' "$tf")"
tl_sed_i 's/beta/gamma/' "$tf"
assert_eq "tl_sed_i edits in place" "alpha gamma" "$(cat "$tf")"
assert_file_absent "tl_sed_i leaves no backup" "$tf.tl-sed-bak"

tl_results
