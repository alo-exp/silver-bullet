#!/usr/bin/env bash
set -euo pipefail
# Backups of user config made during this run keep the pre-install content (sb_host_config.py).
export SB_INSTALL_RUN_START="${SB_INSTALL_RUN_START:-$(date +%s)}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
export SB_RTK_COMPAT_MODE=verbatim
# shellcheck source=hooks/lib/rtk-compat.sh
source "${REPO_ROOT}/hooks/lib/rtk-compat.sh"
# shellcheck source=scripts/lib/agent-bundle-paths.sh
source "${REPO_ROOT}/scripts/lib/agent-bundle-paths.sh"
# shellcheck source=scripts/lib/plugin-cache-version.sh
source "${REPO_ROOT}/scripts/lib/plugin-cache-version.sh"
PURGE_LEGACY_PLUGINS=0
PUBLIC_RELEASE_ONLY=0
# Claude Code keeps its config (settings, plugins) in CLAUDE_CONFIG_DIR when that is set.
CLAUDE_HOME="${CLAUDE_HOME:-${CLAUDE_CONFIG_DIR:-${HOME}/.claude}}"
CLAUDE_SETTINGS_HOME="${CLAUDE_SETTINGS_HOME:-${CLAUDE_CONFIG_DIR:-${HOME}/.claude}}"
CLAUDE_SB_PLUGIN_CACHE="${CLAUDE_SB_PLUGIN_CACHE:-${CLAUDE_HOME}/plugins/cache/alo-labs/silver-bullet}"
CLAUDE_BIN="${CLAUDE_BIN:-$(command -v claude 2>/dev/null || echo "${HOME}/.local/bin/claude")}"
CLAUDE_GIT_HTTPS_REWRITE="${CLAUDE_GIT_HTTPS_REWRITE:-0}"
SB_MARKETPLACE_NAME="${SB_MARKETPLACE_NAME:-alo-labs}"
if [[ -n "${CLAUDE_SB_MARKETPLACE_SOURCE:-}" ]]; then
  CLAUDE_SB_MARKETPLACE_SOURCE_EXPLICIT=1
fi
CLAUDE_SB_MARKETPLACE_SOURCE="${CLAUDE_SB_MARKETPLACE_SOURCE:-$REPO_ROOT}"
CLAUDE_SB_PUBLIC_MARKETPLACE_SOURCE="${CLAUDE_SB_PUBLIC_MARKETPLACE_SOURCE:-https://github.com/alo-labs/agent-plugins.git}"
CLAUDE_SB_MARKETPLACE_PLUGIN="${CLAUDE_SB_MARKETPLACE_PLUGIN:-silver-bullet}"
LEGACY_PLUGINS=(
  "data-engineering@claude-plugins-official"
  "frontend-design@claude-plugins-official"
  "product-tracking-skills@claude-plugins-official"
)
TARGET_PLUGINS=(
  "silver-bullet@alo-labs"
)
AGENT_RENDERER="${REPO_ROOT}/scripts/render-agent-bundle.py"
# True only when CLAUDE_SB_MARKETPLACE_SOURCE was set by the caller, never
# when it merely holds the REPO_ROOT default assigned above.
is_explicit_claude_source() {
  [[ -n "${CLAUDE_SB_MARKETPLACE_SOURCE_EXPLICIT:-}" ]]
}

usage() {
  cat <<'USAGE'
Usage: scripts/install-claude.sh [--purge-legacy-plugins] [--public-release] [--git-https-rewrite]

Registers the Silver Bullet Claude marketplace, refreshes the Silver Bullet
plugin set, and optionally removes legacy alias installs previously used for
Claude.

Options:
  --purge-legacy-plugins  Remove old alias plugin installs from Claude before reinstalling
  --public-release        Refresh from the published marketplace instead of the local checkout
  --git-https-rewrite     Fetch GitHub over HTTPS instead of SSH for this run only (for
                          machines without a GitHub SSH key); your git config is not changed.
                          Same as CLAUDE_GIT_HTTPS_REWRITE=1.
USAGE
}

