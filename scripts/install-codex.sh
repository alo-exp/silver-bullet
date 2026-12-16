#!/usr/bin/env bash
set -euo pipefail
# Backups of user config made during this run keep the pre-install content (sb_host_config.py).
export SB_INSTALL_RUN_START="${SB_INSTALL_RUN_START:-$(date +%s)}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
_LIB="${SCRIPT_DIR}/lib/install-codex"
# shellcheck disable=SC2034  # read by the sourced lib/install-codex/config.sh
AGENT_RENDERER="${SCRIPT_DIR}/render-agent-bundle.py"
# shellcheck source=scripts/lib/agent-bundle-paths.sh
source "${REPO_ROOT}/scripts/lib/agent-bundle-paths.sh"
PURGE_LEGACY_SKILLS=0
PUBLIC_RELEASE_ONLY=0
HOOK_TRUST_SEED_ONLY=0
# Native Codex loads plugin-declared hooks directly, so merging the same SB
# hook bundle into ~/.codex/hooks.json duplicates delivery. Kay still relies on
# the merged user-hook surface, so keep merge enabled there unless explicitly
# overridden.
if [[ -n "${SB_CODEX_MERGE_USER_HOOKS:-}" ]]; then
  MERGE_USER_HOOKS="${SB_CODEX_MERGE_USER_HOOKS}"
elif [[ -n "${KAY_HOME:-}" ]]; then
  MERGE_USER_HOOKS=1
else
  MERGE_USER_HOOKS=0
fi
CODEX_BIN="${CODEX_BIN:-codex}"
CODEX_MARKETPLACE_SOURCE="${CODEX_MARKETPLACE_SOURCE:-https://github.com/alo-labs/agent-plugins}"
CODEX_MARKETPLACE_LEGACY_NAME="${CODEX_MARKETPLACE_LEGACY_NAME:-silver-bullet-local}"
CODEX_HOME_ROOT="${KAY_HOME:-${HOME}}"

for _mod in config marketplace package cache legacy skill-mirror plugin registry hooks path-rewrite; do
  # shellcheck source=/dev/null
  source "${_LIB}/${_mod}.sh"
done

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge-legacy-skills) PURGE_LEGACY_SKILLS=1; shift ;;
    --hook-trust-seed-only) HOOK_TRUST_SEED_ONLY=1; shift ;;
    --public-release) PUBLIC_RELEASE_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$HOOK_TRUST_SEED_ONLY" -eq 1 ]]; then
  # End-user `codex plugin add` installs raw plugin hooks (no adapter wrap).
  # Refresh Codex hook surface from marketplace/cache when present so
  # codex-hook-adapter.sh wraps SB hooks before trust seeding.
  marketplace_root="$(codex_marketplace_root)"
  if [[ -d "${marketplace_root}/plugins/silver-bullet" ]]; then
    rewrite_codex_bundle_host_paths
    normalize_codex_hook_async_flags
  fi
  SB_PROJECT_ROOT=""
  if SB_PROJECT_ROOT="$(find_silver_bullet_project_root)"; then
    seed_silver_bullet_hook_trust_state
  fi
  exit 0
fi

if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 ]]; then
  "${SCRIPT_DIR}/sync-codex-package.sh"
fi

if ! command -v "${CODEX_BIN}" >/dev/null 2>&1; then
  printf 'ERROR: codex CLI not found in PATH\n' >&2
  exit 1
fi

repair_silver_bullet_duplicate_trust_tables
remove_marketplace_if_present "${CODEX_MARKETPLACE_LEGACY_NAME}"
if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
  ensure_marketplace_registered "${CODEX_MARKETPLACE_SOURCE}"
  ensure_marketplace_snapshot "${CODEX_MARKETPLACE_SOURCE}"
else
  if [[ -n "${SB_CODEX_LOCAL_MARKETPLACE_SOURCE:-}" ]]; then
    printf 'install-codex: using explicitly selected local marketplace source SB_CODEX_LOCAL_MARKETPLACE_SOURCE=%s\n' "${SB_CODEX_LOCAL_MARKETPLACE_SOURCE}" >&2
  fi
  ensure_marketplace_registered "${SB_CODEX_LOCAL_MARKETPLACE_SOURCE:-$REPO_ROOT}"
fi
if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 ]]; then
  seed_marketplace_snapshot_if_missing
fi
refresh_marketplace "alo-labs-codex"
cleanup_legacy_marketplace_picker_surfaces
purge_legacy_silver_bullet_codex_alias
if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 ]]; then
  render_agent_bundle "claude"
  render_agent_bundle "codex"
  local_marketplace_root="$(codex_marketplace_root)"
  if [[ "$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$local_marketplace_root")" != "$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$REPO_ROOT")" ]]; then
    sync_marketplace_package_surface
    sync_marketplace_package_snapshot
  fi
