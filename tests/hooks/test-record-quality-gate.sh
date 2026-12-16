#!/usr/bin/env bash
# Behavioural tests for hooks/record-quality-gate.sh (PostToolUse Bash recorder +
# SB APPROVE owner approval) driving hooks/lib/quality-gate-ledger.sh.
# Every case pipes a realistic host payload, as the other record-* tests do.
set -euo pipefail
# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"
KEYF="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.key"
PEND="${SB_RUNTIME_STATE_DIR}/quality-gate-pending-4a-content"
PENDD="${SB_RUNTIME_STATE_DIR}/quality-gate-pending-4a-doc"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"

# A project with the artifacts the stage validators read, on a clean commit.
# $1 = dir, $2 = origin url (empty: no remote)
mkproj() {
  local dir="$1" origin="${2:-}"
  rm -rf "$dir"; mkdir -p "$dir"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.email "test@example.com"
  git -C "$dir" config user.name "Test"
  git -C "$dir" config commit.gpgsign false
  if [[ -n "$origin" ]]; then git -C "$dir" remote add origin "$origin"; fi
  printf '# Silver Bullet\n' >"$dir/silver-bullet.md"
  jq -n --arg v "$CFG_VERSION" --arg sf "$SB_RUNTIME_STATE_DIR/state" \
    '{config_version:$v, sb_initiated:true, project:{active_workflow:"full-dev-cycle"},
      skills:{required_deploy:["silver-quality-gates","silver-context","silver-plan","silver-execute","silver-verify","silver-ship","silver-review","security","silver-secure","silver-validate","silver-review-request","silver-review-triage","silver-triage","silver-branch-finish","silver-completion-audit","tdd","verify-tests"]},
      state:{state_file:$sf},
      release:{require_pre_release_quality_gate:true}}' >"$dir/.silver-bullet.json"
  mkdir -p "$dir/.planning/phases/launch-readiness-adversarial-review" \
           "$dir/docs/audits/sentinel-skills" "$dir/site/content/help" "$dir/tests/scripts" "$dir/scripts"
  cat >"$dir/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md" <<'EOF'
---
status: clean
discovery_clean_streak: 2
manifest_completion: "1177/1177"
git_clean: true
---
body
EOF
  printf '{"audit-skill":{"status":"clean","findings_open":0}}\n' >"$dir/docs/audits/sentinel-skills/manifest.json"
  printf 'security audit clean\n' >"$dir/.planning/pre-release-SECURITY.md"
  printf 'site\n' >"$dir/site/landing.html"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/tests/scripts/test-site-content-freshness.sh"; chmod +x "$dir/tests/scripts/test-site-content-freshness.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/tests/scripts/test-site-doc-freshness.sh"; chmod +x "$dir/tests/scripts/test-site-doc-freshness.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/scripts/validate-launch-review.sh"; chmod +x "$dir/scripts/validate-launch-review.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/scripts/validate-sentinel-skills-manifest.sh"; chmod +x "$dir/scripts/validate-sentinel-skills-manifest.sh"
  git -C "$dir" add -A
  git -C "$dir" commit -q -m init
}

PROJ="$TL_TMP/project"
mkproj "$PROJ" "https://example.com/silver-bullet.git"
SHA="$(git -C "$PROJ" rev-parse HEAD)"
REALPROJ="$(cd "$PROJ" && pwd -P)"

ledger_lines() { [[ -f "$LEDGER" ]] && wc -l <"$LEDGER" | tr -d ' ' || echo 0; }
ledger_stage1_sha() { [[ -f "$LEDGER" ]] || { echo ""; return 0; }; jq -r --arg s "$1" 'select((.stage|tostring)==$s) | .sha' "$LEDGER" 2>/dev/null | head -1; }

