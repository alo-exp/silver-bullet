#!/usr/bin/env bash
# scripts/post-release-host-verify.sh in a temp git repo with stub installers, diagnostics,
# uninstall helper and RC matrix. Nothing touches a real host home, gh or the network.
# Every host is installed, diagnosed and smoke-tested from a checkout of the release tag,
# never from the working tree (R13-06). Failing installs, absent CLIs, skipped mandatory
# stages and stale payloads are failures; verification only touches isolated homes.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

R="$TL_REPO_ROOT"
REL="$TL_TMP/rel"
tl_git_repo "$REL"
mkdir -p "$REL/scripts/lib" "$REL/hooks/lib" "$TL_TMP/tmpdir"
cp "$R/scripts/post-release-host-verify.sh" "$REL/scripts/"
cp "$R/scripts/post-release-refresh.sh" "$REL/scripts/"
cp "$R/scripts/lib/pre-release-host-isolation.sh" "$REL/scripts/lib/"
cp "$R/scripts/lib/post-release-uninstall.sh" "$REL/scripts/lib/"
cp "$R/hooks/lib/runtime-paths.sh" "$REL/hooks/lib/"
export LOG="$TL_TMP/calls.log"
V="$REL/scripts/post-release-host-verify.sh"

# Stub uninstall honours the env overrides the real lib reads: it operates on the
# isolated root the verify script exports, keyed by CODEX_HOME_ROOT/CLAUDE_HOME.
cat >"$REL/scripts/lib/post-release-uninstall.sh" <<'EOS'
sb_post_release_uninstall_host() {
  echo "uninstall $1 codex_root=${CODEX_HOME_ROOT:-} claude_home=${CLAUDE_HOME:-} home=$HOME" >>"$LOG"
  [[ " ${UNINSTALL_FAIL:-} " == *" $1 "* ]] && return 1
  # emulate the real lib's cache removal inside the isolated home
  if [[ "$1" == "codex" && -n "${CODEX_HOME_ROOT:-}" ]]; then
    rm -rf "${CODEX_HOME_ROOT}/.codex/plugins/cache/alo-labs-codex/silver-bullet" 2>/dev/null || true
  fi
  if [[ "$1" == "claude" && -n "${CLAUDE_HOME:-}" ]]; then
    rm -rf "${CLAUDE_HOME}/plugins/cache/alo-labs/silver-bullet" 2>/dev/null || true
  fi
  return 0
}
EOS
for h in codex claude; do
  cat >"$REL/scripts/install-$h.sh" <<EOS
#!/usr/bin/env bash
root="\$(cd "\$(dirname "\$0")/.." && pwd)"
ver="\$(jq -r '.version // empty' "\$root/package.json" 2>/dev/null || true)"
[[ -n "\$ver" ]] || ver="0.0.0"
echo "install $h args=[\$*] from=\$root code=\$(cat "\$root/code.txt") version=\$ver rtk=\${RTK_DISABLED:-} home=\$HOME" >>"\$LOG"
[[ " \${INSTALL_FAIL:-} " == *" $h "* ]] && exit 1
count_file="\$HOME/.sb-stub-install-count"
n="\$(cat "\$count_file" 2>/dev/null || echo 0)"; n="\$((n + 1))"; echo "\$n" >"\$count_file"
[[ "\${INSTALL_FAIL_ON_CALL:-}" == "\$n" ]] && exit 1
[[ -n "\${STUB_SKIP_INSTALL_WRITE_ON_CALL:-}" && "\${STUB_SKIP_INSTALL_WRITE_ON_CALL}" == "\$n" ]] && exit 0
install_ver="\$ver"
[[ -n "\${STUB_WRONG_VERSION:-}" ]] && install_ver="\$STUB_WRONG_VERSION"
if [[ "$h" == "codex" ]]; then
  cache_root="\$HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet"; plugins_dir="\$HOME/.codex/plugins"
else
  cache_root="\$HOME/.claude/plugins/cache/alo-labs/silver-bullet"; plugins_dir="\$HOME/.claude/plugins"
