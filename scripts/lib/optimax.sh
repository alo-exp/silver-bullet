#!/usr/bin/env bash
# Silver Bullet adapter for Optimax, the plugin that owns the context stack (Graphify,
# agentmemory, LeanCTX). Source this file; it defines functions only and runs nothing.
#
# Optimax supports Claude Code and Codex. On every other Silver Bullet runtime the adapter
# reports `unsupported` and never tries to install anything.
#
#   sb_optimax_floor                       the oldest Optimax version Silver Bullet accepts
#   sb_optimax_detect HOST                 JSON {host,state,version,install_path,plugin_id};
#                                          state: installed|missing|below_floor|unknown|unsupported
#   sb_optimax_install HOST [--yes] [--update]
#                                          run the host's two plugin commands (never as a side
#                                          effect: refuses without a tty, in CI, or when
#                                          SB_OPTIMAX_SKIP_INSTALL=1, unless --yes)
#   sb_optimax_stack_verify HOST [DETECT_JSON]
#                                          JSON {host,status,hint,failing}; status: ok|failed|unverified
#   sb_optimax_ensure HOST ask|yes|no      detect, then offer, run or print the install. Always
#                                          returns 0: Optimax must never fail a Silver Bullet install.
#
# Silver Bullet only reads from Optimax. It runs `stack.py verify --json` and nothing else from
# stack.py, never passes --yes to it, and never writes under the Optimax plugin directory.
# Installing, wiring and repairing the stack is `/optimax:context-stack` (Claude Code) or
# `$context-stack` (Codex), run by the agent with the user's consent.
#
# Environment (all optional): SB_CLAUDE_BIN, SB_CODEX_BIN (host CLIs, for tests and unusual
# installs), SB_OPTIMAX_TIMEOUT (seconds for `plugin list`, default 20), SB_OPTIMAX_VERIFY_TIMEOUT
# (seconds for stack verify, default 90), SB_OPTIMAX_SKIP_INSTALL=1 (never install), CI,
# CODEX_HOME, KAY_HOME (Kay runs as the Codex runtime; its Codex home is $KAY_HOME/.codex).
#
# Every function is safe under `set -euo pipefail`: a probe that crashes reads as `unknown`
# (detect) or `unverified` (stack verify), never as an error.

SB_OPTIMAX_MIN_VERSION="0.7.5"
SB_OPTIMAX_MARKETPLACE_REPO="alo-labs/agent-plugins"
_SB_OPTIMAX_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/command-timeout.sh
source "${_SB_OPTIMAX_LIB_DIR}/command-timeout.sh"

sb_optimax_floor() {
  printf '%s\n' "$SB_OPTIMAX_MIN_VERSION"
}

sb_optimax_supported_host() {
  [[ "${1:-}" == claude || "${1:-}" == codex ]]
}

sb_optimax_plugin_id() {
  case "$1" in
    codex) printf 'optimax@alo-labs-codex' ;;
    *) printf 'optimax@alo-labs' ;;
  esac
}

# The host CLI to run: SB_CLAUDE_BIN / SB_CODEX_BIN when set, else the one on PATH.
sb_optimax_bin() {
  case "$1" in
    codex) printf '%s' "${SB_CODEX_BIN:-codex}" ;;
    *) printf '%s' "${SB_CLAUDE_BIN:-claude}" ;;
  esac
}

# The skill invocation that installs, wires and verifies the stack on a host.
sb_optimax_stack_command() {
  # shellcheck disable=SC2016  # the literal Codex skill name
  case "$1" in
    codex) printf '%s' '$context-stack' ;;
    *) printf '%s' '/optimax:context-stack' ;;
  esac
}

# sb_optimax_command_lines HOST [update]: the arguments of the two host commands, one command per line.
sb_optimax_command_lines() {
  local mode="${2:-install}"
  case "$1:$mode" in
    claude:install) printf 'plugin marketplace add %s\nplugin install %s\n' "$SB_OPTIMAX_MARKETPLACE_REPO" "$(sb_optimax_plugin_id claude)" ;;
    claude:update) printf 'plugin marketplace update alo-labs\nplugin update %s\n' "$(sb_optimax_plugin_id claude)" ;;
    codex:install) printf 'plugin marketplace add %s\nplugin add %s\n' "$SB_OPTIMAX_MARKETPLACE_REPO" "$(sb_optimax_plugin_id codex)" ;;
    codex:update) printf 'plugin marketplace upgrade alo-labs-codex\nplugin add %s\n' "$(sb_optimax_plugin_id codex)" ;;
  esac
}

# sb_optimax_command_text HOST [update]: the two commands as one copy-pasteable line.
sb_optimax_command_text() {
  local text="" line
  while IFS= read -r line; do
    text="${text:+${text} && }$1 ${line}"
  done < <(sb_optimax_command_lines "$1" "${2:-install}")
  printf '%s' "$text"
}