# PostToolUse Bash payload: $1 command, $2 exit_code, $3 stdout body, $4 session_id
bash_payload() {
  local cmd="$1" ec="${2:-0}" out="${3:-validator ok}" sid="${4:-sess-a}"
  jq -cn --arg c "$cmd" --argjson ec "$ec" --arg o "$out" --arg s "$sid" --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:$s,cwd:$cwd,tool_input:{command:$c},tool_response:{exit_code:$ec,stdout:$o}}'
}
# PostToolUse Skill payload for the security skill: $1 skill, $2 session_id
skill_payload() {
  jq -cn --arg sk "$1" --arg s "${2:-sess-a}" --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Skill",session_id:$s,cwd:$cwd,tool_input:{skill:$sk},tool_response:{exit_code:0}}'
}
# UserPromptSubmit payload: $1 first line (+ rest), $2 session_id, $3 extra JSON object (default {})
ups_payload() {
  jq -cn --arg p "$1" --arg s "${2-sess-a}" --argjson x "${3:-{}}" \
    '{hook_event_name:"UserPromptSubmit",tool_name:"",session_id:$s,prompt:$p,cwd:"'"$PROJ"'"} + $x'
}
# Skill payload with an exit code: $1 skill, $2 session_id, $3 exit_code
skill_payload_ec() {
  jq -cn --arg sk "$1" --arg s "${2:-sess-a}" --argjson ec "$3" --arg cwd "$PROJ" \
    '{hook_event_name:"PostToolUse",tool_name:"Skill",session_id:$s,cwd:$cwd,tool_input:{skill:$sk},tool_response:{exit_code:$ec}}'
}
# Run the recorder in $PROJ with $1 payload; captures TL_OUT/TL_STATUS.
rec_bash() { tl_run_stdin "$1" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"; }
verify() {  # $1 sha (default HEAD); prints verifier stdout, status in TL_STATUS
  local sha="${1:-$SHA}"
  tl_run bash -c 'cd "$1" && shift && source "$1" && sb_quality_gate_verify "$2"' _ "$PROJ" "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh" "$sha"
}
status_of() { (cd "$PROJ" && source "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh" && sb_quality_gate_status "$1"); }

reset_ledger() { rm -f "$LEDGER" "$KEYF" "$PEND" "$PENDD"; }

# ── Stage 1 via its validator; artifact ready ─────────────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 'launch clean')"
assert_eq "stage 1 validator green records one entry" "1" "$(ledger_lines)"
assert_contains "stage 1 recorded message" "$TL_OUT" "stage 1"
assert_contains "entry 1 binds the HEAD sha" "$TL_OUT" "$(printf '%s' "$SHA" | cut -c1-7)"
assert_eq "entry 1 sha is HEAD" "$SHA" "$(ledger_stage1_sha 1)"
entry1="$(sed -n '1p' "$LEDGER" 2>/dev/null || true)"
assert_eq "entry is chain genesis" "" "$(printf '%s' "$entry1" | jq -r '.prev // ""')"
assert_match "entry 1 carries an HMAC" '^[0-9a-f]{64}$' "$(printf '%s' "$entry1" | jq -r '.hmac // ""')"
assert_eq "entry 1 performer is the payload session" "sess-a" "$(printf '%s' "$entry1" | jq -r '.performer // ""')"
assert_eq "entry 1 policy version comes from config" "$CFG_VERSION" "$(printf '%s' "$entry1" | jq -r '.policy // ""')"
assert_eq "entry 1 project is the toplevel|origin" "$REALPROJ|https://example.com/silver-bullet.git" "$(printf '%s' "$entry1" | jq -r '.project // ""')"
assert_contains "entry 1 keeps the origin url" "$entry1" "example.com/silver-bullet"
assert_eq "entry 1 exit code recorded" "0" "$(printf '%s' "$entry1" | jq -r '.evidence.exit_code // ""')"
assert_contains "entry 1 keeps the exact validator command" "$entry1" "scripts/validate-launch-review.sh"
assert_match "entry 1 evidence is a sha256 of stdout" '^[0-9a-f]{64}$' "$(printf '%s' "$entry1" | jq -r '.evidence.stdout_sha256 // ""')"
assert_contains "entry 1 binds the launch manifest hash" "$entry1" "LAUNCH-REVIEW.md"
assert_eq "ledger key file exists" "present" "$([[ -f "$KEYF" ]] && echo present || echo absent)"
assert_eq "ledger key is 0600" "600" "$(tl_stat %a "$KEYF")"
assert_eq "ledger 0600 too" "600" "$(tl_stat %a "$LEDGER")"

# ── Validator-only green, artifact missing: records nothing, says why ─────────
reset_ledger
rm "$PROJ/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md"
git -C "$PROJ" add -A; git -C "$PROJ" commit -q -m drop-launch
SHA="$(git -C "$PROJ" rev-parse HEAD)"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 'launch clean')"
assert_eq "missing launch artifact records nothing" "0" "$(ledger_lines)"
assert_contains "missing artifact explains itself" "$TL_OUT" "LAUNCH-REVIEW"
git -C "$PROJ" checkout -q HEAD~1 -- .planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md
git -C "$PROJ" add -A; git -C "$PROJ" commit -q -m restore-launch
SHA="$(git -C "$PROJ" rev-parse HEAD)"

