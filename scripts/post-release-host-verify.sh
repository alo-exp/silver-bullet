#!/usr/bin/env bash
# Post-release tri-host verification — clean uninstall, fresh install, smoke, marker.
#
# Mandatory after gh release create (see skills/silver-create-release, pre-release-quality-gate Stage 5).
#
# Usage:
#   bash scripts/post-release-host-verify.sh
#   bash scripts/post-release-host-verify.sh --version v0.51.3 --host codex
#   bash scripts/post-release-host-verify.sh --skip-smoke
#
# Writes per-host markers under the isolated root's post-release-verify/ dir.
# Every install/uninstall/smoke writes only inside an isolated HOME created
# by this script (SB_POST_RELEASE_ISOLATED_ROOT); the operator's HOME is
# never written. A failing install, an absent host CLI, a skipped mandatory
# stage, a wrong/stale payload or lost user setting is a failure. Absent
# CLIs and skipped stages may be reported as unavailable only under
# SB_DIAGNOSTICS_ONLY=1, whose markers never read status=pass.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
export SB_POST_RELEASE_REPO_ROOT="$REPO_ROOT"
export SB_PRE_RELEASE_REPO_ROOT="$REPO_ROOT"

# shellcheck source=scripts/lib/post-release-uninstall.sh
source "${SCRIPT_DIR}/lib/post-release-uninstall.sh"
# shellcheck source=scripts/lib/pre-release-host-isolation.sh
source "${SCRIPT_DIR}/lib/pre-release-host-isolation.sh"

if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
fi

VERSION="${SB_POST_RELEASE_VERSION:-}"
HOST_FILTER=all
SKIP_SMOKE=0
PUBLIC_RELEASE=0
INSTALL_REPO=""
INSTALL_REPO_TMP=""
TAG_COMMIT=""
DIAGNOSTICS_ONLY="${SB_DIAGNOSTICS_ONLY:-0}"
# Persist a caller-pinned isolated root (the test harness and supervising
# runs read the markers back from it); a root this script creates is removed
# on exit, and its path is announced on stdout.
ISOLATED_ROOT_PINNED="${SB_POST_RELEASE_ISOLATED_ROOT:-}"
ISOLATED_ROOT=""
OPERATOR_HOME="${HOME}"

usage() {
  cat <<'USAGE'
Usage: scripts/post-release-host-verify.sh [--version TAG] [--host codex|claude|all] [--skip-smoke] [--public-release]

Per host, inside an isolated HOME created by this script (never the operator HOME):
  1. Uninstall SB only (preserve rtk, context-mode, and other non-SB hooks)
  2. Fresh install from a checkout of the release tag (never the working tree)
  3. Install smoke (sb-diagnostics) + RC fresh cell (isolated delegate smoke), both from that checkout
  4. Write marker under ${SB_POST_RELEASE_ISOLATED_ROOT}/post-release-verify/
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="$2"; shift 2 ;;
    --host) HOST_FILTER="$2"; shift 2 ;;
    --skip-smoke) SKIP_SMOKE=1; shift ;;
    --public-release) PUBLIC_RELEASE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$HOST_FILTER" in
  all|codex|claude) ;;
  *) printf 'Unknown host: %s\n' "$HOST_FILTER" >&2; usage >&2; exit 2 ;;
esac

if [[ -z "$VERSION" ]]; then
  VERSION="$(git -C "$REPO_ROOT" describe --tags --abbrev=0 2>/dev/null || true)"
fi
[[ -n "$VERSION" ]] || { printf 'ERROR: could not resolve release version\n' >&2; exit 1; }
VERSION="v${VERSION#v}"

# The release is the tag, not this checkout: package.json keeps the released version long
# after later commits, and the working tree may hold uncommitted edits. Every host is
# installed, diagnosed and smoke-tested from a detached clone of the tagged commit (a real
# git checkout, so installers that record the installed commit see the tag's).
resolve_install_repo() {
  TAG_COMMIT="$(git -C "$REPO_ROOT" rev-parse --verify --quiet "refs/tags/${VERSION}^{commit}" 2>/dev/null || true)"
  if [[ -z "$TAG_COMMIT" ]]; then
    printf 'ERROR: release tag %s not found in %s (git fetch --tags); post-release verification installs the released tag, never the working tree\n' "$VERSION" "$REPO_ROOT" >&2
    exit 1
  fi
  INSTALL_REPO_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sb-post-release-install.XXXXXX")"
  INSTALL_REPO="${INSTALL_REPO_TMP}/silver-bullet"
  git clone -q --local --no-checkout "$REPO_ROOT" "$INSTALL_REPO"
  git -C "$INSTALL_REPO" -c advice.detachedHead=false checkout -q --detach "$TAG_COMMIT"
}

