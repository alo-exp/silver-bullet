#!/usr/bin/env bash
# The "ensure Optimax" step of scripts/install-claude.sh and scripts/install-codex.sh: it runs after
# Silver Bullet is installed, honours --with-optimax / --no-optimax, prints the exact commands when it
# may not install, and never fails the Silver Bullet install. Fake host CLIs, sandboxed HOME.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

LOG="$TL_TMP/host.log"
LIST="$TL_TMP/list.json"
host_body='
printf "%s\n" "$*" >>"$FAKE_LOG"
case "$1 $2" in
  "plugin list") [[ -f "$FAKE_LIST_FILE" ]] && cat "$FAKE_LIST_FILE" || echo "[]"; exit 0 ;;
  "plugin install") [[ "$3" == optimax@* ]] && exit "${FAKE_RC_OPTIMAX:-0}"; exit 0 ;;
  "plugin add") exit "${FAKE_RC_OPTIMAX:-0}" ;;
esac
exit 0'
tl_stub claude "$host_body"
tl_stub codex "$host_body"

# ---------------- install-claude.sh ----------------
ROOT="$TL_TMP/repo"
mkdir -p "$ROOT/scripts" "$ROOT/.claude-plugin" "$ROOT/agents/claude/demo" "$ROOT/templates" "$ROOT/docs/generated"
cp "$TL_REPO_ROOT/scripts/install-claude.sh" "$ROOT/scripts/"
cp -R "$TL_REPO_ROOT/scripts/lib" "$ROOT/scripts/lib"
cp -R "$TL_REPO_ROOT/hooks" "$ROOT/hooks"
printf '{"version":"9.9.9"}\n' >"$ROOT/.claude-plugin/plugin.json"
printf '{}\n' >"$ROOT/templates/silver-bullet.config.json.default"
printf '{}\n' >"$ROOT/docs/apo-catalog.json"
printf '{}\n' >"$ROOT/docs/generated/atomic-flow-index.json"
printf '#!/usr/bin/env bash\n' >"$ROOT/scripts/phase-lock.sh"
printf 'skill\n' >"$ROOT/agents/claude/demo/SKILL.md"
printf 'import pathlib, sys\na = sys.argv[1:]\np = pathlib.Path(a[a.index("--dest-root") + 1]); p.mkdir(parents=True, exist_ok=True)\n' >"$ROOT/scripts/render-agent-bundle.py"

claude_install() {
  : >"$LOG"
  tl_run env CLAUDE_BIN="$TL_BIN/claude" FAKE_LOG="$LOG" FAKE_LIST_FILE="$LIST" "${ENVS[@]}" bash "$ROOT/scripts/install-claude.sh" "$@"
}
ENVS=()
rm -f "$LIST"

tl_run bash "$ROOT/scripts/install-claude.sh" --help
assert_contains "help documents --with-optimax" "$TL_OUT" "--with-optimax"
assert_contains "help documents --no-optimax" "$TL_OUT" "--no-optimax"

claude_install
assert_eq "default install exits 0 with Optimax missing and no tty" 0 "$TL_STATUS"
assert_contains "the exact Optimax install command is printed" "$TL_ERR" "claude plugin install optimax@alo-labs"
assert_contains "the exact marketplace command is printed" "$TL_ERR" "claude plugin marketplace add alo-labs/agent-plugins"
assert_not_contains "no Optimax install without consent" "$(<"$LOG")" "plugin install optimax@alo-labs"
assert_contains "the SB install itself still reports" "$TL_OUT" "Claude marketplaces registered from $ROOT"

claude_install --with-optimax
assert_eq "--with-optimax exits 0" 0 "$TL_STATUS"
assert_contains "--with-optimax installs Optimax" "$(<"$LOG")" "plugin install optimax@alo-labs"
sb_line="$(grep -n 'plugin install silver-bullet@alo-labs' "$LOG" | head -1 | cut -d: -f1)"
ox_line="$(grep -n 'plugin install optimax@alo-labs' "$LOG" | head -1 | cut -d: -f1)"
assert_eq "Optimax is ensured after Silver Bullet is installed" 1 "$([[ -n "$sb_line" && -n "$ox_line" && "$sb_line" -lt "$ox_line" ]] && echo 1 || echo 0)"
assert_contains "the agent is pointed at the context-stack skill" "$TL_ERR" "/optimax:context-stack"

ENVS=(FAKE_RC_OPTIMAX=1)
claude_install --with-optimax
assert_eq "a failing Optimax install never fails the SB install" 0 "$TL_STATUS"
assert_contains "the failure falls back to the manual commands" "$TL_ERR" "claude plugin install optimax@alo-labs"
ENVS=(SB_OPTIMAX_SKIP_INSTALL=1)
claude_install --with-optimax
assert_eq "SB_OPTIMAX_SKIP_INSTALL=1 exits 0" 0 "$TL_STATUS"
assert_not_contains "SB_OPTIMAX_SKIP_INSTALL=1 blocks --with-optimax" "$(<"$LOG")" "plugin install optimax@alo-labs"
ENVS=()

claude_install --no-optimax
assert_eq "--no-optimax exits 0" 0 "$TL_STATUS"
assert_not_contains "--no-optimax stays silent about Optimax installs" "$TL_ERR" "claude plugin install optimax@alo-labs"
assert_not_contains "--no-optimax installs nothing" "$(<"$LOG")" "optimax@alo-labs"
claude_install --with-optimax --no-optimax
assert_eq "conflicting flags are a usage error" 2 "$TL_STATUS"
assert_contains "the conflict is explained" "$TL_ERR" "--with-optimax and --no-optimax"

printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.5","enabled":true,"installPath":"/x"}]' >"$LIST"
claude_install --with-optimax
assert_eq "install with Optimax present exits 0" 0 "$TL_STATUS"
assert_not_contains "an installed Optimax is left alone" "$(<"$LOG")" "plugin install optimax@alo-labs"
assert_contains "the detected Optimax is reported" "$TL_ERR" "Optimax 0.7.5 is installed"
printf '%s\n' '[{"id":"optimax@alo-labs","version":"0.7.4","enabled":true,"installPath":"/x"}]' >"$LIST"
claude_install --with-optimax
assert_contains "an Optimax below the floor is updated" "$(<"$LOG")" "plugin update optimax@alo-labs"
rm -f "$LIST"

# ---------------- install-codex.sh ----------------
INSTALL="$TL_REPO_ROOT/scripts/install-codex.sh"
CH="$TL_TMP/codex-home"
MP="$CH/.codex/.tmp/marketplaces/alo-labs-codex"
PROJ="$TL_TMP/proj"
mkdir -p "$PROJ"
printf '{}\n' >"$PROJ/.silver-bullet.json"; : >"$PROJ/silver-bullet.md"
make_pkg() {
  local root="$1" s
  mkdir -p "$root/.codex-plugin" "$root/hooks" "$root/scripts"
  printf '{"name":"silver-bullet","version":"1.2.3"}\n' >"$root/.codex-plugin/plugin.json"
  for s in sb-init sb sb-feature; do
    mkdir -p "$root/skill-source/$s"
    printf -- '---\nname: %s\ndescription: d\n---\nbody\n' "$s" >"$root/skill-source/$s/SILVER_SOURCE"
  done
  printf 'rules\n' >"$root/hooks/core-rules.md"
  printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"${CLAUDE_PLUGIN_ROOT}/hooks/a.sh","async":true}]}]}}\n' >"$root/hooks/hooks.json"
  printf '#!/usr/bin/env bash\necho sb\n' >"$root/scripts/silver-bullet"
}
codex_install() {
  rm -rf "$CH"; mkdir -p "$CH/.codex"; make_pkg "$MP/plugins/silver-bullet"
  : >"$LOG"
  tl_run bash -c 'cd "$1"; shift; exec env "$@"' _ "$PROJ" HOME="$CH" CODEX_BIN="$TL_BIN/codex" FAKE_LOG="$LOG" FAKE_LIST_FILE="$TL_TMP/codex-list.json" "${ENVS[@]}" bash "$INSTALL" --public-release "$@"
}
printf '%s\n' '{"installed":[]}' >"$TL_TMP/codex-list.json"

tl_run bash "$INSTALL" --help
assert_contains "codex help documents --with-optimax" "$TL_OUT" "--with-optimax"
assert_contains "codex help documents --no-optimax" "$TL_OUT" "--no-optimax"

codex_install
assert_eq "codex default install exits 0 with Optimax missing" 0 "$TL_STATUS"
assert_contains "the exact codex install command is printed" "$TL_ERR" "codex plugin add optimax@alo-labs-codex"
assert_contains "the /hooks trust step is printed" "$TL_ERR" "optimax@alo-labs-codex:hooks/hooks.json:session_start:0:0"
assert_not_contains "no Optimax install without consent" "$(<"$LOG")" "plugin add optimax@alo-labs-codex"
assert_contains "the SB install itself still reports" "$TL_OUT" "Codex marketplace refreshed from published source"

codex_install --with-optimax
assert_eq "codex --with-optimax exits 0" 0 "$TL_STATUS"
assert_contains "codex --with-optimax installs Optimax" "$(<"$LOG")" "plugin add optimax@alo-labs-codex"
assert_contains "codex hook trust is announced" "$TL_ERR" "pre_tool_use:0:0"
ENVS=(FAKE_RC_OPTIMAX=1)
codex_install --with-optimax
assert_eq "a failing codex Optimax install never fails the SB install" 0 "$TL_STATUS"
ENVS=()
codex_install --no-optimax
assert_eq "codex --no-optimax exits 0" 0 "$TL_STATUS"
assert_not_contains "codex --no-optimax installs nothing" "$(<"$LOG")" "optimax@alo-labs-codex"
assert_not_contains "codex --no-optimax does not even list plugins" "$(<"$LOG")" "plugin list"
assert_contains "codex --no-optimax says it skipped" "$TL_ERR" "skipped (--no-optimax)"
codex_install --with-optimax --no-optimax
assert_eq "codex conflicting flags are a usage error" 2 "$TL_STATUS"
printf '%s\n' '{"installed":[{"pluginId":"optimax@alo-labs-codex","name":"optimax","marketplaceName":"alo-labs-codex","version":"0.7.5","installed":true,"enabled":true}]}' >"$TL_TMP/codex-list.json"
codex_install --with-optimax
assert_not_contains "codex leaves an installed Optimax alone" "$(<"$LOG")" "plugin add optimax@alo-labs-codex"
codex_install --hook-trust-seed-only
assert_eq "seed-only mode does no Optimax work" 0 "$TL_STATUS"
assert_not_contains "seed-only mode never lists plugins" "$(<"$LOG")" "plugin list"

tl_results