# ── Non-zero / unknown exit / unrelated command: nothing ──────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 1 'launch dirty')"
assert_eq "non-zero validator exit records nothing" "0" "$(ledger_lines)"
rec_bash "$(bash_payload 'echo hello' 0 'hello')"
assert_eq "unrelated command records nothing" "0" "$(ledger_lines)"
assert_eq "unrelated command is silent" "" "$TL_OUT"
unknown_ec="$(jq -cn --arg c 'bash scripts/validate-launch-review.sh' '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",tool_input:{command:$c},tool_response:{stdout:"x"}}')"
rec_bash "$unknown_ec"
assert_eq "missing exit code records nothing (never taken as success)" "0" "$(ledger_lines)"

# ── Full ordered completion, then verification passes ─────────────────────────
reset_ledger
mkproj "$PROJ" "https://example.com/silver-bullet.git"
SHA="$(git -C "$PROJ" rev-parse HEAD)"; REALPROJ="$(cd "$PROJ" && pwd -P)"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1 ok')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2 ok')"
assert_contains "stage 2 message" "$TL_OUT" "stage 2"
# security skill completion (sealed state written by record-skill in the real flow)
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
rec_bash "$(skill_payload security)"
assert_contains "stage 3 security message" "$TL_OUT" "stage 3"
for t in test-site-content-freshness test-site-doc-freshness; do
  rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 "${t} ok")"
done
assert_contains "stage 4a content test recorded" "$TL_OUT" "stage 4a"
first7="$(printf '%s' "$SHA" | cut -c1-7)"
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
assert_contains "owner approval for 4a recorded" "$TL_OUT" "SB APPROVE"
approval="$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="approval" and .stage=="4a") | .approve_sha' "$LEDGER" 2>/dev/null | head -1 || true)"
assert_eq "approval binds the full sha" "$SHA" "$approval"
rec_bash "$(ups_payload "SB APPROVE manual-review ${first7}" "sess-owner")"
assert_contains "manual-review approval recorded" "$TL_OUT" "SB APPROVE"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle ok')"
assert_contains "stage 4b message" "$TL_OUT" "stage 4b"
assert_eq "bundle contains exactly 7 entries (5 stages + 2 approvals; halves are pending files)" "7" "$(ledger_lines)"
verify "$SHA"
assert_eq "ordered completion verifies" "0" "$TL_STATUS"
assert_contains "verifier names the sha" "$TL_OUT" "$SHA"
st="$(status_of "$SHA")"
assert_contains "status reports stage 1 done" "$st" "stage 1: done"
assert_contains "status reports approval done" "$st" "approval 4a: done"
assert_contains "status reports manual-review done" "$st" "approval manual-review: done"
assert_contains "status reports complete" "$st" "complete"

# ── Out of order: 4b before 4a approval must not verify ───────────────────────
# (fresh full run minus the approval; 4b present, approval absent)
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok)"; done
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle')"
verify "$SHA"
assert_eq "missing 4a approval blocks verification" "1" "$TL_STATUS"
assert_contains "verifier names the missing approval" "$TL_OUT" "4a"

# ── Interrupted run: stage 1 only ──────────────────────────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
verify "$SHA"
assert_eq "interrupted run (stage 1 only) does not verify" "1" "$TL_STATUS"
st="$(status_of "$SHA")"
assert_contains "status shows stage 2 pending after interrupt" "$st" "stage 2: pending"

# ── Wrong sha / different project ──────────────────────────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
verify "0000000000000000000000000000000000000000"
assert_eq "wrong sha does not verify" "1" "$TL_STATUS"
OTHER="$TL_TMP/other"; mkproj "$OTHER" "https://example.com/other.git"
OSHA="$(git -C "$OTHER" rev-parse HEAD)"
verify "$OSHA"
assert_eq "entries for another project do not verify" "1" "$TL_STATUS"
# approval for another sha never satisfies this one
rec_bash "$(ups_payload "SB APPROVE 4a deadbee" "sess-owner")"
assert_contains "approval with a wrong prefix is refused audibly" "$TL_OUT" "SB APPROVE"
assert_eq "wrong-sha approval adds no entry" "1" "$(ledger_lines)"

