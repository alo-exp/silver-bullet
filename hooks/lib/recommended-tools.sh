# shellcheck shell=bash
# Recommended-tools opt-in consent and shared helpers for the opt-in tools (Alumnium, search-cli).
# Sourced by: the Alumnium gate, session-start, sb-diagnostics.sh and the recommended-tools scripts.
#
# Trust model: .silver-bullet.json is committed, repository-controlled content. It may
# recommend a tool (enabled_by_user: true), turn one off (enabled_by_user: false,
# enforcement_suspended, required_when_enabled: false) and tune validated values. It never
# grants consent and never supplies a command, URL or path that Silver Bullet runs, fetches
# or prints as an instruction. Consent is per user (hooks/lib/user-consent.sh); install and
# setup instructions come only from the built-in tables below.

_sb_rt_lib_dir="${BASH_SOURCE[0]%/*}"
# The package root (used in printed instructions); empty when it cannot be resolved.
_SB_RT_PLUGIN_ROOT="$(cd "${_sb_rt_lib_dir}/../.." 2>/dev/null && pwd)" || _SB_RT_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-}"
if ! declare -f sb_consent_decision >/dev/null 2>&1; then
  # shellcheck source=user-consent.sh
  source "${_sb_rt_lib_dir}/user-consent.sh"
fi

# ---------------------------------------------------------------------------------------
# Consent
# ---------------------------------------------------------------------------------------

# What the committed project file says about a tool: recommended | disabled | unset.
sb_recommended_tool_project_preference() {
  local config_file="${1:-}" tool_id="${2:-}" out
  if [[ -z "$config_file" || ! -f "$config_file" || -z "$tool_id" ]]; then
    printf 'unset'
    return 0
  fi
  out="$(jq -r --arg id "$tool_id" '
    (.recommended_tools[$id].enabled_by_user) as $v
    | if $v == true then "recommended"
      elif $v == false then "disabled"
      else "unset" end' "$config_file" 2>/dev/null || true)"
  case "$out" in
    recommended|disabled) printf '%s' "$out" ;;
    *) printf 'unset' ;;
  esac
}

# Effective consent for a tool's gates in this project: pending | enabled | disabled.
#   disabled  the project file turns the tool off, or the user declined it
#   enabled   the user granted "enforce" for this project or for all projects
#   pending   no user decision (a project recommendation alone is not consent)
sb_recommended_tool_consent() {
  local config_file="${1:-}" tool_id="${2:-}"
  if [[ -z "$config_file" || ! -f "$config_file" || -z "$tool_id" ]]; then
    printf 'pending'
    return 0
  fi
  if [[ "$(sb_recommended_tool_project_preference "$config_file" "$tool_id")" == "disabled" ]]; then
    printf 'disabled'
    return 0
  fi
  case "$(sb_consent_decision "$tool_id" enforce "$(dirname "$config_file")")" in
    granted) printf 'enabled' ;;
    declined) printf 'disabled' ;;
    *) printf 'pending' ;;
  esac
}

sb_recommended_tool_enforcement_suspended() {
  local config_file="${1:-}" tool_id="${2:-}"
  [[ -n "$config_file" && -f "$config_file" && -n "$tool_id" ]] || return 1
  jq -e --arg id "$tool_id" '.recommended_tools[$id].enforcement_suspended == true' "$config_file" >/dev/null 2>&1
}