installed_plugins_json() {
  local cli="$1"
  "$cli" plugin list --json 2>/dev/null || printf '[]'
}

plugin_scopes() {
  local cli="$1"
  local plugin_id="$2"

  installed_plugins_json "$cli" \
    | jq -r --arg id "$plugin_id" '.[]? | select(.id == $id) | .scope // empty' 2>/dev/null || true
}

marketplace_registered() {
  local marketplace="$1"
  local state_file="${CLAUDE_HOME}/plugins/known_marketplaces.json"

  [[ -f "$state_file" ]] || return 1
  jq -e --arg name "$marketplace" 'has($name)' "$state_file" >/dev/null 2>&1
}

marketplace_catalog_has_plugin() {
  local marketplace="$1"
  local plugin_name="$2"
  local marketplace_json="${CLAUDE_HOME}/plugins/marketplaces/${marketplace}/.claude-plugin/marketplace.json"

  [[ -f "$marketplace_json" ]] || return 1
  jq -e --arg name "$plugin_name" 'any(.plugins[]?; .name == $name)' "$marketplace_json" >/dev/null 2>&1
}

marketplace_source_matches() {
  local marketplace="$1"
  local source="$2"
  local state_file="${CLAUDE_HOME}/plugins/known_marketplaces.json"

  [[ -f "$state_file" ]] || return 1

  if [[ "$source" == /* ]]; then
    jq -e --arg name "$marketplace" --arg path "$source" '
      has($name) and .[$name].source.source == "directory" and .[$name].source.path == $path
    ' "$state_file" >/dev/null 2>&1
    return $?
  fi

  jq -e --arg name "$marketplace" --arg source "$source" '
    has($name) and (
      (.[$name].source.source == "github" and (.[$name].source.repo == $source or ("https://github.com/" + .[$name].source.repo) == $source)) or
      (.[$name].source.source == "git" and .[$name].source.url == $source)
    )
  ' "$state_file" >/dev/null 2>&1
}

ensure_marketplace_ready() {
  local marketplace="$1"
  local source="$2"
  shift 2
  local plugin_name
  local source_matches=0
  local has_expected_plugin=1

  if marketplace_registered "$marketplace" && marketplace_source_matches "$marketplace" "$source"; then
    source_matches=1
    has_expected_plugin=0
    for plugin_name in "$@"; do
      if ! marketplace_catalog_has_plugin "$marketplace" "$plugin_name"; then
        has_expected_plugin=1
        break
      fi
    done
  fi

  if [[ "$source_matches" -eq 0 || "$has_expected_plugin" -eq 1 ]]; then
    if marketplace_registered "$marketplace"; then
      "$CLAUDE_BIN" plugin marketplace remove "$marketplace" >/dev/null 2>&1 || true
    fi
    "$CLAUDE_BIN" plugin marketplace add "$source"
  else
    "$CLAUDE_BIN" plugin marketplace update "$marketplace" >/dev/null
  fi
}

# Materialize Silver Bullet into the Claude plugin cache from a local checkout when
# `claude plugin install` cannot fetch GitHub (schema drift, offline, etc.).
materialize_local_silver_bullet_plugin_cache() {
  local version plugin_cache_root version_dir stable_alias registry
  version="$(jq -r '.version // "0.0.0"' "${REPO_ROOT}/.claude-plugin/plugin.json" 2>/dev/null || echo 0.0.0)"
  plugin_cache_root="${CLAUDE_SB_PLUGIN_CACHE}"
  version_dir="${plugin_cache_root}/${version}"
  stable_alias="${plugin_cache_root}/current"
  registry="${CLAUDE_HOME}/plugins/installed_plugins.json"

  # The hooks resolve ../scripts, ../templates and ../docs/{apo-catalog,generated}
  # relative to the plugin root, so the fallback cache must carry them too. An
  # incomplete cache would run enforcement on fallback lists and with silently
  # missing helpers: refuse (loudly) instead.
  local required_path
  for required_path in .claude-plugin/plugin.json hooks agents/claude scripts templates docs/apo-catalog.json docs/generated; do
    if [[ ! -e "${REPO_ROOT}/${required_path}" ]]; then
      echo "install-claude: offline fallback needs ${REPO_ROOT}/${required_path}, which is missing; not writing an incomplete plugin cache." >&2
      return 1
    fi
  done

  mkdir -p "$version_dir/.claude-plugin" "${version_dir}/agents/claude" "${version_dir}/hooks" "${version_dir}/docs"
  install -m 644 "${REPO_ROOT}/.claude-plugin/plugin.json" "${version_dir}/.claude-plugin/plugin.json"
  rsync -a --delete "${REPO_ROOT}/hooks/" "${version_dir}/hooks/"
  rsync -a --delete "${REPO_ROOT}/agents/claude/" "${version_dir}/agents/claude/"
  rsync -a --delete --exclude '__pycache__' --exclude '*.pyc' "${REPO_ROOT}/scripts/" "${version_dir}/scripts/"
  rsync -a --delete "${REPO_ROOT}/templates/" "${version_dir}/templates/"
  rsync -a --delete "${REPO_ROOT}/docs/generated/" "${version_dir}/docs/generated/"
  install -m 644 "${REPO_ROOT}/docs/apo-catalog.json" "${version_dir}/docs/apo-catalog.json"
  ln -sfn "agents/claude" "${version_dir}/skills"
  rm -rf "${version_dir}/commands" 2>/dev/null || true
  prune_claude_cross_host_agent_surfaces "$version_dir"

  python3 - "$registry" "$version" "$stable_alias" <<'PY'
import json
import os
import pathlib
import shutil
import sys
import tempfile

def write_json_atomically(path, data):
    # Serialize before touching the file (a lone surrogate cannot be encoded as UTF-8:
    # fall back to ASCII escapes), then replace it atomically, through a symlink if any.
    try:
        payload = (json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    except UnicodeEncodeError:
        payload = (json.dumps(data, indent=2) + "\n").encode("utf-8")
    target = os.path.realpath(path)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(target), prefix=".tmp-")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(payload)
        if os.path.exists(target):
            shutil.copymode(target, tmp)
        os.replace(tmp, target)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

registry = pathlib.Path(sys.argv[1])
version = sys.argv[2]
stable = pathlib.Path(sys.argv[3]).resolve()

data = {"plugins": {}}
if registry.is_file():
    try:
        data = json.loads(registry.read_text(encoding="utf-8"))
    except Exception as exc:
        sys.stderr.write(f"install-claude: {registry}: not valid JSON ({exc}); leaving it unchanged\n")
        sys.exit(1)
plugins = data.setdefault("plugins", {}) if isinstance(data, dict) else None
if not isinstance(plugins, dict):
    sys.stderr.write(
        f"install-claude: {registry}: unexpected structure (expected an object with a "
        "'plugins' object); leaving it unchanged\n"
    )
    sys.exit(1)
plugins["silver-bullet@alo-labs"] = [{
    "version": version,
    "installPath": str(stable),
    "scope": "user",
}]
registry.parent.mkdir(parents=True, exist_ok=True)
write_json_atomically(registry, data)
PY

  refresh_silver_bullet_install_alias
  enable_silver_bullet_plugin_in_settings
}

# `claude plugin install` enables the plugin; the offline fallback has to do that itself, or Claude
# Code loads nothing and answers "Unknown command: /sb". Only enabledPlugins changes (atomic, with a
# backup); a settings file that does not parse is left unchanged.
enable_silver_bullet_plugin_in_settings() {
  mkdir -p "${CLAUDE_SETTINGS_HOME}"
  python3 - "${CLAUDE_SETTINGS_HOME}/settings.json" "${REPO_ROOT}/scripts/lib" <<'PY'
import sys

settings_path = sys.argv[1]
sys.path.insert(0, sys.argv[2])
from sb_host_config import ConfigError, read_json, write_json  # noqa: E402

try:
    data = read_json(settings_path, default={})
except ConfigError as exc:
    print(f"install-claude: {exc}; silver-bullet@alo-labs not enabled", file=sys.stderr)
    sys.exit(1)
enabled = data.setdefault("enabledPlugins", {})
if not isinstance(enabled, dict):
    print(f"install-claude: {settings_path}: enabledPlugins is not an object; left unchanged", file=sys.stderr)
    sys.exit(1)
if enabled.get("silver-bullet@alo-labs") is not True:
    enabled["silver-bullet@alo-labs"] = True
    write_json(settings_path, data)
PY
}

render_agent_bundle() {
  local agent="$1"

  mkdir -p "${REPO_ROOT}/agents"
  python3 "$AGENT_RENDERER" render \
    --agent "$agent" \
    --source-root "${REPO_ROOT}/skills" \
    --dest-root "${REPO_ROOT}/agents/${agent}"
}

uninstall_plugin_scope() {
  local plugin_id="$1"
  local scope="$2"

  "$CLAUDE_BIN" plugin uninstall "$plugin_id" --scope "$scope" >/dev/null 2>&1 || true
}

purge_legacy_plugins() {
  local plugin_id
  local scope

  for plugin_id in "${LEGACY_PLUGINS[@]}"; do
    while IFS= read -r scope; do
      [[ -n "$scope" ]] || continue
      uninstall_plugin_scope "$plugin_id" "$scope"
    done < <(plugin_scopes "$CLAUDE_BIN" "$plugin_id")
  done
}

purge_plugin_cache() {
  local plugin_id="$1"
  local marketplace="${plugin_id#*@}"
  local name="${plugin_id%@*}"
  local cache_dir="${CLAUDE_HOME}/plugins/cache/${marketplace}/${name}"
  local attempt=0

  # Drop stable alias before purge — concurrent install / claude CLI can race with plain rm.
  rm -f "${cache_dir}/current" 2>/dev/null || true

  while (( attempt < 5 )); do
    if rm -rf "$cache_dir" 2>/dev/null; then
      return 0
    fi
    sleep 0.3
    attempt=$((attempt + 1))
  done
  rm -rf "$cache_dir" || true
}

# After `claude plugin install`, Claude Code delivers Silver Bullet's hooks from the plugin;
# copies that an earlier /sb:init merged into settings.json would run every hook twice
# (R7-21). Remove those copies, and only those: an entry goes when the program it runs lives
# in a Silver Bullet hooks directory (sb_host_config.is_sb_hook_command); every other hook
# and setting is kept as it is. The rewrite is atomic with a backup; an unparseable file is
# left alone.
sync_silver_bullet_settings_paths() {
  local settings_file

  for settings_file in "${CLAUDE_SETTINGS_HOME}/settings.json" "${CLAUDE_HOME}/settings.json"; do
    [[ -f "$settings_file" ]] || continue

    python3 - "$settings_file" "$CLAUDE_SB_PLUGIN_CACHE" "${REPO_ROOT}/scripts/lib" "${REPO_ROOT}/hooks" <<'PY'
import sys

settings_path, cache_root = sys.argv[1], sys.argv[2].rstrip("/")
sys.path.insert(0, sys.argv[3])
from sb_host_config import ConfigError, is_sb_hook_command, read_json, remove_hooks, sb_hook_names, write_json  # noqa: E402

names = sb_hook_names(sys.argv[4])
try:
    data = read_json(settings_path)
except ConfigError as exc:
    print(f"install-claude: {exc}", file=sys.stderr)
    sys.exit(0)
hooks = data.get("hooks")
if isinstance(hooks, dict):
    removed = remove_hooks(hooks, lambda hook: is_sb_hook_command(
        hook.get("command"), hook_names=names, install_roots=(cache_root + "/current",)))
    if removed:
        write_json(settings_path, data)
        print(f"install-claude: removed {removed} Silver Bullet hook copies from {settings_path} "
              "(the plugin delivers them)", file=sys.stderr)
PY
  done
}

refresh_silver_bullet_install_alias() {
  local plugin_cache_root="${CLAUDE_SB_PLUGIN_CACHE}"
  [[ -d "$plugin_cache_root" ]] || return 0
  sb_plugin_cache_prune_orphaned_dirs "$plugin_cache_root"
  sb_plugin_cache_refresh_current_alias "$plugin_cache_root"
}

# Verify the marketplace pin before trusting `claude plugin install`: when
# the registered catalog entry carries a sha, the fetched plugin must be
# exactly that commit. A dead/forged sha (the tag moved, the pin rotted)
# fails closed instead of silently installing whatever the ref resolves to.
verify_claude_marketplace_sha_pin() {
  local marketplace_json="${CLAUDE_HOME}/plugins/marketplaces/${SB_MARKETPLACE_NAME}/.claude-plugin/marketplace.json"
  [[ -f "$marketplace_json" ]] || return 0
  local pinned ref
  pinned="$(jq -r --arg name "$CLAUDE_SB_MARKETPLACE_PLUGIN" '.plugins[]? | select(.name == $name) | .source.sha // empty' "$marketplace_json" 2>/dev/null || true)"
  [[ -n "$pinned" ]] || return 0
  ref="$(jq -r --arg name "$CLAUDE_SB_MARKETPLACE_PLUGIN" '.plugins[]? | select(.name == $name) | .source.ref // empty' "$marketplace_json" 2>/dev/null || true)"
  local source_url
  source_url="$(jq -r --arg name "$CLAUDE_SB_MARKETPLACE_PLUGIN" '.plugins[]? | select(.name == $name) | .source | if .url then .url elif .repo then ("https://github.com/" + .repo + ".git") else empty end' "$marketplace_json" 2>/dev/null || true)"
  [[ -n "$source_url" ]] || return 0
  local remote_url="$source_url"
  if [[ "$remote_url" == file://* ]]; then
    remote_url="${remote_url#file://}"
  fi
  local actual=""
  if [[ -n "$ref" ]]; then
    actual="$(git ls-remote "$remote_url" "refs/tags/$ref" "refs/tags/$ref^{}" "refs/heads/$ref" 2>/dev/null | awk '{ print $1 }' | awk -v p="$pinned" '$1 == p { print $1; exit }')"
  else
    # No ref to resolve: require the bare remote's HEAD to be the pinned
    # commit. An existence probe alone would accept any sha the remote
    # happens to hold, which verifies nothing about the fetched revision.
    actual="$(git ls-remote "$remote_url" HEAD 2>/dev/null | awk '{ print $1; exit }')"
  fi
  if [[ "$actual" != "$pinned" ]]; then
    printf 'ERROR: install-claude: marketplace sha mismatch: %s pins sha %s (ref %s) but the fetched source resolves to %s; refusing to install an unverified revision.\n' "$marketplace_json" "$pinned" "${ref:-<none>}" "${actual:-<unknown>}" >&2
    return 1
  fi
}

refresh_plugin_install() {
  local plugin_id="$1"
  local scope

  while IFS= read -r scope; do
    [[ -n "$scope" ]] || continue
    uninstall_plugin_scope "$plugin_id" "$scope"
  done < <(plugin_scopes "$CLAUDE_BIN" "$plugin_id")

  purge_plugin_cache "$plugin_id"
  if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
    verify_claude_marketplace_sha_pin || return 1
  fi
  if "$CLAUDE_BIN" plugin install "$plugin_id" --scope user >/dev/null 2>&1; then
    if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
      local _cache_root="${CLAUDE_SB_PLUGIN_CACHE}"
      local _ver_dir=""
      _ver_dir="$(sb_plugin_cache_latest_version_dir "$_cache_root" 2>/dev/null || true)"
      if [[ -n "$_ver_dir" && -d "$_ver_dir" ]]; then
        # A missing or failing validator fails the public install closed:
        # an unresolved cache must never be left behind as if it were good.
        if [[ ! -f "${SCRIPT_DIR}/validate-host-install-surface.sh" ]]; then
          printf 'ERROR: install-claude: public install cannot be validated; missing %s.\n' "${SCRIPT_DIR}/validate-host-install-surface.sh" >&2
          rm -rf -- "$_ver_dir"
          return 1
        fi
        if ! bash "${SCRIPT_DIR}/validate-host-install-surface.sh" --cache-root "$_ver_dir" --host claude; then
          printf 'ERROR: install-claude: public install failed validation; refusing to keep an unresolved install at %s.\n' "$_ver_dir" >&2
          rm -rf -- "$_ver_dir"
          return 1
        fi
      fi
      # The alias is refreshed later by refresh_silver_bullet_install_alias;
      # pruning cross-host bleed there stays a public-path no-op by design.
    fi
    return 0
  fi
  if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 && "$CLAUDE_SB_MARKETPLACE_SOURCE" == /* ]]; then
    materialize_local_silver_bullet_plugin_cache
    return 0
  fi
  if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
    printf 'ERROR: install-claude: public install failed and no local-checkout fallback is permitted on the public path; refusing to materialise from %s.\n' "$REPO_ROOT" >&2
  fi
  return 1
}

sync_silver_bullet_hook_cache() {
  local cache_root="${CLAUDE_SB_PLUGIN_CACHE}"
  local current_version_dir=""

  [[ -d "$cache_root" ]] || return 0
  current_version_dir="$(sb_plugin_cache_latest_version_dir "$cache_root" 2>/dev/null || true)"
  [[ -n "$current_version_dir" ]] || return 0

  install -d -m 755 "${current_version_dir}/hooks"
  # Sync full local hook tree so PostToolUse fixes (e.g. hookEventName) reach live TUI cache.
  rsync -a --chmod=Du=rwx,go=rx,Fu=rx,Fgo=rx \
    "${REPO_ROOT}/hooks/" "${current_version_dir}/hooks/"
}

prune_claude_cross_host_agent_surfaces() {
  local plugin_root="$1"
  [[ -n "$plugin_root" && -d "$plugin_root" ]] || return 0
  rm -rf "${plugin_root}/agents/codex"
  # host-bundles/ is canonical Codex source in the dev repo — prune only from live plugin cache.
  if [[ "$(cd "$plugin_root" && pwd -P)" != "$(cd "$REPO_ROOT" && pwd -P)" ]]; then
    rm -rf "${plugin_root}/host-bundles"
  fi
  if [[ -d "${plugin_root}/agents" ]]; then
    find "${plugin_root}/agents" -mindepth 1 -maxdepth 1 -type d ! -name 'claude' -exec rm -rf {} +
  fi
}

sync_silver_bullet_skill_cache() {
  local cache_root="${CLAUDE_SB_PLUGIN_CACHE}"
  local current_version_dir=""
  local source_root
  source_root="$(sb_agent_bundle_root "$REPO_ROOT" claude)"

  [[ -d "$cache_root" ]] || return 0
  current_version_dir="$(sb_plugin_cache_latest_version_dir "$cache_root" 2>/dev/null || true)"
  [[ -n "$current_version_dir" ]] || return 0

  rm -rf "${current_version_dir}/commands"
  prune_claude_cross_host_agent_surfaces "$current_version_dir"

  if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 && -d "$source_root" ]]; then
    rm -rf "${current_version_dir}/skills"
    mkdir -p "${current_version_dir}/agents/claude"
    rsync -a --delete "${source_root}/" "${current_version_dir}/agents/claude/"
  elif [[ -d "${current_version_dir}/skills" && ! -L "${current_version_dir}/skills" ]]; then
    rm -rf "${current_version_dir}/skills"
  fi

  prune_claude_cross_host_agent_surfaces "$current_version_dir"

  if [[ -d "${current_version_dir}/agents/claude" ]]; then
    ln -sfn "agents/claude" "${current_version_dir}/skills"
  fi
}

# Opt-in (--git-https-rewrite or CLAUDE_GIT_HTTPS_REWRITE=1): the git processes this
# installer starts (the claude CLI's marketplace clone) reach GitHub over HTTPS instead of
# SSH. The rewrite lives in GIT_CONFIG_* variables of this process only; the user's global
# git config, and with it every other repository's remotes, is never changed (R7-13).
enable_scoped_github_https_rewrite() {
  [[ "$CLAUDE_GIT_HTTPS_REWRITE" == "1" ]] || return 0

  local count="${GIT_CONFIG_COUNT:-0}"
  [[ "$count" =~ ^[0-9]+$ ]] || count=0
  export "GIT_CONFIG_KEY_${count}=url.https://github.com/.insteadOf" "GIT_CONFIG_VALUE_${count}=git@github.com:"
  count=$((count + 1))
  export "GIT_CONFIG_KEY_${count}=url.https://github.com/.insteadOf" "GIT_CONFIG_VALUE_${count}=ssh://git@github.com/"
  export GIT_CONFIG_COUNT=$((count + 1))
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge-legacy-plugins) PURGE_LEGACY_PLUGINS=1; shift ;;
    --public-release) PUBLIC_RELEASE_ONLY=1; shift ;;
    --git-https-rewrite) CLAUDE_GIT_HTTPS_REWRITE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$CLAUDE_BIN" ]] || [[ ! -x "$CLAUDE_BIN" ]]; then
  printf 'ERROR: claude CLI not found in PATH\n' >&2
  exit 1
fi

if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
  CLAUDE_SB_MARKETPLACE_SOURCE="$CLAUDE_SB_PUBLIC_MARKETPLACE_SOURCE"
elif is_explicit_claude_source; then
  printf 'install-claude: using explicitly selected marketplace source CLAUDE_SB_MARKETPLACE_SOURCE=%s\n' "$CLAUDE_SB_MARKETPLACE_SOURCE" >&2
fi

enable_scoped_github_https_rewrite
ensure_marketplace_ready "$SB_MARKETPLACE_NAME" "$CLAUDE_SB_MARKETPLACE_SOURCE" "$CLAUDE_SB_MARKETPLACE_PLUGIN"
if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 ]]; then
  render_agent_bundle "claude"
  prune_claude_cross_host_agent_surfaces "$REPO_ROOT"
fi

if [[ "$PURGE_LEGACY_PLUGINS" -eq 1 ]]; then
  purge_legacy_plugins
fi

for plugin_id in "${TARGET_PLUGINS[@]}"; do
  refresh_plugin_install "$plugin_id"
done

refresh_silver_bullet_install_alias
sync_silver_bullet_settings_paths
if [[ -x "${REPO_ROOT}/scripts/prune-stale-claude-user-hooks.sh" ]]; then
  bash "${REPO_ROOT}/scripts/prune-stale-claude-user-hooks.sh" >&2 || true
fi
if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 ]]; then
  sync_silver_bullet_hook_cache
fi
sync_silver_bullet_skill_cache

if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
  printf 'Claude marketplace refreshed from public source %s\n' "$CLAUDE_SB_MARKETPLACE_SOURCE"
else
  printf 'Claude marketplaces registered from %s\n' "$REPO_ROOT"
fi
