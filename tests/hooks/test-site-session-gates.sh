#!/usr/bin/env bash
# test-site-session-gates.sh — Wave 1 site session hooks (instruction ledger + site gates).
set -euo pipefail
# The opt-in tools act only on the user's own consent, never on .silver-bullet.json alone.
# shellcheck source=../lib/consent-helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/consent-helpers.sh"
sb_test_consent_grant_all

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [[ -f "$REPO_ROOT/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "$REPO_ROOT/hooks/lib/runtime-paths.sh"
fi

export SILVER_BULLET_TEST_HOOK_ENFORCED=1
export SB_RUNTIME_PRESERVE_STATE_DIR=1

LEDGER_HOOK="$REPO_ROOT/hooks/instruction-ledger-gate.sh"
SITE_REG_HOOK="$REPO_ROOT/hooks/site-regression-gate.sh"
LIVE_HOOK="$REPO_ROOT/hooks/live-publish-evidence-gate.sh"
SUBAGENT_HOOK="$REPO_ROOT/hooks/subagent-stop-enforcement.sh"
SUBAGENT_START_HOOK="$REPO_ROOT/hooks/subagent-start.sh"
OUTCOMES_HOOK="$REPO_ROOT/hooks/outcomes-check.sh"
VLOOP_HOOK="$REPO_ROOT/hooks/v-loop-rollup-gate.sh"
VISUAL_HOOK="$REPO_ROOT/hooks/site-visual-evidence-gate.sh"
RECORD_VISUAL_HOOK="$REPO_ROOT/hooks/record-site-visual-evidence.sh"
RECORD_HOOK="$REPO_ROOT/hooks/record-site-session.sh"
PREVIEW_HOOK="$REPO_ROOT/hooks/site-preview-preflight.sh"
CHROME_HOOK="$REPO_ROOT/hooks/site-chrome-guard.sh"
MCP_RECORD_HOOK="$REPO_ROOT/hooks/record-recommended-mcp.sh"

PASS=0
FAIL=0

setup() {
  TMPDIR_TEST=$(mktemp -d)
  SB_TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sb-site-gates.XXXXXX")
  export SB_RUNTIME_STATE_DIR="$SB_TEST_DIR"
  export SB_RUNTIME_PRESERVE_STATE_DIR=1
  cat >"$TMPDIR_TEST/.silver-bullet.json" <<'JSON'
{"sb_initiated":true,"orchestrator_mode":"parent","project":{"name":"test","active_workflow":"full-dev-cycle"},"skills":{"required_planning":["silver-quality-gates"]},"site_profile":{"enabled":true,"stop_block_limit":1000,"dir":"site","live_url":"https://site.example/","regression_scripts":["tests/site-regression.sh"]}}
JSON
  cp "$REPO_ROOT/silver-bullet.md" "$TMPDIR_TEST/silver-bullet.md"
  mkdir -p "$TMPDIR_TEST/tests"
  printf '#!/usr/bin/env bash\nexit "${SITE_REGRESSION_RC:-1}"\n' >"$TMPDIR_TEST/tests/site-regression.sh"
  git -C "$TMPDIR_TEST" init -q -b main
  git -C "$TMPDIR_TEST" add -A >/dev/null 2>&1
  git -C "$TMPDIR_TEST" -c user.name=t -c user.email=t@t commit -q -m init
  SITE_ROOT="$(cd "$TMPDIR_TEST" && pwd -P)"
  HEAD_SHA="$(git -C "$TMPDIR_TEST" rev-parse HEAD)"
  export SB_RUNTIME_STATE_DIR="$SB_TEST_DIR"
  export SILVER_BULLET_STATE_FILE="${SB_TEST_DIR}/state-$$"
  export SILVER_BULLET_BRANCH_FILE="${SB_TEST_DIR}/branch-$$"
  printf 'main\n' >"$SILVER_BULLET_BRANCH_FILE"
  : >"$SILVER_BULLET_STATE_FILE"
  rm -f "${SB_TEST_DIR}/instruction-ledger.json" \
    "${SB_TEST_DIR}/site-session.json" \
    "${SB_TEST_DIR}/live-publish-evidence.json" \
    "${SB_TEST_DIR}/subagent-spawns.jsonl" \
    "${SB_TEST_DIR}/orchestrator-worker-active.json" 2>/dev/null || true
}

teardown() {
  [[ -n "${PREVIEW_PID:-}" ]] && kill "$PREVIEW_PID" 2>/dev/null || true
  PREVIEW_PID=""
  rm -rf "$TMPDIR_TEST" "$SB_TEST_DIR"
  rm -f "$SILVER_BULLET_STATE_FILE" "$SILVER_BULLET_BRANCH_FILE"
}

setup_with_agentmemory() {
  setup
  AM_STATE="${SB_TEST_DIR}/t$$-agentmemory-usage"
  CURRENT_CONFIG_VERSION="$(jq -r '.config_version' "$REPO_ROOT/templates/silver-bullet.config.json.default")"
  cat >"$TMPDIR_TEST/.silver-bullet.json" <<EOF
{"sb_initiated":true,"config_version":"${CURRENT_CONFIG_VERSION}","orchestrator_mode":"parent","project":{"name":"test","active_workflow":"full-dev-cycle"},"skills":{"required_planning":["silver-quality-gates"]},"recommended_tools":{"agentmemory":{"enabled_by_user":true,"usage_state_file":"${AM_STATE}"}}}
EOF
}

# mk_session JSON: write site-session.json in this project's scope with one counted edit unless JSON says otherwise.
mk_session() {
  jq -n --arg sc "$SITE_ROOT" "{scope:\$sc, edit_seq:1, nonce:\"n1\"} + $1" >"${SB_TEST_DIR}/site-session.json"
}
# A profile-aware lib call needs the profile loaded for the project.
load_profile() { local old="$PWD"; sb_integrity_forget; cd "$TMPDIR_TEST"; sb_site_profile_load; cd "$old"; }

run_hook() {
  local hook="$1" payload="$3" # $2 (event) labels the call site only
  printf '%s' "$payload" | ( cd "$TMPDIR_TEST" && SB_RUNTIME_PRESERVE_STATE_DIR=1 bash "$hook" 2>/dev/null )
}

run_hook_worker() {
  local hook="$1" payload="$3" # $2 (event) labels the call site only
  printf '%s' "$payload" | ( cd "$TMPDIR_TEST" && SB_RUNTIME_PRESERVE_STATE_DIR=1 SB_ORCHESTRATOR_PARENT=0 bash "$hook" 2>/dev/null )
}

assert_block() {
  local label="$1" out="$2"
  if grep -q '"decision":"block"' <<<"$out"; then
    echo "  ok: $label"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $label"
    FAIL=$((FAIL + 1))
  fi
}

assert_deny() {
  local label="$1" out="$2"
  if grep -qE '"permissionDecision":"deny"|"decision":"block"' <<<"$out"; then
    echo "  ok: $label"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $label"
    FAIL=$((FAIL + 1))
  fi
}

assert_allow() {
  local label="$1" out="$2"
  if grep -q '"decision":"block"' <<<"$out"; then
    echo "  FAIL: $label (unexpected block)"
    FAIL=$((FAIL + 1))
  else
    echo "  ok: $label"
    PASS=$((PASS + 1))
  fi
}

assert_permit() {
  local label="$1" out="$2"
  if grep -qE '"decision":"block"|"permissionDecision":"deny"' <<<"$out"; then
    echo "  FAIL: $label (unexpected deny/block)"
    FAIL=$((FAIL + 1))
  else
    echo "  ok: $label"
    PASS=$((PASS + 1))
  fi
}

echo "--- instruction-ledger-gate ---"
setup
prompt=$'- fix header overlap\n- unify card hover\n- remove duplicate callout'
out=$(run_hook "$LEDGER_HOOK" UserPromptSubmit "$(jq -n --arg p "$prompt" '{hook_event_name:"UserPromptSubmit",prompt:$p}')")
if grep -qiE 'instruction ledger|unresolved' <<<"$out"; then
  echo "  ok: seeds ledger context for multi-bullet prompt"
  PASS=$((PASS + 1))
else
  echo "  FAIL: seeds ledger context"
  FAIL=$((FAIL + 1))
fi
out=$(run_hook "$LEDGER_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "Stop blocks with unresolved ledger items" "$out"
teardown

echo "--- site-regression-gate ---"
setup
mk_session '{active:true,regression_passed_seq:0,push_intent:false,touch_reason:"edit:site/index.html"}'
out=$(run_hook "$SITE_REG_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "Stop blocks active site session without regression pass" "$out"
jq '.regression_passed_seq = 1' "${SB_TEST_DIR}/site-session.json" >"${SB_TEST_DIR}/site-session.json.tmp" \
  && mv "${SB_TEST_DIR}/site-session.json.tmp" "${SB_TEST_DIR}/site-session.json"
out=$(run_hook "$SITE_REG_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "Stop allows when the regression pass covers the latest counted edit" "$out"
teardown

echo "--- live-publish-evidence-gate ---"
setup
mk_session '{active:true,push_intent:true,live_claim_pending:false}'
out=$(run_hook "$LIVE_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "Stop blocks site push intent without live evidence" "$out"
jq -n --arg sha "$HEAD_SHA" --arg r "$SITE_ROOT" --argjson e "$(date +%s)" '{commit_sha:$sha,project:$r,urls:["https://site.example/"],markers_matched:["hero"],status:"LIVE",verified_at:"t",verified_epoch:$e}' \
  >"${SB_TEST_DIR}/live-publish-evidence.json"
out=$(run_hook "$LIVE_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "Stop allows with valid live-publish-evidence.json" "$out"
teardown

echo "--- R9-05: a fresh spawn marker never skips the parent's Stop gates ---"
setup
mk_session '{active:true,push_intent:true,live_claim_pending:false}'
printf '{"spawned_at":"%s"}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"${SB_TEST_DIR}/orchestrator-worker-active.json"
out=$(run_hook "$LIVE_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "live-publish gate still blocks Stop with a fresh worker marker" "$out"
out=$(run_hook "$VLOOP_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "v-loop rollup gate still blocks Stop with a fresh worker marker" "$out"
teardown

echo "--- R9-31: a prompt that names a delegation keeps the delegation guard on ---"
setup
jq -n '{active:true,host:"codex",task_id:"t1",ownership_scope:["src/"]}' >"${SB_TEST_DIR}/agent-delegation-active.json"
run_hook "$RECORD_HOOK" UserPromptSubmit "$(jq -n --arg p 'Quick question: is the silver-agent-codex delegation still running? Do not change anything.' '{hook_event_name:"UserPromptSubmit",prompt:$p}')" >/dev/null
if [[ -f "${SB_TEST_DIR}/agent-delegation-active.json" ]]; then
  echo "  ok: delegation state survives a prompt that mentions the delegation"
  PASS=$((PASS + 1))
else
  echo "  FAIL: a status question deleted the active delegation state"
  FAIL=$((FAIL + 1))
fi
teardown

echo "--- subagent-stop-enforcement ---"
setup
printf '{"spawned_at":"2026-06-28T12:00:00Z","site_related":true}\n' >"${SB_TEST_DIR}/subagent-spawns.jsonl"
out=$(run_hook "$SUBAGENT_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "Stop blocks when subagents spawned without completion-audit" "$out"
printf 'silver-completion-audit\n' >"$SILVER_BULLET_STATE_FILE"
out=$(run_hook "$SUBAGENT_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "Stop allows when silver-completion-audit recorded" "$out"
teardown

echo "--- subagent per-task completion-audit ---"
setup
run_hook "$SUBAGENT_HOOK" PostToolUse "$(jq -n '{hook_event_name:"PostToolUse",tool_name:"Task",tool_input:{description:"test"}}')" >/dev/null
out=$(run_hook "$SUBAGENT_HOOK" PreToolUse "$(jq -n '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"src/foo.ts"}}')")
assert_deny "PreToolUse Edit blocked after Task return without completion-audit" "$out"
printf 'silver-completion-audit\n' >"$SILVER_BULLET_STATE_FILE"
run_hook "$SUBAGENT_HOOK" PreToolUse "$(jq -n '{hook_event_name:"PreToolUse",tool_name:"Skill",tool_input:{skill:"silver-completion-audit"}}')" >/dev/null
out=$(run_hook "$SUBAGENT_HOOK" PreToolUse "$(jq -n '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"src/foo.ts"}}')")
assert_allow "PreToolUse Edit allowed after completion-audit skill" "$out"
teardown

echo "--- subagent-start ---"
setup
out=$(run_hook "$SUBAGENT_START_HOOK" SubagentStart "$(jq -n '{hook_event_name:"SubagentStart",subagent_type:"generalPurpose",prompt:"invoke sb:execute"}')")
if grep -qiE 'graphify|agentmemory|evidence' <<<"$out"; then
  echo "  ok: subagentStart injects worker tooling banner"
  PASS=$((PASS + 1))
else
  echo "  FAIL: subagentStart banner"
  FAIL=$((FAIL + 1))
fi
if [[ -f "${SB_TEST_DIR}/orchestrator-worker-active.json" ]]; then
  echo "  ok: subagentStart writes worker marker"
  PASS=$((PASS + 1))
else
  echo "  FAIL: worker marker missing"
  FAIL=$((FAIL + 1))
fi
teardown

echo "--- outcomes-check worker skip ---"
setup
printf '{"items":[{"id":"route","status":"pending"}]}' >"${SB_TEST_DIR}/outcomes-session.json"
printf '{"spawned_at":"2026-06-28T12:00:00Z"}' >"${SB_TEST_DIR}/orchestrator-worker-active.json"
out=$(run_hook "$OUTCOMES_HOOK" SubagentStop "$(jq -n '{hook_event_name:"SubagentStop"}')")
assert_allow "SubagentStop skips outcomes-check for worker session" "$out"
teardown

echo "--- v-loop-rollup-gate ---"
setup
mk_session '{active:true,regression_passed_seq:0,touch_reason:"edit:site/index.html"}'
source "$REPO_ROOT/hooks/lib/site-session.sh"
export SB_RUNTIME_STATE_DIR="$SB_TEST_DIR"
load_profile
sb_site_session_init_vloops
out=$(run_hook "$VLOOP_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "Stop blocks active site session with incomplete V-loops" "$out"
sb_site_session_sync_vloops_from_state
printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"${SB_TEST_DIR}/screenshot.png"
sb_site_session_mark_visual_evidence "${SB_TEST_DIR}/screenshot.png"
jq '.regression_passed_seq = 1' "${SB_TEST_DIR}/site-session.json" >"${SB_TEST_DIR}/site-session.json.tmp" && mv "${SB_TEST_DIR}/site-session.json.tmp" "${SB_TEST_DIR}/site-session.json"
sb_site_session_sync_vloops_from_state
out=$(run_hook "$VLOOP_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "Stop allows when site V-loops synced" "$out"
teardown

echo "--- site-visual-evidence-gate ---"
setup
mk_session '{active:true,touch_reason:"edit:site/index.html"}'
out=$(run_hook "$VISUAL_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "Stop blocks site session without visual evidence" "$out"
printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"${SB_TEST_DIR}/x.png"
jq -n --arg r "$SITE_ROOT" --arg p "${SB_TEST_DIR}/x.png" '{captured_at:"t",project:$r,nonce:"n1",edit_seq:1,paths:[$p]}' >"${SB_TEST_DIR}/site-visual-evidence.json"
out=$(run_hook "$VISUAL_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "Stop allows with site-visual-evidence.json" "$out"
teardown

echo "--- record-site-visual-evidence ---"
setup
mk_session '{active:true,touch_reason:"edit:site/index.html"}'
printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' >"${SB_TEST_DIR}/site-shot.png"
run_hook "$RECORD_VISUAL_HOOK" PostToolUse "$(jq -n --arg p "${SB_TEST_DIR}/site-shot.png" '{hook_event_name:"PostToolUse",tool_name:"mcp__playwright__browser_take_screenshot",tool_response:{path:$p}}')" >/dev/null
if [[ -f "${SB_TEST_DIR}/site-visual-evidence.json" ]]; then
  echo "  ok: records screenshot path for visual V-loop"
  PASS=$((PASS + 1))
else
  echo "  FAIL: visual evidence not recorded"
  FAIL=$((FAIL + 1))
fi
teardown

echo "--- this repository's site regression scripts ---"
while IFS= read -r regression; do
  if [[ -f "$REPO_ROOT/$regression" ]] && bash "$REPO_ROOT/$regression" >/dev/null 2>&1; then
    echo "  ok: $regression passes"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $regression"
    FAIL=$((FAIL + 1))
  fi
done < <(jq -r '.site_profile.regression_scripts[]' "$REPO_ROOT/.silver-bullet.json")

echo "--- record-site-session ---"
setup
run_hook "$RECORD_HOOK" PostToolUse "$(jq -n '{hook_event_name:"PostToolUse",tool_name:"Edit",tool_input:{file_path:"site/index.html"}}')" >/dev/null
if [[ -f "${SB_TEST_DIR}/site-session.json" ]] && jq -e '.active == true' "${SB_TEST_DIR}/site-session.json" >/dev/null; then
  echo "  ok: records site/** edit as active site session"
  PASS=$((PASS + 1))
else
  echo "  FAIL: record site edit"
  FAIL=$((FAIL + 1))
fi
teardown

echo "--- site-preview-preflight ---"
setup
# A free ephemeral port: a fixed one can collide with a concurrent run.
SB_SITE_PREVIEW_PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
export SB_SITE_PREVIEW_PORT
out=$(run_hook_worker "$PREVIEW_HOOK" PreToolUse "$(jq -n --arg fp "site/index.html" '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:$fp}}')")
assert_deny "PreToolUse Edit site/** denied when preview unhealthy" "$out"
printf '<html><body>preview</body></html>\n' >"$TMPDIR_TEST/index.html"
python3 -m http.server "$SB_SITE_PREVIEW_PORT" --bind 127.0.0.1 --directory "$TMPDIR_TEST" >/dev/null 2>&1 &
PREVIEW_PID=$!
# Wait until the server accepts connections (a fixed sleep lost the race under load).
python3 - "$SB_SITE_PREVIEW_PORT" <<'PY' || echo "  note: preview server not listening after 15s"
import socket, sys, time
deadline = time.time() + 15
while time.time() < deadline:
    try:
        socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=0.5).close()
        sys.exit(0)
    except OSError:
        time.sleep(0.1)
sys.exit(1)
PY
out=$(run_hook_worker "$PREVIEW_HOOK" PreToolUse "$(jq -n --arg fp "site/index.html" '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:$fp}}')")
assert_permit "PreToolUse Edit site/** allowed when preview healthy" "$out"
teardown

echo "--- site-chrome-guard ---"
setup
out=$(run_hook "$CHROME_HOOK" PreToolUse "$(jq -n --arg fp "site/help/test.html" --arg ns '<nav class="nav-inner">bad</nav>' '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:$fp,new_string:$ns}}')")
assert_deny "PreToolUse denies inline nav chrome in site/help HTML" "$out"
out=$(run_hook "$CHROME_HOOK" PreToolUse "$(jq -n --arg fp "site/tokens.css" --arg ns '@font-face { font-family: Bad; }' '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:$fp,new_string:$ns}}')")
assert_deny "PreToolUse denies tokens.css font-face without override marker" "$out"
out=$(run_hook "$CHROME_HOOK" PreToolUse "$(jq -n --arg fp "site/tokens.css" --arg ns '/* SB FONT TOKEN OVERRIDE */ @font-face { font-family: Bad; }' '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:$fp,new_string:$ns}}')")
assert_permit "PreToolUse allows tokens.css with SB FONT TOKEN OVERRIDE" "$out"
teardown

echo "--- record-recommended-mcp ---"
setup_with_agentmemory
EXPECTED_AM_STATE="$AM_STATE"
out=$(run_hook "$MCP_RECORD_HOOK" PostToolUse "$(jq -n '{hook_event_name:"PostToolUse",tool_name:"MCP",tool_input:{server:"user-agentmemory",toolName:"memory_recall"}}')")
if [[ -f "$EXPECTED_AM_STATE" ]] && grep -qE '^[0-9]+$' "$EXPECTED_AM_STATE"; then
  echo "  ok: records agentmemory MCP usage"
  PASS=$((PASS + 1))
else
  echo "  FAIL: agentmemory MCP usage not recorded"
  FAIL=$((FAIL + 1))
fi
if grep -q 'agentmemory usage recorded' <<<"$out"; then
  echo "  ok: emits recorded confirmation message"
  PASS=$((PASS + 1))
else
  echo "  FAIL: missing recorded confirmation"
  FAIL=$((FAIL + 1))
fi
teardown

echo "--- site-session gate scoping (#244/#245) ---"
setup
mk_session '{active:true,edit_seq:0}'
out=$(run_hook "$VISUAL_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "active without site work — visual gate allows Stop" "$out"
out=$(run_hook "$VLOOP_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "active without site work — vloop gate allows Stop" "$out"
out=$(run_hook "$SITE_REG_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_allow "active without site work — regression gate allows Stop" "$out"
teardown

setup
mk_session '{active:true,touch_reason:"edit:site/index.html"}'
jq -n '{active:true,host:"opencode",task_id:"t1",work_dir:"/tmp",ownership_scope:[]}' \
  >"${SB_TEST_DIR}/agent-delegation-active.json"
out=$(run_hook "$VISUAL_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "site work + agent delegation — visual gate still blocks Stop (R9-04)" "$out"
out=$(run_hook "$VLOOP_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "site work + agent delegation — vloop gate still blocks Stop (R9-04)" "$out"
out=$(run_hook "$SITE_REG_HOOK" Stop "$(jq -n '{hook_event_name:"Stop"}')")
assert_block "site work + agent delegation — regression gate still blocks Stop (R9-04)" "$out"
teardown

setup
mk_session '{active:true,touch_reason:"site-intent"}'
source "$REPO_ROOT/hooks/lib/site-session.sh"
export SB_RUNTIME_STATE_DIR="$SB_TEST_DIR"
load_profile
sb_site_session_record_subagent_spawn '{"description":"silver-agent-opencode pi TUI delegation"}'
if [[ -f "${SB_TEST_DIR}/site-session.json" ]] && jq -e '.touch_reason == "site-intent"' "${SB_TEST_DIR}/site-session.json" >/dev/null; then
  echo "  ok: silver-agent-opencode spawn does not mark site session"
  PASS=$((PASS + 1))
else
  echo "  FAIL: silver-agent-opencode spawn marked site session"
  FAIL=$((FAIL + 1))
fi
teardown

setup
mk_session '{active:true,touch_reason:"edit:site/index.html"}'
run_hook "$RECORD_HOOK" UserPromptSubmit "$(jq -n --arg p 'invoke silver-agent-opencode for pi TUI delegation' '{hook_event_name:"UserPromptSubmit",prompt:$p}')" >/dev/null
if [[ -f "${SB_TEST_DIR}/site-session.json" ]]; then
  echo "  ok: an agent delegation prompt never wipes the site session (R9-12)"
  PASS=$((PASS + 1))
else
  echo "  FAIL: an agent delegation prompt cleared the site session"
  FAIL=$((FAIL + 1))
fi
teardown

echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
