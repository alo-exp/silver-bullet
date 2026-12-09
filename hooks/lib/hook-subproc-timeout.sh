#!/usr/bin/env bash
# Portable subprocess timeout for Silver Bullet hook bridges (GNU timeout, python3, or direct).

# _sb_hooked_now_ms: wall-clock milliseconds from EPOCHREALTIME (bash 5); on older bash, whole
# seconds from SECONDS, with "s" appended so the caller allows for the coarser clock.
_sb_hooked_now_ms() {
  if [[ -n "${EPOCHREALTIME:-}" ]]; then
    local t="${EPOCHREALTIME/,/.}"
    local frac="${t#*.}000"
    printf '%s\n' "$(( ${t%%.*} * 1000 + 10#${frac:0:3} ))"
  else
    printf '%ss\n' "$(( SECONDS * 1000 ))"
  fi
}

# _sb_hooked_limit_reached started_ms timeout_seconds: the time since started_ms is at least the
# limit. With only whole seconds to go by, it errs late: it needs one more second, so an early
# TERM is never counted as reached (a reading in whole seconds can be up to one second off either
# way). A limit of 0 (no timer) or one that is not plain digits with an
# optional fraction (such as 1e-1, which timeout itself accepts) is never reached.
_sb_hooked_limit_reached() {
  local started="$1" limit="$2" now slack=0 limit_ms frac
  [[ "$limit" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  frac="${limit#*.}"
  [[ "$frac" != "$limit" ]] || frac=""
  frac="${frac}000"
  limit_ms=$(( 10#${limit%%.*} * 1000 + 10#${frac:0:3} ))
  # No timer only when every digit is 0; a positive limit under a millisecond counts as 1 ms.
  [[ -n "${limit//[0.]/}" ]] || return 1
  (( limit_ms > 0 )) || limit_ms=1
  now="$(_sb_hooked_now_ms)"
  if [[ "$started" == *s || "$now" == *s ]]; then
    slack=1000
  fi
  (( ${now%s} - ${started%s} >= limit_ms + slack ))
}

# sb_run_hooked_command timeout_seconds stdin_file stdout_file stderr_file command...
# Returns the command's exit status, 124 when the time ran out, or 128 + N when the
# command died from signal N (GNU timeout and the python3 fallback agree on this).
sb_run_hooked_command() {
  local timeout_seconds="$1"
  local stdin_file="$2"
  local stdout_file="$3"
  local stderr_file="$4"
  shift 4

  if command -v timeout >/dev/null 2>&1; then
    local started_ms rc=0
    started_ms="$(_sb_hooked_now_ms)"
    timeout --signal=TERM "${timeout_seconds}s" "$@" <"$stdin_file" >"$stdout_file" 2>"$stderr_file" || rc=$?
    # On the ubuntu-26.04 CI image (uutils timeout) an expired limit has been seen to come back
    # as 143 instead of 124, from a TERM whose origin is not known. A 143 once the limit has
    # passed is reported as the timeout; that also relabels an outside TERM that lands after
    # the limit, which only changes the message, since both fail closed. A 143 before the
    # limit stays a signal.
    if [[ "$rc" -eq 143 ]] && _sb_hooked_limit_reached "$started_ms" "$timeout_seconds"; then
      rc=124
    fi
    return "$rc"
  fi

  if command -v python3 >/dev/null 2>&1; then
    python3 - "$timeout_seconds" "$stdin_file" "$stdout_file" "$stderr_file" "$@" <<'PY'
import os
import signal
import subprocess
import sys

def main() -> None:
    timeout_sec = float(sys.argv[1])
    stdin_path = sys.argv[2]
    stdout_path = sys.argv[3]
    stderr_path = sys.argv[4]
    cmd = sys.argv[5:]
    if not cmd:
        sys.exit(2)

    try:
        with (
            open(stdin_path, "rb") as stdin_f,
            open(stdout_path, "wb") as stdout_f,
            open(stderr_path, "wb") as stderr_f,
        ):
            proc = subprocess.Popen(
                cmd,
                stdin=stdin_f,
                stdout=stdout_f,
                stderr=stderr_f,
                start_new_session=True,
            )
    except FileNotFoundError:
        sys.exit(127)

    try:
        rc = proc.wait(timeout=timeout_sec)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait()
        sys.exit(124)

    if rc < 0:
        # Killed by a signal: report it the way a shell does (128 + signal).
        rc = 128 - rc
    sys.exit(rc)


if __name__ == "__main__":
    main()
PY
    return $?
  fi

  "$@" <"$stdin_file" >"$stdout_file" 2>"$stderr_file"
}
