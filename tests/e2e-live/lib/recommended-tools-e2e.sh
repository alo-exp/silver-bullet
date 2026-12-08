#!/usr/bin/env bash
# E2E helpers — opt in SB's recommended tools (Alumnium) for live enterprise testing. The context
# stack (Graphify, agentmemory, LeanCTX) is Optimax's and has no recommended_tools keys.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TEMPLATE="${REPO_ROOT}/templates/silver-bullet.config.json.default"

sb_e2e_recommended_tool_ids() {
  printf '%s\n' alumnium
}

# Merge recommended_tools from template into target .silver-bullet.json with all tools enabled.
sb_e2e_enable_all_recommended_tools() {
  local config_file="${1:-}"
  [[ -n "$config_file" && -f "$config_file" ]] || return 1
  command -v jq >/dev/null 2>&1 || return 1

  jq --slurpfile tpl "$TEMPLATE" '
    .recommended_tools = ($tpl[0].recommended_tools // .recommended_tools // {})
    | .recommended_tools.alumnium.enabled_by_user = true
    | .recommended_tools.alumnium.install_status = "installed"
    | .recommended_tools.alumnium.enforcement_suspended = false
  ' "$config_file" >"${config_file}.tmp" && mv "${config_file}.tmp" "$config_file"
}

sb_e2e_assert_all_recommended_tools_enabled() {
  local config_file="${1:-}"
  local tool_id
  [[ -f "$config_file" ]] || return 1
  for tool_id in $(sb_e2e_recommended_tool_ids); do
    jq -e --arg id "$tool_id" '.recommended_tools[$id].enabled_by_user == true' "$config_file" >/dev/null 2>&1 || return 1
    jq -e --arg id "$tool_id" '.recommended_tools[$id].install_status == "installed"' "$config_file" >/dev/null 2>&1 || return 1
  done
}
