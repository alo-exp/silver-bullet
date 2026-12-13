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

  for candidate in /opt/homebrew/bin/pi "${HOME}/.local/bin/pi"; do
    if [[ -x "$candidate" ]]; then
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