fi
if ! marketplace_has_fat_silver_bullet_package; then
  prune_stale_silver_bullet_cache_versions
  if ! hydrate_silver_bullet_from_thin_manifest; then
    printf 'ERROR: Codex thin marketplace source could not be fetched/materialised; refusing to fall back to the local checkout on the public path.\n' >&2
    printf 'ERROR: Silver Bullet installed package is missing internal skill-source/ at %s\n' "$(silver_bullet_cache_version_dir 2>/dev/null || echo '<unknown cache dir>')" >&2
    exit 1
  fi
  if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
    thin_cache_dir="$(silver_bullet_cache_version_dir 2>/dev/null || true)"
    if [[ -n "$thin_cache_dir" && -d "$thin_cache_dir" ]]; then
      # Preserve the legacy package-surface wording for structurally broken
      # packages; the installer still fails closed on any violation.
      if [[ ! -d "${thin_cache_dir}/skill-source" ]]; then
        validate_silver_bullet_skill_surface "installed package" "$thin_cache_dir" || true
      fi
      if [[ ! -f "${SCRIPT_DIR}/validate-host-install-surface.sh" ]]; then
        printf 'ERROR: Codex thin install cannot be validated; missing %s.\n' "${SCRIPT_DIR}/validate-host-install-surface.sh" >&2
        if [[ ! -d "${thin_cache_dir}/skill-source" ]]; then
          printf 'ERROR: Silver Bullet installed package is missing internal skill-source/ at %s\n' "${thin_cache_dir}/skill-source" >&2
        fi
        exit 1
      fi
      bash "${SCRIPT_DIR}/validate-host-install-surface.sh" --cache-root "$thin_cache_dir" --host codex >/dev/null || {
        printf 'ERROR: Codex thin install failed validation; refusing to keep an unresolved install.\n' >&2
        if [[ ! -d "${thin_cache_dir}/skill-source" ]]; then
          printf 'ERROR: Silver Bullet installed package is missing internal skill-source/ at %s\n' "${thin_cache_dir}/skill-source" >&2
        fi
        exit 1
      }
    fi
  fi
fi
materialize_silver_bullet_package
if [[ "$PUBLIC_RELEASE_ONLY" -eq 0 ]] && marketplace_has_fat_silver_bullet_package; then
  sync_materialized_package_surface
fi
sanitize_codex_package_surface
sync_codex_cache_package_surface
prune_stale_silver_bullet_cache_versions
refresh_silver_bullet_current_alias
if [[ ! -e "${CODEX_HOME_ROOT}/.codex/plugins/cache/alo-labs-codex/silver-bullet/current" ]]; then
  refresh_silver_bullet_current_alias || true
fi
prune_legacy_silver_bullet_picker_surfaces
if [[ "$PURGE_LEGACY_SKILLS" -eq 1 ]]; then
  purge_legacy_silver_bullet_standalone_skills
fi
sync_silver_bullet_skill_cache
if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
  "$CODEX_BIN" plugin add silver-bullet@alo-labs-codex >/dev/null 2>&1 || true
  # The host CLI re-materialises the package verbatim (including any
  # Claude-only agents/* surface the thin snapshot carries, which the text
  # sanitizer does not prune); re-apply the Codex sanitizer so the installed
  # cache stays Codex-clean.
  codex_cache_dir="$(silver_bullet_cache_version_dir 2>/dev/null || true)"
  if [[ -n "$codex_cache_dir" && -d "$codex_cache_dir" ]]; then
    rm -rf -- "$codex_cache_dir/agents" "$codex_cache_dir/host-bundles"
    sanitize_codex_cache_copy "$codex_cache_dir"
    # The host re-materialises the raw package; prove the re-pruned copy
    # still validates before reporting success.
    if [[ -f "${SCRIPT_DIR}/validate-host-install-surface.sh" ]]; then
      if ! bash "${SCRIPT_DIR}/validate-host-install-surface.sh" --cache-root "$codex_cache_dir" --host codex >/dev/null; then
        printf 'ERROR: Codex public install failed validation after host re-materialisation; refusing to keep an unresolved install.\n' >&2
        exit 1
      fi
    else
      printf 'ERROR: Codex public install cannot be validated; missing %s.\n' "${SCRIPT_DIR}/validate-host-install-surface.sh" >&2
      exit 1
    fi
  fi
fi
sync_silver_bullet_native_codex_skill_mirror
install_silver_bullet_codex_cli
rewrite_codex_bundle_host_paths
sync_codex_installed_plugin_registry_paths
normalize_codex_hook_async_flags
ensure_feature_enabled "plugin_hooks"
remove_plugin_enabled "silver@alo-labs-codex"
purge_legacy_silver_bullet_hooks_from_user_config

SB_PROJECT_ROOT=""
if SB_PROJECT_ROOT="$(find_silver_bullet_project_root)"; then
  ensure_plugin_enabled "silver-bullet@alo-labs-codex"
  ensure_silver_bullet_registry_entry
  validate_silver_bullet_skill_surface "installed package alias" "${CODEX_HOME_ROOT}/.codex/plugins/cache/alo-labs-codex/silver-bullet/current"
  if [[ "$MERGE_USER_HOOKS" == "1" ]]; then
    merge_silver_bullet_hooks_into_user_config
  fi
else
  # Plugin enablement in ~/.codex/config.toml is global: running the installer from
  # some other directory must neither enable nor disable Silver Bullet for every
  # project (R7-10). An existing [plugins."silver-bullet@alo-labs-codex"] stays.
  printf 'Skipping Silver Bullet plugin auto-enable outside a Silver Bullet project root (existing Codex enablement left unchanged).\n'
fi

if [[ -n "$SB_PROJECT_ROOT" ]]; then
  seed_silver_bullet_hook_trust_state
fi

scrub_legacy_silver_bullet_traces

if [[ "$PUBLIC_RELEASE_ONLY" -eq 1 ]]; then
  printf 'Codex marketplace refreshed from published source %s\n' "${CODEX_MARKETPLACE_SOURCE}"
else
  printf 'Codex marketplace registered from %s\n' "${REPO_ROOT}"
fi
