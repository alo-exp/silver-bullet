#!/usr/bin/env bash
# scripts/site-preview.sh against a stub site kit and a stub curl (no build, no network).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

S="$TL_REPO_ROOT/scripts/site-preview.sh"
SITE="$TL_TMP/site"
HEALTH="$TL_TMP/health"
CALLS="$TL_TMP/kit-calls.log"
SERVERS="$TL_TMP/servers.log"
NOT_READY="$TL_TMP/not-ready"
mkdir -p "$SITE"
export SB_SITE_PREVIEW_DIR="$SITE" SB_SITE_PREVIEW_PORT=8799 HEALTH CALLS SERVERS NOT_READY

# A killed process can linger as a zombie where nothing reaps orphans (some containers); it counts as ended.
alive() { [[ -n "$1" && -n "$(ps -o stat= -p "$1" 2>/dev/null | grep -v '^Z' || true)" ]]; }
server() { tail -n 1 "$SERVERS" 2>/dev/null || true; }

# curl answers 200 while the newest stub server process is alive and ready, or when the health file
# says another server already holds the port; otherwise 000.
tl_stub curl "$(declare -f alive)
[[ \"\$(cat \"\$HEALTH\" 2>/dev/null)\" == 200 ]] && { printf 200; exit 0; }
p=\"\$(tail -n 1 \"\$SERVERS\" 2>/dev/null)\"
if [[ ! -f \"\$NOT_READY\" ]] && alive \"\$p\"; then printf 200; else printf 000; fi"

# The stub kit records each launch and its own pid, then serves (sleeps) as that same process.
install_kit() {
  mkdir -p "$SITE/node_modules/.bin"
  cat >"$SITE/node_modules/.bin/alo-site" <<'EOS'
#!/usr/bin/env bash
echo "cwd=$PWD args=$* site_url=${SITE_URL-unset}" >>"$CALLS"
case "${STUB_MODE:-}" in
  die) echo "build failed: boom"; exit 1 ;;
  hang) : >"$NOT_READY" ;;
  stubborn) trap '' TERM ;;
  *) rm -f "$NOT_READY" ;;
esac
echo "$$" >>"$SERVERS"
exec sleep 30
EOS
  chmod +x "$SITE/node_modules/.bin/alo-site"
}

kill_preview() {
  local pid
  while read -r pid; do kill "$pid" 2>/dev/null || true; done <"$SERVERS" 2>/dev/null || true
  rm -f "$SITE/.preview-server.pid"
}
trap 'kill_preview; tl_cleanup' EXIT

# --- usage ---------------------------------------------------------------------
tl_run bash "$S"
assert_eq "no command -> 2" 2 "$TL_STATUS"
assert_contains "usage names the commands" "$TL_ERR" "start|stop|status|restart"
tl_run bash "$S" serve
assert_eq "unknown command -> 2" 2 "$TL_STATUS"

# --- status ----------------------------------------------------------------------
rm -f "$HEALTH"
tl_run bash "$S" status
assert_eq "status: not serving -> 1" 1 "$TL_STATUS"
assert_contains "status: not serving message" "$TL_OUT" "not serving at http://127.0.0.1:8799/"
printf 200 >"$HEALTH"
tl_run bash "$S" status
assert_eq "status: serving -> 0" 0 "$TL_STATUS"
assert_contains "status: serving message" "$TL_OUT" "serving at http://127.0.0.1:8799/"

# --- start -----------------------------------------------------------------------
tl_run bash "$S" start
assert_eq "start: already healthy -> 0" 0 "$TL_STATUS"
assert_contains "start: already serving" "$TL_OUT" "already serving"
assert_file_absent "start: nothing launched when healthy" "$CALLS"

rm -f "$HEALTH"
tl_run bash "$S" start
assert_eq "start: kit missing -> 1" 1 "$TL_STATUS"
assert_contains "start: kit missing names the fix" "$TL_ERR" "npm --prefix \"$SITE\" ci"

install_kit
tl_run env STUB_MODE=ok SITE_URL=https://example.invalid/sub bash "$S" start
assert_eq "start: launches and waits for health -> 0" 0 "$TL_STATUS"
assert_contains "start: serving line" "$TL_OUT" "Site preview serving at http://127.0.0.1:8799/"
# A SITE_URL from the shell would move the preview under a sub-path, where the health check gets 404.
assert_eq "start: kit runs preview on the port from the site folder, at the site's own root" "cwd=$SITE args=preview --port 8799 site_url=unset" "$(cat "$CALLS")"
assert_file_exists "start: pid recorded" "$SITE/.preview-server.pid"
pid="$(cat "$SITE/.preview-server.pid")"
assert_eq "start: the recorded pid is the server itself" "$(server)" "$pid"
if alive "$pid"; then tl_pass "start: server left running"; else tl_fail "start: server left running"; fi