# sb_optimax_print_commands HOST [update]: the exact commands, one per line, on stderr.
sb_optimax_print_commands() {
  local line
  while IFS= read -r line; do
    printf 'optimax:   %s %s\n' "$1" "$line" >&2
  done < <(sb_optimax_command_lines "$1" "${2:-install}")
}

# sb_optimax_print_manual HOST [update]: what a person (or the agent, with consent) runs by hand.
sb_optimax_print_manual() {
  printf 'optimax: to %s Optimax on %s, run:\n' "${2:-install}" "$1" >&2
  sb_optimax_print_commands "$1" "${2:-install}"
  sb_optimax_print_next_steps "$1"
}

sb_optimax_print_next_steps() {
  printf 'optimax: then ask the agent to run %s to install and wire Graphify, agentmemory and LeanCTX (it asks for your consent first).\n' \
    "$(sb_optimax_stack_command "$1")" >&2
  if [[ "$1" == codex ]]; then
    printf 'optimax: Codex trusts hooks by hash: open /hooks in Codex and trust optimax@alo-labs-codex:hooks/hooks.json:session_start:0:0 and optimax@alo-labs-codex:hooks/hooks.json:pre_tool_use:0:0\n' >&2
  fi
}

sb_optimax_codex_home() {
  printf '%s' "${CODEX_HOME:-${KAY_HOME:-${HOME}}/.codex}"
}

sb_optimax_detect() {
  local host="${1:-}" payload="null" bin
  if sb_optimax_supported_host "$host"; then
    bin="$(sb_optimax_bin "$host")"
    if command -v "$bin" >/dev/null 2>&1; then
      payload="$(sb_run_with_timeout "${SB_OPTIMAX_TIMEOUT:-20}" "optimax plugin list" -- "$bin" plugin list --json 2>/dev/null)" || payload="null"
    fi
  fi
  printf '%s' "$payload" | python3 -I -B "${_SB_OPTIMAX_LIB_DIR}/optimax_probe.py" detect \
    --host "$host" --floor "$SB_OPTIMAX_MIN_VERSION" --codex-home "$(sb_optimax_codex_home)" 2>/dev/null ||
    jq -cn --arg host "$host" '{host:$host,state:"unknown",version:"",install_path:"",plugin_id:""}'
}

# sb_optimax_install_refusal: prints why an install without --yes must not run; fails when none applies.
sb_optimax_install_refusal() {
  case "${CI:-}" in
    true | TRUE | True | 1)
      printf 'running in CI (CI=%s)' "$CI"
      return 0
      ;;
  esac
  if [[ ! -t 0 ]]; then
    printf 'not interactive (no terminal on stdin)'
    return 0
  fi
  return 1
}

sb_optimax_install() {
  local host="${1:-}" yes=0 update=0 arg why bin line step=0 mode=install
  shift "$(( $# > 0 ? 1 : 0 ))"
  for arg in "$@"; do
    case "$arg" in
      --yes) yes=1 ;;
      --update) update=1 ;;
      *)
        printf 'optimax: unknown option: %s\n' "$arg" >&2
        return 2
        ;;
    esac
  done
  if ! sb_optimax_supported_host "$host"; then
    printf 'optimax: Optimax supports only Claude Code and Codex; nothing to install on "%s".\n' "$host" >&2
    return 2
  fi
  if [[ "${SB_OPTIMAX_SKIP_INSTALL:-}" == "1" ]]; then
    printf 'optimax: install refused: SB_OPTIMAX_SKIP_INSTALL=1 is set.\n' >&2
    return 2
  fi
  if [[ "$yes" -eq 0 ]] && why="$(sb_optimax_install_refusal)"; then
    printf 'optimax: install refused: %s. Pass --yes only after the user has agreed.\n' "$why" >&2
    return 2
  fi
  bin="$(sb_optimax_bin "$host")"
  if ! command -v "$bin" >/dev/null 2>&1; then
    printf 'optimax: %s CLI not found (%s); cannot install Optimax.\n' "$host" "$bin" >&2
    return 1
  fi
  if [[ "$update" -eq 1 ]]; then
    mode=update
  fi
  while IFS= read -r line; do
    step=$((step + 1))
    # shellcheck disable=SC2086  # the command lines are fixed words
    if ! "$bin" $line >&2; then
      if [[ "$step" -eq 1 ]]; then
        printf 'optimax: warning: "%s %s" failed (the marketplace may already be registered); continuing.\n' "$host" "$line" >&2
      else
        printf 'optimax: "%s %s" failed.\n' "$host" "$line" >&2
        return 1
      fi
    fi
  done < <(sb_optimax_command_lines "$host" "$mode")
  printf 'optimax: Optimax %s on %s finished.\n' "$mode" "$host" >&2
  sb_optimax_print_next_steps "$host"
}

