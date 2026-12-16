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
(cd "$PROJ" && QG_STAGE=manual-review QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval >/dev/null 2>&1) || true
run_append 4b sess-direct
assert_eq "all entries appended (5 stages + 2 approvals)" "7" "$(lines)"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "fake artifact hash blocks verify (re-verifiable)" "1" "$rc"

# Coverage: fallbacks, validation refusals, chain branches, lock protocol, expiry/status.
NOSHA256="$(tl_path_without sha256sum)"
NOSHA2="$(tl_path_without sha256sum shasum)"
NOSHA3="$(tl_path_without sha256sum shasum openssl)"
NOJQ9="$(tl_path_without jq)"
NOSSL9="$(tl_path_without openssl)"
NOPYSSL9="$(tl_path_without python3 openssl)"
# Ensure a ledger+key exist for hmac tests (the run above minted them).
printf 'abc' >"$TL_TMP/f9"
assert_eq "policy helper reads config_version" "$CFG_VERSION" "$(cd "$PROJ" && sb_quality_gate_policy "$PROJ")"
assert_eq "stage order 1" "1" "$(_sb_qg_stage_order 1)"
assert_eq "stage order 2" "2" "$(_sb_qg_stage_order 2)"
assert_eq "stage order 3" "3" "$(_sb_qg_stage_order 3)"
assert_eq "stage order 4a" "4" "$(_sb_qg_stage_order 4a)"
assert_eq "stage order 4b" "5" "$(_sb_qg_stage_order 4b)"
assert_eq "stage order manual-review" "0" "$(_sb_qg_stage_order manual-review)"
assert_eq "stage order unknown" "-1" "$(_sb_qg_stage_order bogus)"
# sha256 fallbacks (stdin + file); failing tool stubbed in TL_BIN and removed after.
want9="$(printf 'abc' | sha256sum | cut -d' ' -f1)"
assert_eq "sha256 stdin: shasum fallback" "$want9" "$(printf 'abc' | PATH="$NOSHA256" _sb_qg_sha256)"
assert_eq "sha256 stdin: shasum ok" "$want9" "$(printf 'abc' | PATH="$NOSHA256" _sb_qg_sha256)"
assert_eq "sha256 stdin: openssl fallback" "$want9" "$(printf 'abc' | PATH="$NOSHA2" _sb_qg_sha256)"
rc=0; printf 'abc' | PATH="$NOSHA3" _sb_qg_sha256 >/dev/null 2>&1 || rc=$?; assert_eq "sha256 stdin: no tool fails" "1" "$rc"
assert_eq "sha256 file: shasum fallback" "$want9" "$(PATH="$NOSHA256" _sb_qg_file_sha256 "$TL_TMP/f9")"
assert_eq "sha256 file: openssl fallback" "$want9" "$(PATH="$NOSHA2" _sb_qg_file_sha256 "$TL_TMP/f9")"
rc=0; PATH="$NOSHA3" _sb_qg_file_sha256 "$TL_TMP/f9" >/dev/null 2>&1 || rc=$?; assert_eq "sha256 file: no tool fails" "1" "$rc"
rc=0; _sb_qg_file_sha256 "$TL_TMP/nonexistent9" >/dev/null 2>&1 || rc=$?; assert_eq "sha256 file: missing file fails" "1" "$rc"
for tool9 in sha256sum shasum openssl; do
  tl_stub "$tool9" 'exit 1'; hash -r
  case "$tool9" in
    sha256sum) P9="$PATH" ;;
    shasum) P9="$TL_BIN:$NOSHA256" ;;
    openssl) P9="$TL_BIN:$NOSHA2" ;;
  esac
  rc=0; printf 'x' | PATH="$P9" _sb_qg_sha256 >/dev/null 2>&1 || rc=$?; assert_eq "sha256 stdin: failing $tool9 fails" "1" "$rc"
  rc=0; PATH="$P9" _sb_qg_file_sha256 "$TL_TMP/f9" >/dev/null 2>&1 || rc=$?; assert_eq "sha256 file: failing $tool9 fails" "1" "$rc"
  rm -f "$TL_BIN/$tool9"; hash -r
