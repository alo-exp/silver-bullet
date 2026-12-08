#!/usr/bin/env bash
# Local preview of the website for the site-session hooks (site_profile.preview_script in .silver-bullet.json).
# Builds site/ with the Ālo Labs site kit and serves it in the background on 127.0.0.1, at the port the
# site-preview preflight hook checks.
#
# Usage: bash scripts/site-preview.sh start|stop|status|restart
#   SB_SITE_PREVIEW_PORT  port to serve on (default 8765, the profile's preview_port)
#   SB_SITE_PREVIEW_DIR   site folder (default <repo>/site)
#   SB_SITE_PREVIEW_WAIT  seconds to wait for the first build to answer (default 90)
# The kit builds the site once when the server starts: run `restart` to see later edits.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SITE_DIR="${SB_SITE_PREVIEW_DIR:-$REPO_ROOT/site}"
PORT="${SB_SITE_PREVIEW_PORT:-8765}"
WAIT="${SB_SITE_PREVIEW_WAIT:-90}"
PID_FILE="$SITE_DIR/.preview-server.pid"
LOG_FILE="$SITE_DIR/.preview-server.log"
URL="http://127.0.0.1:${PORT}/"

healthy() {
  [[ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "$URL" 2>/dev/null)" == "200" ]]
}

# A process that has exited but was never reaped (a zombie) counts as ended.
alive() {
  [[ -n "$(ps -o stat= -p "$1" 2>/dev/null | grep -v '^Z' || true)" ]]
}

running_pid() {
  local pid
  [[ -f "$PID_FILE" ]] || return 1
  pid="$(cat "$PID_FILE")"
  [[ "$pid" =~ ^[0-9]+$ ]] && alive "$pid" || return 1
  printf '%s\n' "$pid"
}

# Signals the server and any children it started. A process already gone is not an error, so the
# status is always 0 and callers test it, which keeps a failed pkill or kill clear of errexit.
signal_server() {
  pkill "-$1" -P "$2" 2>/dev/null
  kill "-$1" "$2" 2>/dev/null
  return 0
}

# Ends the server: TERM first, KILL after five seconds.
end_server() {
  local pid="$1" tries=0
  if signal_server TERM "$pid"; then
    while alive "$pid" && ((tries < 50)); do
      sleep 0.1
      tries=$((tries + 1))
    done
  fi
  if alive "$pid" && signal_server KILL "$pid"; then
    echo "Site preview: pid $pid ignored TERM and was killed" >&2
  fi
}

start() {
  if healthy; then
    echo "Site preview already serving at $URL"
    return 0
  fi
  local bin="$SITE_DIR/node_modules/.bin/alo-site"
  if [[ ! -x "$bin" ]]; then
    echo "Site preview: the site kit is not installed. Run: npm --prefix \"$SITE_DIR\" ci" >&2
    return 1
  fi
  # The subshell execs the kit, so the recorded pid is the server process itself. SITE_URL is dropped so a
  # value meant for a deploy cannot move the preview under a sub-path the health check does not ask for.
  (cd "$SITE_DIR" && unset SITE_URL && exec nohup "$bin" preview --port "$PORT") >"$LOG_FILE" 2>&1 &
  printf '%s\n' "$!" >"$PID_FILE"
  local waited=0 pid
  until healthy; do
    if ((waited >= WAIT)) || ! running_pid >/dev/null; then
      echo "Site preview did not start on $URL. Last lines of $LOG_FILE:" >&2
      tail -n 20 "$LOG_FILE" >&2
      if pid="$(running_pid)"; then end_server "$pid"; fi
      rm -f "$PID_FILE"
      return 1
    fi
    sleep 1
    waited=$((waited + 1))
  done
  echo "Site preview serving at $URL (log: $LOG_FILE)"
}

stop() {
  local pid
  if pid="$(running_pid)"; then
    end_server "$pid"
    echo "Site preview stopped (pid $pid)"
  else
    echo "Site preview is not running"
  fi
  rm -f "$PID_FILE"
}

status() {
  if healthy; then
    echo "Site preview serving at $URL"
    return 0
  fi
  echo "Site preview is not serving at $URL"
  return 1
}

case "${1:-}" in
  start) start ;;
  stop) stop ;;
  status) status ;;
  restart) stop && start ;;
  *)
    echo "Usage: bash scripts/site-preview.sh start|stop|status|restart" >&2
    exit 2
    ;;
esac