fi
if [[ -n "\${STUB_STALE_BEFORE_INSTALL:-}" ]]; then
  mkdir -p "\$cache_root/\$STUB_STALE_BEFORE_INSTALL/scripts"
  printf '#!/usr/bin/env bash\\necho stale\\n' >"\$cache_root/\$STUB_STALE_BEFORE_INSTALL/scripts/silver-bullet"; chmod +x "\$cache_root/\$STUB_STALE_BEFORE_INSTALL/scripts/silver-bullet"
  rm -rf "\$cache_root/current"; ln -s "\$STUB_STALE_BEFORE_INSTALL" "\$cache_root/current"
fi
mkdir -p "\$cache_root/\$install_ver/scripts"
printf '#!/usr/bin/env bash\\necho %s\\n' "\$install_ver" >"\$cache_root/\$install_ver/scripts/silver-bullet"; chmod +x "\$cache_root/\$install_ver/scripts/silver-bullet"
if [[ "\${STUB_PAYLOAD_MODE:-full}" != "bare" ]]; then
  rm -rf "\$cache_root/current"; ln -s "\$install_ver" "\$cache_root/current"
  mkdir -p "\$plugins_dir"
  if [[ "$h" == "codex" ]]; then
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" '{version:2,plugins:{"silver-bullet@alo-labs-codex":[{version:\$v,installPath:\$p}]}}' >"\$plugins_dir/installed_plugins.json"
  else
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" '{plugins:{"silver-bullet@alo-labs":[{version:\$v,installPath:\$p}]}}' >"\$plugins_dir/installed_plugins.json"
  fi
fi
if [[ "\${STUB_CLOBBER_CONFIG:-}" == "1" ]]; then
  if [[ "$h" == "codex" ]]; then mkdir -p "\$HOME/.codex"; printf '[model]\\nname = "installer"\\n' >"\$HOME/.codex/config.toml";
  else mkdir -p "\$HOME/.claude"; printf '{"installerOnly":true}\\n' >"\$HOME/.claude/settings.json"; fi
fi
if [[ "\${STUB_REMOVE_PAYLOAD_ON_CALL:-}" == "\$n" ]]; then
  rm -rf "\$cache_root"; rm -f "\$plugins_dir/installed_plugins.json"
fi
if [[ "\${STUB_SAME_PATH_AS_PRIOR:-}" == "1" ]]; then
  prior_ver="\${STUB_PRIOR_VERSION:-0.9.0}"
  mkdir -p "\$cache_root/\$prior_ver/scripts"
  printf '#!/usr/bin/env bash\necho prior\n' >"\$cache_root/\$prior_ver/scripts/silver-bullet"; chmod +x "\$cache_root/\$prior_ver/scripts/silver-bullet"
  rm -rf "\$cache_root/\$install_ver"; ln -s "\$prior_ver" "\$cache_root/\$install_ver"
  rm -rf "\$cache_root/current"; ln -s "\$install_ver" "\$cache_root/current"
  mkdir -p "\$plugins_dir"
  if [[ "$h" == "codex" ]]; then
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" --arg id "silver-bullet@alo-labs-codex" '{version:2,plugins:{(\$id):[{version:\$v,installPath:\$p}]}}' >"\$plugins_dir/installed_plugins.json"
  else
    jq -n --arg v "\$install_ver" --arg p "\$cache_root/current" --arg id "silver-bullet@alo-labs" '{plugins:{(\$id):[{version:\$v,installPath:\$p}]}}' >"\$plugins_dir/installed_plugins.json"
  fi
fi
exit 0
EOS
  chmod +x "$REL/scripts/install-$h.sh"
