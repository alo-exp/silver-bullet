#!/usr/bin/env bash
# Native Pi CLI adapter: shipped with the plugin (scripts/lib/agent-adapters) so /sb:agent-pi
# and the live tests share it. tests/live/agents/pi/agent.sh is a shim.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/pi-cli.sh
source "${SCRIPT_DIR}/../pi-cli.sh"

agent_name() {
  printf 'pi'
}

agent_cli_path() {
  local cli
  cli="$(resolve_native_pi_cli_path "${PI_BIN:-}" || true)"
  if [[ -z "$cli" ]]; then
    printf 'ERROR: Pi CLI not found on PATH\n' >&2
    return 1
  fi
  printf '%s\n' "$cli"
}

agent_preflight() {
  local cli
  cli="$(agent_cli_path)" || return 1
  if ! "$cli" --version >/dev/null 2>&1; then
    printf 'ERROR: Pi CLI not working at %s\n' "$cli" >&2
    return 1
  fi
}

agent_invoke() {
  local mode="$1"
  local prompt="$2"
  local cli work_dir provider model output log_file timeout tail_idle
  local -a args=()

  cli="$(agent_cli_path)" || return 1

  work_dir="${PI_WORK_DIR:-${WORK_DIR:-}}"
  [[ -n "$work_dir" ]] || { printf 'ERROR: PI_WORK_DIR or WORK_DIR required\n' >&2; return 1; }

  provider="${PI_PROVIDER:-}"
  model="${PI_MODEL:-}"
  timeout="${PI_RUN_TIMEOUT:-900}"
  tail_idle="${PI_RUN_TAIL_IDLE_TIMEOUT:-45}"
  log_file="${CLAUDE_INTERACTIVE_LOG_FILE:-${PI_RUN_LOG_FILE:-}}"

  local use_interactive=0
  if [[ "${PI_USE_INTERACTIVE:-0}" == "1" || "${SB_AGENT_RESOLVED_MODE:-}" == "interactive" ]]; then
    use_interactive=1
  fi

  # --provider / --model only when the caller set them; otherwise Pi uses its
  # own configured default.
  if [[ "$use_interactive" -eq 1 ]]; then
    args=()
  else
    args=(-p)
  fi
  [[ -n "$provider" ]] && args+=(--provider "$provider")
  [[ -n "$model" ]] && args+=(--model "$model")
  [[ "$use_interactive" -eq 1 ]] || args+=("$prompt")

  printf '{"type":"prompt.submitted","provider":"%s","model":"%s","work_dir":"%s"}\n' \
    "$provider" "$model" "$work_dir" >&2

  if [[ "$use_interactive" -eq 1 ]]; then
    local host_exec="${SB_ROOT:-${SCRIPT_DIR}/../../..}/scripts/lib/agent-host-exec.sh"
    if [[ -f "$host_exec" ]]; then
      # shellcheck source=scripts/lib/agent-host-exec.sh
      source "$host_exec"
      output="$(agent_host_run_pty "pi" "$work_dir" "$prompt" "$mode" "$timeout")"
      invoke_rc=$?
      if [[ -n "$log_file" && "${SB_AGENT_PI_DELEGATE:-}" != "1" ]]; then
        printf '%s' "$output" >"$log_file"
      fi
      printf '%s' "$output"
      if [[ "$invoke_rc" -ne 0 ]]; then
        printf 'ERROR: mode-unavailable\n' >&2
        if declare -f agent_mode_fail_unavailable >/dev/null 2>&1; then
          agent_mode_fail_unavailable "mode-unavailable"
        fi
        return 3
      fi
      return 0
    fi
  fi

  # Build the child environment as argv words for `env`: assignment words are
  # recognised before expansion, so ${provider:+PI_PROVIDER=...} would become the
  # command word when set ("PI_PROVIDER=...: command not found").
  local -a env_args=(
    "SB_ORCHESTRATOR_WORKER=${SB_ORCHESTRATOR_WORKER:-}"
    "SB_ORCHESTRATOR_PARENT=${SB_ORCHESTRATOR_PARENT:-}"
    "SB_AGENT_PI_DELEGATE=${SB_AGENT_PI_DELEGATE:-}"
  )
  [[ -n "$provider" ]] && env_args+=("PI_PROVIDER=$provider")
  [[ -n "$model" ]] && env_args+=("PI_MODEL=$model")

  output="$(
    cd "$work_dir" && \
      env "${env_args[@]}" \
      python3 - "$cli" "$timeout" "$tail_idle" ${args[@]+"${args[@]}"} <<'PY'
import os
import select
import subprocess
import sys
import time

cli = sys.argv[1]
timeout = int(sys.argv[2])
tail_idle = int(sys.argv[3])
args = [cli, *sys.argv[4:]]
child_env = os.environ.copy()

proc = subprocess.Popen(
    args,
    env=child_env,
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    cwd=os.getcwd(),
)
hard_deadline = time.monotonic() + timeout
stdout_parts = []
activity_at = None
fd = proc.stdout.fileno()

eof = False
while True:
    now = time.monotonic()
    if now >= hard_deadline:
        break
    if activity_at is not None and now - activity_at >= tail_idle:
        break
    ready, _, _ = select.select([fd], [], [], 0.2)
    if ready:
        data = os.read(fd, 65536)
        if not data:
            eof = True
            break
        chunk = data.decode(errors="replace")
        stdout_parts.append(chunk)
        if chunk.strip():
            activity_at = time.monotonic()
    elif proc.poll() is not None:
        # The CLI may have written its last chunk and exited while select() was timing out:
        # drain what is left in the pipe (non-blocking, to EOF) before leaving the loop.
        os.set_blocking(fd, False)
        while time.monotonic() < hard_deadline:
            try:
                data = os.read(fd, 65536)
            except BlockingIOError:
                break
            if not data:
                break
            stdout_parts.append(data.decode(errors="replace"))
        break

if eof and proc.poll() is None:
    # output closed: let the CLI finish, but never past the hard deadline
    try:
        proc.wait(timeout=max(0.1, hard_deadline - time.monotonic()))
    except subprocess.TimeoutExpired:
        pass
combined = "".join(stdout_parts)
if combined:
    sys.stdout.write(combined)

if proc.poll() is None:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)
    if not combined.strip():
        sys.stdout.write(f"\nERROR: timed out waiting for pi -p after {timeout}s\n")
        sys.exit(124)

sys.exit(proc.returncode or 0)
PY
  )" || true

  if [[ -n "$log_file" && "${SB_AGENT_PI_DELEGATE:-}" != "1" ]]; then
    printf '%s' "$output" >"$log_file"
  fi
  printf '%s' "$output"
}