# ── Tampering, key deletion, truncated/stale restore ───────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
cp "$LEDGER" "$TL_TMP/ledger-good" 2>/dev/null || : >"$TL_TMP/ledger-good"
# tamper one entry's evidence
jq -c 'if .stage==2 then .evidence.exit_code=9 else . end' "$TL_TMP/ledger-good" >"$LEDGER"
verify "$SHA"
assert_eq "tampered entry fails verification" "1" "$TL_STATUS"
# restore good, then delete the key
cp "$TL_TMP/ledger-good" "$LEDGER"
rm "$KEYF"
verify "$SHA"
assert_eq "deleted key fails verification" "1" "$TL_STATUS"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
assert_eq "recorder refuses to re-key silently" "2" "$(ledger_lines)"
# restore, then truncate the chain (stale restore: an older prefix)
cp "$TL_TMP/ledger-good" "$LEDGER"
head -n 1 "$TL_TMP/ledger-good" >"$LEDGER"
verify "$SHA"
assert_eq "truncated (stale-restored) ledger does not verify" "1" "$TL_STATUS"
# append a forged entry with a wrong HMAC to the good ledger
cp "$TL_TMP/ledger-good" "$LEDGER"
jq -c '{stage:3,sha:"'"$SHA"'",type:"stage",hmac:"0000000000000000000000000000000000000000000000000000000000000000",prev:"x"}' >>"$LEDGER" 2>/dev/null || true
verify "$SHA"
assert_eq "forged HMAC entry fails verification" "1" "$TL_STATUS"

# ── Expiry and renewal ─────────────────────────────────────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok)"; done
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
rec_bash "$(ups_payload "SB APPROVE manual-review ${first7}" "sess-owner")"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle')"
verify "$SHA"
assert_eq "fresh completion verifies before expiry" "0" "$TL_STATUS"
# age every entry past the configured max age (default 24h), re-signing so the
# chain stays valid and the failure reason is expiry, not tampering
python3 - "$LEDGER" "$KEYF" <<'PY'
import json, sys, hmac, hashlib
path, key_path = sys.argv[1], sys.argv[2]
key = open(key_path, "rb").read().strip()
rows = [json.loads(l) for l in open(path) if l.strip()]
prev = ""
for r in rows:
    r["time"] = "2000-01-01T00:00:00Z"
    r["prev"] = prev
    canon = {k: r.get(k) for k in ("type","stage","sha","project","policy","performer","time","prev","evidence","artifacts","approve_sha","prompt_sha256")}
    mac = hmac.new(key, json.dumps(canon, sort_keys=True, separators=(",", ":")).encode(), hashlib.sha256).hexdigest()
    r["hmac"] = mac
    prev = mac
open(path, "w").write("\n".join(json.dumps(r, sort_keys=True) for r in rows) + "\n")
PY
verify "$SHA"
assert_eq "expired entries do not verify" "1" "$TL_STATUS"
assert_contains "expiry is named" "$TL_OUT" "expired"
# renewal: a fresh stage-1 run now; stage 2+ still expired → still blocked, then all renewed
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1 fresh')"
verify "$SHA"
assert_eq "partial renewal still blocked by expired later stages" "1" "$TL_STATUS"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2 fresh')"
rec_bash "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 'fresh ok')"; done
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
rec_bash "$(ups_payload "SB APPROVE manual-review ${first7}" "sess-owner")"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle fresh')"
verify "$SHA"
assert_eq "full renewal verifies again (later entry replaces expired)" "0" "$TL_STATUS"

# ── Nested sessions (two performers) ───────────────────────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1' sess-a)"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2' sess-b)"
rec_bash "$(skill_payload security sess-b)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok sess-a)"; done
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
rec_bash "$(ups_payload "SB APPROVE manual-review ${first7}" "sess-owner")"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle' sess-b)"
verify "$SHA"
assert_eq "two performers (nested sessions) verify together" "0" "$TL_STATUS"
assert_eq "both stage performers are recorded" "sess-a sess-b" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="stage") | .performer // ""' "$LEDGER" 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//' || true)"
assert_contains "owner approval performer is recorded too" "$([[ -f "$LEDGER" ]] && cat "$LEDGER" || true)" "sess-owner"