# Gates run only with the user's "enforce" consent, and the project file can still switch
# them off (enabled_by_user false, enforcement_suspended, required_when_enabled false).
# The consent check comes first: without a consent store it costs no subprocess.
sb_recommended_tool_enforced() {
  local config_file="${1:-}" tool_id="${2:-}"
  [[ -n "$config_file" && -f "$config_file" && -n "$tool_id" ]] || return 1
  sb_consent_granted "$tool_id" enforce "$(dirname "$config_file")" || return 1
  jq -e --arg id "$tool_id" '
    (.recommended_tools[$id] // {}) as $t
    | ($t.enabled_by_user != false)
      and ($t.enforcement_suspended != true)
      and ($t.required_when_enabled != false)' \
    "$config_file" >/dev/null 2>&1
}

# sb_rt_stamp_write PATH: write the current epoch to PATH atomically. The temp file is
# created next to PATH and renamed over it, so a symlink at PATH is replaced, not followed.
sb_rt_stamp_write() {
  local path="${1:-}" dir tmp state_dir
  [[ -n "$path" && ! -d "$path" ]] || return 1
  dir="$(dirname "$path")"
  # Only the runtime state dir itself is created with parents (a fixed path); a marker
  # subdirectory of it is created one level deep with plain mkdir, never a tree.
  state_dir="${SB_RUNTIME_STATE_DIR:-${HOME}/.silver-bullet}"
  state_dir="${state_dir%/}"
  case "$dir" in
    "$state_dir") mkdir -p "$dir" 2>/dev/null || return 1 ;;
    "$state_dir"/*/*) [[ -d "$dir" ]] || return 1 ;;
    "$state_dir"/*) mkdir -p "$state_dir" 2>/dev/null && { [[ -d "$dir" ]] || mkdir "$dir" 2>/dev/null; } || return 1 ;;
    *) [[ -d "$dir" ]] || return 1 ;;
  esac
  tmp="$(mktemp "${path}.XXXXXX" 2>/dev/null)" || return 1
  if date +%s >"$tmp" 2>/dev/null && mv -f -- "$tmp" "$path" 2>/dev/null; then
    return 0
  fi
  rm -f -- "$tmp" 2>/dev/null
  return 1
}

# Print an absolute path to one of Silver Bullet's own scripts, shell-quoted. Instructions
# never point at a project-relative scripts/ path: in a cloned repository that would run
# the repository's copy instead of Silver Bullet's.
sb_rt_plugin_script() {
  printf '%q' "${_SB_RT_PLUGIN_ROOT}/${1:-}"
}

# ---------------------------------------------------------------------------------------
# Built-in, pinned descriptions and install instructions
# ---------------------------------------------------------------------------------------

sb_recommended_tool_benefits() {
  local tool_id="${2:-}"
  case "$tool_id" in
    alumnium)
      printf '%s' 'AI-native browser/visual testing via MCP (do/check/get/wait); preferred for clarify, ui-review, verify. See alumnium.ai.'
      ;;
    *)
      printf '%s' 'Improves SB workflow quality when enabled.'
      ;;
  esac
}

# CLI install commands. The CONFIG argument is accepted for compatibility and ignored:
# install_commands in .silver-bullet.json is repository content and is never shown or run.
sb_recommended_tool_install_commands() {
  local tool_id="${2:-}"
  case "$tool_id" in
    alumnium) printf '%s\n' 'npm install -g alumnium' ;;
    search_cli) printf '%s\n' 'brew tap paperfoot/tap && brew install paperfoot/tap/search-cli' ;;
  esac
}

# Host detection — mirrors hooks/lib/runtime-paths.sh.
sb_runtime_host() {
  if [[ -n "${SILVER_BULLET_RUNTIME:-}" ]]; then
    case "$SILVER_BULLET_RUNTIME" in
      claude|codex|opencode|pi|goose|hermes) printf '%s' "$SILVER_BULLET_RUNTIME"; return 0 ;;
    esac
  fi
  if [[ -n "${CODEX_CI:-}" || -n "${CODEX_THREAD_ID:-}" || -n "${CODEX_INTERNAL_ORIGINATOR_OVERRIDE:-}" ]]; then
    printf 'codex'
    return 0
  fi
  if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    case "$CLAUDE_PLUGIN_ROOT" in
      */.codex/*) printf 'codex'; return 0 ;;
    esac
  fi
  if [[ -n "${OPENCODE:-}" || -n "${OPENCODE_PID:-}" ]]; then
    printf 'opencode'
    return 0
  fi
  if [[ -n "${PI_CODING_AGENT_DIR:-}" ]]; then
    printf 'pi'
    return 0
  fi
  printf 'claude'
}

# Platform setup for a tool on a host (built-in table; the CONFIG argument is ignored, see
# sb_recommended_tool_install_commands).
sb_recommended_tool_platform_install_commands() {
  local tool_id="${2:-}" host="${3:-}"
  host="${host:-$(sb_runtime_host)}"
  case "$tool_id:$host" in
    alumnium:claude)
      # shellcheck disable=SC2016  # the instruction text keeps $OPENAI_API_KEY for the user's shell
      printf '%s\n' 'claude mcp add alumnium --env OPENAI_API_KEY=$OPENAI_API_KEY -- npx -y alumnium mcp'
      ;;
    alumnium:codex) printf '%s\n' 'Merge [mcp_servers.alumnium] into ~/.codex/config.toml (see docs/ALUMNIUM.md)' ;;
  esac
}

# CLI install commands followed by the platform setup commands, all built in.
sb_recommended_tool_full_install_lines() {
  local tool_id="${2:-}" host="${3:-}" cli_lines platform_lines
  host="${host:-$(sb_runtime_host)}"
  cli_lines="$(sb_recommended_tool_install_commands "" "$tool_id")"
  platform_lines="$(sb_recommended_tool_platform_install_commands "" "$tool_id" "$host")"
  if [[ -n "$cli_lines" ]]; then
    printf '%s' "$cli_lines"
  fi
  if [[ -n "$platform_lines" ]]; then
    [[ -n "$cli_lines" ]] && printf '\n'
    printf '%s' "$platform_lines"
  fi
}

# ---------------------------------------------------------------------------------------
# SessionStart consent context
# ---------------------------------------------------------------------------------------

# The commands that record the user's answer, for this project. With a third argument
# ("enforce") Yes records that capability only; without it Yes also allows installing and
# wiring the tool on this machine (install and wire are machine-wide).
_sb_rt_consent_commands() {
  local tool_id="$1" project_root="$2" only="${3:-}" cli
  cli="bash $(sb_rt_plugin_script scripts/sb-consent.sh)"
  if [[ -n "$only" ]]; then
    printf '  Yes: %s grant %s --project %q --capabilities %s\n' "$cli" "$tool_id" "$project_root" "$only"
  else
    printf '  Yes (also allows installing and wiring it on this machine): %s grant %s --project %q\n' \
      "$cli" "$tool_id" "$project_root"
  fi
  printf '  No:  %s decline %s --project %q\n' "$cli" "$tool_id" "$project_root"
}

# One-time marker for the migration notice, per tool and project (in the runtime state dir).
_sb_rt_notice_marker() {
  local tool_id="$1" project_root="$2" key sum
  key="$(sb_consent_project_key "$project_root" 2>/dev/null || printf '%s' "$project_root")"
  sum="$(printf '%s' "$key" | cksum | awk '{print $1}')"
  printf '%s/consent-notices/%s-%s' "${SB_RUNTIME_STATE_DIR:-${HOME}/.silver-bullet}" "$tool_id" "$sum"
}

sb_recommended_tool_consent_prompt_block() {
  local config_file="${1:-}" tool_id="${2:-}"
  local benefits install_lines host project_root marker display
  [[ -n "$config_file" && -f "$config_file" ]] && sb_consent_tool_valid "$tool_id" || return 0
  project_root="$(dirname "$config_file")"
  benefits="$(sb_recommended_tool_benefits "" "$tool_id")"
  host="$(sb_runtime_host)"
  install_lines="$(sb_recommended_tool_full_install_lines "" "$tool_id" "$host")"
  display="$(sb_recommended_tool_display_name "$tool_id")"

  case "$(sb_recommended_tool_consent "$config_file" "$tool_id")" in
    pending)
      if [[ "$(sb_recommended_tool_project_preference "$config_file" "$tool_id")" == "recommended" ]]; then
        # Shown once per tool and project: the project file used to count as consent.
        marker="$(_sb_rt_notice_marker "$tool_id" "$project_root")"
        [[ -e "$marker" ]] && return 0
        sb_rt_stamp_write "$marker" || true
        cat <<EOF
RECOMMENDED TOOL CONSENT NEEDED — ${display} (${tool_id})

This project's .silver-bullet.json recommends ${display} (recommended_tools.${tool_id}.enabled_by_user: true). Silver Bullet no longer treats a setting in a repository file as your consent, so ${display} hooks, installs and host wiring stay off until the user confirms.

Ask the user once: "Enable ${display} for this project? (Yes / No)". Record the answer (this notice is shown once; Yes turns on this project's ${display} hooks only, installs and host wiring need their own grant):
$(_sb_rt_consent_commands "$tool_id" "$project_root" enforce)
EOF
        return 0
      fi
      cat <<EOF
RECOMMENDED TOOL CONSENT PENDING — ${tool_id}

Silver Bullet recommends ${tool_id} for this project.

Benefits: ${benefits}

ASK THE USER NOW (do not auto-install without explicit permission):
"Enable ${tool_id} for this project? (Yes / No)"

Record the answer in the user's own consent store (never in .silver-bullet.json):
$(_sb_rt_consent_commands "$tool_id" "$project_root")
- Yes → install (commands below), then the ${tool_id} hooks enforce.
- No → all ${tool_id} hook enforcements stay off (advisory/docs fallback only).

Install options (only after Yes):
${install_lines}

Until the user answers, ${tool_id} enforcement hooks are inactive.
EOF
      ;;
    disabled)
      printf '%s\n' "${tool_id} opted out for this project. Its enforcement is off."
      ;;
    enabled)
      if sb_recommended_tool_enforcement_suspended "$config_file" "$tool_id"; then
        cat <<EOF
${tool_id} opted in but install failed — enforcement suspended until upgrade; retry on /sb:update.
User consent preserved. Hooks treat ${tool_id} as advisory until install succeeds.
EOF
      fi
      ;;
  esac
}
