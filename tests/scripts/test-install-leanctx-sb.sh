#!/usr/bin/env bash
# Dry-run install tests for scripts/install-leanctx-sb.sh — no host config clobber; MCP merge valid
set -euo pipefail

SOURCE_REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PASS=0
FAIL=0
TEST_HOME=""
WORK_TMP=""

cleanup() {
  rm -rf "$TEST_HOME" "$WORK_TMP"
}
trap cleanup EXIT

# The installer writes project wiring under --project-root and guards the
# AGENTS.md of the checkout it runs from. Run it from a snapshot used as the
# project root, so the test never writes into the repository; logs go to the
# same private temp dir instead of fixed /tmp names.
WORK_TMP="$(mktemp -d)"
LOG_DIR="${WORK_TMP}/logs"
mkdir -p "$LOG_DIR"
# shellcheck source=tests/lib/repo-snapshot.sh
source "$SOURCE_REPO_ROOT/tests/lib/repo-snapshot.sh"
REPO_ROOT="$(sb_repo_snapshot "$SOURCE_REPO_ROOT" "${WORK_TMP}/repo")"
INSTALL="$REPO_ROOT/scripts/install-leanctx-sb.sh"
MERGE_PY="$REPO_ROOT/scripts/lib/merge-leanctx-mcp-config.py"

pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

TEST_HOME="$(mktemp -d)"
export HOME="$TEST_HOME"
export SILVER_BULLET_RUNTIME=claude
export SB_RUNTIME_HOME_ROOT="${TEST_HOME}/.claude"
export SB_RUNTIME_STATE_DIR="${SB_RUNTIME_HOME_ROOT}/.silver-bullet"
mkdir -p "${TEST_HOME}/.claude" "${SB_RUNTIME_STATE_DIR}"
# The user's consent (docs/CONSENT.md): LeanCTX is wired only for a user who said yes.
source "$SOURCE_REPO_ROOT/tests/lib/consent-helpers.sh"
sb_test_consent_grant_all

# Seed CM + guard paths that must not be touched (conflict #8).
printf '{"mcpServers":{"context-mode":{"command":"context-mode"}}}\n' >"${TEST_HOME}/.claude.json"
touch "${TEST_HOME}/.claude/CLAUDE.md" "${REPO_ROOT}/AGENTS.md" 2>/dev/null || true
AGENTS_HASH_BEFORE="$(shasum -a 256 "${REPO_ROOT}/AGENTS.md" 2>/dev/null | awk '{print $1}')"

if bash "$INSTALL" --host claude --project-root "$REPO_ROOT" --dry-run --skip-install --skip-verify >"${LOG_DIR}/sb-install-leanctx-dry.log" 2>&1; then
  pass "dry-run install exits 0"
else
  fail "dry-run install exits 0"
  cat "${LOG_DIR}/sb-install-leanctx-dry.log" >&2 || true
fi

grep -q 'DRY-RUN' "${LOG_DIR}/sb-install-leanctx-dry.log" && pass "dry-run logs actions" || fail "dry-run logs actions"
grep -q 'five_tool_routed\|LeanCTX SB install complete' "${LOG_DIR}/sb-install-leanctx-dry.log" \
  && pass "dry-run completes install flow" || fail "dry-run completes install flow"

grep -q 'merge-leanctx-mcp-config' "${LOG_DIR}/sb-install-leanctx-dry.log" \
  && pass "dry-run uses the merge helper" || fail "dry-run uses the merge helper"

# Real merge in isolated HOME (not dry-run) — validates MCP JSON via the merge helper.
if python3 "$MERGE_PY" --host claude >/dev/null 2>&1; then
  pass "merge helper writes valid JSON for leanctx"
else
  fail "merge helper writes valid JSON for leanctx"
fi

if jq -e '.mcpServers.leanctx.env.LEANCTX_MCP_TOOL_PREFIX == "lctx_"' "${TEST_HOME}/.claude.json" >/dev/null 2>&1; then
  pass "merged MCP has lctx_ prefix"
else
  fail "merged MCP has lctx_ prefix"
fi