# ── Restart does not clear; session-start leaves the ledger alone ─────────────
before="$(ledger_lines)"
assert_eq "ledger survives across recorder invocations (restart)" "7" "$before"
# approval text inside a quoted/mention context is not an approval (first line only)
reset_ledger
rec_bash "$(ups_payload "please run SB APPROVE 4a ${first7} now" "sess-owner")"
assert_eq "SB APPROVE not on the first line records nothing" "0" "$(ledger_lines)"
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-worker")"
assert_eq "SB APPROVE with a valid prefix records the approval" "1" "$(ledger_lines)"
# the approval never lands in the general skill state file
assert_not_contains "approval is not in the skill state file" "$(cat "$SB_RUNTIME_STATE_DIR/state" 2>/dev/null)" "SB APPROVE"

# ── Stage 4a needs BOTH freshness halves; doc half alone is not 4a ────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
rec_bash "$(skill_payload security)"
_int_before="$(ledger_lines)"
rec_bash "$(bash_payload 'bash tests/scripts/test-site-doc-freshness.sh' 0 ok)"
assert_eq "one freshness half records no stage entry yet" "$_int_before" "$(ledger_lines)"
assert_file_exists "half progress kept in pending file" "$PENDD"
rec_bash "$(bash_payload 'bash tests/scripts/test-site-content-freshness.sh' 0 ok)"
assert_eq "second freshness half completes stage 4a entry" "$((_int_before + 1))" "$(ledger_lines)"
assert_eq "4a entry stage" "4a" "$(jq -r 'select(.type=="stage") | .stage // ""' "$LEDGER" | tail -1)"
assert_file_absent "pending halves cleared after 4a" "$PENDD"

# ── Stage 3 requires the security skill record, not a bare claim ──────────────
reset_ledger
printf 'silver-quality-gates\n' >"$SB_RUNTIME_STATE_DIR/state"
rec_bash "$(skill_payload security)"
assert_eq "security payload without a sealed record records nothing" "0" "$(ledger_lines)"
# with the record sealed (record-skill's own seal), the payload records stage 3
# shellcheck source=../../hooks/lib/state-seal.sh
source "$TL_REPO_ROOT/hooks/lib/state-seal.sh"
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
sb_state_seal_write "$SB_RUNTIME_STATE_DIR/state"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
_int3_before="$(ledger_lines)"
rec_bash "$(skill_payload security)"
assert_eq "security with sealed record records stage 3" "$((_int3_before + 1))" "$(ledger_lines)"
assert_eq "stage 3 entry" "3" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="stage") | .stage // "" | tostring' "$LEDGER" 2>/dev/null | tail -1 || true)"
assert_contains "stage 3 names the skill channel" "$([[ -f "$LEDGER" ]] && cat "$LEDGER" || true)" "security"

# ── Manual review approval (stage 1 human part) ────────────────────────────────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(ups_payload "SB APPROVE manual-review ${first7}" "sess-owner")"
assert_contains "manual-review approval recorded" "$TL_OUT" "SB APPROVE"
assert_eq "manual-review approval entry" "manual-review" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="approval") | .stage' "$LEDGER" 2>/dev/null | head -1 || true)"

# RED additions: manual-review required, SB APPROVE provenance, ordering
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok)"; done
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle')"
verify "$SHA"
assert_eq "missing manual-review approval blocks verification" "1" "$TL_STATUS"
assert_contains "verifier names the missing manual-review approval" "$TL_OUT" "manual-review"
reset_ledger
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "")"
assert_eq "SB APPROVE without session_id records nothing" "0" "$(ledger_lines)"
assert_contains "no-session approval is refused audibly" "$TL_OUT" "session_id"
reset_ledger
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner" '{"agent_id":"worker-1"}')"
assert_eq "worker SB APPROVE records nothing" "0" "$(ledger_lines)"
reset_ledger
rec_bash "$(ups_payload "SB APPROVE 4a-site-scan ${first7}" "sess-owner")"
assert_eq "4a-site-scan alias records canonical 4a approval" "4a" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="approval") | .stage' "$LEDGER" 2>/dev/null | head -1 || true)"
reset_ledger
rec_bash "$(ups_payload "SB APPROVE site-scan ${first7}" "sess-owner")"
assert_eq "site-scan alias records canonical 4a approval" "4a" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="approval") | .stage' "$LEDGER" 2>/dev/null | head -1 || true)"
reset_ledger
rec_bash "$(ups_payload "SB APPROVE adversarial ${first7}" "sess-owner")"
assert_eq "adversarial alias records canonical manual-review approval" "manual-review" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="approval") | .stage' "$LEDGER" 2>/dev/null | head -1 || true)"
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok)"; done
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
_lines_before_bundle="$(ledger_lines)"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle')"
assert_eq "4b before manual-review approval records nothing" "$_lines_before_bundle" "$(ledger_lines)"
assert_contains "4b refusal names manual-review" "$TL_OUT" "manual-review"
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
for t in test-site-content-freshness test-site-doc-freshness; do rec_bash "$(bash_payload "bash tests/scripts/${t}.sh" 0 ok)"; done
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
rec_bash "$(ups_payload "SB APPROVE manual-review ${first7}" "sess-owner")"
rec_bash "$(bash_payload 'bash tests/run-all-tests.sh' 0 'bundle')"
verify "$SHA"
assert_eq "in-order completion verifies before disorder" "0" "$TL_STATUS"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1 again')"
verify "$SHA"
assert_eq "out-of-order latest entries do not verify" "1" "$TL_STATUS"
assert_contains "order failure is named" "$TL_OUT" "order"