cleanup_install_repo() {
  if [[ -n "$INSTALL_REPO_TMP" && -d "$INSTALL_REPO_TMP" ]]; then
    rm -rf "$INSTALL_REPO_TMP"
  fi
  if [[ -z "${ISOLATED_ROOT_PINNED:-}" && -n "${ISOLATED_ROOT:-}" && -d "$ISOLATED_ROOT" ]]; then
    rm -rf "$ISOLATED_ROOT"
  fi
}

# The trap is in place before the temporary directory exists, so a failing clone or
# checkout cannot leak it.
trap cleanup_install_repo EXIT
resolve_install_repo

# Isolated root: honoured when the caller (a test or a supervising run) pins
# SB_POST_RELEASE_ISOLATED_ROOT; otherwise created by this script under TMPDIR.
# Markers and every host write live here; the operator HOME is only read for
# the pre-isolation runtime-paths resolution above, never written.
if [[ -n "${SB_POST_RELEASE_ISOLATED_ROOT:-}" ]]; then
  ISOLATED_ROOT="$SB_POST_RELEASE_ISOLATED_ROOT"
  mkdir -p "$ISOLATED_ROOT"
else
  ISOLATED_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sb-post-release-isolated.XXXXXX")"
  SB_POST_RELEASE_ISOLATED_ROOT="$ISOLATED_ROOT"
  export SB_POST_RELEASE_ISOLATED_ROOT
fi
printf 'SB_POST_RELEASE_ISOLATED_ROOT=%s\n' "$ISOLATED_ROOT"
printf 'isolated HOME: %s (operator HOME %s is never written)\n' "$ISOLATED_ROOT" "$OPERATOR_HOME"

marker_dir_for_host() {
  # Markers live inside the isolated root, keyed <isolated>/.<host>/.silver-bullet/post-release-verify/<host>
  # (the same shape the operator-home layout had), so nothing is written to the operator HOME.
  local host="$1"
  printf '%s/.%s/.silver-bullet/post-release-verify\n' "$ISOLATED_ROOT" "$host"
}

write_marker() {
  local host="$1" status="$2" detail="${3:-}"
  local dir file
  dir="$(marker_dir_for_host "$host")"
  mkdir -p "$dir"
  file="${dir}/${host}"
  {
    printf 'host=%s\nversion=%s\nstatus=%s\n' "$host" "$VERSION" "$status"
    printf 'commit=%s\n' "$TAG_COMMIT"
    printf 'timestamp=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [[ -n "$detail" ]] && printf 'detail=%s\n' "$detail"
  } >"$file"
}

host_install_args() {
  local host="$1"
  case "$host" in
    claude) printf '%s\n' --purge-legacy-plugins ;;
    codex) printf '%s\n' --purge-legacy-skills ;;
  esac
  [[ "$PUBLIC_RELEASE" -eq 1 ]] && printf '%s\n' --public-release
}

run_fresh_install() {
  local host="$1" script arg
  script="${INSTALL_REPO}/scripts/install-${host}.sh"
  [[ -f "$script" ]] || { printf 'ERROR: missing %s\n' "$script" >&2; return 1; }
  local -a extra=()
  while IFS= read -r arg; do
    [[ -n "$arg" ]] && extra+=("$arg")
  done < <(host_install_args "$host")
  # codex and claude always get at least their purge flag; the expansion stays safe for an empty list on Bash 3.2
  RTK_DISABLED=1 bash "$script" ${extra[@]+"${extra[@]}"}
}

run_install_smoke() {
  local host="$1"
  export SILVER_BULLET_RUNTIME="$host"
  case "$host" in
    codex) export SILVER_BULLET_RUNTIME=codex ;;
    claude) export SILVER_BULLET_RUNTIME=claude ;;
  esac
  SB_DIAG_SMOKE=1 RTK_DISABLED=1 bash "${INSTALL_REPO}/scripts/sb-diagnostics.sh" >/dev/null
}

# The RC cell reinstalls from the tree it runs from (scripts/lib/host-smoke-cell.sh), so it
# runs from the tag checkout too.
run_rc_fresh_smoke() {
  local host="$1"
  RTK_DISABLED=1 bash "${INSTALL_REPO}/scripts/run-rc-validation-matrix.sh" --host "$host" --mode fresh
}

