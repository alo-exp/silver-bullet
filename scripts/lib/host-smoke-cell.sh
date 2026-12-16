#!/usr/bin/env bash
# Shared host smoke cell — fresh | upgrade | structural-only.
#
# Release-scope cells fail on every real failure: an unresolvable or
# uncheckoutable previous tag, any install exit != 0 (seed, upgrade or
# reinstall), a payload that does not report the expected version at a
# versioned executable path, loss of a seeded user setting, a stale
# cached payload, a skipped mandatory stage, or diagnostics/claims
# failure. An absent host CLI is "unavailable" only in the explicit
# diagnostics-only scope, which never prints PASS and so can never
# satisfy release acceptance. All installs run under an isolated HOME
# the script creates; the operator's HOME is never read for config and
# never written.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
export SB_PRE_RELEASE_REPO_ROOT="$REPO_ROOT"
# shellcheck source=scripts/lib/pre-release-host-isolation.sh
source "${SCRIPT_DIR}/pre-release-host-isolation.sh"
# shellcheck source=scripts/lib/agent-bundle-paths.sh
source "${SCRIPT_DIR}/agent-bundle-paths.sh"

HOST=""
MODE=""
SCOPE="default"
RUN_CLAIMS=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) HOST="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --scope) SCOPE="$2"; shift 2 ;;
    *) exit 2 ;;
  esac
done
[[ -n "$HOST" && -n "$MODE" ]] || exit 2

case "$SCOPE" in
  tri-host|rc) RUN_CLAIMS=1 ;;
esac

SB_PRE_RELEASE_SMOKE_ROOT="$(sb_smoke_root)"
export SB_PRE_RELEASE_SMOKE_ROOT
trap sb_smoke_cleanup EXIT

host_bin() { case "$1" in
  codex) printf '%s\n' "${CODEX_BIN:-codex}" ;;
  claude) printf '%s\n' "${CLAUDE_BIN:-claude}" ;;
esac; }

host_install() { case "$1" in
  codex) bash "${REPO_ROOT}/scripts/install-codex.sh" ;;
  claude) bash "${REPO_ROOT}/scripts/install-claude.sh" ;;
esac; }

begin_host() { case "$1" in
  codex) sb_smoke_begin_codex ;;
  claude) sb_smoke_begin_claude ;;
esac; }

# Installed-payload identity for a host under the isolated HOME ($HOME):
# prints "version<TAB>executable-path<TAB>stamp". Version prefers the registry
# record (installed_plugins.json) and falls back to the versioned cache
# directory the `current` alias resolves to. The executable is the
# versioned cache copy's scripts/silver-bullet, so distinct versions
# live at distinct paths; a stale `current` alias reports the stale
# version and path.
installed_payload() {
  local host="$1" registry="" plugin_id="" cache_root="" version="" exe="" alias="" stamp="" stamp_file=""
  case "$host" in
    codex)
      registry="${HOME}/.codex/plugins/installed_plugins.json"
      plugin_id="silver-bullet@alo-labs-codex"
      cache_root="${HOME}/.codex/plugins/cache/alo-labs-codex/silver-bullet" ;;
    claude)
      registry="${HOME}/.claude/plugins/installed_plugins.json"
      plugin_id="silver-bullet@alo-labs"
      cache_root="${HOME}/.claude/plugins/cache/alo-labs/silver-bullet" ;;
  esac
  if [[ -f "$registry" ]]; then
    version="$(jq -r --arg id "$plugin_id" '.plugins[$id][0].version // empty' "$registry" 2>/dev/null)"
  fi
  alias="${cache_root}/current"
  if [[ -L "$alias" ]] && [[ -d "$alias" ]]; then
    exe="$(cd "$alias" 2>/dev/null && pwd -P)/scripts/silver-bullet"
    if [[ -z "$version" ]]; then
      version="$(cd "$alias" 2>/dev/null && pwd -P)"; version="${version##*/}"
    fi
  fi
  [[ -n "$version" && -n "$exe" && -x "$exe" ]] || return 1
  # Stamp: registry mtime when present, else the executable's mtime. Two reads
  # compare equal only when nothing was (re)installed in between, so a
  # reinstall that exits 0 but writes nothing is still a failure (the payload
  # left on disk reports the right version, but it is not the reinstall's).
  stamp_file="$exe"
  [[ -f "$registry" ]] && stamp_file="$registry"
  # GNU stat format (%y carries nanoseconds) first, then BSD %Fm.
  stamp="$(stat -c %y "$stamp_file" 2>/dev/null)"
  if [[ -z "$stamp" ]]; then
    stamp="$(stat -f %Fm "$stamp_file" 2>/dev/null)"
  fi
  printf '%s\t%s\t%s\n' "$version" "$exe" "$stamp"
}

