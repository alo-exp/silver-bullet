#!/usr/bin/env bash
# Direct tests for hooks/lib/quality-gate-ledger.sh: append/verify/status,
# hash chain + HMAC, containment, ordering, expiry, re-verification.
set -euo pipefail
# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

# shellcheck source=../../hooks/lib/quality-gate-ledger.sh
source "$TL_REPO_ROOT/hooks/lib/quality-gate-ledger.sh"

LEDGER="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl"
KEYF="$SB_RUNTIME_STATE_DIR/quality-gate-ledger.key"
CFG_VERSION="$(jq -r '.config_version' "$TL_REPO_ROOT/templates/silver-bullet.config.json.default")"

PROJ="$TL_TMP/qproj"; mkdir -p "$PROJ"
git -C "$PROJ" init -q -b main
git -C "$PROJ" config user.email "test@example.com"; git -C "$PROJ" config user.name "Test"; git -C "$PROJ" config commit.gpgsign false
git -C "$PROJ" remote add origin "https://example.com/q.git"
printf '# SB\n' >"$PROJ/silver-bullet.md"
jq -n --arg v "$CFG_VERSION" '{config_version:$v, sb_initiated:true, release:{require_pre_release_quality_gate:true}}' >"$PROJ/.silver-bullet.json"
printf '{"a":{"status":"clean","findings_open":0}}\n' >"$PROJ/manifest.json"
git -C "$PROJ" add -A; git -C "$PROJ" commit -q -m init
SHA="$(git -C "$PROJ" rev-parse HEAD)"

run_append() {  # $1 stage, $2 performer ; evidence/artifacts via env-tuned defaults
  (cd "$PROJ" && QG_STAGE="$1" QG_SHA="$SHA" QG_PERFORMER="$2" QG_TOOL="Bash" \
    QG_COMMAND="bash scripts/validate-x.sh" QG_EXIT=0 QG_STDOUT_SHA="$(printf 'ok' | shasum -a 256 | cut -d' ' -f1)" \
    QG_ARTIFACTS='{"docs/audits/sentinel-skills/manifest.json":"deadbeef"}' \
    sb_quality_gate_append) >/dev/null 2>&1 || true
}
lines() { [[ -f "$LEDGER" ]] && wc -l <"$LEDGER" | tr -d ' ' || echo 0; }

# Path resolution stays inside the state dir even with a hostile override.
assert_eq "default ledger path is in the state dir" "$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl" "$(sb_quality_gate_ledger_file)"
assert_eq "out-of-scope env override is refused" "$SB_RUNTIME_STATE_DIR/quality-gate-ledger.jsonl" "$(SILVER_BULLET_QUALITY_GATE_LEDGER_FILE=/etc/passwd sb_quality_gate_ledger_file)"
assert_eq "in-scope env override honoured" "$SB_RUNTIME_STATE_DIR/custom-ledger.jsonl" "$(SILVER_BULLET_QUALITY_GATE_LEDGER_FILE="$SB_RUNTIME_STATE_DIR/custom-ledger.jsonl" sb_quality_gate_ledger_file)"

# Append mints a 0600 key, chains prev -> hmac, binds sha/project/policy.
run_append 1 sess-direct
assert_eq "direct append writes one entry" "1" "$(lines)"
assert_eq "key created 0600" "600" "$(tl_stat %a "$KEYF")"
e1="$(sed -n '1p' "$LEDGER")"
assert_eq "genesis prev is empty" "" "$(printf '%s' "$e1" | jq -r '.prev // ""')"
assert_match "hmac is 64 hex" '^[0-9a-f]{64}$' "$(printf '%s' "$e1" | jq -r '.hmac // ""')"
assert_eq "entry sha" "$SHA" "$(printf '%s' "$e1" | jq -r '.sha // ""')"
assert_eq "entry policy" "$CFG_VERSION" "$(printf '%s' "$e1" | jq -r '.policy // ""')"
assert_eq "entry project is toplevel|origin" "$(cd "$PROJ" && pwd -P)|https://example.com/q.git" "$(printf '%s' "$e1" | jq -r '.project // ""')"
assert_contains "entry keeps origin" "$e1" "example.com/q.git"
assert_eq "entry time is set" "set" "$([[ -n "$(printf '%s' "$e1" | jq -r '.time // ""')" ]] && echo set || echo unset)"

run_append 2 sess-direct
assert_eq "second entry chains to first hmac" "$(printf '%s' "$e1" | jq -r '.hmac')" "$(sed -n '2p' "$LEDGER" | jq -r '.prev // ""')"

# verify(sha) is per-sha and order-aware at the status level.
assert_eq "verify passes with 2 of 5 stages? no (incomplete)" "1" "$( _v_status=""; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1); printf '%s' "$?" )"
st="$(cd "$PROJ" && sb_quality_gate_status "$SHA")"
assert_contains "status: stage 1 present (stale: fake artifact hash)" "$st" "stage 1: stale"
assert_contains "status: stage 2 present (stale: fake artifact hash)" "$st" "stage 2: stale"
assert_contains "status: stage 3 pending" "$st" "stage 3: pending"
assert_contains "status: 4a pending" "$st" "stage 4a: pending"
assert_contains "status: 4b pending" "$st" "stage 4b: pending"
assert_contains "status: manual-review pending" "$st" "approval manual-review: pending"
assert_contains "status: incomplete" "$st" "incomplete"

# Out-of-order append is refused at record time (4b before 4a).
run_append 4b sess-direct
assert_eq "4b before 4a approval is refused" "2" "$(lines)"

# Expiry config: numeric hours, default 24; garbage falls back to 24.
assert_eq "max age default 24" "24" "$(cd "$PROJ" && sb_quality_gate_max_age_hours)"
assert_eq "max age garbage falls back" "24" "$(cd "$PROJ" && SILVER_BULLET_QG_MAX_AGE_HOURS=soon sb_quality_gate_max_age_hours)"

# Tamper: flipping any byte breaks the chain/HMAC.
cp "$LEDGER" "$TL_TMP/good"
jq -c 'if .stage==2 then .sha="ffffffffffffffffffffffffffffffffffffffff" else . end' "$TL_TMP/good" >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "tampered sha breaks verify" "1" "$rc"
cp "$TL_TMP/good" "$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "restored good ledger back to incomplete-not-tampered" "1" "$rc"
st="$(cd "$PROJ" && sb_quality_gate_status "$SHA")"
assert_contains "restored ledger status parses (not tampered)" "$st" "stage 1: stale"

# Artifact re-verification: entry artifact hash must still match the file at that sha.
# (manifest.json hash was the fake "deadbeef" above, so a full-chain verify must fail
# on re-verification once all stages exist; here it already fails as incomplete, so
# check the dedicated failure surfaces in status after completion below.)
run_append 3 sess-direct
run_append 4a sess-direct
(cd "$PROJ" && QG_TYPE=approval QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval >/dev/null 2>&1) || true
run_append 4b sess-direct
assert_eq "all entries appended (5 stages + approval)" "6" "$(lines)"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "fake artifact hash blocks verify (re-verifiable)" "1" "$rc"

tl_results