# Installed payload identity under the isolated HOME ("version<TAB>exe" or empty).
# Mirrors scripts/lib/host-smoke-cell.sh: registry version first, versioned
# cache dir as fallback; exe is the versioned copy's scripts/silver-bullet.
pr_installed_payload() {
  local host="$1" registry="" plugin_id="" cache_root="" version="" exe="" alias=""
  case "$host" in
    codex)
      registry="${HOME}/.codex/plugins/installed_plugins.json"; plugin_id="silver-bullet@alo-labs-codex"
      cache_root="${HOME}/.codex/plugins/cache/alo-labs-codex/silver-bullet" ;;
    claude)
      registry="${HOME}/.claude/plugins/installed_plugins.json"; plugin_id="silver-bullet@alo-labs"
      cache_root="${HOME}/.claude/plugins/cache/alo-labs/silver-bullet" ;;
  esac
  if [[ -f "$registry" ]]; then
    version="$(jq -r --arg id "$plugin_id" '.plugins[$id][0].version // empty' "$registry" 2>/dev/null)"
  fi
  alias="${cache_root}/current"
  if [[ -L "$alias" ]] && [[ -d "$alias" ]]; then
    exe="$(cd "$alias" 2>/dev/null && pwd -P)/scripts/silver-bullet"
    if [[ -z "$version" ]]; then version="$(cd "$alias" 2>/dev/null && pwd -P)"; version="${version##*/}"; fi
  fi
  [[ -n "$version" && -n "$exe" && -x "$exe" ]] || return 1
  printf '%s\t%s\n' "$version" "$exe"
}

pr_seed_setting() {
  local host="$1"
  case "$host" in
    codex) mkdir -p "${HOME}/.codex"; printf '[model]\nname = "operator-keep"\n' >"${HOME}/.codex/config.toml" ;;
    claude) mkdir -p "${HOME}/.claude"; printf '{"theme":"operator-keep"}\n' >"${HOME}/.claude/settings.json" ;;
  esac
}

pr_setting_preserved() {
  local host="$1"
  case "$host" in
    codex) grep -qxF 'name = "operator-keep"' "${HOME}/.codex/config.toml" 2>/dev/null ;;
    claude) grep -qxF '{"theme":"operator-keep"}' "${HOME}/.claude/settings.json" 2>/dev/null ;;
  esac
}

pr_host_bin() { case "$1" in
  codex) printf '%s\n' "${CODEX_BIN:-codex}" ;;
  claude) printf '%s\n' "${CLAUDE_BIN:-claude}" ;;
esac; }

