#!/usr/bin/env bash
set -euo pipefail

PASS=0
FAIL=0

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — expected [$expected], got [$actual]"
    (( FAIL++ )) || true
  fi
}

assert_file_contains() {
  local desc="$1" path="$2" needle="$3"
  if grep -qF "$needle" "$path"; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — missing [$needle] in $path"
    (( FAIL++ )) || true
  fi
}

assert_file_not_contains() {
  local desc="$1" path="$2" needle="$3"
  if grep -qF "$needle" "$path"; then
    echo "FAIL: $desc — unexpected [$needle] in $path"
    (( FAIL++ )) || true
  else
    echo "PASS: $desc"
    (( PASS++ )) || true
  fi
}

assert_file_exists() {
  local desc="$1" path="$2"
  if [[ -e "$path" ]]; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc — missing [$path]"
    (( FAIL++ )) || true
  fi
}

assert_command_succeeds() {
  local desc="$1"
  shift
  if "$@"; then
    echo "PASS: $desc"
    (( PASS++ )) || true
  else
    echo "FAIL: $desc"
    (( FAIL++ )) || true
  fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ORIGINAL_HOME="$TMP/original-home"
FAKE_BIN="$TMP/bin/codex"
mkdir -p "$ORIGINAL_HOME/.codex/agents" "$ORIGINAL_HOME/.codex/hooks" "$ORIGINAL_HOME/.codex/skills/silver-context" "$ORIGINAL_HOME/.agents/skills/silver-plan" "$(dirname "$FAKE_BIN")"
mkdir -p "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/.codex-plugin"
mkdir -p "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/hooks"
mkdir -p "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/scripts"
mkdir -p "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/sb-live-version.zzzzzz"
mkdir -p "$ORIGINAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/.codex-plugin"
mkdir -p "$ORIGINAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/hooks"

cat > "$FAKE_BIN" <<'EOF'
#!/usr/bin/env bash
printf 'codex-cli 0.133.0-alpha.1\n'
EOF
chmod +x "$FAKE_BIN"
ln -sfn 0.37.4 "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/current"

cat > "$ORIGINAL_HOME/.codex/config.toml" <<EOF
model = "gpt-5.5"
model_reasoning_effort = "medium"
approval_policy = "on-request"
sandbox_mode = "read-only"

[marketplaces.alo-labs-codex]
source_type = "git"
source = "https://github.com/alo-labs/agent-plugins"

[features]
plugin_hooks = true

hooks = true

[plugins."silver-bullet@alo-labs-codex"]
enabled = true

[agents.sb-planner]
config_file = "${ORIGINAL_HOME}/.codex/agents/sb-planner.toml"

[projects."/Users/example/projects/silver-bullet"]
trust_level = "trusted"

[mcp_servers.agentmemory]
command = "agentmemory-mcp"

[mcp_servers.agentmemory.env]
AGENTMEMORY_URL = "http://localhost:3111"

[mcp_servers.decoy-commented] # a trailing comment is still a header
command = "decoy-commented-cmd"

[mcp_servers.alumnium]
command = "/bin/sh"
args = ["${ORIGINAL_HOME}/.config/alumnium/mcp-wrapper.sh"]
grid = [
[1],
[2]
]
notes = """
[mcp_servers.inside-a-string]
"""
after_array = "kept-after-array"
escaped = """
x\"""
"""
[mcp_servers.decoy-after-escaped]
command = "decoy-escaped-cmd"

[mcp_servers.'lean-ctx']
command = "lean-ctx-single-quoted"

[mcp_servers."decoy\"quoted"]
command = "decoy-quoted-cmd"

quad = [ """x"""" ]
[mcp_servers.decoy-after-quad]
command = "decoy-quad-cmd"

[zz_dropped_table]
marker = "decoy-top-level-cmd"

[projects."/Users/example/a\"b"]
trust_level = "trusted"

[mcp_servers.agentmemory-evil]
command = "decoy-lookalike-cmd"

[mcp_servers.lean-ctx2]
command = "decoy-lookalike2-cmd"

[mcp_servers."context-mode"]
command = "context-mode"

  [mcp_servers.decoy-indented]
command = "decoy-indented-cmd"

[mcp_servers.personal-notes]
command = "notes-mcp"
EOF

cat > "$ORIGINAL_HOME/.codex/agents/sb-planner.toml" <<'EOF'
model = "gpt-5.5"
EOF
cat > "$ORIGINAL_HOME/.codex/skills/silver-context/SKILL.md" <<'EOF'
---
name: "sb:context"
---
EOF
cat > "$ORIGINAL_HOME/.agents/skills/silver-plan/SKILL.md" <<'EOF'
---
name: "sb:plan"
---
EOF
cat > "$ORIGINAL_HOME/.codex/hooks/sb-check-update.js" <<'EOF'
console.log("check-update");
EOF
cat > "$ORIGINAL_HOME/.codex/hooks.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Write|Edit|MultiEdit",
        "hooks": [
          {
            "command": "\"__ORIGINAL_HOME__/.codex/hooks/sb-check-update.js\""
          }
        ]
      }
    ]
  }
}
EOF
python3 - "$ORIGINAL_HOME/.codex/hooks.json" "$ORIGINAL_HOME" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
path.write_text(path.read_text().replace("__ORIGINAL_HOME__", sys.argv[2]))
PY
cat > "$ORIGINAL_HOME/.codex/plugins/installed_plugins.json" <<EOF
{
  "plugins": {
    "silver-bullet@alo-labs-codex": [
      {
        "version": "sb-live-version.zzzzzz",
        "installPath": "${ORIGINAL_HOME}/.codex/plugins/cache/alo-labs-codex/silver-bullet/current"
      }
    ]
  }
}
EOF
cat > "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/.codex-plugin/plugin.json" <<'EOF'
{
  "name": "silver-bullet",
  "hooks": "./hooks/hooks.json"
}
EOF
cat > "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/hooks/session-start" <<'EOF'
#!/usr/bin/env bash
printf '{"hookSpecificOutput":{"hookEventName":"SessionStart"}}'
EOF
chmod +x "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/hooks/session-start"
cat > "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/scripts/silver-bullet" <<'EOF'
#!/usr/bin/env bash
printf 'silver-bullet %s\n' "$*"
EOF
chmod +x "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/scripts/silver-bullet"
cat > "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/hooks/hooks.json" <<EOF
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "command": "\"${ORIGINAL_HOME}/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/hooks/session-start\""
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "command": "\"${ORIGINAL_HOME}/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4/hooks/prompt-reminder.sh\""
          }
        ]
      }
    ]
  }
}
EOF
cat > "$ORIGINAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/.codex-plugin/plugin.json" <<'EOF'
{
  "name": "silver-bullet",
  "hooks": "./hooks/hooks.json"
}
EOF
cat > "$ORIGINAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/hooks/session-start" <<'EOF'
#!/usr/bin/env bash
printf '{"hookSpecificOutput":{"hookEventName":"SessionStart"}}'
EOF
chmod +x "$ORIGINAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/hooks/session-start"
cat > "$ORIGINAL_HOME/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/hooks/hooks.json" <<EOF
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "command": "\"${ORIGINAL_HOME}/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/hooks/session-start\""
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "command": "\"${ORIGINAL_HOME}/.codex/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/hooks/prompt-reminder.sh\""
          }
        ]
      }
    ]
  }
}
EOF

