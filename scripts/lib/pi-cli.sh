#!/usr/bin/env bash
# Canonical Pi CLI resolution for scripts/ and tests/live/ harnesses.

resolve_native_pi_cli_path() {
  local requested="${1:-${PI_BIN:-}}"
  local candidate=""

  if [[ -n "$requested" ]]; then
    candidate="$(command -v "$requested" 2>/dev/null || true)"
    if [[ -z "$candidate" ]]; then
      candidate="$requested"
    fi
    if [[ -x "$candidate" && "$(basename "$candidate")" == "pi" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi

  # SB_PI_CLI_SYSTEM_PATHS: colon-separated system candidates checked before ~/.local/bin/pi.
  # Unset means /opt/homebrew/bin/pi; empty means none (the test runner hides host CLIs this way).
  local system_paths="${SB_PI_CLI_SYSTEM_PATHS-/opt/homebrew/bin/pi}"
  local -a candidates=()
  if [[ -n "$system_paths" ]]; then
    IFS=: read -r -a candidates <<<"$system_paths"
  fi
  candidates+=("${HOME}/.local/bin/pi")
  for candidate in "${candidates[@]}"; do
    if [[ -n "$candidate" && -x "$candidate" && "$(basename "$candidate")" == "pi" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  candidate="$(command -v pi 2>/dev/null || true)"
  if [[ -n "$candidate" && -x "$candidate" && "$(basename "$candidate")" == "pi" ]]; then
    printf '%s\n' "$candidate"
    return 0
  fi

  return 1
}
