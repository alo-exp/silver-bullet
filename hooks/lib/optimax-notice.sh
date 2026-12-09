#!/usr/bin/env bash
# Silver Bullet — session-start notice about Optimax (the plugin that owns the context stack).
#
# Sourced by hooks/session-start on startup and clear. It adds at most one short line to the
# session context, and only when Optimax is missing or older than the minimum version, on Claude
# Code and Codex. Installing is never done here: the line tells the agent to ask the user first.
#
# Cheap and non-blocking by design:
#   - the host CLI (`plugin list --json`) is asked at most once a day, and once an hour after an
#     answer that could not be read; every other session reads a one-line cache;
#   - a project is told at most once a day;
#   - the host CLI call is cut off after SB_OPTIMAX_NOTICE_TIMEOUT seconds (default 3; with the
#     2-second kill grace the worst case is about 5 s, once a day, or once an hour while unreadable);
#   - all state is two small files in the runtime state dir, never written through a symlink.
#
# Environment: SB_OPTIMAX_NOTICE_DISABLED=1 silences the notice and skips the host CLI call.
#
#   sb_optimax_notice_block PROJECT_ROOT PLUGIN_ROOT   prints the notice line, or nothing
#   sb_optimax_notice_delegates TOOL                    succeeds when Optimax owns TOOL (graphify,
#                                                       agentmemory, leanctx) and the detect cache,
#                                                       under a day old, says Optimax is installed

_SB_OPTIMAX_NOTICE_DAY=86400
_SB_OPTIMAX_NOTICE_UNKNOWN_RETRY=3600

# _sb_optimax_notice_age FILE: seconds since the epoch recorded on the first line of FILE; fails when
# FILE is absent, a symlink, or has no valid epoch (a future epoch counts as stale).
_sb_optimax_notice_age() {
  local file="$1" stamp now
  [[ -f "$file" && ! -L "$file" ]] || return 1
  stamp="$(awk 'NR == 1 { print $1 }' "$file")"
  [[ "$stamp" =~ ^[0-9]+$ ]] || return 1
  now="$(date +%s)"
  (( now >= stamp )) || return 1
  printf '%d' $((now - stamp))
}

# _sb_optimax_notice_write FILE TEXT: a small state file; a symlinked FILE is left alone.
_sb_optimax_notice_write() {
  [[ ! -L "$1" ]] || return 0
  { printf '%s %s\n' "$(date +%s)" "$2" >"$1"; } 2>/dev/null || true
}

# _sb_optimax_notice_text ADAPTER FUNCTION ARGS...: the output of an adapter function (the adapter is
# sourced in a subshell, so none of its names leak into the hook).
_sb_optimax_notice_text() {
  local adapter="$1" fn="sb_optimax_$2"
  shift 2
  (
    # shellcheck source=/dev/null
    source "$adapter" 2>/dev/null || exit 0
    "$fn" "$@"
  )
}

# _sb_optimax_notice_state HOST ADAPTER STATE_DIR: prints "state version" from the cache, or from the
# host CLI (and caches it).
_sb_optimax_notice_state() {
  local host="$1" adapter="$2" dir="$3" cache age state version timeout detected
  cache="${dir}/optimax-detect-cache"
  if age="$(_sb_optimax_notice_age "$cache")"; then
    read -r _ state version <"$cache" || true
    case "$state" in
      installed | missing | below_floor | unsupported)
        if (( age < _SB_OPTIMAX_NOTICE_DAY )); then printf '%s %s' "$state" "$version"; return 0; fi
        ;;
      unknown)
        if (( age < _SB_OPTIMAX_NOTICE_UNKNOWN_RETRY )); then printf '%s %s' "$state" "$version"; return 0; fi
        ;;
    esac
  fi
  timeout="${SB_OPTIMAX_NOTICE_TIMEOUT:-3}"
  [[ "$timeout" =~ ^[0-9]+$ ]] || timeout=3
  detected="$(SB_OPTIMAX_TIMEOUT="$timeout" _sb_optimax_notice_text "$adapter" detect "$host" 2>/dev/null)" || detected=""
  state="$(jq -r '.state // "unknown"' <<<"$detected" 2>/dev/null || true)"
  version="$(jq -r '.version // ""' <<<"$detected" 2>/dev/null || true)"
  case "$state" in
    installed | missing | below_floor | unsupported | unknown) ;;
    *) state=unknown ;;
  esac
  [[ "$version" =~ ^[0-9A-Za-z.+-]+$ ]] || version=""
  _sb_optimax_notice_write "$cache" "${state} ${version}"
  printf '%s %s' "$state" "$version"
}

sb_optimax_notice_block() {
  local project_root="${1:-}" plugin_root="${2:-}" host adapter dir marker key age state version
  [[ "${SB_OPTIMAX_NOTICE_DISABLED:-}" != "1" && -n "$project_root" && -n "$plugin_root" ]] || return 0
  host="${SB_RUNTIME_NAME:-${SILVER_BULLET_RUNTIME:-}}"
  [[ "$host" == claude || "$host" == codex ]] || return 0
  adapter="${plugin_root}/scripts/lib/optimax.sh"
  [[ -f "$adapter" ]] || return 0
  dir="${SB_RUNTIME_STATE_DIR:-}"
  [[ -n "$dir" && -d "$dir" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0

  key="$(printf '%s' "$project_root" | cksum | awk '{ print $1 }')"
  marker="${dir}/optimax-notice-${key}"
  if age="$(_sb_optimax_notice_age "$marker")" && (( age < _SB_OPTIMAX_NOTICE_DAY )); then
    return 0
  fi

  read -r state version <<<"$(_sb_optimax_notice_state "$host" "$adapter" "$dir")"
  case "$state" in
    missing | below_floor) ;;
    *) return 0 ;;
  esac
  _sb_optimax_notice_write "$marker" "$state"

  local stack install update floor
  stack="$(_sb_optimax_notice_text "$adapter" stack_command "$host")"
  install="$(_sb_optimax_notice_text "$adapter" command_text "$host" install)"
  update="$(_sb_optimax_notice_text "$adapter" command_text "$host" update)"
  floor="$(_sb_optimax_notice_text "$adapter" floor)"
  if [[ "$state" == missing ]]; then
    printf 'SB OPTIMAX — Optimax is not installed; Silver Bullet delegates the context stack (Graphify, agentmemory, LeanCTX) to it. Mention it once and ask the user whether to install it (%s), then run %s; do not install without their consent.\n' \
      "$install" "$stack"
  else
    printf 'SB OPTIMAX — the installed Optimax%s is older than the minimum %s, which Silver Bullet needs for the context stack. Mention it once and ask the user whether to update it (%s), then run %s; do not update without their consent.\n' \
      "${version:+ ${version}}" "$floor" "$update" "$stack"
  fi
}

sb_optimax_notice_delegates() {
  local cache age
  case "${1:-}" in
    graphify | agentmemory | leanctx) ;;
    *) return 1 ;;
  esac
  cache="${SB_RUNTIME_STATE_DIR:-}/optimax-detect-cache"
  age="$(_sb_optimax_notice_age "$cache")" || return 1
  (( age < _SB_OPTIMAX_NOTICE_DAY )) || return 1
  [[ "$(awk 'NR == 1 { print $2 }' "$cache")" == installed ]]
}