export HOME="$ORIGINAL_HOME"
export CODEX_BIN="$FAKE_BIN"
unset CODEX_HOME CODEX_SB_TEST_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME
unset SB_LIVE_AGENT SB_LIVE_CODEX_MODEL SB_LIVE_CODEX_MODEL_PROVIDER SB_LIVE_CODEX_REASONING_EFFORT CODEX_REASONING_EFFORT

# The harness regenerates the Codex package with sync-codex-package.sh inside
# SB_ROOT and, by default, keeps isolated homes in <checkout>/../.tmp. Point it
# at a snapshot and a private isolation parent so the test writes neither into
# the checkout nor next to it. The parent must stay outside macOS's symlinked
# /var temp tree (asserted below), so use /tmp there.
# shellcheck source=tests/lib/repo-snapshot.sh
source "$REPO_ROOT/tests/lib/repo-snapshot.sh"
SB_ROOT="$(sb_repo_snapshot "$REPO_ROOT" "$TMP/sb-root")"
export SB_ROOT
CODEX_ISOLATION_PARENT="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/sb-codex-isolation.XXXXXX")" && pwd -P)"
case "$CODEX_ISOLATION_PARENT" in
  /var/*|/private/var/*)
    rmdir "$CODEX_ISOLATION_PARENT"
    CODEX_ISOLATION_PARENT="$(mktemp -d /tmp/sb-codex-isolation.XXXXXX)"
    ;;
esac
export SB_LIVE_CODEX_ISOLATION_PARENT="$CODEX_ISOLATION_PARENT"
trap 'rm -rf "$TMP" "$CODEX_ISOLATION_PARENT"' EXIT

# shellcheck source=tests/live/lib/codex-cli-isolation.sh
source "$REPO_ROOT/tests/live/lib/codex-cli-isolation.sh"
setup_codex_cli_isolation
export SILVER_BULLET_RUNTIME=codex
source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
source "$REPO_ROOT/hooks/lib/skill-discovery.sh"

NORMALIZED_CODEX_HOME="$(python3 - "$CODEX_HOME" <<'PY'
import pathlib
import sys
print(pathlib.Path(sys.argv[1]))
PY
)"

assert_eq "HOME is redirected to isolated Codex root" "$SB_LIVE_CODEX_ISOLATION_DIR" "$HOME"
assert_eq "CODEX_HOME is rooted under isolated HOME" "$HOME/.codex" "$CODEX_HOME"
assert_eq "runtime-paths resolves Codex home under isolation root" "$CODEX_HOME" "$SB_RUNTIME_HOME_ROOT"
assert_eq "runtime-paths resolves Codex state under isolation root" "$CODEX_HOME/.silver-bullet" "$SB_RUNTIME_STATE_DIR"
assert_eq "native Codex binary is preserved" "$FAKE_BIN" "$CODEX_BIN"
assert_eq "isolated Codex PATH exposes SB CLI shim first" "$CODEX_HOME/bin/silver-bullet" "$(command -v silver-bullet || true)"
assert_file_contains "isolated SB CLI shim targets isolated package cache" "$CODEX_HOME/bin/silver-bullet" "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/current/scripts/silver-bullet"
assert_eq "trusted command package root uses the isolated Codex cache current path" "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/current" "$SB_LIVE_COMMAND_PACKAGE_ROOT"
assert_file_exists "trusted command package temp version root exists" "$SB_LIVE_COMMAND_PACKAGE_VERSION_ROOT"
case "$SB_LIVE_CODEX_ISOLATION_DIR" in
  /var/*|/private/var/*)
    echo "FAIL: isolated Codex runtime root avoids symlinked temp trees — got [$SB_LIVE_CODEX_ISOLATION_DIR]"
    (( FAIL++ )) || true
    ;;
  *)
    echo "PASS: isolated Codex runtime root avoids symlinked temp trees"
    (( PASS++ )) || true
    ;;
esac
assert_file_contains "Isolated Codex config preserves supported model" "$CODEX_HOME/config.toml" 'model = "gpt-5.5"'
assert_file_contains "Isolated Codex config preserves reasoning when unspecified" "$CODEX_HOME/config.toml" 'model_reasoning_effort = "medium"'
assert_file_contains "Isolated Codex config forces approval never" "$CODEX_HOME/config.toml" 'approval_policy = "never"'
assert_file_contains "Isolated Codex config forces danger-full-access" "$CODEX_HOME/config.toml" 'sandbox_mode = "danger-full-access"'
assert_file_contains "Isolated Codex config rewrites alo-labs marketplace to a local isolation root" "$CODEX_HOME/config.toml" "source = \"${NORMALIZED_CODEX_HOME}/.tmp/marketplaces/alo-labs-codex\""
assert_file_not_contains "Isolated Codex config does not add GSD marketplace" "$CODEX_HOME/config.toml" "get-shit-done-marketplace"
assert_file_not_contains "Isolated Codex config does not add Superpowers marketplace" "$CODEX_HOME/config.toml" "superpowers-marketplace"
assert_file_contains "Isolated Codex config keeps only required Silver Bullet plugin enablement" "$CODEX_HOME/config.toml" '[plugins."silver-bullet@alo-labs-codex"]'
assert_file_contains "Isolated Codex config keeps existing trusted projects" "$CODEX_HOME/config.toml" '[projects."/Users/example/projects/silver-bullet"]'
assert_file_contains "Isolated Codex config keeps trusted project level" "$CODEX_HOME/config.toml" 'trust_level = "trusted"'
# The recommended-tool MCP servers the E2E scenarios opt into follow the host config; others stay out.
assert_file_contains "Isolated Codex config keeps the agentmemory MCP server" "$CODEX_HOME/config.toml" '[mcp_servers.agentmemory]'
assert_file_contains "Isolated Codex config keeps its env sub-table" "$CODEX_HOME/config.toml" '[mcp_servers.agentmemory.env]'
assert_file_contains "Isolated Codex config keeps the alumnium MCP server" "$CODEX_HOME/config.toml" '[mcp_servers.alumnium]'
assert_file_contains "Isolated Codex config keeps a quoted server name" "$CODEX_HOME/config.toml" '[mcp_servers.context-mode]'
assert_file_contains "Lines after a multi-line array stay with their table" "$CODEX_HOME/config.toml" 'after_array = "kept-after-array"'
assert_file_not_contains "A header with a trailing comment starts a new (dropped) table" "$CODEX_HOME/config.toml" 'decoy-commented-cmd'
assert_file_not_contains "An indented header starts a new (dropped) table" "$CODEX_HOME/config.toml" 'decoy-indented-cmd'
assert_file_not_contains "An escaped triple quote does not end a multi-line string" "$CODEX_HOME/config.toml" 'decoy-escaped-cmd'
assert_file_contains "A single-quoted allowed server name is kept" "$CODEX_HOME/config.toml" 'lean-ctx-single-quoted'
assert_file_not_contains "A quoted key with an escaped quote is a header (dropped)" "$CODEX_HOME/config.toml" 'decoy-quoted-cmd'
assert_file_not_contains "A four-quote string ending does not hide the next header" "$CODEX_HOME/config.toml" 'decoy-quad-cmd'
assert_file_not_contains "Unrelated top-level tables stay out" "$CODEX_HOME/config.toml" 'decoy-top-level-cmd'
assert_file_contains "A kept server keeps its multi-line array values" "$CODEX_HOME/config.toml" 'grid = [[1], [2]]'
assert_file_contains "A project key with an escaped quote keeps its trust entry" "$CODEX_HOME/config.toml" '[projects."/Users/example/a\"b"]'
if ! python3 -c 'import tomllib' 2>/dev/null; then
  echo "SKIP: Isolated Codex config parses as TOML (needs tomllib, Python 3.11+)"
elif python3 -c 'import tomllib, sys; tomllib.load(open(sys.argv[1], "rb"))' "$CODEX_HOME/config.toml" 2>/dev/null; then
  echo "PASS: Isolated Codex config parses as TOML"; (( PASS++ )) || true
else
  echo "FAIL: Isolated Codex config parses as TOML"; (( FAIL++ )) || true
fi
assert_file_not_contains "A look-alike server name is dropped" "$CODEX_HOME/config.toml" 'decoy-lookalike-cmd'
assert_file_not_contains "A look-alike lean-ctx name is dropped" "$CODEX_HOME/config.toml" 'decoy-lookalike2-cmd'
case "$(stat -c %a "$CODEX_HOME/config.toml" 2>/dev/null || stat -f %Lp "$CODEX_HOME/config.toml")" in
  600) echo "PASS: Isolated Codex config is owner-only"; (( PASS++ )) || true ;;
  *) echo "FAIL: Isolated Codex config is owner-only"; (( FAIL++ )) || true ;;
esac
assert_file_not_contains "Isolated Codex config drops unrelated MCP servers" "$CODEX_HOME/config.toml" 'personal-notes'
assert_file_exists "Isolated Codex env mirrors host Codex skill roots" "$CODEX_HOME/skills/silver-context/SKILL.md"
assert_file_exists "Isolated Codex env mirrors host .agents skill roots" "$HOME/.agents/skills/silver-plan/SKILL.md"
assert_command_succeeds "Isolated Codex hook discovery resolves silver-context" sb_skill_is_installed "silver-context"
assert_command_succeeds "Isolated Codex hook discovery resolves silver-plan" sb_skill_is_installed "silver-plan"
if [[ ! -e "$CODEX_HOME/agents/sb-planner.toml" ]]; then
  echo "PASS: isolated Codex env does not mirror host agent-role files"
  (( PASS++ )) || true
else
  echo "FAIL: isolated Codex env unexpectedly mirrored host agent-role files"
  (( FAIL++ )) || true
fi
if [[ ! -e "$CODEX_HOME/hooks/sb-check-update.js" ]]; then
  echo "PASS: isolated Codex env does not mirror host user hook scripts"
  (( PASS++ )) || true
else
  echo "FAIL: isolated Codex env unexpectedly mirrored host user hook scripts"
  (( FAIL++ )) || true
fi
if [[ ! -e "$CODEX_HOME/hooks.json" ]]; then
  echo "PASS: isolated native Codex env does not preseed user hooks.json"
  (( PASS++ )) || true
else
  echo "FAIL: isolated native Codex env unexpectedly preseeded hooks.json"
  (( FAIL++ )) || true
fi
assert_file_exists "Isolated Silver Bullet plugin cache exists" "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/current/.codex-plugin/plugin.json"
assert_eq "Isolated Silver Bullet current alias preserves the real installed version" "$(cd "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/0.37.4" && pwd -P)" "$(python3 - "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/current" <<'PY'
import pathlib
import sys
print(pathlib.Path(sys.argv[1]).resolve())
PY
)"
if [[ ! -e "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/sb-live-version.zzzzzz" ]]; then
  echo "PASS: invalid transient Silver Bullet cache versions are pruned from isolation"
  (( PASS++ )) || true
else
  echo "FAIL: invalid transient Silver Bullet cache version still present in isolation"
  (( FAIL++ )) || true
fi
assert_file_exists "Synthetic local marketplace exposes Silver Bullet" "$CODEX_HOME/.tmp/marketplaces/alo-labs-codex/plugins/silver-bullet/.codex-plugin/plugin.json"

ISOLATED_SB_INSTALL_PATH="$(
  python3 - <<'PY'
import json
import os
from pathlib import Path
data = json.loads((Path(os.environ["CODEX_HOME"]) / "plugins/installed_plugins.json").read_text())
print(data["plugins"]["silver-bullet@alo-labs-codex"][0]["installPath"])
PY
)"
assert_eq "Silver Bullet install path rewrites to isolated cache" "$CODEX_HOME/plugins/cache/alo-labs-codex/silver-bullet/current" "$ISOLATED_SB_INSTALL_PATH"

ISOLATED_SB_VERSION="$(
  python3 - <<'PY'
import json
import os
from pathlib import Path
data = json.loads((Path(os.environ["CODEX_HOME"]) / "plugins/installed_plugins.json").read_text())
print(data["plugins"]["silver-bullet@alo-labs-codex"][0]["version"])
PY
)"
assert_eq "Silver Bullet registry version normalizes to the resolved current target" "0.37.4" "$ISOLATED_SB_VERSION"

isolated_root="$SB_LIVE_CODEX_ISOLATION_DIR"
teardown_codex_cli_isolation

if [[ -z "${CODEX_HOME:-}" ]]; then
  echo "PASS: CODEX_HOME unset after teardown"
  (( PASS++ )) || true
else
  echo "FAIL: CODEX_HOME still set after teardown: $CODEX_HOME"
  (( FAIL++ )) || true
fi
if [[ "$HOME" == "$ORIGINAL_HOME" ]]; then
  echo "PASS: HOME restored after teardown"
  (( PASS++ )) || true
else
  echo "FAIL: HOME not restored after teardown: $HOME"
  (( FAIL++ )) || true
fi
if [[ ":$PATH:" != *":$isolated_root/.codex/bin:"* ]]; then
  echo "PASS: isolated Codex bin removed from PATH after teardown"
  (( PASS++ )) || true
else
  echo "FAIL: isolated Codex bin still present in PATH after teardown"
  (( FAIL++ )) || true
fi
if [[ ! -e "$isolated_root" ]]; then
  echo "PASS: isolated runtime directory cleaned up"
  (( PASS++ )) || true
else
  echo "FAIL: isolated runtime directory still exists: $isolated_root"
  (( FAIL++ )) || true
fi
if [[ "$(python3 - "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/current" <<'PY'
import pathlib
import sys
print(pathlib.Path(sys.argv[1]).resolve())
PY
)" == "$(python3 - "$ORIGINAL_HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/0.37.4" <<'PY'
import pathlib
import sys
print(pathlib.Path(sys.argv[1]).resolve())
PY
)" ]]; then
  echo "PASS: original command package current symlink restored after teardown"
  (( PASS++ )) || true
else
  echo "FAIL: original command package current symlink not restored after teardown"
  (( FAIL++ )) || true
fi

# ---- MCP seeding edge cases, each on its own host config (no other harness state involved)
seed_case() { # name config-text -> prints stderr; config lands in $SEED_DIR/codex/config.toml
  local SEED_DIR="$TMP/seed-$1"
  mkdir -p "$SEED_DIR/orig/.codex" "$SEED_DIR/codex"
  printf '%s\n' "$2" >"$SEED_DIR/orig/.codex/config.toml"
  SB_LIVE_ORIGINAL_HOME="$SEED_DIR/orig" CODEX_HOME="$SEED_DIR/codex" CODEX_SB_TEST_HOME="$SEED_DIR/home" \
    seed_native_codex_runtime_config 3>&1 1>/dev/null 2>&3
}
if python3 -c 'import tomllib' 2>/dev/null || python3 -c 'import tomli' 2>/dev/null; then
  SEED_DIR="$TMP/seed-unparseable"; err="$(seed_case unparseable $'[mcp_servers.agentmemory]\ncommand = "am"\n[[broken]')"
  assert_file_not_contains "An unparseable host config copies no MCP server" "$SEED_DIR/codex/config.toml" 'mcp_servers'
  case "$err" in *"does not parse"*) echo "PASS: an unparseable host config is reported"; (( PASS++ )) || true ;;
    *) echo "FAIL: an unparseable host config is reported"; (( FAIL++ )) || true ;; esac
  SEED_DIR="$TMP/seed-unsupported"; err="$(seed_case unsupported $'[mcp_servers.alumnium]\ncommand = "al"\nitems = [ { a = 1 } ]\n[mcp_servers.agentmemory]\ncommand = "am"')"
  assert_file_not_contains "A server with values the seeder cannot write is left out" "$SEED_DIR/codex/config.toml" 'mcp_servers.alumnium'
  assert_file_contains "Other allowed servers are still copied" "$SEED_DIR/codex/config.toml" '[mcp_servers.agentmemory]'
  case "$err" in *"mcp_servers.alumnium] not copied"*) echo "PASS: a skipped server is reported"; (( PASS++ )) || true ;;
    *) echo "FAIL: a skipped server is reported"; (( FAIL++ )) || true ;; esac
  SEED_DIR="$TMP/seed-projects-only"; seed_case projects-only $'[projects."/p"]\ntrust_level = "trusted"\nquad = """x""""\n[zz_dropped_table]\nmarker = "dropped-top-level"' >/dev/null
  assert_file_not_contains "With no MCP server, a four-quote ending still hides nothing" "$SEED_DIR/codex/config.toml" 'dropped-top-level'
  mkdir -p "$TMP/seed-link/orig/.codex" "$TMP/seed-link/codex"
  printf '[mcp_servers.agentmemory]\ncommand = "am"\n' >"$TMP/seed-link/orig/.codex/config.toml"
  SEED_DIR="$TMP/seed-trailing"; seed_case trailing $'[projects."/p"]\ntrust_level = "trusted"\n[zz_secret] # trailing\nmarker = "zz-secret-value"\n[features] # trailing\nx = 1' >/dev/null
  assert_file_contains "A project block is kept" "$SEED_DIR/codex/config.toml" '[projects."/p"]'
  assert_file_not_contains "A table with a commented header after a project stays out" "$SEED_DIR/codex/config.toml" 'zz-secret-value'
  if python3 -c 'import tomllib, sys; tomllib.load(open(sys.argv[1], "rb"))' "$SEED_DIR/codex/config.toml" 2>/dev/null \
    || python3 -c 'import tomli, sys; tomli.load(open(sys.argv[1], "rb"))' "$SEED_DIR/codex/config.toml" 2>/dev/null; then
    echo "PASS: a commented [features] header after a project does not duplicate [features]"; (( PASS++ )) || true
  else
    echo "FAIL: a commented [features] header after a project does not duplicate [features]"; (( FAIL++ )) || true
  fi
  SEED_DIR="$TMP/seed-del"; seed_case del $'[mcp_servers.alumnium]\ncommand = "al"\ns = "a\\u007fb"' >/dev/null
  if python3 -c 'import tomllib, sys; d = tomllib.load(open(sys.argv[1], "rb")); sys.exit(d["mcp_servers"]["alumnium"]["s"] != "a\x7fb")' "$SEED_DIR/codex/config.toml" 2>/dev/null \
    || python3 -c 'import tomli, sys; d = tomli.load(open(sys.argv[1], "rb")); sys.exit(d["mcp_servers"]["alumnium"]["s"] != "a\x7fb")' "$SEED_DIR/codex/config.toml" 2>/dev/null; then
    echo "PASS: a DEL character in a kept value is escaped"; (( PASS++ )) || true
  else
    echo "FAIL: a DEL character in a kept value is escaped"; (( FAIL++ )) || true
  fi
  mkdir -p "$TMP/seed-dir/orig/.codex" "$TMP/seed-dir/codex/config.toml"
  printf '[mcp_servers.agentmemory]\ncommand = "am"\n' >"$TMP/seed-dir/orig/.codex/config.toml"
  SB_LIVE_ORIGINAL_HOME="$TMP/seed-dir/orig" CODEX_HOME="$TMP/seed-dir/codex" CODEX_SB_TEST_HOME="$TMP/seed-dir/home" \
    seed_native_codex_runtime_config >/dev/null 2>&1 || true
  if compgen -G "$TMP/seed-dir/codex/.config.toml.*" >/dev/null; then
    echo "FAIL: a failed rename leaves no temp file behind"; (( FAIL++ )) || true
  else
    echo "PASS: a failed rename leaves no temp file behind"; (( PASS++ )) || true
  fi
  SEED_DIR="$TMP/seed-rewrite"; OH="$SEED_DIR/orig/.codex"
  seed_case rewrite "[projects.\"$OH/work\"]
trust_level = \"trusted\"
[projects.\"$OH-other/work\"]
trust_level = \"trusted\"
[hooks.state.\"$OH/hooks.json:Stop:0:0\"]
trusted_hash = \"abc\"
[hooks.state.\"note-only\"]
note = \"trusted_hash\"
[mcp_servers.agentmemory]
command = \"$OH/bin/am\"" >/dev/null
  assert_file_contains "A project key under the host Codex home is rewritten" "$SEED_DIR/codex/config.toml" "[projects.\"$SEED_DIR/home/.codex/work\"]"
  assert_file_contains "A sibling path that only shares the prefix is left alone" "$SEED_DIR/codex/config.toml" "[projects.\"$OH-other/work\"]"
  assert_file_contains "A hook-state key naming the host hooks.json is rewritten" "$SEED_DIR/codex/config.toml" "[hooks.state.\"$SEED_DIR/home/.codex/hooks.json:Stop:0:0\"]"
  assert_file_not_contains "The words trusted_hash in a value do not make an entry trusted" "$SEED_DIR/codex/config.toml" 'note-only'
  assert_file_contains "MCP commands keep pointing at the host program" "$SEED_DIR/codex/config.toml" "command = \"$OH/bin/am\""
  SEED_DIR="$TMP/seed-collide"; OH="$SEED_DIR/orig/.codex"; IH="$SEED_DIR/home/.codex"
  err="$(seed_case collide "[projects.\"/p\"]
trust_level = \"trusted\"
[projects.\"/p\".\"$OH/k\"]
a = 1
[projects.\"/p\".\"$IH/k\"]
a = 2
[projects.\"/q\"]
trust_level = \"trusted\"")"
  assert_file_not_contains "An entry whose keys collide after the rewrite is left out" "$SEED_DIR/codex/config.toml" '[projects."/p"]'
  assert_file_contains "Other entries are still copied" "$SEED_DIR/codex/config.toml" '[projects."/q"]'
  case "$err" in *"after the path rewrite"*) echo "PASS: a key collision is reported"; (( PASS++ )) || true ;;
    *) echo "FAIL: a key collision is reported"; (( FAIL++ )) || true ;; esac
  SEED_DIR="$TMP/seed-dup"; OH="$SEED_DIR/orig/.codex"; IH="$SEED_DIR/home/.codex"
  mkdir -p "$SEED_DIR/codex"; printf 'previous = true\n' >"$SEED_DIR/codex/config.toml"
  err="$(seed_case dup "[projects.\"$OH/w\"]
trust_level = \"trusted\"
[projects.\"$IH/w\"]
trust_level = \"trusted\"")" && dup_rc=0 || dup_rc=$?
  [[ "$dup_rc" != 0 ]] && echo "PASS: an output that cannot parse fails the seed" && (( PASS++ )) || { echo "FAIL: an output that cannot parse fails the seed"; (( FAIL++ )) || true; }
  case "$err" in *"still does not parse"*) echo "PASS: an output that cannot parse is reported"; (( PASS++ )) || true ;;
    *) echo "FAIL: an output that cannot parse is reported"; (( FAIL++ )) || true ;; esac
  assert_file_contains "an output that cannot parse leaves the previous config in place" "$SEED_DIR/codex/config.toml" 'previous = true'
  assert_eq_simple() { if [[ "$2" == "$3" ]]; then echo "PASS: $1"; (( PASS++ )) || true; else echo "FAIL: $1 (expected $2, got $3)"; (( FAIL++ )) || true; fi; }
  # setup inside a condition: a failed seed returns non-zero, undoes the isolation, and a retry
  # seeds again instead of finding the isolation "already active".
  SF="$TMP/setup-fail"; mkdir -p "$SF/orig/.codex"
  printf '[projects."%s/w"]\ntrust_level = "trusted"\n[projects."%s/w"]\ntrust_level = "trusted"\n' \
    "$SF/orig/.codex" "$SF/iso/.codex" >"$SF/orig/.codex/config.toml"
  out="$(export HOME="$SF/orig" CODEX_SB_TEST_HOME="$SF/iso"
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
    first=ok; if ! setup_codex_cli_isolation >/dev/null 2>&1; then first=failed; fi
    echo "first=$first active=${SB_LIVE_CODEX_ISOLATION_ACTIVE:-} home=$HOME"
    export CODEX_SB_TEST_HOME="$SF/iso"
    second=ok; if ! setup_codex_cli_isolation >/dev/null 2>&1; then second=failed; fi
    echo "second=$second")"
  assert_eq_simple "setup in a condition reports a failed seed" "first=failed active= home=$SF/orig" "$(sed -n 1p <<<"$out")"
  assert_eq_simple "a retry after a failed setup seeds again" "second=failed" "$(sed -n 2p <<<"$out")"
  # A failure partway through a step: under the runners' set -euo pipefail the run stops at the
  # failing command; called in a condition, the step still reports it and setup undoes itself.
  SM="$TMP/setup-mid"; mkdir -p "$SM/orig/.codex"; printf '{}' >"$SM/orig/.codex/auth.json"
  out="$(bash -c 'set -euo pipefail; source "$1"; HOME="$2/orig"; export CODEX_SB_TEST_HOME="$2/iso"
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
    mirror_native_codex_runtime_surface() { false; echo after-false; }
    echo calling-setup; setup_codex_cli_isolation >/dev/null 2>&1; echo setup-returned' _ "$REPO_ROOT/tests/live/lib/codex-cli-isolation.sh" "$SM" 2>/dev/null; echo "rc=$?")"
  assert_eq_simple "under set -e a failure partway through a step stops setup" $'calling-setup\nrc=1' "$out"
  out="$(export HOME="$SM/orig" CODEX_SB_TEST_HOME="$SM/iso"
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME CODEX_TRANSCRIPT_DIR
    cp() { return 3; }
    setup_codex_cli_isolation >/dev/null 2>&1 || true
    setup_codex_cli_isolation >/dev/null 2>&1; rc2=$?
    echo "active=${SB_LIVE_CODEX_ISOLATION_ACTIVE:-} home=$HOME transcripts=${CODEX_TRANSCRIPT_DIR-unset} iso=$([[ -e "$SM/iso" ]] && echo kept || echo removed) rc2=$rc2")"
  assert_eq_simple "in a condition a failed copy of auth.json undoes setup" "active= home=$SM/orig transcripts=unset iso=removed rc2=3" "$out"
  out="$(export HOME="$SM/orig" CODEX_SB_TEST_HOME="$SM/iso2" CODEX_TRANSCRIPT_DIR="$SM/mine"
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
    seed_native_codex_cli_shims() { return 42; }
    teardown_codex_cli_isolation() { return 17; }
    setup_codex_cli_isolation >/dev/null 2>&1 && rc=0 || rc=$?
    echo "rc=$rc transcripts=$CODEX_TRANSCRIPT_DIR")"
  assert_eq_simple "a failing teardown keeps the step's status and an operator transcript dir" "rc=42 transcripts=$SM/mine" "$out"
  out="$(export HOME="$SM/orig" CODEX_SB_TEST_HOME="$SM/iso3" CODEX_TRANSCRIPT_DIR=""
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
    seed_native_codex_cli_shims() { return 4; }
    setup_codex_cli_isolation >/dev/null 2>&1 || true
    echo "transcripts=[${CODEX_TRANSCRIPT_DIR-unset}]")"
  assert_eq_simple "a failed setup restores an empty transcript dir" "transcripts=[]" "$out"
  # Commands inside the marketplace and shim steps report their own failure, even in a condition.
  out="$(export HOME="$SM/orig" CODEX_SB_TEST_HOME="$SM/iso4"
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
    seed_native_codex_dependency_cache() { :; }
    cd() { return 9; }
    setup_codex_cli_isolation >/dev/null 2>&1 && rc=0 || rc=$?
    echo "rc=$rc active=${SB_LIVE_CODEX_ISOLATION_ACTIVE:-}")"
  assert_eq_simple "a failed package sync in the marketplace step undoes setup" "rc=9 active=" "$out"
  out="$(export HOME="$SM/orig" CODEX_SB_TEST_HOME="$SM/iso5"
    unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
    seed_native_codex_local_marketplaces() { :; }
    cat() { return 8; }
    setup_codex_cli_isolation >/dev/null 2>&1 && rc=0 || rc=$?
    echo "rc=$rc active=${SB_LIVE_CODEX_ISOLATION_ACTIVE:-}")"
  assert_eq_simple "a failed shim write in the shim step undoes setup" "rc=8 active=" "$out"
  for st in seed_native_codex_dependency_cache seed_native_codex_local_marketplaces; do
    out="$(export HOME="$SM/orig" CODEX_SB_TEST_HOME="$SM/iso-$st"
      unset CODEX_HOME SB_LIVE_CODEX_ISOLATION_ACTIVE SB_LIVE_CODEX_ISOLATION_DIR SB_LIVE_ORIGINAL_HOME SB_LIVE_ORIGINAL_PATH SB_LIVE_ORIGINAL_CODEX_HOME
      eval "$st() { return 5; }"
      setup_codex_cli_isolation >/dev/null 2>&1 && rc=0 || rc=$?
      echo "rc=$rc active=${SB_LIVE_CODEX_ISOLATION_ACTIVE:-}")"
    assert_eq_simple "a failed $st step undoes setup" "rc=5 active=" "$out"
  done
  mkdir -p "$TMP/no-toml"; printf 'raise ImportError("blocked for the test")\n' >"$TMP/no-toml/tomllib.py"; cp "$TMP/no-toml/tomllib.py" "$TMP/no-toml/tomli.py"
  SEED_DIR="$TMP/seed-noparser"
  err="$(PYTHONPATH="$TMP/no-toml" seed_case noparser $'[projects."/p"]\ntrust_level = "trusted"\n[mcp_servers.agentmemory]\ncommand = "am"')"
  assert_file_contains "Without a TOML parser, projects still come across" "$SEED_DIR/codex/config.toml" '[projects."/p"]'
  assert_file_not_contains "Without a TOML parser, no MCP server is copied" "$SEED_DIR/codex/config.toml" 'mcp_servers'
  case "$err" in *"no TOML parser"*) echo "PASS: a missing TOML parser is reported"; (( PASS++ )) || true ;;
    *) echo "FAIL: a missing TOML parser is reported"; (( FAIL++ )) || true ;; esac
  ln -s "$TMP/seed-symlink-target" "$TMP/seed-link/codex/config.toml"
  SB_LIVE_ORIGINAL_HOME="$TMP/seed-link/orig" CODEX_HOME="$TMP/seed-link/codex" CODEX_SB_TEST_HOME="$TMP/seed-link/home" \
    seed_native_codex_runtime_config >/dev/null 2>&1
  if [[ ! -L "$TMP/seed-link/codex/config.toml" && ! -e "$TMP/seed-symlink-target" ]]; then
    echo "PASS: a symlinked config.toml is replaced, not written through"; (( PASS++ )) || true
  else
    echo "FAIL: a symlinked config.toml is replaced, not written through"; (( FAIL++ )) || true
  fi
else
  echo "SKIP: MCP seeding edge cases need tomllib (Python 3.11+) or tomli"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