# Skip-install path with mock lean-ctx on PATH.
MOCK_BIN="$(mktemp -d)"
cat >"$MOCK_BIN/lean-ctx" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "lean-ctx 0.1.0"; exit 0; fi
if [[ "${1:-}" == "mcp" ]]; then exit 0; fi
exit 0
EOF
chmod +x "$MOCK_BIN/lean-ctx"
export PATH="$MOCK_BIN:$PATH"

if bash "$INSTALL" --host claude --project-root "$REPO_ROOT" --skip-verify 2>"${LOG_DIR}/sb-install-leanctx-real.log"; then
  pass "skip-verify install with mock CLI exits 0"
else
  fail "skip-verify install with mock CLI exits 0"
  cat "${LOG_DIR}/sb-install-leanctx-real.log" >&2 || true
fi

PROFILE="${SB_RUNTIME_HOME_ROOT}/leanctx-profile/five-tool-routed.env"
if [[ -f "$PROFILE" ]] && grep -q 'LEANCTX_MCP_TOOL_PREFIX=lctx_' "$PROFILE"; then
  pass "profile env file written"
else
  fail "profile env file written"
fi

# Guarded AGENTS.md must be byte-identical to before the dry-run and real
# installs (the old check hashed it twice in a row, after the dry run only).
AGENTS_HASH_AFTER="$(shasum -a 256 "${REPO_ROOT}/AGENTS.md" 2>/dev/null | awk '{print $1}')"
[[ -n "$AGENTS_HASH_BEFORE" && "$AGENTS_HASH_BEFORE" == "$AGENTS_HASH_AFTER" ]] \
  && pass "repo AGENTS.md unchanged" || fail "repo AGENTS.md unchanged"

rm -rf "$MOCK_BIN"

# #278: Claude host dry-run must merge via merge-leanctx-mcp-config (not silent SKIP)
if bash "$INSTALL" --host claude --project-root "$REPO_ROOT" --dry-run --skip-install --skip-verify >"${LOG_DIR}/sb-install-leanctx-claude-dry.log" 2>&1; then
  pass "claude dry-run install exits 0"
else
  fail "claude dry-run install exits 0"
  cat "${LOG_DIR}/sb-install-leanctx-claude-dry.log" >&2 || true
fi
if grep -q 'merge-leanctx-mcp-config\|Merging LeanCTX MCP for host=claude\|DRY-RUN: python3 .*merge-leanctx' "${LOG_DIR}/sb-install-leanctx-claude-dry.log" \
  && ! grep -q 'SKIP: MCP merge' "${LOG_DIR}/sb-install-leanctx-claude-dry.log"; then
  pass "claude dry-run merges MCP (#278)"
else
  fail "claude dry-run merges MCP (#278)"
  cat "${LOG_DIR}/sb-install-leanctx-claude-dry.log" >&2 || true
fi

mkdir -p "${TEST_HOME}"
printf '{"mcpServers":{}}\n' >"${TEST_HOME}/.claude.json"
if python3 "$MERGE_PY" --host claude >/dev/null 2>&1 \
  && jq -e '.mcpServers.leanctx.env.LEANCTX_MCP_TOOL_PREFIX == "lctx_"' "${TEST_HOME}/.claude.json" >/dev/null 2>&1; then
  pass "merge-leanctx-mcp-config writes claude leanctx (#278)"
else
  fail "merge-leanctx-mcp-config writes claude leanctx (#278)"
fi

# Unknown --host values are rejected (usage, exit 2) instead of silently skipping every merge.
set +e
bash "$INSTALL" --host unknown-host --project-root "$REPO_ROOT" --dry-run --skip-install --skip-verify --skip-merge >"${LOG_DIR}/sb-install-leanctx-unknown-host.log" 2>&1
unknown_rc=$?
set -e
[[ "$unknown_rc" -eq 2 ]] && pass "--host unknown-host exits 2" || fail "--host unknown-host exits 2"
grep -q 'Usage: bash scripts/install-leanctx-sb.sh' "${LOG_DIR}/sb-install-leanctx-unknown-host.log" \
  && pass "--host unknown-host prints usage" || fail "--host unknown-host prints usage"

echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] || exit 1