repo_version() {
  local root="$1" plugin=""
  case "$HOST" in
    claude) plugin="${root}/.claude-plugin/plugin.json" ;;
    *) plugin="${root}/plugins/silver-bullet/.codex-plugin/plugin.json" ;;
  esac
  if [[ -f "$plugin" ]]; then
    jq -r '.version // empty' "$plugin"
    return 0
  fi
  if [[ -f "${root}/package.json" ]]; then
    jq -r '.version // empty' "${root}/package.json"
    return 0
  fi
  # No readable version file: print nothing; callers fail on the empty result.
  printf ''
  return 0
}

seed_setting() {
  local host="$1"
  case "$host" in
    codex)
      mkdir -p "${HOME}/.codex"
      printf '[model]\nname = "operator-keep"\n' >"${HOME}/.codex/config.toml" ;;
    claude)
      mkdir -p "${HOME}/.claude"
      printf '{"theme":"operator-keep"}\n' >"${HOME}/.claude/settings.json" ;;
  esac
}

setting_preserved() {
  local host="$1"
  case "$host" in
    codex) grep -qxF 'name = "operator-keep"' "${HOME}/.codex/config.toml" 2>/dev/null ;;
    claude) grep -qxF '{"theme":"operator-keep"}' "${HOME}/.claude/settings.json" 2>/dev/null ;;
  esac
}

cell_fail() {
  printf 'FAIL: host-smoke-cell %s %s (%s)\n' "$HOST" "$MODE" "$1"
  exit 1
}

