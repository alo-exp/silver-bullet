#!/usr/bin/env bash
# tests/lib/static-http-server.py: the local web server the site tests serve fixtures from.
# It must be listening within seconds even where reverse DNS hangs (the GitHub macOS runner:
# the stdlib `python3 -m http.server` resolves its own name with getfqdn() before it listens),
# and it reports its port only once it is listening, so callers need no port race or poll.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

SERVER="${SB_TEST_STATIC_HTTP_SERVER:-$TL_REPO_ROOT/tests/lib/static-http-server.py}"

mkdir -p "$TL_TMP/www" "$TL_TMP/slowdns"
printf '<html>fixture page</html>' >"$TL_TMP/www/index.html"
# Every name lookup hangs for a minute, as reverse DNS does on the affected runners.
cat >"$TL_TMP/slowdns/sitecustomize.py" <<'PY'
import socket, time
def _hang(*_a, **_k):
    time.sleep(60)
    raise OSError("reverse DNS timed out")
socket.getfqdn = _hang
socket.gethostbyaddr = _hang
PY

source "$TL_REPO_ROOT/tests/lib/static-http-helpers.sh"
trap 'kill "${STATIC_HTTP_PID:-}" 2>/dev/null || true; tl_cleanup' EXIT

st=0
SECONDS=0
PYTHONPATH="$TL_TMP/slowdns" STATIC_HTTP_WAIT_SEC=5 start_static_http_server "$TL_TMP/www" "$TL_TMP" 2>"$TL_TMP/helper.err" || st=$?
assert_eq "the server reports its port within 5s while reverse DNS hangs" 0 "$st"
assert_match "the wait ended as soon as the server listened" '^[0-4]$' "$SECONDS"
PORT="${STATIC_HTTP_PORT:-}"
assert_match "the reported port is a number" '^[0-9]+$' "$PORT"

body="$(curl -fsS --max-time 5 "http://127.0.0.1:${PORT:-1}/" 2>/dev/null || true)"
assert_eq "the reported port serves the directory at once" "<html>fixture page</html>" "$body"

missing="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${PORT:-1}/nope.html" 2>/dev/null || true)"
assert_eq "a missing file is a 404" "404" "$missing"

kill "$STATIC_HTTP_PID" 2>/dev/null || true
wait "$STATIC_HTTP_PID" 2>/dev/null || true

st=0
python3 -B "$SERVER" --directory "$TL_TMP/absent" --port-file "$TL_TMP/p2" 2>"$TL_TMP/err2" || st=$?
assert_eq "a missing directory is a usage error" 2 "$st"
assert_file_absent "no port is reported for a server that never started" "$TL_TMP/p2"


# A server that never comes up: the helper fails fast and shows the server's own error.
st=0
start_static_http_server "$TL_TMP/absent" "$TL_TMP" 2>"$TL_TMP/helper2.err" || st=$?
assert_eq "the helper fails when the server never listens" 1 "$st"
assert_contains "the helper shows why the server failed" "$(cat "$TL_TMP/helper2.err")" "not a directory"

tl_results