sb_optimax_stack_verify() {
  local host="${1:-}" detected="${2:-}" state path stack out rc=0
  [[ -n "$detected" ]] || detected="$(sb_optimax_detect "$host")"
  state="$(jq -r '.state // "unknown"' <<<"$detected" 2>/dev/null)" || state=unknown
  path="$(jq -r '.install_path // ""' <<<"$detected" 2>/dev/null)" || path=""
  if ! sb_optimax_supported_host "$host"; then
    sb_optimax_verify_unverified "$host" "Optimax supports only Claude Code and Codex"
    return 0
  fi
  case "$state" in
    installed) ;;
    *)
      sb_optimax_verify_unverified "$host" "Optimax is not installed at or above $(sb_optimax_floor) (state: ${state})"
      return 0
      ;;
  esac
  if [[ -z "$path" ]]; then
    sb_optimax_verify_unverified "$host" "Optimax reports no install path"
    return 0
  fi
  stack="${path}/skills/context-stack/scripts/stack.py"
  if [[ ! -f "$stack" ]]; then
    sb_optimax_verify_unverified "$host" "stack.py not found at ${stack}"
    return 0
  fi
  out="$(sb_run_with_timeout "${SB_OPTIMAX_VERIFY_TIMEOUT:-90}" "optimax stack verify" -- \
    python3 -I -B "$stack" --platform "$host" verify --json 2>/dev/null)" || rc=$?
  printf '%s' "$out" | python3 -I -B "${_SB_OPTIMAX_LIB_DIR}/optimax_probe.py" verify --host "$host" --exit-code "$rc" 2>/dev/null ||
    sb_optimax_verify_unverified "$host" "the verify result could not be read"
}

sb_optimax_verify_unverified() {
  jq -cn --arg host "$1" --arg hint "$2" '{host:$host,status:"unverified",hint:$hint,failing:[]}'
}

# sb_optimax_ensure HOST ask|yes|no: always returns 0.
sb_optimax_ensure() {
  local host="${1:-}" mode="${2:-ask}" detected state version mode_cmd=install answer
  if ! sb_optimax_supported_host "$host"; then
    printf 'optimax: Optimax supports only Claude Code and Codex; nothing to do on "%s".\n' "$host" >&2
    return 0
  fi
  if [[ "$mode" == no ]]; then
    printf 'optimax: skipped (--no-optimax).\n' >&2
    return 0
  fi
  detected="$(sb_optimax_detect "$host")" || detected=""
  state="$(jq -r '.state // "unknown"' <<<"$detected" 2>/dev/null)" || state=unknown
  version="$(jq -r '.version // ""' <<<"$detected" 2>/dev/null)" || version=""
  case "$state" in
    installed)
      printf 'optimax: Optimax %s is installed (minimum %s).\n' "$version" "$SB_OPTIMAX_MIN_VERSION" >&2
      return 0
      ;;
    missing | below_floor) ;;
    *)
      printf 'optimax: could not determine whether Optimax is installed (the %s CLI is unavailable or its output was unreadable); skipping.\n' "$host" >&2
      return 0
      ;;
  esac
  if [[ "$state" == below_floor ]]; then
    mode_cmd=update
    printf 'optimax: Optimax %s is older than the minimum %s.\n' "$version" "$SB_OPTIMAX_MIN_VERSION" >&2
  else
    printf 'optimax: Optimax is not installed on %s. Silver Bullet delegates the context stack to it.\n' "$host" >&2
  fi
  if [[ "$mode" != yes ]]; then
    if [[ "${SB_OPTIMAX_SKIP_INSTALL:-}" == "1" ]] || sb_optimax_install_refusal >/dev/null; then
      sb_optimax_print_manual "$host" "$mode_cmd"
      return 0
    fi
    printf 'optimax: the %s would run:\n' "$mode_cmd" >&2
    sb_optimax_print_commands "$host" "$mode_cmd"
    printf 'optimax: %s Optimax on %s now? [y/N] ' "$mode_cmd" "$host" >&2
    answer=""
    read -r answer || true
    case "$answer" in
      y | Y | yes | YES | Yes) ;;
      *)
        printf '\noptimax: not changed; run the commands above whenever you are ready.\n' >&2
        sb_optimax_print_next_steps "$host"
        return 0
        ;;
    esac
  fi
  local -a flags=(--yes)
  if [[ "$mode_cmd" == update ]]; then
    flags+=(--update)
  fi
  if ! sb_optimax_install "$host" "${flags[@]}"; then
    sb_optimax_print_manual "$host" "$mode_cmd"
  fi
  return 0
}