# ── Hardening RED: only a command that actually runs the validator records ─────
# A payload whose command merely names a validator (echo/cat/grep) or chains it
# behind a failing-first command must not record. The recorder proves the
# invoked script (shell analysis) instead of substring-matching the command.
reset_ledger
_rec_before="$(ledger_lines)"
rec_bash "$(bash_payload 'echo scripts/validate-launch-review.sh' 0 'scripts/validate-launch-review.sh')"
assert_eq "echo of validator path records nothing" "$_rec_before" "$(ledger_lines)"
rec_bash "$(bash_payload 'cat scripts/validate-launch-review.sh' 0 'validator body')"
assert_eq "cat of validator records nothing" "$_rec_before" "$(ledger_lines)"
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh && echo done' 0 's1 done')"
assert_eq "chained validator run records stage 1" "1" "$(ledger_lines)"
reset_ledger
rec_bash "$(bash_payload 'false; bash scripts/validate-launch-review.sh' 0 's1 x')"
assert_eq "failing-first chain records nothing (whole-call exit untrusted)" "0" "$(ledger_lines)"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh; false' 0 's1 x')"
assert_eq "validator then false records nothing" "0" "$(ledger_lines)"

# ── Hardening RED: Codex exec_command runs the validators too ──────────────────
reset_ledger
exec_payload() { jq -cn --arg c "$1" --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"exec_command",session_id:"sess-codex",cwd:$cwd,tool_input:{cmd:$c},tool_response:{exit_code:0,stdout:"ok"}}'; }
rec_bash "$(exec_payload 'bash scripts/validate-launch-review.sh')"
assert_eq "exec_command validator records stage 1" "1" "$(ledger_lines)"
assert_eq "exec_command performer recorded" "sess-codex" "$([[ -f "$LEDGER" ]] && jq -r '.performer // ""' "$LEDGER" 2>/dev/null | head -1 || true)"

# ── Hardening RED: Codex security skill via the invoke-skill adapter (stage 3) ─
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
sb_state_seal_write "$SB_RUNTIME_STATE_DIR/state"
_int_before="$(ledger_lines)"
adapter_payload() { jq -cn --arg c "$1" --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"exec_command",session_id:"sess-codex",cwd:$cwd,tool_input:{cmd:$c},tool_response:{exit_code:0,stdout:"skill ok"}}'; }
rec_bash "$(adapter_payload "bash $TL_REPO_ROOT/scripts/silver-bullet invoke-skill security")"
assert_eq "invoke-skill security records stage 3" "$((_int_before + 1))" "$(ledger_lines)"
assert_eq "stage 3 entry via adapter" "3" "$([[ -f "$LEDGER" ]] && jq -r 'select(.type=="stage") | .stage // "" | tostring' "$LEDGER" 2>/dev/null | tail -1 || true)"
assert_contains "stage 3 names the adapter channel" "$([[ -f "$LEDGER" ]] && cat "$LEDGER" || true)" "invoke-skill"

# ── Hardening RED: session restart keeps the ledger; approval without host session refused ─
reset_ledger
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "")"
assert_eq "approval without host session records nothing" "0" "$(ledger_lines)"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
assert_eq "ledger survives a session restart (fresh invocation)" "1" "$(ledger_lines)"