done
# HMAC: openssl path, python fallback, no-key, empty key, failing openssl, no tool.
assert_match "hmac via openssl is hex" '^[0-9a-f]{64}$' "$(printf 'data' | _sb_qg_hmac)"
assert_match "hmac via python fallback is hex" '^[0-9a-f]{64}$' "$(printf 'data' | PATH="$NOSSL9" _sb_qg_hmac)"
rc=0; printf 'data' | PATH="$NOPYSSL9" _sb_qg_hmac >/dev/null 2>&1 || rc=$?; assert_eq "hmac with no tool fails" "1" "$rc"
_saved_key="$(cat "$KEYF")"
mv "$KEYF" "$TL_TMP/key9.bak"
rc=0; printf 'x' | _sb_qg_hmac >/dev/null 2>&1 || rc=$?; assert_eq "hmac with no key fails" "1" "$rc"
printf '   \n' >"$KEYF"
rc=0; printf 'x' | _sb_qg_hmac >/dev/null 2>&1 || rc=$?; assert_eq "hmac with blank key fails" "1" "$rc"
printf '%s' "$_saved_key" >"$KEYF"; chmod 600 "$KEYF"
tl_stub openssl 'exit 1'; hash -r
rc=0; printf 'x' | _sb_qg_hmac >/dev/null 2>&1 || rc=$?; assert_eq "hmac with failing openssl fails" "1" "$rc"
rm -f "$TL_BIN/openssl"; hash -r
# Symlinked key is refused.
mv "$KEYF" "$TL_TMP/key9.real"; ln -s "$TL_TMP/key9.real" "$KEYF"
rc=0; printf 'x' | _sb_qg_hmac >/dev/null 2>&1 || rc=$?; assert_eq "hmac with symlinked key fails" "1" "$rc"
rc=0; (cd "$PROJ" && _sb_qg_ensure_key) >/dev/null 2>&1 || rc=$?; assert_eq "ensure_key refuses symlinked key" "1" "$rc"
rm -f "$KEYF"; mv "$TL_TMP/key9.real" "$KEYF"; chmod 600 "$KEYF"
# ensure_key: no hmac tool, openssl rand fails, python urandom fails, already exists.
assert_eq "ensure_key with existing key ok" "0" "$(cd "$PROJ" && _sb_qg_ensure_key >/dev/null 2>&1; printf '%s' "$?")"
rm -f "$KEYF"
rc=0; (cd "$PROJ" && PATH="$NOPYSSL9" _sb_qg_ensure_key) >/dev/null 2>&1 || rc=$?; assert_eq "ensure_key with no hmac tool fails" "1" "$rc"
tl_stub openssl 'exit 1'; hash -r
rc=0; (cd "$PROJ" && _sb_qg_ensure_key) >/dev/null 2>&1 || rc=$?; assert_eq "ensure_key openssl rand failure fails" "1" "$rc"
rm -f "$TL_BIN/openssl"; hash -r
REALPY9="$(command -v python3)"
tl_stub python3 "case \"\$*\" in *urandom*) exit 1 ;; esac; exec \"$REALPY9\" \"\$@\""; hash -r
rc=0; (cd "$PROJ" && PATH="$TL_BIN:$NOSSL9" _sb_qg_ensure_key) >/dev/null 2>&1 || rc=$?; assert_eq "ensure_key python urandom failure fails" "1" "$rc"
rm -f "$TL_BIN/python3"; hash -r
# python-only key creation succeeds under a PATH without openssl.
(cd "$PROJ" && PATH="$NOSSL9" _sb_qg_ensure_key) >/dev/null 2>&1 || true
assert_eq "python-only ensure_key mints 0600 key" "600" "$(tl_stat %a "$KEYF")"
# now_iso / epoch / iso_epoch validation.
assert_match "now_iso shape" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$(_sb_qg_now_iso)"
assert_match "epoch numeric" '^[0-9]+$' "$(_sb_qg_epoch)"
assert_eq "iso_epoch valid" "$(_sb_qg_iso_epoch 1970-01-01T00:00:00Z)" "0"
rc=0; _sb_qg_iso_epoch "not-a-date" >/dev/null 2>&1 || rc=$?; assert_eq "iso_epoch junk fails" "1" "$rc"
rc=0; _sb_qg_iso_epoch "2020-13-01T00:00:00Z" >/dev/null 2>&1 || rc=$?; assert_eq "iso_epoch bad month fails" "1" "$rc"
rc=0; _sb_qg_iso_epoch "2000-01-01T00:00:00Z" >/dev/null 2>&1 || rc=$?; assert_eq "iso_epoch ok status" "0" "$rc"
# project_id failures.
rc=0; sb_quality_gate_project_id "$TL_TMP/nope9" >/dev/null 2>&1 || rc=$?; assert_eq "project_id outside git fails" "1" "$rc"
# policy_at: missing cfg, symlink cfg, no jq.
assert_eq "policy_at missing dir empty" "" "$(_sb_qg_policy_at "$TL_TMP/nope9")"
assert_eq "policy_at without jq empty" "" "$(PATH="$NOJQ9" _sb_qg_policy_at "$PROJ")"
ln -s "$PROJ/.silver-bullet.json" "$TL_TMP/linkcfg9.json"
assert_eq "policy_at symlinked cfg empty" "" "$(_sb_qg_policy_at "$TL_TMP")"
# max_age: from config file, env override, zero/garbage.
assert_eq "max_age env numeric" "48" "$(SILVER_BULLET_QG_MAX_AGE_HOURS=48 sb_quality_gate_max_age_hours "$PROJ")"
assert_eq "max_age env zero falls back" "24" "$(SILVER_BULLET_QG_MAX_AGE_HOURS=0 sb_quality_gate_max_age_hours "$PROJ")"
jq '.release.quality_gate_max_age_hours=72' "$PROJ/.silver-bullet.json" >"$TL_TMP/cfg72.json" && cp "$TL_TMP/cfg72.json" "$PROJ/.silver-bullet.json"
assert_eq "max_age from config" "72" "$(cd "$PROJ" && sb_quality_gate_max_age_hours)"
jq '.release.quality_gate_max_age_hours=24 | del(.release.quality_gate_max_age_hours)' "$PROJ/.silver-bullet.json" >/dev/null 2>&1 || true
jq 'del(.release.quality_gate_max_age_hours) | .release.require_pre_release_quality_gate=true' "$PROJ/.silver-bullet.json" >"$TL_TMP/cfg24.json" && cp "$TL_TMP/cfg24.json" "$PROJ/.silver-bullet.json"
# Lock protocol: take/release, stale reclaim (dead pid, pid file, garbage, empty, old dir), live owner busy, symlink/file refused, uncreatable, try with contention.
LK9="${LEDGER}.lock"
rm -rf "$LK9"
sb_quality_gate_lock_acquire; assert_eq "lock acquire ok" "0" "$?"
sb_quality_gate_lock_release; assert_file_absent "lock released dir gone" "$LK9"
mkdir "$LK9"; printf '99999999 %s\n' "$(date +%s)" >"$LK9/claim.99999999.1"
sb_quality_gate_lock_acquire; assert_file_absent "stale dead claim reclaimed" "$LK9/claim.99999999.1"; sb_quality_gate_lock_release
mkdir "$LK9"; printf '99999999\n' >"$LK9/pid"
sb_quality_gate_lock_acquire; assert_file_absent "stale pid file reclaimed" "$LK9/pid"; sb_quality_gate_lock_release
mkdir "$LK9"; printf 'garbage\n' >"$LK9/claim.1.1"
rc=0; SB_QG_LOCK_TRIES=1 sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "fresh garbage claim not taken" "1" "$rc"
touch -t 202001010000 "$LK9/claim.1.1"
sb_quality_gate_lock_acquire; assert_file_absent "old garbage claim reclaimed" "$LK9/claim.1.1"; sb_quality_gate_lock_release
mkdir "$LK9"; : >"$LK9/claim.1.3"
rc=0; SB_QG_LOCK_TRIES=1 sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "fresh empty claim not taken" "1" "$rc"
touch -t 202001010000 "$LK9/claim.1.3"
sb_quality_gate_lock_acquire; sb_quality_gate_lock_release
mkdir "$LK9"; printf '%s %s\n' "$$" "$(date +%s)" >"$LK9/claim.$$.5"
rc=0; SB_QG_LOCK_TRIES=2 sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "live owner lock busy" "1" "$rc"
touch -t 202001010000 "$LK9/claim.$$.5"
sb_quality_gate_lock_acquire; assert_file_absent "old live claim reclaimed as reused pid" "$LK9/claim.$$.5"; sb_quality_gate_lock_release
mkdir "$LK9"; printf '%s %s\n' "$$" "$(date +%s)" >"$LK9/claim.$$.6"; touch -t 202001010000 "$LK9/claim.$$.6"
SB_QG_LOCK_STALE_MINUTES=x sb_quality_gate_lock_acquire; assert_eq "garbage stale age falls back" "0" "$?"; sb_quality_gate_lock_release
mkdir "$LK9"
rc=0; SB_QG_LOCK_TRIES=1 sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "fresh empty lock dir not taken" "1" "$rc"
touch -t 202001010000 "$LK9"
sb_quality_gate_lock_acquire; sb_quality_gate_lock_release
mkdir -p "$LK9/sub"; printf 'x\n' >"$LK9/sub/f"; touch -t 202001010000 "$LK9" "$LK9/sub"
rc=0; SB_QG_LOCK_TRIES=1 sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "foreign entry keeps lock held" "1" "$rc"
assert_file_exists "foreign entry untouched" "$LK9/sub/f"; rm -rf "$LK9"
ln -s "$TL_TMP" "$LK9"; rc=0; sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "symlinked lock refused" "1" "$rc"; rm -f "$LK9"
printf 'x\n' >"$LK9"; rc=0; sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "file at lock path refused" "1" "$rc"; rm -f "$LK9"
rc=0; SB_QG_LOCK_TRIES=abc sb_quality_gate_lock_acquire >/dev/null 2>&1 || rc=$?; assert_eq "garbage tries falls back and acquires" "0" "$rc"; sb_quality_gate_lock_release
# claim_name helper variants.
assert_eq "claim_name pid" "0" "$(_sb_qg_claim_name pid >/dev/null 2>&1; printf '%s' "$?")"
assert_eq "claim_name claim" "0" "$(_sb_qg_claim_name claim.12.34 >/dev/null 2>&1; printf '%s' "$?")"
rc=0; _sb_qg_claim_name other >/dev/null 2>&1 || rc=$?; assert_eq "claim_name other rejected" "1" "$rc"
# lock_try contention: a second claim appearing before check loses.
mkdir "$LK9"
date() { mkdir -p "$LK9"; : >"$LK9/other"; command date "$@"; }
rc=0; _sb_qg_lock_try "$LK9" >/dev/null 2>&1 || rc=$?; unset -f date
assert_eq "try with foreign entry loses" "1" "$rc"; rm -rf "$LK9"
# release with no claim / symlinked claim is a no-op leaving foreign entries.
sb_quality_gate_lock_release; assert_eq "release twice ok" "0" "$?"
sb_quality_gate_lock_acquire; : >"$LK9/other"; sb_quality_gate_lock_release; assert_file_exists "foreign entry keeps lock dir on release" "$LK9/other"; rm -rf "$LK9"
# Uncreatable lock: ledger file pointing into a missing dir via contained override is hard; use missing-count path by removing lock parent writability is flaky, so cover via direct try on missing parent.
rc=0; _sb_qg_lock_try "$TL_TMP/nodir9/lock" >/dev/null 2>&1 || rc=$?; assert_eq "try on missing parent fails" "1" "$rc"
# Append validation refusals (each must write nothing new).
_lines0="$(lines)"
bad_append() { local _kv _rc=0; (cd "$PROJ" || exit 1; for _kv in "$@"; do export "${_kv?}"; done; sb_quality_gate_append) >/dev/null 2>&1 || _rc=$?; printf '%s' "$_rc"; }
assert_eq "append bad stage refused" "1" "$(bad_append QG_STAGE=9 QG_SHA="$SHA" QG_PERFORMER=sess-x)"
assert_eq "append bad sha refused" "1" "$(bad_append QG_STAGE=1 QG_SHA=xyz QG_PERFORMER=sess-x)"
assert_eq "append bad performer refused" "1" "$(bad_append QG_STAGE=1 QG_SHA="$SHA" 'QG_PERFORMER=bad perf!')"
assert_eq "append bad exit refused" "1" "$(bad_append QG_STAGE=1 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=zz)"
assert_eq "append bad stdout_sha refused" "1" "$(bad_append QG_STAGE=1 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0 QG_STDOUT_SHA=zz)"
assert_eq "append bad artifacts refused" "1" "$(bad_append QG_STAGE=1 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0 'QG_ARTIFACTS=[1,2]')"
assert_eq "append bad time refused" "1" "$(bad_append QG_STAGE=1 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0 QG_TIME=nope)"
assert_eq "append no-jq refused" "1" "$(cd "$PROJ" && PATH="$NOJQ9" QG_STAGE=1 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0 sb_quality_gate_append >/dev/null 2>&1; printf '%s' "$?")"
assert_eq "append refusals wrote nothing" "$_lines0" "$(lines)"
# Out-of-order appends for stages 2,3,4a on a fresh ledger.
rm -f "$LEDGER" "$KEYF"
assert_eq "stage2 without stage1 refused" "1" "$(bad_append QG_STAGE=2 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0)"
run_append 1 sess-direct
assert_eq "stage3 without stage2 refused" "1" "$(bad_append QG_STAGE=3 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0)"
run_append 2 sess-direct
assert_eq "stage4a without stage3 refused" "1" "$(bad_append QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0)"
# Approval validation refusals.
bad_appr() { local _kv _rc=0; (cd "$PROJ" || exit 1; for _kv in "$@"; do export "${_kv?}"; done; sb_quality_gate_append_approval) >/dev/null 2>&1 || _rc=$?; printf '%s' "$_rc"; }
assert_eq "approval bad stage refused" "1" "$(bad_appr QG_STAGE=1 QG_SHA="$SHA" QG_PERFORMER=sess-x)"
assert_eq "approval bad sha refused" "1" "$(bad_appr QG_STAGE=4a QG_SHA=xyz QG_PERFORMER=sess-x)"
assert_eq "approval bad performer refused" "1" "$(bad_appr QG_STAGE=4a QG_SHA="$SHA" 'QG_PERFORMER=bad perf!')"
assert_eq "approval bad prefix refused" "1" "$(bad_appr QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-x QG_PREFIX=zz)"
assert_eq "approval bad time refused" "1" "$(bad_appr QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-x QG_TIME=nope)"
assert_eq "approval bad prompt sha refused" "1" "$(bad_appr QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-x QG_PROMPT_SHA256=zz)"
assert_eq "approval no-jq refused" "1" "$(cd "$PROJ" && PATH="$NOJQ9" QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-x sb_quality_gate_append_approval >/dev/null 2>&1; printf '%s' "$?")"
# Symlinked ledger refused by append.
mv "$LEDGER" "$TL_TMP/led9.real"; ln -s "$TL_TMP/led9.real" "$LEDGER"
assert_eq "append over symlinked ledger refused" "1" "$(bad_append QG_STAGE=3 QG_SHA="$SHA" QG_PERFORMER=sess-x QG_EXIT=0)"
assert_eq "approval over symlinked ledger refused" "1" "$(bad_appr QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-x)"
rm -f "$LEDGER"; mv "$TL_TMP/led9.real" "$LEDGER"
# Chain failure branches via verify reasons (re-signed tampering would pass HMAC; use raw edits that break shapes).
cp "$LEDGER" "$TL_TMP/led9.good"
printf '\n' >>"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "blank line breaks chain" "1" "$rc"
cp "$TL_TMP/led9.good" "$LEDGER"
printf 'not json\n' >>"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "malformed line breaks chain" "1" "$rc"
cp "$TL_TMP/led9.good" "$LEDGER"
jq -c '. + {sha:"xyz"}' "$TL_TMP/led9.good" | head -n 1 >"$TL_TMP/one9.jsonl"; cat "$TL_TMP/one9.jsonl" >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad sha breaks chain" "1" "$rc"
jq -c '. + {project:"nopipe"}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad project breaks chain" "1" "$rc"
jq -c '. + {time:"nope"}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad time breaks chain" "1" "$rc"
jq -c '. + {stage:9}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad stage breaks chain" "1" "$rc"
jq -c '. + {evidence:{tool:"Bash",command:"x",exit_code:9,stdout_sha256:""}}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad evidence breaks chain" "1" "$rc"
jq -c '. + {type:"weird"}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "unknown type breaks chain" "1" "$rc"
jq -c '. + {prev:"deadbeef"}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad prev breaks chain" "1" "$rc"
jq -c '. + {hmac:"zz"}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad hmac breaks chain" "1" "$rc"
jq -c '. + {type:"approval",stage:"1",approve_sha:.sha}' "$TL_TMP/led9.good" | head -n 1 >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "bad approval stage breaks chain" "1" "$rc"
cp "$TL_TMP/led9.good" "$LEDGER"
jq -c 'select(.type=="approval") | . + {approve_sha:"ffffffffffffffffffffffffffffffffffffffff"}' "$TL_TMP/led9.good" >"$TL_TMP/appr9.jsonl" || true
if [[ -s "$TL_TMP/appr9.jsonl" ]]; then cp "$TL_TMP/appr9.jsonl" "$LEDGER"; fi
# (approval-unbound covered by a dedicated signed entry below when approvals exist)
cp "$TL_TMP/led9.good" "$LEDGER"
# Empty / missing ledger chain branches via status.
rm -f "$LEDGER"; : >"$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "empty ledger does not verify" "1" "$rc"
rm -f "$LEDGER"
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "missing ledger does not verify" "1" "$rc"
st="$(cd "$PROJ" && sb_quality_gate_status "$SHA")"; assert_contains "status with missing ledger parses" "$st" "pending"
# no-jq / no-hmac-tool chain branches.
cp "$TL_TMP/led9.good" "$LEDGER"
rc=0; (cd "$PROJ" && PATH="$NOJQ9" sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "verify without jq fails" "1" "$rc"
rc=0; (cd "$PROJ" && PATH="$NOPYSSL9" sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "verify without hmac tool fails" "1" "$rc"
# Rebuild a clean full ledger with REAL artifact hashes for gather branches.
rm -f "$LEDGER" "$KEYF"
ART9="$(shasum -a 256 "$PROJ/manifest.json" | cut -d' ' -f1)"
run_real() { (cd "$PROJ" && QG_STAGE="$1" QG_SHA="$SHA" QG_PERFORMER=sess-direct QG_TOOL=Bash QG_COMMAND="bash scripts/validate-x.sh" QG_EXIT=0 QG_STDOUT_SHA="$(printf 'ok' | shasum -a 256 | cut -d' ' -f1)" QG_ARTIFACTS="{\"manifest.json\":\"$ART9\"}" sb_quality_gate_append) >/dev/null 2>&1 || true; }
run_real 1; run_real 2; run_real 3; run_real 4a
(cd "$PROJ" && QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval) >/dev/null 2>&1 || true
(cd "$PROJ" && QG_STAGE=manual-review QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval) >/dev/null 2>&1 || true
run_real 4b
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "real-hash full ledger verifies" "0" "$rc"
st="$(cd "$PROJ" && sb_quality_gate_status)"; assert_contains "status defaults to HEAD sha" "$st" "quality-gate status for $SHA"
st="$(cd "$PROJ" && sb_quality_gate_status "$SHA")"; assert_contains "status complete with real hashes" "$st" "complete"
# Missing manual-review in gather (remove manual approval by truncating chain is invalid; instead verify missing-sha variants).
rc=0; (cd "$PROJ" && sb_quality_gate_verify "" >/dev/null 2>&1) || rc=$?; assert_eq "verify empty sha fails" "1" "$rc"
rc=0; (cd "$TL_TMP" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "verify outside git fails" "1" "$rc"
# Policy mismatch: re-sign with a different policy on one entry.
python3 - "$LEDGER" "$KEYF" <<'PYOUTER'
import json, sys, hmac, hashlib
path, key_path = sys.argv[1], sys.argv[2]
rows = [json.loads(l) for l in open(path)]
key = open(key_path, "rb").read().strip()
rows[0]["policy"] = "bogus-policy"
prev = ""
for r in rows:
    r["prev"] = prev
    canon = {k: r.get(k) for k in ("type","stage","sha","project","policy","performer","time","prev","evidence","artifacts","approve_sha","prompt_sha256")}
    mac = hmac.new(key, json.dumps(canon, sort_keys=True, separators=(",", ":")).encode(), hashlib.sha256).hexdigest()
    r["hmac"] = mac; prev = mac
open(path, "w").write("\n".join(json.dumps(r, sort_keys=True) for r in rows) + "\n")
PYOUTER
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "policy mismatch fails verify" "1" "$rc"
# Approval-unbound chain branch (re-signed approval with approve_sha != sha).
cp "$TL_TMP/led9.good" "$LEDGER" 2>/dev/null || true
rm -f "$LEDGER" "$KEYF"; run_real 1
(cd "$PROJ" && QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval) >/dev/null 2>&1 || true
python3 - "$LEDGER" "$KEYF" <<'PYOUTER'
import json, sys, hmac, hashlib
path, key_path = sys.argv[1], sys.argv[2]
rows = [json.loads(l) for l in open(path)]
key = open(key_path, "rb").read().strip()
for r in rows:
    if r.get("type") == "approval":
        r["approve_sha"] = "ffffffffffffffffffffffffffffffffffffffff"
prev = ""
for r in rows:
    r["prev"] = prev
    canon = {k: r.get(k) for k in ("type","stage","sha","project","policy","performer","time","prev","evidence","artifacts","approve_sha","prompt_sha256")}
    mac = hmac.new(key, json.dumps(canon, sort_keys=True, separators=(",", ":")).encode(), hashlib.sha256).hexdigest()
    r["hmac"] = mac; prev = mac
open(path, "w").write("\n".join(json.dumps(r, sort_keys=True) for r in rows) + "\n")
PYOUTER
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "unbound approval breaks chain" "1" "$rc"
# Artifacts-ok rejection branches (direct).
rc=0; _sb_qg_entry_artifacts_ok "$(head -n 1 "$LEDGER")" "" >/dev/null 2>&1 || rc=$?; assert_eq "artifacts empty root fails" "1" "$rc"
rc=0; _sb_qg_entry_artifacts_ok "$(jq -nc --arg sha "$SHA" '{artifacts:{"/abs/path":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}')" "$PROJ" >/dev/null 2>&1 || rc=$?; assert_eq "artifacts abs path fails" "1" "$rc"
rc=0; _sb_qg_entry_artifacts_ok "$(jq -nc '{artifacts:{"../escape":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}')" "$PROJ" >/dev/null 2>&1 || rc=$?; assert_eq "artifacts dotdot fails" "1" "$rc"
rc=0; _sb_qg_entry_artifacts_ok "$(jq -nc '{artifacts:{"manifest.json":"zz"}}')" "$PROJ" >/dev/null 2>&1 || rc=$?; assert_eq "artifacts bad hash fails" "1" "$rc"
printf 'changed\n' >"$PROJ/manifest.json"
rc=0; _sb_qg_entry_artifacts_ok "$(jq -nc --arg h "$ART9" '{artifacts:{("manifest.json"):$h}}')" "$PROJ" >/dev/null 2>&1 || rc=$?; assert_eq "artifacts changed file fails" "1" "$rc"
printf '{"a":{"status":"clean","findings_open":0}}\n' >"$PROJ/manifest.json"
# last_hmac on empty/missing ledger via a fresh append genesis prev already covered; direct:
rm -f "$LEDGER"; assert_eq "last_hmac missing ledger empty" "" "$(_sb_qg_last_hmac)"
: >"$LEDGER"; assert_eq "last_hmac empty ledger empty" "" "$(_sb_qg_last_hmac)"; rm -f "$LEDGER"
# Expired status lines: aged (re-signed) entries show expired in status.
rm -f "$LEDGER" "$KEYF"; run_real 1
python3 - "$LEDGER" "$KEYF" <<'PYOUTER'
import json, sys, hmac, hashlib
path, key_path = sys.argv[1], sys.argv[2]
rows = [json.loads(l) for l in open(path)]
key = open(key_path, "rb").read().strip()
for r in rows: r["time"] = "2000-01-01T00:00:00Z"
prev = ""
for r in rows:
    r["prev"] = prev
    canon = {k: r.get(k) for k in ("type","stage","sha","project","policy","performer","time","prev","evidence","artifacts","approve_sha","prompt_sha256")}
    mac = hmac.new(key, json.dumps(canon, sort_keys=True, separators=(",", ":")).encode(), hashlib.sha256).hexdigest()
    r["hmac"] = mac; prev = mac
open(path, "w").write("\n".join(json.dumps(r, sort_keys=True) for r in rows) + "\n")
PYOUTER
st="$(cd "$PROJ" && sb_quality_gate_status "$SHA")"; assert_contains "status expired stage line" "$st" "stage 1: expired"


# ── Hardening RED: artifact must match the blob at the entry's SHA ──────────────
# A dirty worktree file that happens to hash to the recorded value is not proof:
# re-verification compares against `git show <sha>:<path>` too.
rm -f "$LEDGER" "$KEYF"
run_real2() { (cd "$PROJ" && QG_STAGE="$1" QG_SHA="$SHA" QG_PERFORMER=sess-direct QG_TOOL=Bash QG_COMMAND="bash scripts/validate-x.sh" QG_EXIT=0 QG_STDOUT_SHA="$(printf 'ok' | shasum -a 256 | cut -d' ' -f1)" QG_ARTIFACTS="{\"manifest.json\":\"$ART9\"}" sb_quality_gate_append) >/dev/null 2>&1 || true; }
run_real2 1; run_real2 2; run_real2 3; run_real2 4a
(cd "$PROJ" && QG_STAGE=4a QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval) >/dev/null 2>&1 || true
(cd "$PROJ" && QG_STAGE=manual-review QG_SHA="$SHA" QG_PERFORMER=sess-owner sb_quality_gate_append_approval) >/dev/null 2>&1 || true
run_real2 4b
rc=0; (cd "$PROJ" && sb_quality_gate_verify "$SHA" >/dev/null 2>&1) || rc=$?; assert_eq "committed artifact hashes verify" "0" "$rc"
# Change the committed manifest under the same HEAD? Simulate: record entry whose
# artifact matches worktree but NOT the blob at SHA (dirty file at record time is
# indistinguishable; instead corrupt the blob expectation: point at absent path).
rc=0; _sb_qg_entry_artifacts_ok "$(jq -nc '{sha:"'"$SHA"'",artifacts:{"manifest.json":"'"$ART9"'"}}')" "$PROJ" >/dev/null 2>&1 || rc=$?; assert_eq "matching blob at sha passes artifacts check" "0" "$rc"
rc=0; _sb_qg_entry_artifacts_ok "$(jq -nc '{sha:"'"$SHA"'",artifacts:{"no-such-file.json":"'"$ART9"'"}}')" "$PROJ" >/dev/null 2>&1 || rc=$?; assert_eq "artifact absent at sha fails artifacts check" "1" "$rc"

tl_results
