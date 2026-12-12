#!/usr/bin/env bash
# Start tests/lib/static-http-server.py in the background and wait until it is listening.
#
#   start_static_http_server DIR WORKDIR
#
# Sets STATIC_HTTP_PID and STATIC_HTTP_PORT and returns 0 once the server reports its port.
# The server's stderr goes to WORKDIR/static-http.err; when no port arrives within
# ${STATIC_HTTP_WAIT_SEC:-15} seconds, it prints that log on stderr and returns 1, so a CI
# failure shows why the server never came up. The caller kills STATIC_HTTP_PID when done.
# Callers may set SB_TEST_STATIC_HTTP_SERVER to run another server with the same interface.

start_static_http_server() {
  local dir="$1" work="$2"
  local server="${SB_TEST_STATIC_HTTP_SERVER:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/static-http-server.py}"
  local port_file="$work/static-http.port" err="$work/static-http.err" tries
  rm -f "$port_file"
  STATIC_HTTP_PORT=""
  python3 -B "$server" --directory "$dir" --port-file "$port_file" >/dev/null 2>"$err" &
  STATIC_HTTP_PID=$!
  tries=$(( ${STATIC_HTTP_WAIT_SEC:-15} * 10 ))
  while (( tries-- > 0 )); do
    if [[ -s "$port_file" ]]; then
      STATIC_HTTP_PORT="$(tr -dc '0-9' <"$port_file")"
      [[ -n "$STATIC_HTTP_PORT" ]] && return 0
    fi
    kill -0 "$STATIC_HTTP_PID" 2>/dev/null || break
    sleep 0.1
  done
  {
    echo "static-http-server did not report a port (pid $STATIC_HTTP_PID); its stderr:"
    sed 's/^/  | /' "$err" 2>/dev/null || true
  } >&2
  return 1
}