# ── Coverage: inert guards and payload fallbacks ───────────────────────────────
run_hook_raw() { tl_run_stdin "$1" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"; }
run_hook_raw ""
assert_eq "empty payload is inert" "0" "$TL_STATUS"
run_hook_raw "not json"
assert_eq "non-JSON payload is inert" "0" "$TL_STATUS"
run_hook_raw '[]'
assert_eq "non-object payload is inert" "0" "$TL_STATUS"
run_hook_raw "$(jq -cn '{hook_event_name:"PreToolUse",tool_name:"Bash",session_id:"sess-a",tool_input:{command:"bash scripts/validate-launch-review.sh"},tool_response:{exit_code:0}}')"
assert_eq "non-PostToolUse event is inert" "0" "$TL_STATUS"
run_hook_raw "$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Read",session_id:"sess-a",cwd:$cwd,tool_input:{file_path:"x"},tool_response:{exit_code:0}}')"
assert_eq "non-shell tool is inert" "0" "$TL_STATUS"
run_hook_raw "$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",cwd:$cwd,tool_input:{command:""},tool_response:{exit_code:0}}')"
assert_eq "empty command is inert" "0" "$TL_STATUS"
# Outside any SB project: inert (run from a bare temp dir).
BARE9="$TL_TMP/bare9"; mkdir -p "$BARE9"
tl_run_stdin "$(jq -cn --arg cwd "$BARE9" '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",cwd:$cwd,tool_input:{command:"bash scripts/validate-launch-review.sh"},tool_response:{exit_code:0}}')" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$BARE9" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"
assert_eq "outside an SB project is inert" "0" "$TL_STATUS"
# Inactive project: sb_initiated false.
INACT9="$TL_TMP/inact9"; mkdir -p "$INACT9"
git -C "$INACT9" init -q -b main; git -C "$INACT9" config user.email "t@e.c"; git -C "$INACT9" config user.name T; git -C "$INACT9" config commit.gpgsign false
printf '# SB\n' >"$INACT9/silver-bullet.md"; jq -n '{config_version:"0.54.0", sb_initiated:false}' >"$INACT9/.silver-bullet.json"
git -C "$INACT9" add -A; git -C "$INACT9" commit -qm init
tl_run_stdin "$(jq -cn --arg cwd "$INACT9" '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",cwd:$cwd,tool_input:{command:"bash scripts/validate-launch-review.sh"},tool_response:{exit_code:0}}')" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$INACT9" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"
assert_eq "inactive project is inert" "0" "$TL_STATUS"
# Missing jq / git: inert (PATH without them).
NOJQ_QG="$(tl_path_without jq)"
NOGIT_QG="$(tl_path_without git)"
reset_ledger
rec_path() { tl_run_stdin "$1" /usr/bin/env PATH="$2" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$PROJ" "$TL_REPO_ROOT/hooks/record-quality-gate.sh"; }
rec_path "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 'x')" "$NOJQ_QG"
assert_eq "without jq the recorder stays inert" "0" "$(ledger_lines)"
rec_path "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 'x')" "$NOGIT_QG"
assert_eq "without git the recorder stays inert" "0" "$(ledger_lines)"
# Odd session ids are sanitised to a safe performer.
reset_ledger
odd_sid="$(printf 'bad sid!%s' "$(printf 'x%.0s' $(seq 1 80))")"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1' "$odd_sid")"
assert_eq "long odd session records with sanitised performer" "unknown" "$(jq -r '.performer // ""' "$LEDGER" 2>/dev/null | head -1)"
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1' 'bad sid!')"
assert_eq "second odd-session run also records" "2" "$(ledger_lines)"
# Separator owns the exit status: validator piped refuses even though argv matches.
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh | tail -5' 0 's1')"
assert_eq "piped validator records nothing" "0" "$(ledger_lines)"
assert_contains "pipe refusal says why" "$TL_OUT" "not recorded"
# Stage-3 tail refusals: missing exit code and non-zero exit on the Skill call.
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
printf 'security\n' >"$SB_RUNTIME_STATE_DIR/state"
skill_noec="$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Skill",session_id:"sess-a",cwd:$cwd,tool_input:{skill:"security"},tool_response:{stdout:"x"}}')"
rec_bash "$skill_noec"
assert_eq "security skill without exit code records nothing" "2" "$(ledger_lines)"
rec_bash "$(skill_payload_ec security sess-a 3)"
assert_eq "security skill non-zero exit records nothing" "2" "$(ledger_lines)"
assert_contains "non-zero skill refusal says why" "$TL_OUT" "exit 3"
# Non-security skill payloads are ignored quietly.
rec_bash "$(skill_payload silver-plan)"
assert_eq "other skill payloads record nothing" "2" "$(ledger_lines)"
# Tool payloads without stdout still record (empty hash is fine).
reset_ledger
nostdout="$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",cwd:$cwd,tool_input:{command:"bash scripts/validate-launch-review.sh"},tool_response:{exit_code:0}}')"
rec_bash "$nostdout"
assert_eq "validator without stdout evidence still records" "1" "$(ledger_lines)"
# exitCode spelling (Codex) is honoured.
reset_ledger
rec_bash "$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"exec_command",session_id:"sess-a",cwd:$cwd,tool_input:{cmd:"bash scripts/validate-launch-review.sh"},tool_response:{exitCode:0,output:"ok"}}')"
assert_eq "exitCode spelling records" "1" "$(ledger_lines)"
# Approval failure message when the prefix does not match (already covered) and
# the empty-prompt UserPromptSubmit path.
reset_ledger
rec_bash "$(ups_payload '' 'sess-owner')"
assert_eq "empty prompt records nothing" "0" "$(ledger_lines)"