done
cat >"$REL/scripts/sb-diagnostics.sh" <<'EOS'
#!/usr/bin/env bash
echo "diag rt=$SILVER_BULLET_RUNTIME smoke=${SB_DIAG_SMOKE:-} from=$(cd "$(dirname "$0")/.." && pwd) home=$HOME" >>"$LOG"
[[ " ${DIAG_FAIL:-} " == *" $SILVER_BULLET_RUNTIME "* ]] && exit 1
exit 0
EOS
cat >"$REL/scripts/run-rc-validation-matrix.sh" <<'EOS'
#!/usr/bin/env bash
echo "rc $* from=$(cd "$(dirname "$0")/.." && pwd) home=$HOME" >>"$LOG"
host=""; while [[ $# -gt 0 ]]; do [[ "$1" == --host ]] && host="$2"; shift; done
[[ " ${RC_FAIL:-} " == *" $host "* ]] && exit 1
exit 0
EOS
echo '{"version":"1.0.0"}' >"$REL/package.json"
echo released >"$REL/code.txt"

vrun() { local -a envs=(); while [[ $# -gt 0 && "$1" == *=* ]]; do envs+=("$1"); shift; done
         : >"$LOG"; rm -rf "$HOME/.claude" "$HOME/.codex" "$HOME/.claude"
         tl_run env -u SB_POST_RELEASE_VERSION -u SB_POST_RELEASE_ISOLATED_ROOT -u SB_DIAGNOSTICS_ONLY TMPDIR="$TL_TMP/tmpdir" "${envs[@]}" bash "$V" "$@"
         capture_isolated_root; }
# Markers now live under the isolated root; resolve them through the script's own
# SB_POST_RELEASE_ISOLATED_ROOT when set, else the sandbox HOME layout.
# The verify script creates (and removes) its own isolated root per run and
# announces it on stdout; markers are read back from that announced root.
LAST_ISOLATED_ROOT=""
capture_isolated_root() {
  LAST_ISOLATED_ROOT="$(sed -n 's/^SB_POST_RELEASE_ISOLATED_ROOT=//p' <<<"$TL_OUT" | head -n 1)"
}
marker_path() {
  # $1 host: print marker file path of the last run
  local root="${LAST_ISOLATED_ROOT:-${SB_POST_RELEASE_ISOLATED_ROOT:-$HOME}}"
  printf '%s\n' "${root}/.$1/.silver-bullet/post-release-verify/$1"
}
marker() { cat "$(marker_path "$1")" 2>/dev/null || true; }
# vrun_pin <root> [env...] -- args: like vrun but pins SB_POST_RELEASE_ISOLATED_ROOT
vrun_pin() {
  local root="$1"; shift
  vrun SB_POST_RELEASE_ISOLATED_ROOT="$root" "$@"
  LAST_ISOLATED_ROOT="$root"
}
mfield() { marker "$1" 2>/dev/null | sed -n "s/^$2=//p"; }
install_src() { sed -n "s/^install $1 .* from=\\(.*\\) code=.*/\\1/p" "$LOG"; }
TAG_TREE_RE='/tmpdir/sb-post-release-install\.[A-Za-z0-9]+/silver-bullet$'

# --- usage / args -------------------------------------------------------------------------------------
vrun -h
assert_eq "help exits 0" 0 "$TL_STATUS"; assert_contains "help text" "$TL_OUT" "Usage: scripts/post-release-host-verify.sh"
assert_contains "help names the tag as the install source" "$TL_OUT" "Fresh install from a checkout of the release tag"
assert_contains "help names isolated homes" "$TL_OUT" "isolated HOME"
vrun --nope
assert_eq "unknown arg -> 2" 2 "$TL_STATUS"; assert_contains "unknown arg msg" "$TL_ERR" "Unknown argument: --nope"; assert_contains "usage on stderr" "$TL_ERR" "Usage:"

vrun --version v1.0.0 --host bogus
assert_eq "unknown host is a usage error" 2 "$TL_STATUS"
assert_contains "unknown host message" "$TL_ERR" "Unknown host: bogus"
assert_contains "unknown host shows usage" "$TL_ERR" "Usage:"
assert_eq "unknown host runs nothing" "" "$(cat "$LOG")"

# --- version resolution (no tags yet) -----------------------------------------------------------------------------------
git -C "$REL" add -A >/dev/null; git -C "$REL" commit -qm stubs
vrun
assert_eq "no version and no tag -> 1" 1 "$TL_STATUS"; assert_contains "no version msg" "$TL_ERR" "could not resolve release version"

git -C "$REL" tag v1.0.0
# --- happy path, version from git describe ---------------------------------------------------------------
# Stub host CLIs so the CLI-presence gate passes hermetically.
tl_stub claude 'exit 0'; tl_stub codex 'exit 0'; hash -r
vrun SB_POST_RELEASE_ISOLATED_ROOT="$TL_TMP/isolated-happy"
assert_eq "all hosts pass" 0 "$TL_STATUS"
assert_contains "isolated root pinned by caller is announced" "$TL_OUT" "SB_POST_RELEASE_ISOLATED_ROOT=$TL_TMP/isolated-happy"
LAST_ISOLATED_ROOT="$TL_TMP/isolated-happy"
assert_contains "version from git describe" "$TL_OUT" "Post-release host verify: 2 passed, 0 failed (version v1.0.0)"
assert_contains "claude result line" "$TL_OUT" "host=claude uninstall=PASS install=PASS diag=PASS rc=PASS result=PASS"
assert_contains "section header" "$TL_OUT" "[post-release-verify] === codex (v1.0.0) ==="
calls="$(cat "$LOG")"
assert_match "claude installs from a checkout of the tag" "$TAG_TREE_RE" "$(install_src claude)"
assert_contains "codex purges legacy skills" "$calls" "install codex args=[--purge-legacy-skills]"
assert_contains "claude purges legacy plugins" "$calls" "install claude args=[--purge-legacy-plugins]"
assert_contains "diag claude" "$calls" "diag rt=claude smoke=1"
assert_contains "diag codex" "$calls" "diag rt=codex smoke=1"
assert_contains "diagnostics run from the tag checkout" "$calls" "diag rt=codex smoke=1 from=$(install_src codex)"
assert_contains "rc fresh cell per host, from the tag checkout" "$calls" "rc --host codex --mode fresh from=$(install_src codex)"
for h in codex claude; do
  assert_eq "$h marker status" pass "$(mfield "$h" status)"
  assert_eq "$h marker version" v1.0.0 "$(mfield "$h" version)"
  assert_eq "$h marker detail" fresh-smoke "$(mfield "$h" detail)"
  assert_eq "$h marker host" "$h" "$(mfield "$h" host)"
  assert_eq "$h marker records the tagged commit" "$(git -C "$REL" rev-parse 'v1.0.0^{commit}')" "$(mfield "$h" commit)"
  assert_match "$h marker timestamp" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$(mfield "$h" timestamp)"
done
assert_contains "isolated root announced" "$TL_OUT" "SB_POST_RELEASE_ISOLATED_ROOT="
assert_contains "installs ran under isolated HOME (not operator HOME)" "$calls" "home=$LAST_ISOLATED_ROOT"
assert_not_contains "no install ran with operator HOME" "$calls" "home=$HOME args"
assert_eq "tag checkout removed on exit" "" "$(ls -A "$TL_TMP/tmpdir")"
vrun --host codex
assert_eq "unpinned run passes" 0 "$TL_STATUS"
CREATED_ROOT="$(sed -n 's/^SB_POST_RELEASE_ISOLATED_ROOT=//p' <<<"$TL_OUT" | head -n 1)"
assert_eq "script-created isolated root removed on exit" "absent" "$([[ -e "$CREATED_ROOT" ]] && echo present || echo absent)"
LAST_ISOLATED_ROOT="$TL_TMP/isolated-happy"
# A caller-pinned root is kept so markers stay inspectable after the run.
PINNED_ROOT="$TL_TMP/pinned-isolated"
vrun SB_POST_RELEASE_ISOLATED_ROOT="$PINNED_ROOT" --host codex
assert_eq "pinned isolated root run passes" 0 "$TL_STATUS"
assert_eq "pinned isolated root kept" "present" "$([[ -d "$PINNED_ROOT" ]] && echo present || echo absent)"
assert_eq "pinned root marker readable" pass "$(sed -n 's/^status=//p' "$PINNED_ROOT/.codex/.silver-bullet/post-release-verify/codex" 2>/dev/null || true)"
LAST_ISOLATED_ROOT="$PINNED_ROOT"

# --- options -----------------------------------------------------------------------------------------------------------------------
vrun --version v1.0.0 --host claude --public-release
assert_contains "host filter totals" "$TL_OUT" "1 passed, 0 failed"
assert_contains "public-release forwarded (claude)" "$(cat "$LOG")" "install claude args=[--purge-legacy-plugins --public-release]"
assert_not_contains "host filter skips others" "$(cat "$LOG")" "install codex"
vrun --host codex --public-release
assert_contains "public-release forwarded (codex)" "$(cat "$LOG")" "install codex args=[--purge-legacy-skills --public-release]"
vrun SB_POST_RELEASE_VERSION=v1.0.0 --host codex
assert_contains "version from env" "$TL_OUT" "(version v1.0.0)"
# --skip-smoke is a skipped mandatory stage: it FAILS in release scope (inverted expectation)
vrun_pin "$TL_TMP/isolated-skip" --host codex --skip-smoke
assert_eq "skip-smoke fails in release scope" 1 "$TL_STATUS"
assert_contains "skip-smoke FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (mandatory smoke skipped)"
assert_not_contains "skip-smoke never reports PASS" "$TL_OUT" "result=PASS"
assert_eq "skip-smoke marker status is fail" fail "$(mfield codex status)"
assert_eq "skip-smoke marker detail" install-or-diagnostics-skipped "$(mfield codex detail)"
assert_not_contains "skip-smoke runs no rc matrix" "$(cat "$LOG")" "rc --host"
# diagnostics-only mode may skip, but can never satisfy release acceptance
vrun_pin "$TL_TMP/isolated-diagskip" SB_DIAGNOSTICS_ONLY=1 --host codex --skip-smoke
assert_eq "diagnostics-only skip-smoke exits 0" 0 "$TL_STATUS"
assert_contains "diagnostics-only skip reported" "$TL_OUT" "SKIP: post-release-verify codex (mandatory smoke skipped)"
assert_eq "diagnostics-only marker status is diagnostics-only" diagnostics-only "$(mfield codex status)"
assert_not_contains "diagnostics-only marker never passes" "$(marker codex)" "status=pass"
assert_contains "diagnostics-only totals never claim passed" "$TL_OUT" "0 passed, 0 failed"

# --- failures: install, diagnostics, rc, uninstall — all fail, none print green diagnostics after ---
vrun_pin "$TL_TMP/isolated-uninstall" UNINSTALL_FAIL=claude
assert_eq "uninstall failure -> 1" 1 "$TL_STATUS"
assert_contains "uninstall failure line" "$TL_OUT" "host=claude uninstall=FAIL install=FAIL diag=SKIP rc=SKIP result=FAIL"
assert_eq "uninstall failure marker" fail "$(mfield claude status)"
assert_eq "uninstall failure detail" uninstall "$(mfield claude detail)"
assert_not_contains "no install after uninstall failure" "$(grep '^install claude' "$LOG" || true)" "install claude"
assert_contains "totals with failure" "$TL_OUT" "1 passed, 1 failed"
vrun_pin "$TL_TMP/isolated-diag" DIAG_FAIL=codex --host codex
assert_eq "diag failure -> 1" 1 "$TL_STATUS"
assert_contains "diag failure line" "$TL_OUT" "host=codex uninstall=PASS install=FAIL diag=FAIL rc=SKIP result=FAIL"
assert_not_contains "no green diagnostics line after diag failure" "$TL_OUT" "diagnostics: PASS"
assert_eq "diag failure detail" install-or-diagnostics "$(mfield codex detail)"
# A failing install FAILS even when diagnostics would pass (inverted expectation)
vrun_pin "$TL_TMP/isolated-installfail" INSTALL_FAIL=claude --host claude
assert_eq "install failure fails the host" 1 "$TL_STATUS"
assert_contains "install failure FAIL line" "$TL_OUT" "host=claude uninstall=PASS install=FAIL diag=SKIP rc=SKIP result=FAIL"
assert_not_contains "install failure never warns-and-passes" "$TL_OUT" "WARN: install script exited"
assert_not_contains "no green diagnostics after install failure" "$TL_OUT" "diagnostics: PASS"
assert_eq "install failure marker" fail "$(mfield claude status)"
vrun_pin "$TL_TMP/isolated-rcfail" RC_FAIL=claude --host claude
assert_eq "rc failure -> 1" 1 "$TL_STATUS"
assert_contains "rc failure line" "$TL_OUT" "host=claude uninstall=PASS install=PASS diag=PASS rc=FAIL result=FAIL"
assert_eq "rc failure marker" fail "$(mfield claude status)"
assert_eq "rc failure detail" rc-fresh "$(mfield claude detail)"
# wrong installed version, stale cache, clobbered settings all fail
vrun_pin "$TL_TMP/isolated-wrongver" STUB_WRONG_VERSION=9.9.9 --host codex
assert_eq "wrong installed version fails" 1 "$TL_STATUS"
assert_contains "version mismatch FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (installed payload is stale"
vrun_pin "$TL_TMP/isolated-stale" STUB_STALE_BEFORE_INSTALL=0.1.0 STUB_PAYLOAD_MODE=bare --host codex
assert_eq "stale cache fails" 1 "$TL_STATUS"
assert_contains "stale cache FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (installed payload is stale"
vrun_pin "$TL_TMP/isolated-clobber" STUB_CLOBBER_CONFIG=1 --host codex
assert_eq "clobbered settings fail" 1 "$TL_STATUS"
assert_contains "settings FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (settings not preserved)"

# an install that writes no payload at all fails as a stale/missing payload
vrun_pin "$TL_TMP/isolated-nopayload" STUB_SKIP_INSTALL_WRITE_ON_CALL=1 --host codex
assert_eq "install writing no payload fails" 1 "$TL_STATUS"
assert_contains "no-payload FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (installed payload is stale)"
assert_eq "no-payload marker detail" stale-payload "$(mfield codex detail)"
assert_not_contains "no green diagnostics after no-payload install" "$TL_OUT" "diagnostics: PASS"
# a fully passing diagnostics-only run still never writes a pass marker
vrun_pin "$TL_TMP/isolated-diagpass" SB_DIAGNOSTICS_ONLY=1 --host codex
assert_eq "diagnostics-only happy path exits 0" 0 "$TL_STATUS"
assert_eq "diagnostics-only happy marker is not pass" diagnostics-only "$(mfield codex status)"
assert_not_contains "diagnostics-only happy marker never reads pass" "$(marker codex)" "status=pass"

# settings preservation: a user setting seeded before install survives
vrun --host codex
assert_eq "settings-preserving install passes" 0 "$TL_STATUS"
assert_contains "settings preserved reported" "$TL_OUT" "settings: PASS"

# a payload that vanishes before verification fails as stale
vrun_pin "$TL_TMP/isolated-vanish" STUB_REMOVE_PAYLOAD_ON_CALL=1 --host codex
assert_eq "vanishing payload fails" 1 "$TL_STATUS"
assert_contains "vanishing payload FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (installed payload is stale)"
# a payload at the prior path fails the distinct-path guard
mkdir -p "$TL_TMP/isolated-samepath/codex/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.9.0/scripts" "$TL_TMP/isolated-samepath/codex/.codex/plugins"
printf '#!/usr/bin/env bash\necho prior\n' >"$TL_TMP/isolated-samepath/codex/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.9.0/scripts/silver-bullet"; chmod +x "$TL_TMP/isolated-samepath/codex/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.9.0/scripts/silver-bullet"
ln -s 0.9.0 "$TL_TMP/isolated-samepath/codex/.codex/plugins/cache/alo-labs-codex/silver-bullet/current"
jq -n --arg p "$TL_TMP/isolated-samepath/codex/.codex/plugins/cache/alo-labs-codex/silver-bullet/current" '{version:2,plugins:{"silver-bullet@alo-labs-codex":[{version:"0.9.0",installPath:$p}]}}' >"$TL_TMP/isolated-samepath/codex/.codex/plugins/installed_plugins.json"
vrun_pin "$TL_TMP/isolated-samepath" STUB_SAME_PATH_AS_PRIOR=1 --host codex
assert_eq "same-path payload fails" 1 "$TL_STATUS"
assert_contains "same-path FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (installed payload is non-distinct (expected 1.0.0, got 1.0.0))"
# an absolute-path CODEX_BIN that is missing fails the CLI gate
vrun_pin "$TL_TMP/isolated-abscli" CODEX_BIN="$TL_TMP/nope-codex-bin" --host codex
assert_eq "absolute-path missing codex fails" 1 "$TL_STATUS"
assert_contains "absolute-path FAIL line" "$TL_OUT" "FAIL: post-release-verify codex (host CLI unavailable: codex)"

# --- absent host CLI: fails in release scope, unavailable only in diagnostics-only ---
rm -f "$TL_BIN/claude" "$TL_BIN/codex"; hash -r
vrun_pin "$TL_TMP/isolated-nocli" PATH="$(tl_path_without claude)" --host claude
assert_eq "absent claude CLI fails release verification" 1 "$TL_STATUS"
assert_contains "absent claude FAIL line" "$TL_OUT" "FAIL: post-release-verify claude (host CLI unavailable: claude)"
assert_eq "absent claude installs nothing" "" "$(grep '^install claude' "$LOG" || true)"
vrun_pin "$TL_TMP/isolated-diagnocli" PATH="$(tl_path_without codex claude)" SB_DIAGNOSTICS_ONLY=1 --host codex
assert_eq "diagnostics-only absent codex exits 0" 0 "$TL_STATUS"
assert_contains "diagnostics-only unavailable reported" "$TL_OUT" "SKIP: post-release-verify codex (host CLI unavailable: codex)"
assert_eq "diagnostics-only unavailable marker" diagnostics-only "$(mfield codex status)"
tl_stub claude 'exit 0'; tl_stub codex 'exit 0'; hash -r

# --- operator HOME is byte-identical after a full run (isolated homes only) ---
OP="$TL_TMP/operator-home"; mkdir -p "$OP/.codex" "$OP/.claude"
printf '[model]\nname = "operator-keep"\n' >"$OP/.codex/config.toml"
printf '{"theme":"operator-keep"}\n' >"$OP/.claude/settings.json"
printf 'sentinel\n' >"$OP/sentinel.txt"
OP_BEFORE="$(cd "$OP" && find . -type f -exec sh -c 'for f; do printf "%s " "$f"; cat "$f"; shasum -a 256 "$f"; done' _ {} + | sort)"
vrun HOME="$OP" CODEX_HOME_ROOT="$OP" CLAUDE_HOME="$OP/.claude" CLAUDE_CONFIG_DIR="$OP/.claude" CODEX_HOME="$OP/.codex" SB_RUNTIME_STATE_DIR="$OP/.claude/.silver-bullet" --host codex
assert_eq "operator-HOME run exits 0" 0 "$TL_STATUS"
OP_AFTER="$(cd "$OP" && find . -type f -exec sh -c 'for f; do printf "%s " "$f"; cat "$f"; shasum -a 256 "$f"; done' _ {} + | sort)"
assert_eq "operator HOME byte-identical afterwards" "$OP_BEFORE" "$OP_AFTER"

# The tag that is verified lacks an installer: reported and FAILS (not tolerated)
git -C "$REL" rm -q scripts/install-claude.sh
git -C "$REL" commit -qm "drop the claude installer"
git -C "$REL" tag v1.0.1
vrun --version v1.0.1 --host claude
assert_eq "missing installer fails" 1 "$TL_STATUS"
assert_contains "missing install script reported" "$TL_ERR" "ERROR: missing "
assert_contains "missing install script named" "$TL_ERR" "/silver-bullet/scripts/install-claude.sh"
assert_contains "missing installer FAIL line" "$TL_OUT" "host=claude uninstall=PASS install=FAIL diag=SKIP rc=SKIP result=FAIL"
git -C "$REL" revert --no-edit HEAD >/dev/null

# --- install source: always the tag, never the working tree (R13-06) ------------------------------------------------------------------
echo '{"version":"1.1.0"}' >"$REL/package.json"
echo "unreleased change" >"$REL/code.txt"
git -C "$REL" commit -qam "post-release work, package.json still says 1.1.0"
echo "uncommitted edit" >"$REL/code.txt"

vrun --version v1.0.0 --host codex
assert_eq "older tag verified" 0 "$TL_STATUS"
assert_match "older tag: installed from a checkout of the tag" "$TAG_TREE_RE" "$(install_src codex)"
assert_contains "older tag: the tag's code is installed" "$(cat "$LOG")" "code=released"

vrun --version v1.1.0 --host codex
assert_eq "untagged version refused" 1 "$TL_STATUS"
assert_contains "untagged version explained" "$TL_ERR" "release tag v1.1.0 not found in $REL"
assert_eq "untagged version installs nothing" "" "$(grep '^install' "$LOG" || true)"
vrun --version 1.1.0 --host codex
assert_eq "bare untagged version refused" 1 "$TL_STATUS"

git -C "$REL" tag v1.1.0
vrun_pin "$TL_TMP/isolated-head" --version 1.1.0 --host claude
assert_eq "tag at HEAD verified" 0 "$TL_STATUS"
assert_match "tag at HEAD: installed from a checkout of the tag" "$TAG_TREE_RE" "$(install_src claude)"
assert_contains "tag at HEAD: committed tag content, not the uncommitted edit" "$(cat "$LOG")" "code=unreleased change"
assert_not_contains "uncommitted edit never installed" "$(cat "$LOG")" "uncommitted edit"
assert_eq "bare version recorded as the tag" v1.1.0 "$(mfield claude version)"
assert_eq "working tree left as it was" "uncommitted edit" "$(<"$REL/code.txt")"

vrun --version v9.9.9 --host claude
assert_eq "unknown tag refused" 1 "$TL_STATUS"
assert_contains "unknown tag explained" "$TL_ERR" "release tag v9.9.9 not found"
assert_eq "unknown tag installs nothing" "" "$(grep '^install' "$LOG" || true)"

REAL_GIT="$(command -v git)"
tl_stub git "if [[ \" \$* \" == *' clone '* ]]; then echo 'clone refused' >&2; exit 1; fi; exec '$REAL_GIT' \"\$@\""
hash -r
vrun --version v1.0.0 --host codex
assert_eq "failed tag checkout -> non-zero" nonzero "$([[ $TL_STATUS -ne 0 ]] && echo nonzero || echo zero)"
assert_eq "failed tag checkout installs nothing" "" "$(grep '^install' "$LOG" || true)"
assert_eq "failed tag checkout leaves no temporary directory" "" "$(ls -A "$TL_TMP/tmpdir")"
rm -f "$TL_BIN/git"; hash -r

# runtime-paths library absent from the checkout: still runs
mv "$REL/hooks/lib/runtime-paths.sh" "$TL_TMP/rp.hold"
vrun --version v1.1.0 --host claude --skip-smoke
# --skip-smoke now fails in release scope, but the run itself must work without runtime-paths
assert_contains "works without runtime-paths (mandatory-smoke failure is the reported failure)" "$TL_OUT" "FAIL: post-release-verify claude (mandatory smoke skipped)"
mv "$TL_TMP/rp.hold" "$REL/hooks/lib/runtime-paths.sh"

# --- post-release-refresh delegates and propagates failure ---
printf '#!/usr/bin/env bash\necho "refresh-verify $*"; exit 3\n' >"$TL_TMP/verify-stub.sh"; chmod +x "$TL_TMP/verify-stub.sh"
tl_run env SB_POST_RELEASE_VERIFY_SCRIPT="$TL_TMP/verify-stub.sh" bash "$R/scripts/post-release-refresh.sh" --version v1.0.0
assert_eq "refresh propagates verify failure" 3 "$TL_STATUS"
assert_contains "refresh delegates" "$TL_OUT" "[post-release-refresh] Delegating to post-release-host-verify.sh"

tl_results