pr_cli_present() {
  local bin
  bin="$(pr_host_bin "$1")"
  if [[ "$bin" == /* ]]; then
    [[ -x "$bin" ]]
  else
    command -v "$bin" >/dev/null 2>&1
  fi
}

# Begin isolated host home: HOME, CODEX_HOME_ROOT, CLAUDE_HOME, CLAUDE_CONFIG_DIR,
# CODEX_HOME, SB_RUNTIME_STATE_DIR all point inside ISOLATED_ROOT/<host> for this host.
# The operator's original variables are saved by the caller and never written.
pr_begin_host() {
  local host="$1" root
  root="${ISOLATED_ROOT}/${host}"
  mkdir -p "$root"
  export HOME="$root"
  export CODEX_HOME_ROOT="$root"
  export CLAUDE_HOME="${root}/.claude"
  export CLAUDE_CONFIG_DIR="${root}/.claude"
  export CODEX_HOME="${root}/.codex"
  export SB_RUNTIME_STATE_DIR="${root}/.silver-bullet"
  export SB_RUNTIME_PRESERVE_STATE_DIR=1
  export SILVER_BULLET_RUNTIME="$host"
  if [[ -f "${INSTALL_REPO}/hooks/lib/runtime-paths.sh" ]]; then
    # shellcheck source=hooks/lib/runtime-paths.sh
    source "${INSTALL_REPO}/hooks/lib/runtime-paths.sh" >/dev/null 2>&1
  fi
}

verify_host() {
  local host="$1"
  local uninstall_ok=FAIL install_ok=FAIL diag_ok=SKIP rc_ok=SKIP final=FAIL

  printf '\n[post-release-verify] === %s (%s) ===\n' "$host" "$VERSION"
  pr_begin_host "$host"
  pr_seed_setting "$host"

  if ! pr_cli_present "$host"; then
    if [[ "$DIAGNOSTICS_ONLY" == "1" ]]; then
      printf 'SKIP: post-release-verify %s (host CLI unavailable: %s)\n' "$host" "$host"
      write_marker "$host" diagnostics-only "host-cli-unavailable"
      printf 'host=%s uninstall=SKIP install=SKIP diag=SKIP rc=SKIP result=SKIP\n' "$host"
      return 2
    fi
    printf 'FAIL: post-release-verify %s (host CLI unavailable: %s)\n' "$host" "$host"
    write_marker "$host" fail "host-cli-unavailable"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' "$host" "$uninstall_ok" "$install_ok" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi

  local prior_payload=""
  prior_payload="$(pr_installed_payload "$host" || true)"

  if sb_post_release_uninstall_host "$host"; then
    uninstall_ok=PASS
  else
    write_marker "$host" fail "uninstall"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "$install_ok" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi

  local install_exit=0 payload="" expected="${VERSION#v}" prior_exe=""
  run_fresh_install "$host" || install_exit=$?
  if [[ "$install_exit" -ne 0 ]]; then
    printf 'FAIL: post-release-verify %s (install failed with exit %s)\n' "$host" "$install_exit"
    write_marker "$host" fail "install"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "FAIL" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi
  payload="$(pr_installed_payload "$host" || true)"
  if [[ -z "$payload" ]]; then
    printf 'FAIL: post-release-verify %s (installed payload is stale)\n' "$host"
    write_marker "$host" fail "stale-payload"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "FAIL" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi
  if [[ "${payload%%$'\t'*}" != "$expected" ]]; then
    printf 'FAIL: post-release-verify %s (installed payload is stale (expected %s, got %s))\n' "$host" "$expected" "${payload%%$'\t'*}"
    write_marker "$host" fail "version-mismatch"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "FAIL" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi
  if [[ -n "$prior_payload" && "${prior_payload%%$'\t'*}" != "$expected" ]]; then
    prior_exe="${prior_payload#*$'\t'}"; prior_exe="${prior_exe%%$'\t'*}"
    if [[ "${payload#*$'\t'}" == "$prior_exe" ]]; then
      printf 'FAIL: post-release-verify %s (installed payload is non-distinct (expected %s, got %s))\n' "$host" "$expected" "${payload%%$'\t'*}"
      write_marker "$host" fail "version-mismatch"
      printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
        "$host" "$uninstall_ok" "FAIL" "$diag_ok" "$rc_ok" "$final"
      return 1
    fi
  fi
  install_ok=PASS
  if ! pr_setting_preserved "$host"; then
    printf 'FAIL: post-release-verify %s (settings not preserved)\n' "$host"
    write_marker "$host" fail "settings"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "$install_ok" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi
  printf 'settings: PASS\n'

  if [[ "$SKIP_SMOKE" -eq 1 ]]; then
    if [[ "$DIAGNOSTICS_ONLY" == "1" ]]; then
      printf 'SKIP: post-release-verify %s (mandatory smoke skipped)\n' "$host"
      write_marker "$host" diagnostics-only "install-or-diagnostics-skipped"
      printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=SKIP\n' \
        "$host" "$uninstall_ok" "$install_ok" "$diag_ok" "$rc_ok"
      return 2
    fi
    printf 'FAIL: post-release-verify %s (mandatory smoke skipped)\n' "$host"
    write_marker "$host" fail "install-or-diagnostics-skipped"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "$install_ok" "$diag_ok" "$rc_ok" "$final"
    return 1
  fi

  if run_install_smoke "$host"; then
    diag_ok=PASS
    printf 'diagnostics: PASS\n'
  else
    printf 'FAIL: post-release-verify %s (diagnostics failed)\n' "$host"
    write_marker "$host" fail "install-or-diagnostics"
    printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
      "$host" "$uninstall_ok" "FAIL" "FAIL" "$rc_ok" "$final"
    return 1
  fi

  if run_rc_fresh_smoke "$host"; then
    rc_ok=PASS
    final=PASS
    if [[ "$DIAGNOSTICS_ONLY" == "1" ]]; then
      write_marker "$host" diagnostics-only "fresh-smoke"
    else
      write_marker "$host" pass "fresh-smoke"
    fi
  else
    rc_ok=FAIL
    final=FAIL
    write_marker "$host" fail "rc-fresh"
  fi

  printf 'host=%s uninstall=%s install=%s diag=%s rc=%s result=%s\n' \
    "$host" "$uninstall_ok" "$install_ok" "$diag_ok" "$rc_ok" "$final"
  [[ "$final" == PASS ]]
}

PASS=0
FAIL=0
SKIPPED=0
for host in codex claude; do
  [[ "$HOST_FILTER" == all || "$HOST_FILTER" == "$host" ]] || continue
  vrc=0
  verify_host "$host" || vrc=$?
  if [[ "$vrc" -eq 0 ]]; then
    PASS=$((PASS + 1))
  elif [[ "$vrc" -eq 2 ]]; then
    SKIPPED=$((SKIPPED + 1))
  else
    FAIL=$((FAIL + 1))
  fi
done

printf '\nPost-release host verify: %s passed, %s failed (version %s)\n' "$PASS" "$FAIL" "$VERSION"
if [[ "$DIAGNOSTICS_ONLY" == "1" && "$SKIPPED" -gt 0 ]]; then
  printf 'diagnostics-only: %s skipped (never satisfies release acceptance)\n' "$SKIPPED"
fi
[[ "$FAIL" -eq 0 && "$PASS" -gt 0 || ( "$DIAGNOSTICS_ONLY" == "1" && "$FAIL" -eq 0 ) ]]