# --- stop ------------------------------------------------------------------------
t0=$SECONDS
tl_run bash "$S" stop
assert_eq "stop: running -> 0" 0 "$TL_STATUS"
if ((SECONDS - t0 <= 3)); then tl_pass "stop: the server ends on TERM, without the KILL fallback"; else tl_fail "stop: the server ends on TERM, without the KILL fallback ($((SECONDS - t0))s)"; fi
assert_contains "stop: names the pid" "$TL_OUT" "stopped (pid $pid)"
assert_file_absent "stop: pid file removed" "$SITE/.preview-server.pid"
if alive "$pid"; then tl_fail "stop: server process ended"; else tl_pass "stop: server process ended"; fi
tl_run bash "$S" status
assert_eq "stop: nothing serves the port afterwards" 1 "$TL_STATUS"
tl_run bash "$S" stop
assert_contains "stop: nothing running" "$TL_OUT" "is not running"
printf '%s\n' "$pid" >"$SITE/.preview-server.pid"
tl_run bash "$S" stop
assert_contains "stop: a pid file naming an ended process is not a server" "$TL_OUT" "is not running"
printf 'not-a-pid\n' >"$SITE/.preview-server.pid"
tl_run bash "$S" stop
assert_contains "stop: a garbage pid file is not a server" "$TL_OUT" "is not running"
assert_file_absent "stop: garbage pid file removed" "$SITE/.preview-server.pid"

# --- a server that ignores TERM is killed after the grace period ---------------------
rm -f "$HEALTH"
tl_run env STUB_MODE=stubborn bash "$S" start
assert_eq "start: a server that ignores TERM starts" 0 "$TL_STATUS"
stubborn="$(server)"
t0=$SECONDS
tl_run bash "$S" stop
assert_contains "stop: a server that ignores TERM is reported stopped" "$TL_OUT" "stopped (pid $stubborn)"
if alive "$stubborn"; then tl_fail "stop: a server that ignores TERM ends by KILL"; else tl_pass "stop: a server that ignores TERM ends by KILL"; fi
if ((SECONDS - t0 >= 4)); then tl_pass "stop: KILL comes only after the TERM grace period"; else tl_fail "stop: KILL comes only after the TERM grace period ($((SECONDS - t0))s)"; fi

# --- start failures ----------------------------------------------------------------
rm -f "$HEALTH"
t0=$SECONDS
tl_run env STUB_MODE=die SB_SITE_PREVIEW_WAIT=60 bash "$S" start
assert_eq "start: server exits -> 1" 1 "$TL_STATUS"
if ((SECONDS - t0 <= 10)); then tl_pass "start: an exited server fails at once, not after the wait"; else tl_fail "start: an exited server fails at once, not after the wait ($((SECONDS - t0))s)"; fi
assert_contains "start: failure explains" "$TL_ERR" "did not start on http://127.0.0.1:8799/"
assert_contains "start: failure shows the log" "$TL_ERR" "build failed: boom"

tl_run env STUB_MODE=hang SB_SITE_PREVIEW_WAIT=1 bash "$S" start
assert_eq "start: never healthy within the wait -> 1" 1 "$TL_STATUS"
assert_contains "start: timeout explains" "$TL_ERR" "did not start"
hung="$(server)"
if alive "$hung"; then tl_fail "start: a server that never answered is stopped"; else tl_pass "start: a server that never answered is stopped"; fi
assert_file_absent "start: no pid file left after a failed start" "$SITE/.preview-server.pid"
kill_preview

# --- restart -----------------------------------------------------------------------
rm -f "$HEALTH"
tl_run env STUB_MODE=ok bash "$S" restart
assert_eq "restart -> 0" 0 "$TL_STATUS"
assert_contains "restart: stops first" "$TL_OUT" "is not running"
assert_contains "restart: then serves" "$TL_OUT" "Site preview serving at"
first="$(server)"
tl_run env STUB_MODE=ok bash "$S" restart
assert_eq "restart of a running server -> 0" 0 "$TL_STATUS"
second="$(server)"
assert_contains "restart: stops the running server" "$TL_OUT" "stopped (pid $first)"
assert_contains "restart: serves a fresh build" "$TL_OUT" "Site preview serving at"
if [[ "$second" != "$first" ]] && alive "$second" && ! alive "$first"; then
  tl_pass "restart: the old server ended and a new one serves"
else
  tl_fail "restart: the old server ended and a new one serves (first=$first second=$second)"
fi
kill_preview

tl_results