# ── Coverage: 4a pending halves, approval failure, missing-artifact branches ────
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
rec_bash "$(bash_payload 'bash tests/scripts/test-site-doc-freshness.sh' 0 ok)"
rec_bash "$(bash_payload 'bash tests/scripts/test-site-content-freshness.sh' 0 ok)"
assert_eq "4a completes from doc-first order" "4" "$(ledger_lines)"
assert_contains "4a completion names both halves" "$TL_OUT" "both freshness halves"
# Other half pending for a different sha: refused and cleared.
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
rec_bash "$(skill_payload security)"
rec_bash "$(bash_payload 'bash tests/scripts/test-site-doc-freshness.sh' 0 ok)"
printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' >"$PENDD"
_lines_before_4a="$(ledger_lines)"
rec_bash "$(bash_payload 'bash tests/scripts/test-site-content-freshness.sh' 0 ok)"
assert_eq "stale pending half for another sha records nothing new" "$_lines_before_4a" "$(ledger_lines)"
assert_contains "stale half refusal names the sha problem" "$TL_OUT" "different sha"
assert_file_absent "stale pending half cleared" "$PENDD"
# Approval append failure message: broken ledger (tampered) refuses the approval.
reset_ledger
rec_bash "$(bash_payload 'bash scripts/validate-launch-review.sh' 0 's1')"
printf 'garbage\n' >>"$LEDGER"
rec_bash "$(ups_payload "SB APPROVE 4a ${first7}" "sess-owner")"
assert_contains "approval on a broken ledger is refused audibly" "$TL_OUT" "could not be recorded"
# Missing sentinel artifact (validator-only green) records nothing.
reset_ledger
rm -f "$PROJ/docs/audits/sentinel-skills/manifest.json"
rec_bash "$(bash_payload 'bash scripts/validate-sentinel-skills-manifest.sh' 0 's2')"
assert_eq "missing sentinel manifest records nothing" "0" "$(ledger_lines)"
printf '{"audit-skill":{"status":"clean","findings_open":0}}\n' >"$PROJ/docs/audits/sentinel-skills/manifest.json"
# Stage 3 ledger refusal (prior stages missing) names the prior stage.
reset_ledger
rec_bash "$(skill_payload security)"
assert_eq "stage 3 before stages 1-2 records nothing" "0" "$(ledger_lines)"
assert_contains "stage 3 refusal names the missing prior stage" "$TL_OUT" "prior stage"
# Array cmd (exec_command argv form) joins into a command string.
reset_ledger
rec_bash "$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"exec_command",session_id:"sess-a",cwd:$cwd,tool_input:{cmd:["bash","scripts/validate-launch-review.sh"]},tool_response:{exit_code:0,output:"ok"}}')"
assert_eq "argv-form cmd records stage 1" "1" "$(ledger_lines)"
# Numeric-string exit codes and tool_response output fallback.
reset_ledger
rec_bash "$(jq -cn --arg cwd "$PROJ" '{hook_event_name:"PostToolUse",tool_name:"Bash",session_id:"sess-a",cwd:$cwd,tool_input:{command:"bash scripts/validate-launch-review.sh"},tool_response:{exit_code:"0",output:"ok"}}')"
assert_eq "string exit code records" "1" "$(ledger_lines)"
tl_results