run_install_cell() {
  local host="$1" mode="$2" tag="" checkout="" prior_version="" prior_exe=""
  local new_version="" new_exe="" new_stamp="" payload="" rc=0
  begin_host "$host"
  seed_setting "$host"

  if [[ "$mode" == "upgrade" ]]; then
    tag="$(sb_smoke_resolve_previous_tag 2>/dev/null || true)"
    if [[ -z "$tag" ]]; then
      cell_fail "previous tag unresolvable: ${SB_RC_PREVIOUS_TAG:-}"
    fi
    checkout="$(sb_smoke_root)/prior-tag"
    rm -rf "$checkout"
    if ! sb_smoke_checkout_at_tag "$tag" "$checkout" >/dev/null 2>&1; then
      cell_fail "previous tag unresolvable: ${tag}"
    fi
    prior_version="$(repo_version "$checkout")"
    if [[ -z "$prior_version" ]]; then
      cell_fail "prior payload version unknown: ${tag}"
    fi
    rc=0
    case "$host" in
      codex)
        SB_PRE_RELEASE_REPO_ROOT="$checkout" bash "${checkout}/scripts/install-codex.sh" >/dev/null 2>&1 || rc=$? ;;
      claude)
        SB_PRE_RELEASE_REPO_ROOT="$checkout" bash "${checkout}/scripts/install-claude.sh" >/dev/null 2>&1 || rc=$?
        ;;
    esac
    export SB_PRE_RELEASE_REPO_ROOT="$REPO_ROOT"
    if [[ "$rc" -ne 0 ]]; then
      cell_fail "seed install failed"
    fi
    payload="$(installed_payload "$host" || true)"
    if [[ -z "$payload" ]]; then
      cell_fail "prior payload missing after seed install"
    fi
    prior_exe="${payload#*$'\t'}"; prior_exe="${prior_exe%%$'\t'*}"
    if [[ "${payload%%$'\t'*}" != "$prior_version" ]]; then
      cell_fail "prior payload version mismatch (expected ${prior_version}, got ${payload%%$'\t'*})"
    fi
    printf 'prior version=%s path=%s\n' "$prior_version" "$prior_exe"
    if ! setting_preserved "$host"; then
      cell_fail "settings not preserved"
    fi
  fi

  rc=0
  host_install "$host" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    cell_fail "install failed"
  fi

  if [[ "$mode" == "upgrade" ]]; then
    new_version="$(repo_version "$REPO_ROOT")"
    if [[ -z "$new_version" ]]; then
      cell_fail "new payload version unknown"
    fi
    payload="$(installed_payload "$host" || true)"
    if [[ -z "$payload" ]]; then
      cell_fail "new payload missing after upgrade install"
    fi
    new_exe="${payload#*$'\t'}"; new_exe="${new_exe%%$'\t'*}"
    new_stamp="${payload##*$'\t'}"
    if [[ "${payload%%$'\t'*}" != "$new_version" ]]; then
      cell_fail "installed payload is stale (expected ${new_version}, got ${payload%%$'\t'*})"
    fi
    if [[ "$new_exe" == "$prior_exe" && "$new_version" != "$prior_version" ]]; then
      cell_fail "new payload path is not distinct from prior payload path"
    fi
    printf 'new version=%s path=%s\n' "$new_version" "$new_exe"
    if ! setting_preserved "$host"; then
      cell_fail "settings not preserved"
    fi
    rc=0
    host_install "$host" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      cell_fail "re-install failed"
    fi
    payload="$(installed_payload "$host")"
    if [[ -z "$payload" || "${payload%%$'\t'*}" != "$new_version" || "${payload##*$'\t'}" == "$new_stamp" ]]; then
      cell_fail "new payload version mismatch after re-install"
    fi
    if ! setting_preserved "$host"; then
      cell_fail "settings not preserved"
    fi
  else
    # Fresh: the installed payload must be this tree's version, not a stale cache.
    new_version="$(repo_version "$REPO_ROOT")"
    payload="$(installed_payload "$host" || true)"
    if [[ -z "$payload" ]]; then
      cell_fail "installed payload is stale (none installed)"
    fi
    if [[ -n "$new_version" && "${payload%%$'\t'*}" != "$new_version" ]]; then
      cell_fail "installed payload is stale (expected ${new_version}, got ${payload%%$'\t'*})"
    fi
    if ! setting_preserved "$host"; then
      cell_fail "settings not preserved"
    fi
  fi

  rc=0
  SB_DIAG_SMOKE=1 SILVER_BULLET_RUNTIME="$host" bash "${REPO_ROOT}/scripts/sb-diagnostics.sh" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    cell_fail "diagnostics failed"
  fi
  printf 'diagnostics: PASS\n'
  if [[ "$RUN_CLAIMS" -eq 1 ]]; then
    rc=0
    RTK_DISABLED=1 bash "${REPO_ROOT}/scripts/claims-audit.sh" >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      cell_fail "claims audit failed"
    fi
  fi
}

case "$MODE" in
  fresh|upgrade)
    bin="$(host_bin "$HOST")"
    present=0
    if [[ -n "$bin" ]]; then
      if [[ "$bin" == /* ]]; then
        [[ -x "$bin" ]] && present=1
      else
        command -v "$bin" >/dev/null 2>&1 && present=1
      fi
    fi
    if [[ "$present" -ne 1 ]]; then
      if [[ "$SCOPE" == "diagnostics-only" ]]; then
        echo "SKIP: host-smoke-cell ${HOST} ${MODE} (host CLI unavailable)"
        exit 0
      fi
      cell_fail "host CLI unavailable: ${HOST}"
    fi
    run_install_cell "$HOST" "$MODE" ;;
  structural-only)
    bash "${REPO_ROOT}/scripts/validate-host-agnostic-core.sh" --repo-root "$REPO_ROOT"
    bash "${REPO_ROOT}/scripts/validate-host-install-surface.sh" --repo-root "$REPO_ROOT"
    bash "${REPO_ROOT}/scripts/validate-host-skill-surface.sh" --repo-root "$REPO_ROOT" ;;
  *)
    cell_fail "unknown mode" ;;
esac
printf 'PASS: host-smoke-cell %s %s\n' "$HOST" "$MODE"
