# shellcheck shell=bash
# shellcheck disable=SC2034  # QG_* are caller inputs and _SB_QG_* results read by callers
# Silver Bullet — trusted, append-only ledger for the pre-release quality stages.
#
# The agent used to hand-write the markers adversarial-review-clean,
# sentinel-skills-clean, quality-gate-stage-3 and full-test-suite-rerun into the
# quality-gate-state file, and nothing proved a stage actually happened. This
# library is the recorder the hooks trust instead: hooks/record-quality-gate.sh
# appends one hash-chained, HMAC-signed entry per completed stage, bound to the
# commit (sha), the project (toplevel realpath + origin URL), the policy version
# (the project config's config_version), the stage and the performer (the host
# session id from the hook payload). Owner approvals for the manual parts are
# entries of their own type, never skill-state lines.
#
#   sb_quality_gate_ledger_file        ledger path (contained in the state dir)
#   sb_quality_gate_key_file           HMAC key path (0600, state dir)
#   sb_quality_gate_append             append the entry described by QG_* (below)
#   sb_quality_gate_append_approval    append an owner-approval entry (QG_STAGE/QG_SHA/QG_PERFORMER/QG_PREFIX)
#   sb_quality_gate_verify SHA         status 0 only when stages 1, 2, 3, 4a, 4b
#                                      for exactly SHA exist in order, with the
#                                      needed approvals, a valid chain+HMACs,
#                                      entries inside the expiry window and
#                                      artifact hashes still matching at SHA
#   sb_quality_gate_status [SHA]       one "stage N: done|pending" line each,
#                                      approvals, expiry and a final verdict
#   sb_quality_gate_max_age_hours      release.quality_gate_max_age_hours (24)
#   sb_quality_gate_project_id [DIR]   "<toplevel realpath>|<origin url>"
#   sb_quality_gate_policy [DIR]       config_version of the project at DIR
#   sb_quality_gate_lock_acquire / _release   the append lock (directory claim)
#
# Append inputs (environment, read by sb_quality_gate_append):
#   QG_STAGE 1|2|3|4a|4b   QG_SHA full HEAD sha   QG_PERFORMER session/run id
#   QG_TOOL tool name      QG_COMMAND exact validator command
#   QG_EXIT exit code      QG_STDOUT_SHA sha256 of the command's stdout
#   QG_ARTIFACTS JSON object {project-relative path: sha256}
#   QG_TIME optional ISO time override (tests); default: now (UTC)
#   QG_PROJECT optional "realpath|origin" override; default: this repo
#   QG_POLICY optional policy version override; default: this repo's config
#
# Locking: appends serialise on <ledger>.lock, a directory claim in the state-seal
# style (claim.<pid>.<nonce>, reclaimed only when provably abandoned, never
# removed recursively). A lock that cannot be taken means no entry is written.
# The key is minted once (0600) and never silently re-minted over an existing
# ledger: a deleted key makes verification fail and appends refuse, they do
# not quietly start a new chain.
#
# Expiry: an entry counts only while younger than
# release.quality_gate_max_age_hours (default 24 h). A later fresh entry for
# the same stage replaces an expired one (renewal); approvals renew likewise.
#
# Honest limit (as with state-seal.sh): the key sits in a file the same OS user
# can read, so this raises effort and leaves a trace; it is not proof against
# the user themselves. What it proves is that the recorder saw the validator
# exit 0 for this sha/project, that the artifact bytes hashed then still hash
# the same at that sha, and that nobody edited the record afterwards without
# the key — hand-written markers prove none of that.

_sb_qg_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null)" || _sb_qg_lib_dir=""
if [[ -n "$_sb_qg_lib_dir" && -f "$_sb_qg_lib_dir/runtime-paths.sh" ]] && ! declare -F sb_runtime_path_is_state_scoped >/dev/null 2>&1; then
  # shellcheck source=runtime-paths.sh
  source "$_sb_qg_lib_dir/runtime-paths.sh"
fi
if [[ -n "$_sb_qg_lib_dir" && -f "$_sb_qg_lib_dir/integrity.sh" ]] && ! declare -F sb_iv_jq >/dev/null 2>&1; then
  # shellcheck source=integrity.sh
  source "$_sb_qg_lib_dir/integrity.sh"
fi

# sb_quality_gate_ledger_file: SILVER_BULLET_QUALITY_GATE_LEDGER_FILE when it
# resolves inside a state root, else the default in the runtime state dir.
sb_quality_gate_ledger_file() {
  local candidate="${SILVER_BULLET_QUALITY_GATE_LEDGER_FILE:-${SB_RUNTIME_STATE_DIR}/quality-gate-ledger.jsonl}"
  if declare -f sb_runtime_state_path >/dev/null 2>&1; then
    local resolved=""
    resolved="$(sb_runtime_state_path "$candidate" 2>/dev/null || true)"
    if [[ -n "$resolved" ]]; then printf '%s' "$resolved"; return 0; fi
  fi
  printf '%s' "${SB_RUNTIME_STATE_DIR}/quality-gate-ledger.jsonl"
}

sb_quality_gate_key_file() {
  printf '%s' "${SB_RUNTIME_STATE_DIR}/quality-gate-ledger.key"
}

# sha256 of stdin (GNU, BSD/macOS, OpenSSL fallbacks). Empty + status 1 without one.
_sb_qg_sha256() {
  local out=""
  if command -v sha256sum >/dev/null 2>&1; then
    out="$(sha256sum 2>/dev/null)" || return 1
  elif command -v shasum >/dev/null 2>&1; then
    out="$(shasum -a 256 2>/dev/null)" || return 1
  elif command -v openssl >/dev/null 2>&1; then
    out="$(openssl dgst -sha256 -r 2>/dev/null)" || return 1
  else
    return 1
  fi
  printf '%s' "${out%% *}"
}

# sha256 of a file's bytes; empty + status 1 when unreadable.
_sb_qg_file_sha256() {
  local file="$1" out=""
  [[ -f "$file" && ! -L "$file" ]] || return 1
  if command -v sha256sum >/dev/null 2>&1; then
    out="$(sha256sum -- "$file" 2>/dev/null)" || return 1
  elif command -v shasum >/dev/null 2>&1; then
    out="$(shasum -a 256 -- "$file" 2>/dev/null)" || return 1
  elif command -v openssl >/dev/null 2>&1; then
    out="$(openssl dgst -sha256 -r -- "$file" 2>/dev/null)" || return 1
  else
    return 1
  fi
  printf '%s' "${out%% *}"
}

# HMAC-SHA256 of stdin under the ledger key; empty + status 1 without a key/tool.
_sb_qg_hmac() {
  local key secret out=""
  key="$(sb_quality_gate_key_file)"
  [[ -f "$key" && ! -L "$key" ]] || return 1
  if command -v openssl >/dev/null 2>&1; then
    secret="$(<"$key")" || return 1
    secret="${secret//[[:space:]]/}"
    [[ -n "$secret" ]] || return 1
    out="$(openssl dgst -sha256 -hmac "$secret" 2>/dev/null)" || return 1
    printf '%s' "${out##* }"
    return 0
  fi
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -c 'import hmac,hashlib,sys;k=open(sys.argv[1],"rb").read().strip();sys.stdout.write(hmac.new(k,sys.stdin.buffer.read(),hashlib.sha256).hexdigest())' "$key" 2>/dev/null
}

_sb_qg_can_hmac() { command -v openssl >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1; }

# Create the per-install key (0600, atomic hard-link publish; never replaces).
_sb_qg_ensure_key() {
  local key tmp
  key="$(sb_quality_gate_key_file)"
  [[ ! -L "$key" ]] || return 1
  [[ -f "$key" ]] && return 0
  _sb_qg_can_hmac || return 1
  mkdir -p "$(dirname "$key")" 2>/dev/null || return 1
  tmp="${key}.$$"
  rm -f -- "$tmp" 2>/dev/null || true
  if command -v openssl >/dev/null 2>&1; then
    (umask 077 && openssl rand -hex 32 >"$tmp") 2>/dev/null || { rm -f -- "$tmp"; return 1; }
  else
    (umask 077 && python3 -c 'import os,sys;sys.stdout.write(os.urandom(32).hex())' >"$tmp") 2>/dev/null || { rm -f -- "$tmp"; return 1; }
  fi
  chmod 600 "$tmp" 2>/dev/null || true
  if [[ ! -e "$key" ]]; then ln "$tmp" "$key" 2>/dev/null || true; fi
  rm -f -- "$tmp" 2>/dev/null || true
  [[ -f "$key" && ! -L "$key" ]]
}

_sb_qg_now_iso() { date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || date -u +"%Y-%m-%dT%H:%M:%SZ"; }
_sb_qg_epoch() { date +%s 2>/dev/null || echo 0; }

# ISO-8601 UTC -> epoch seconds (unknown: empty). Pure bash arithmetic on the
# broken-down fields (Howard Hinnant days-from-civil), plus python3 fallback.
_sb_qg_iso_epoch() {
  local s="${1:-}" y mo d h mi se days era yoe doe mp doy
  [[ "$s" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$ ]] || return 1
  y=${BASH_REMATCH[1]}; mo=${BASH_REMATCH[2]}; d=${BASH_REMATCH[3]}
  h=${BASH_REMATCH[4]}; mi=${BASH_REMATCH[5]}; se=${BASH_REMATCH[6]}
  # strip leading zeros: bash arithmetic reads them as octal
  y=$((10#$y)); mo=$((10#$mo)); d=$((10#$d)); h=$((10#$h)); mi=$((10#$mi)); se=$((10#$se))
  [[ "$mo" -ge 1 && "$mo" -le 12 && "$d" -ge 1 && "$d" -le 31 && "$h" -le 23 && "$mi" -le 59 && "$se" -le 60 ]] || return 1
  if ((mo <= 2)); then y=$((y - 1)); mp=$((mo + 9)); else mp=$((mo - 3)); fi
  era=$((y / 400)); yoe=$((y - era * 400)); doy=$(((153 * mp + 2) / 5 + d - 1)); doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
  days=$((era * 146097 + doe - 719468))
  printf '%s' $((days * 86400 + h * 3600 + mi * 60 + se))
}

# Project identity: "<git toplevel realpath>|<origin url>" for the repo at DIR.
sb_quality_gate_project_id() {
  local dir="${1:-$PWD}" top origin=""
  top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
  [[ -n "$top" ]] || return 1
  top="$(cd "$top" 2>/dev/null && pwd -P)" || return 1
  origin="$(git -C "$top" config --get remote.origin.url 2>/dev/null || true)"
  printf '%s|%s' "$top" "$origin"
}

# One value from the project's VERIFIED config (hooks/lib/integrity.sh): the recorded config
# while the project is verified, the strict "{}" (so the filter's own default applies) while
# it is unbaselined or untrusted. A caller that already verified its project reuses that
# verification (SB_IV_* set); otherwise the project of DIR is verified here. Empty when the
# filter fails, jq is missing, or DIR is outside any project. The ledger never reads the live
# config: an unrecorded edit must not move the policy an entry is bound to, nor stretch the
# expiry window past what was baselined.
_sb_qg_recorded_value() {  # DIR FILTER
  local dir="${1:-$PWD}" filter="${2:-}" root=""
  [[ -n "$filter" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  declare -F sb_iv_jq >/dev/null 2>&1 || return 0
  root="$(cd "$dir" 2>/dev/null && pwd -P)" || return 0
  [[ -n "$root" ]] || return 0
  if [[ "${SB_IV_ROOT:-}" != "$root" ]]; then
    declare -F sb_integrity_gate >/dev/null 2>&1 || return 0
    sb_integrity_gate "$root" >/dev/null 2>&1 || return 0
  fi
  sb_iv_jq -r "$filter" 2>/dev/null || true
}

_sb_qg_policy_at() {  # DIR: config_version of the project's recorded config at DIR, else ""
  _sb_qg_recorded_value "${1:-$PWD}" '.config_version // "" | strings'
}

sb_quality_gate_policy() { _sb_qg_policy_at "${1:-$PWD}"; }

# Expiry window in hours: release.quality_gate_max_age_hours from the project
# config (or SILVER_BULLET_QG_MAX_AGE_HOURS), a positive number, else 24.
sb_quality_gate_max_age_hours() {
  local v="${SILVER_BULLET_QG_MAX_AGE_HOURS:-}"
  if [[ -z "$v" ]]; then
    v="$(_sb_qg_recorded_value "${1:-$PWD}" '.release.quality_gate_max_age_hours // "" | tostring')"
  fi
  if [[ "$v" =~ ^[0-9]+$ ]] && ((v > 0)); then printf '%s' "$v"; else printf '24'; fi
}

# ── Append lock (<ledger>.lock, directory claim) ───────────────────────────────
_SB_QG_LOCK_CLAIM=""
_SB_QG_LOCK_DIR=""
_sb_qg_lock_sane() {
  local lock="$1"
  [[ -L "$lock" ]] && return 1
  if [[ -d "$lock" ]]; then
    [[ -O "$lock" ]] || [[ ! -e "$lock" ]]
    return
  fi
  [[ ! -e "$lock" ]]
}
_sb_qg_claim_name() { [[ "$1" == pid || "$1" =~ ^claim\.[0-9]+\.[0-9]+$ ]]; }
_sb_qg_claim_stale() {
  local claim="$1" pid="" age="${SB_QG_LOCK_STALE_MINUTES:-1}"
  [[ "$age" =~ ^[0-9]+$ ]] || age=1
  { read -r pid _ <"$claim"; } 2>/dev/null || true
  if [[ "$pid" =~ ^[0-9]+$ ]]; then
    if ! kill -0 "$pid" 2>/dev/null && ! ps -p "$pid" >/dev/null 2>&1; then return 0; fi
    [[ -n "$(find "$claim" -maxdepth 0 -mmin +"$age" 2>/dev/null)" ]]
  else
    [[ -n "$(find "$claim" -maxdepth 0 -mmin +1 2>/dev/null)" ]]
  fi
}
_sb_qg_lock_reclaim() {
  local lock="$1" entry seen=0 live=0
  _sb_qg_lock_sane "$lock" || return 1
  for entry in "$lock"/*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    seen=1
    if [[ -f "$entry" && ! -L "$entry" ]] && _sb_qg_claim_name "${entry##*/}" && _sb_qg_claim_stale "$entry"; then
      rm -f -- "$entry"
    else
      live=1
    fi
  done
  ((live == 0)) || return 1
  if ((seen == 0)) && [[ -z "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]]; then
    return 1
  fi
  rmdir "$lock" 2>/dev/null
}
_sb_qg_lock_try() {
  local lock="$1" claim entry names="" pid="$$"
  mkdir "$lock" 2>/dev/null || return 1
  if [[ "${BASHPID:-}" =~ ^[0-9]+$ ]]; then pid="$BASHPID"; fi
  claim="$lock/claim.$pid.$RANDOM$RANDOM"
  if { printf '%s %s\n' "$pid" "$(date +%s)" >"$claim"; } 2>/dev/null; then
    for entry in "$lock"/*; do
      if [[ -e "$entry" || -L "$entry" ]]; then names="$names${entry##*/} "; fi
    done
    if [[ "$names" == "${claim##*/} " ]]; then
      _SB_QG_LOCK_CLAIM="$claim"
      _SB_QG_LOCK_DIR="$lock"
      return 0
    fi
  fi
  rm -f -- "$claim" 2>/dev/null || true
  rmdir "$lock" 2>/dev/null || true
  return 1
}
sb_quality_gate_lock_acquire() {
  local lock ledger max="${SB_QG_LOCK_TRIES:-60}" waited=0 spins=0 missing=0 start limit now
  [[ "$max" =~ ^[0-9]+$ ]] || max=60
  limit=$(((max + 9) / 10))
  ledger="$(sb_quality_gate_ledger_file)"
  lock="${ledger}.lock"
  mkdir -p "$(dirname "$ledger")" 2>/dev/null || return 1
  until _sb_qg_lock_sane "$lock"; do
    if ((spins++ >= 3)); then
      printf 'silver-bullet: %s is not a plain directory of yours; the quality-gate ledger is not updated\n' "$lock" >&2
      return 1
    fi
    sleep 0.05
  done
  spins=0
  start=$SECONDS
  until _sb_qg_lock_try "$lock"; do
    if _sb_qg_lock_reclaim "$lock" && ((spins++ < 1000)); then continue; fi
    if [[ ! -e "$lock" && ! -L "$lock" ]]; then
      if ((missing++ >= 3)); then
        printf 'silver-bullet: cannot create %s (is its directory there and writable?); the quality-gate ledger is not updated\n' "$lock" >&2
        return 1
      fi
      sleep 0.05
      continue
    fi
    missing=0
    now="$(date +%s 2>/dev/null || echo 0)"
    if ((waited >= max || SECONDS - start >= limit)); then
      printf 'silver-bullet: %s stayed busy; gave up after about %s.%ss of waiting; the quality-gate ledger is not updated\n' \
        "$lock" "$((waited / 10))" "$((waited % 10))" >&2
      return 1
    fi
    sleep "0.1$((RANDOM % 5))"
    waited=$((waited + 1))
  done
  return 0
}
sb_quality_gate_lock_release() {
  local claim="${_SB_QG_LOCK_CLAIM:-}" lock="${_SB_QG_LOCK_DIR:-}"
  _SB_QG_LOCK_CLAIM=""; _SB_QG_LOCK_DIR=""
  if [[ -n "$claim" && -f "$claim" && ! -L "$claim" ]]; then
    rm -f -- "$claim" 2>/dev/null || true
    rmdir "$lock" 2>/dev/null || true
  fi
  return 0
}

# ── canonical entry text the HMAC covers (everything except hmac itself) ───────
# Fields are emitted by jq with sorted keys and only the covered fields, so a
# verifier recomputes the same bytes. JSON numbers stay numbers.
_sb_qg_canonical() {  # ENTRY_JSON
  printf '%s' "$1" | jq -cS '{type,stage,sha,project,policy,performer,time,prev,evidence,artifacts,approve_sha,prompt_sha256}' 2>/dev/null
}

# The previous entry's HMAC ("" for genesis). Caller holds the lock (append)
# or accepts a racy read (verify reads every entry anyway).
_sb_qg_last_hmac() {
  local ledger last
  ledger="$(sb_quality_gate_ledger_file)"
  [[ -f "$ledger" && ! -L "$ledger" ]] || { printf ''; return 0; }
  last="$(tail -n 1 "$ledger" 2>/dev/null || true)"
  [[ -n "$last" ]] || { printf ''; return 0; }
  printf '%s' "$last" | jq -r '.hmac // "" | strings' 2>/dev/null || printf ''
}

_sb_qg_stage_order() {  # stage -> 1..6 (approval-4a shares the 4a slot, after its stage entry)
  case "$1" in 1) echo 1 ;; 2) echo 2 ;; 3) echo 3 ;; 4a) echo 4 ;; 4b) echo 5 ;; manual-review) echo 0 ;; *) echo -1 ;; esac
}

# Latest line numbers per stage for SHA+PROJECT, from VALID (chain-verified) entries.
# Sets _SB_QG_LATEST_<stage> (1-based ledger line) and _SB_QG_COUNT.
_sb_qg_latest_map() {  # LEDGER SHA PROJECT
  local ledger="$1" sha="$2" proj="$3" ln=0
  _SB_QG_COUNT=0
  _SB_QG_LATEST_1=0; _SB_QG_LATEST_2=0; _SB_QG_LATEST_3=0; _SB_QG_LATEST_4a=0; _SB_QG_LATEST_4b=0
  _SB_QG_LATEST_APPROVAL_4A=0; _SB_QG_LATEST_APPROVAL_MANUAL_REVIEW=0
  [[ -f "$ledger" && ! -L "$ledger" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    ln=$((ln + 1)); _SB_QG_COUNT="$ln"
    [[ -n "$line" ]] || continue
    local typ="" stg="" esha="" eproj=""
    typ="$(printf '%s' "$line" | jq -r '.type // "" | strings' 2>/dev/null || true)"
    stg="$(printf '%s' "$line" | jq -r '.stage // "" | if type == "number" then (.|tostring) elif type == "string" then . else "" end' 2>/dev/null || true)"
    esha="$(printf '%s' "$line" | jq -r '.sha // "" | strings' 2>/dev/null || true)"
    eproj="$(printf '%s' "$line" | jq -r '.project // "" | strings' 2>/dev/null || true)"
    [[ "$esha" == "$sha" && "$eproj" == "$proj" ]] || continue
    if [[ "$typ" == "approval" ]]; then
      case "$stg" in
        4a) _SB_QG_LATEST_APPROVAL_4A="$ln" ;;
        manual-review) _SB_QG_LATEST_APPROVAL_MANUAL_REVIEW="$ln" ;;
      esac
    else
      case "$stg" in
        1) _SB_QG_LATEST_1="$ln" ;; 2) _SB_QG_LATEST_2="$ln" ;; 3) _SB_QG_LATEST_3="$ln" ;;
        4a) _SB_QG_LATEST_4a="$ln" ;; 4b) _SB_QG_LATEST_4b="$ln" ;;
      esac
    fi
  done <"$ledger"
  return 0
}

_sb_qg_performers_ok() {  # PERFORMER: host session/run id charset
  [[ "$1" =~ ^[A-Za-z0-9_-]{1,64}$ ]]
}

# Append one stage entry. Returns 1 (no entry) on any refusal; callers print why.
# Refusals: bad input, a broken existing chain, a missing key over an existing
# ledger, out-of-order stage, or a lock that cannot be taken.
sb_quality_gate_append() {
  local ledger key stage sha performer tool command exit_code stdout_sha artifacts project policy time prev entry canon mac
  command -v jq >/dev/null 2>&1 || return 1
  ledger="$(sb_quality_gate_ledger_file)"; key="$(sb_quality_gate_key_file)"
  stage="${QG_STAGE:-}"; sha="${QG_SHA:-}"; performer="${QG_PERFORMER:-}"
  tool="${QG_TOOL:-Bash}"; command="${QG_COMMAND:-}"; exit_code="${QG_EXIT:-}"
  stdout_sha="${QG_STDOUT_SHA:-}"; artifacts="${QG_ARTIFACTS:-{\}}"
  [[ "$stage" =~ ^(1|2|3|4a|4b)$ ]] || return 1
  [[ "$sha" =~ ^[0-9a-f]{40,64}$ ]] || return 1
  _sb_qg_performers_ok "$performer" || return 1
  [[ "$exit_code" =~ ^[0-9]+$ ]] || return 1
  [[ -z "$stdout_sha" || "$stdout_sha" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$artifacts" | jq -e 'type == "object"' >/dev/null 2>&1 || return 1
  project="${QG_PROJECT:-}"
  if [[ -z "$project" ]]; then project="$(sb_quality_gate_project_id "$PWD" 2>/dev/null || true)"; fi
  [[ -n "$project" ]] || return 1
  policy="${QG_POLICY:-}"; [[ -n "$policy" ]] || policy="$(_sb_qg_policy_at "$PWD")"
  time="${QG_TIME:-}"; [[ -n "$time" ]] || time="$(_sb_qg_now_iso)"
  [[ "$time" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  mkdir -p "$(dirname "$ledger")" 2>/dev/null || return 1
  [[ ! -L "$ledger" ]] || return 1
  sb_quality_gate_lock_acquire || return 1
  # A ledger with no key cannot be extended: re-keying would silently start a
  # new chain over old entries. (Genesis: no ledger yet, key is minted below.)
  if [[ -s "$ledger" && ! -f "$key" ]]; then sb_quality_gate_lock_release; return 1; fi
  if [[ -s "$ledger" ]] && ! _sb_qg_chain_ok_now >/dev/null 2>&1; then sb_quality_gate_lock_release; return 1; fi
  _sb_qg_ensure_key || { sb_quality_gate_lock_release; return 1; }
  # Ordering at record time: every earlier stage (by ledger line) must already
  # have an entry for this sha+project, and 4b additionally needs the 4a approval.
  _sb_qg_latest_map "$ledger" "$sha" "$project"
  local need=""
  case "$stage" in
    2) [[ "$_SB_QG_LATEST_1" -gt 0 ]] || need=1 ;;
    3) [[ "$_SB_QG_LATEST_2" -gt 0 ]] || need=2 ;;
    4a) [[ "$_SB_QG_LATEST_3" -gt 0 ]] || need=3 ;;
    4b)
      if [[ "$_SB_QG_LATEST_4a" -eq 0 || "$_SB_QG_LATEST_APPROVAL_4A" -eq 0 ]]; then
        need=4a
      elif [[ "$_SB_QG_LATEST_APPROVAL_MANUAL_REVIEW" -eq 0 ]]; then
        need=manual-review
      fi
      ;;
  esac
  if [[ -n "$need" ]]; then sb_quality_gate_lock_release; return 1; fi
  prev="$(_sb_qg_last_hmac)"
  entry="$(jq -nc --arg type stage --arg stage_str "$stage" --arg sha "$sha" --arg project "$project" \
    --arg policy "$policy" --arg performer "$performer" --arg time "$time" --arg prev "$prev" \
    --arg tool "$tool" --arg command "$command" --argjson exit_code "$exit_code" \
    --arg stdout_sha256 "$stdout_sha" --argjson artifacts "$artifacts" \
    '{type:$type,stage:(if $stage_str == "1" or $stage_str == "2" or $stage_str == "3" then ($stage_str|tonumber) else $stage_str end),sha:$sha,project:$project,policy:$policy,performer:$performer,time:$time,prev:$prev,
      evidence:{tool:$tool,command:$command,exit_code:$exit_code,stdout_sha256:$stdout_sha256},artifacts:$artifacts,approve_sha:"",prompt_sha256:""}' 2>/dev/null)" || { sb_quality_gate_lock_release; return 1; }
  canon="$(_sb_qg_canonical "$entry")" || { sb_quality_gate_lock_release; return 1; }
  mac="$(printf '%s' "$canon" | _sb_qg_hmac)" || { sb_quality_gate_lock_release; return 1; }
  [[ "$mac" =~ ^[0-9a-f]{64}$ ]] || { sb_quality_gate_lock_release; return 1; }
  entry="$(printf '%s' "$entry" | jq -c --arg hmac "$mac" '. + {hmac:$hmac}' 2>/dev/null)" || { sb_quality_gate_lock_release; return 1; }
  if ! (umask 077 && printf '%s\n' "$entry" >>"$ledger") 2>/dev/null; then sb_quality_gate_lock_release; return 1; fi
  chmod 600 "$ledger" 2>/dev/null || true
  sb_quality_gate_lock_release
  printf '%s' "$entry"
  return 0
}

# Append an owner-approval entry (QG_TYPE=approval semantics). QG_STAGE is
# 4a or manual-review. The approval binds QG_SHA (full sha the owner named,
# matched by prefix at the hook) and records the prompt hash, never its text.
sb_quality_gate_append_approval() {
  local ledger key stage sha performer prefix project policy time prev entry canon mac psha
  command -v jq >/dev/null 2>&1 || return 1
  ledger="$(sb_quality_gate_ledger_file)"; key="$(sb_quality_gate_key_file)"
  stage="${QG_STAGE:-}"; sha="${QG_SHA:-}"; performer="${QG_PERFORMER:-}"; prefix="${QG_PREFIX:-}"
  case "$stage" in 4a | manual-review) ;; *) return 1 ;; esac
  [[ "$sha" =~ ^[0-9a-f]{40,64}$ ]] || return 1
  _sb_qg_performers_ok "$performer" || return 1
  [[ -z "$prefix" || "$prefix" =~ ^[0-9a-f]{7,64}$ ]] || return 1
  project="${QG_PROJECT:-}"
  if [[ -z "$project" ]]; then project="$(sb_quality_gate_project_id "$PWD" 2>/dev/null || true)"; fi
  [[ -n "$project" ]] || return 1
  policy="${QG_POLICY:-}"; [[ -n "$policy" ]] || policy="$(_sb_qg_policy_at "$PWD")"
  time="${QG_TIME:-}"; [[ -n "$time" ]] || time="$(_sb_qg_now_iso)"
  [[ "$time" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  psha="${QG_PROMPT_SHA256:-}"
  [[ -z "$psha" || "$psha" =~ ^[0-9a-f]{64}$ ]] || return 1
  mkdir -p "$(dirname "$ledger")" 2>/dev/null || return 1
  [[ ! -L "$ledger" ]] || return 1
  sb_quality_gate_lock_acquire || return 1
  if [[ -s "$ledger" && ! -f "$key" ]]; then sb_quality_gate_lock_release; return 1; fi
  if [[ -s "$ledger" ]] && ! _sb_qg_chain_ok_now >/dev/null 2>&1; then sb_quality_gate_lock_release; return 1; fi
  _sb_qg_ensure_key || { sb_quality_gate_lock_release; return 1; }
  prev="$(_sb_qg_last_hmac)"
  entry="$(jq -nc --arg type approval --arg stage_str "$stage" --arg sha "$sha" --arg project "$project" \
    --arg policy "$policy" --arg performer "$performer" --arg time "$time" --arg prev "$prev" \
    --arg approve_sha "$sha" --arg prompt_sha256 "$psha" \
    '{type:$type,stage:(if $stage_str == "1" or $stage_str == "2" or $stage_str == "3" then ($stage_str|tonumber) else $stage_str end),sha:$sha,project:$project,policy:$policy,performer:$performer,time:$time,prev:$prev,
      evidence:{tool:"UserPromptSubmit",command:"SB APPROVE",exit_code:0,stdout_sha256:""},artifacts:{},approve_sha:$approve_sha,prompt_sha256:$prompt_sha256}' 2>/dev/null)" || { sb_quality_gate_lock_release; return 1; }
  canon="$(_sb_qg_canonical "$entry")" || { sb_quality_gate_lock_release; return 1; }
  mac="$(printf '%s' "$canon" | _sb_qg_hmac)" || { sb_quality_gate_lock_release; return 1; }
  [[ "$mac" =~ ^[0-9a-f]{64}$ ]] || { sb_quality_gate_lock_release; return 1; }
  entry="$(printf '%s' "$entry" | jq -c --arg hmac "$mac" '. + {hmac:$hmac}' 2>/dev/null)" || { sb_quality_gate_lock_release; return 1; }
  if ! (umask 077 && printf '%s\n' "$entry" >>"$ledger") 2>/dev/null; then sb_quality_gate_lock_release; return 1; fi
  chmod 600 "$ledger" 2>/dev/null || true
  sb_quality_gate_lock_release
  printf '%s' "$entry"
  return 0
}

# Whole-chain check against the live key: every line parses, prev links, HMACs
# recompute, entry shapes are sane. Sets _SB_QG_CHAIN_WHY on failure.
_sb_qg_chain_ok_now() {
  local ledger prev="" line ln=0 typ stg sha proj time mac expected canon
  _SB_QG_CHAIN_WHY=""
  ledger="$(sb_quality_gate_ledger_file)"
  [[ -f "$ledger" && ! -L "$ledger" ]] || { _SB_QG_CHAIN_WHY="ledger missing"; return 1; }
  [[ -s "$ledger" ]] || { _SB_QG_CHAIN_WHY="ledger empty"; return 1; }
  command -v jq >/dev/null 2>&1 || { _SB_QG_CHAIN_WHY="jq unavailable"; return 1; }
  _sb_qg_can_hmac || { _SB_QG_CHAIN_WHY="no HMAC tool (openssl/python3)"; return 1; }
  [[ -f "$(sb_quality_gate_key_file)" && ! -L "$(sb_quality_gate_key_file)" ]] || { _SB_QG_CHAIN_WHY="key missing"; return 1; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    ln=$((ln + 1))
    [[ -n "$line" ]] || { _SB_QG_CHAIN_WHY="blank line $ln"; return 1; }
    printf '%s' "$line" | jq -e 'type == "object" and (.type|type=="string") and (.sha|type=="string") and (.project|type=="string") and (.performer|type=="string") and (.time|type=="string") and (.prev|type=="string") and (.hmac|type=="string") and (.evidence|type=="object") and (.artifacts|type=="object")' >/dev/null 2>&1 \
      || { _SB_QG_CHAIN_WHY="entry $ln malformed"; return 1; }
    typ="$(printf '%s' "$line" | jq -r '.type')"
    stg="$(printf '%s' "$line" | jq -r '.stage | if type=="number" then tostring elif type=="string" then . else "" end')"
    sha="$(printf '%s' "$line" | jq -r '.sha')"
    proj="$(printf '%s' "$line" | jq -r '.project')"
    time="$(printf '%s' "$line" | jq -r '.time')"
    [[ "$sha" =~ ^[0-9a-f]{40,64}$ ]] || { _SB_QG_CHAIN_WHY="entry $ln bad sha"; return 1; }
    [[ "$proj" == *"|"* ]] || { _SB_QG_CHAIN_WHY="entry $ln bad project"; return 1; }
    [[ "$time" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || { _SB_QG_CHAIN_WHY="entry $ln bad time"; return 1; }
    if [[ "$typ" == stage ]]; then
      case "$stg" in 1 | 2 | 3 | 4a | 4b) ;; *) _SB_QG_CHAIN_WHY="entry $ln bad stage"; return 1 ;; esac
      printf '%s' "$line" | jq -e '.evidence.exit_code == 0 and (.evidence.tool|type=="string") and (.evidence.command|type=="string")' >/dev/null 2>&1 \
        || { _SB_QG_CHAIN_WHY="entry $ln bad evidence"; return 1; }
    elif [[ "$typ" == approval ]]; then
      case "$stg" in 4a | manual-review) ;; *) _SB_QG_CHAIN_WHY="entry $ln bad approval stage"; return 1 ;; esac
      printf '%s' "$line" | jq -e '.approve_sha == .sha' >/dev/null 2>&1 \
        || { _SB_QG_CHAIN_WHY="entry $ln approval not bound to sha"; return 1; }
    else
      _SB_QG_CHAIN_WHY="entry $ln unknown type"; return 1
    fi
    local eprev=""
    eprev="$(printf '%s' "$line" | jq -r '.prev')"
    [[ "$eprev" == "$prev" ]] || { _SB_QG_CHAIN_WHY="entry $ln prev does not link (stale restore or reorder)"; return 1; }
    mac="$(printf '%s' "$line" | jq -r '.hmac')"
    [[ "$mac" =~ ^[0-9a-f]{64}$ ]] || { _SB_QG_CHAIN_WHY="entry $ln bad hmac"; return 1; }
    canon="$(_sb_qg_canonical "$line")" || { _SB_QG_CHAIN_WHY="entry $ln uncanonical"; return 1; }
    expected="$(printf '%s' "$canon" | _sb_qg_hmac)" || { _SB_QG_CHAIN_WHY="entry $ln hmac unverifiable (key missing?)"; return 1; }
    [[ "$expected" == "$mac" ]] || { _SB_QG_CHAIN_WHY="entry $ln hmac mismatch (tampered)"; return 1; }
    prev="$mac"
  done <"$ledger"
  return 0
}

# sha256 of the blob bytes at "<sha>:<path>" in the repo at ROOT, or "" when the
# object is absent (not a blob, or the sha is unknown). Streamed through the
# same sha256 helper, so no temp file and no size assumptions.
_sb_qg_blob_sha256() {  # ROOT SHA PATH
  local root="$1" sha="$2" path="$3" err
  err="$(git -C "$root" cat-file blob "${sha}:${path}" 2>/dev/null | _sb_qg_sha256 2>/dev/null || true)"
  printf '%s' "$err"
}

# Artifact re-verification for one entry line: every recorded project-relative
# path must hash to the recorded value BOTH in the working tree at ROOT and, when
# the entry's sha object exists in this repo, as the blob at that sha. A dirty
# worktree file that happens to match is not proof the artifact was that hash at
# the commit; a shallow clone without the object falls back to the tree check.
_sb_qg_entry_artifacts_ok() {  # LINE PROJECT_ROOT
  local line="$1" root="$2" path want have blob esha
  [[ -n "$root" && -d "$root" ]] || return 1
  esha="$(printf '%s' "$line" | jq -r '.sha // "" | strings' 2>/dev/null || true)"
  while IFS=$'\t' read -r path want; do
    [[ -n "$path" ]] || continue
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] || return 1
    case "$path" in /* | *".."* | *$'\n'*) return 1 ;; esac
    have="$(_sb_qg_file_sha256 "$root/$path" 2>/dev/null || true)"
    [[ "$have" == "$want" ]] || return 1
    if [[ "$esha" =~ ^[0-9a-f]{40,64}$ ]] && git -C "$root" cat-file -e "${esha}^{commit}" 2>/dev/null; then
      blob="$(_sb_qg_blob_sha256 "$root" "$esha" "$path")"
      [[ "$blob" == "$want" ]] || return 1
    fi
  done < <(printf '%s' "$line" | jq -r '.artifacts | to_entries[] | [.key, .value] | @tsv' 2>/dev/null)
  return 0
}

# Gather the verdict for SHA. Sets _SB_QG_VERDICT (pass|fail), _SB_QG_REASONS.
_sb_qg_gather() {  # SHA
  local sha="${1:-}" ledger proj root now max_h max_s
  _SB_QG_VERDICT=fail; _SB_QG_REASONS=""
  ledger="$(sb_quality_gate_ledger_file)"
  proj="$(sb_quality_gate_project_id "$PWD" 2>/dev/null || true)"
  root="${proj%%|*}"
  if [[ -z "$sha" || ! "$sha" =~ ^[0-9a-f]{40,64}$ ]]; then
    _SB_QG_REASONS="no valid sha given"
    return 0
  fi
  if [[ -z "$proj" ]]; then
    _SB_QG_REASONS="not inside a git project"
    return 0
  fi
  if ! _sb_qg_chain_ok_now; then
    _SB_QG_REASONS="ledger chain invalid (${_SB_QG_CHAIN_WHY:-unknown}); entries cannot be trusted"
    return 0
  fi
  _sb_qg_latest_map "$ledger" "$sha" "$proj"
  now="$(_sb_qg_epoch)"
  max_h="$(sb_quality_gate_max_age_hours "$root")"
  [[ "$max_h" =~ ^[0-9]+$ ]] || max_h=24
  max_s=$((max_h * 3600))
  local -a need_lines=()
  local stage_line="" label ln line etime eepoch
  for label in 1 2 3 4a 4b; do
    case "$label" in
      1) ln="$_SB_QG_LATEST_1" ;; 2) ln="$_SB_QG_LATEST_2" ;; 3) ln="$_SB_QG_LATEST_3" ;;
      4a) ln="$_SB_QG_LATEST_4a" ;; 4b) ln="$_SB_QG_LATEST_4b" ;;
    esac
    if [[ "$ln" -eq 0 ]]; then
      _SB_QG_REASONS="${_SB_QG_REASONS:+$_SB_QG_REASONS; }stage $label missing for $sha"
      continue
    fi
    line="$(sed -n "${ln}p" "$ledger")"
    etime="$(printf '%s' "$line" | jq -r '.time')"
    eepoch="$(_sb_qg_iso_epoch "$etime" 2>/dev/null || true)"
    if [[ ! "$eepoch" =~ ^[0-9]+$ ]] || ((now - eepoch > max_s)); then
      _SB_QG_REASONS="${_SB_QG_REASONS:+$_SB_QG_REASONS; }stage $label expired (>${max_h}h old at $etime)"
      continue
    fi
    if ! _sb_qg_entry_artifacts_ok "$line" "$root"; then
      _SB_QG_REASONS="${_SB_QG_REASONS:+$_SB_QG_REASONS; }stage $label artifact hashes no longer match the tree"
      continue
    fi
    need_lines+=("$ln")
  done
  # Approvals: 4a (manual site scan) and manual-review (stage 1 human part) are
  # both required. Both must be fresh entries for this sha+project.
  for label in 4a manual-review; do
    if [[ "$label" == 4a ]]; then ln="$_SB_QG_LATEST_APPROVAL_4A"; else ln="$_SB_QG_LATEST_APPROVAL_MANUAL_REVIEW"; fi
    if [[ "$ln" -eq 0 ]]; then
      if [[ "$label" == 4a ]]; then
        _SB_QG_REASONS="${_SB_QG_REASONS:+$_SB_QG_REASONS; }approval 4a missing for $sha (owner must type: SB APPROVE 4a <sha-prefix>)"
      else
        _SB_QG_REASONS="${_SB_QG_REASONS:+$_SB_QG_REASONS; }approval manual-review missing for $sha (owner must type: SB APPROVE manual-review <sha-prefix>)"
      fi
      continue
    fi
    line="$(sed -n "${ln}p" "$ledger")"
    etime="$(printf '%s' "$line" | jq -r '.time')"
    eepoch="$(_sb_qg_iso_epoch "$etime" 2>/dev/null || true)"
    if [[ ! "$eepoch" =~ ^[0-9]+$ ]] || ((now - eepoch > max_s)); then
      _SB_QG_REASONS="${_SB_QG_REASONS:+$_SB_QG_REASONS; }approval $label expired (>${max_h}h old at $etime)"
    fi
  done
  # Order over the chosen (latest, fresh) lines: 1 < 2 < 3 < 4a < approval4a < 4b by line.
  if [[ -z "$_SB_QG_REASONS" ]]; then
    if (( _SB_QG_LATEST_1 >= _SB_QG_LATEST_2 || _SB_QG_LATEST_2 >= _SB_QG_LATEST_3 || _SB_QG_LATEST_3 >= _SB_QG_LATEST_4a || _SB_QG_LATEST_4a >= _SB_QG_LATEST_APPROVAL_4A || _SB_QG_LATEST_APPROVAL_4A >= _SB_QG_LATEST_4b || _SB_QG_LATEST_APPROVAL_MANUAL_REVIEW >= _SB_QG_LATEST_4b )); then
      _SB_QG_REASONS="stages out of order (latest fresh entries are not 1<2<3<4a<approvals<4b)"
    fi
  fi
  # Policy: the chosen entries must name the policy the project config states now.
  if [[ -z "$_SB_QG_REASONS" ]]; then
    local want_policy="" eline
    want_policy="$(_sb_qg_policy_at "$root")"
    if [[ -n "$want_policy" ]]; then
      for ln in "${_SB_QG_LATEST_1}" "${_SB_QG_LATEST_2}" "${_SB_QG_LATEST_3}" "${_SB_QG_LATEST_4a}" "${_SB_QG_LATEST_4b}" "${_SB_QG_LATEST_APPROVAL_4A}" "${_SB_QG_LATEST_APPROVAL_MANUAL_REVIEW}"; do
        eline="$(sed -n "${ln}p" "$ledger")"
        local ep=""
        ep="$(printf '%s' "$eline" | jq -r '.policy // ""')"
        if [[ "$ep" != "$want_policy" ]]; then
          _SB_QG_REASONS="policy mismatch (entries were recorded under a different policy version)"
          break
        fi
      done
    fi
  fi
  [[ -n "$_SB_QG_REASONS" ]] || _SB_QG_VERDICT=pass
  return 0
}

sb_quality_gate_verify() {  # SHA
  local sha="${1:-}"
  _sb_qg_gather "$sha"
  if [[ "$_SB_QG_VERDICT" == pass ]]; then
    printf 'quality-gate verified for %s\n' "$sha"
    return 0
  fi
  printf 'quality-gate NOT verified for %s: %s\n' "${sha:-<none>}" "${_SB_QG_REASONS:-unknown}"
  return 1
}

sb_quality_gate_status() {  # [SHA]
  local sha="${1:-}" ledger proj root now max_h max_s ln line etime eepoch state
  ledger="$(sb_quality_gate_ledger_file)"
  proj="$(sb_quality_gate_project_id "$PWD" 2>/dev/null || true)"
  root="${proj%%|*}"
  if [[ -z "$sha" ]]; then sha="$(git -C "${root:-$PWD}" rev-parse HEAD 2>/dev/null || true)"; fi
  [[ -n "$sha" ]] || sha="<none>"
  local chain_ok="yes"
  if ! _sb_qg_chain_ok_now >/dev/null 2>&1; then chain_ok="no (${_SB_QG_CHAIN_WHY:-invalid})"; fi
  _sb_qg_latest_map "$ledger" "$sha" "$proj"
  now="$(_sb_qg_epoch)"; max_h="$(sb_quality_gate_max_age_hours "${root:-$PWD}")"; [[ "$max_h" =~ ^[0-9]+$ ]] || max_h=24; max_s=$((max_h * 3600))
  _sb_qg_gather "$sha"
  printf 'quality-gate status for %s\n' "$sha"
  printf 'chain: %s\n' "$chain_ok"
  for ln in 1 2 3 4a 4b; do
    case "$ln" in
      1) state="$_SB_QG_LATEST_1" ;; 2) state="$_SB_QG_LATEST_2" ;; 3) state="$_SB_QG_LATEST_3" ;;
      4a) state="$_SB_QG_LATEST_4a" ;; 4b) state="$_SB_QG_LATEST_4b" ;;
    esac
    if [[ "$state" -eq 0 ]]; then
      printf 'stage %s: pending\n' "$ln"
    else
      line="$(sed -n "${state}p" "$ledger")"
      etime="$(printf '%s' "$line" | jq -r '.time // ""')"
      eepoch="$(_sb_qg_iso_epoch "$etime" 2>/dev/null || true)"
      if [[ "$eepoch" =~ ^[0-9]+$ ]] && ((now - eepoch > max_s)); then
        printf 'stage %s: expired\n' "$ln"
      elif _sb_qg_entry_artifacts_ok "$line" "$root"; then
        printf 'stage %s: done\n' "$ln"
      else
        printf 'stage %s: stale (artifacts changed)\n' "$ln"
      fi
    fi
  done
  for ln in 4a manual-review; do
    if [[ "$ln" == 4a ]]; then state="$_SB_QG_LATEST_APPROVAL_4A"; else state="$_SB_QG_LATEST_APPROVAL_MANUAL_REVIEW"; fi
    if [[ "$state" -eq 0 ]]; then
      printf 'approval %s: pending\n' "$ln"
    else
      line="$(sed -n "${state}p" "$ledger")"
      etime="$(printf '%s' "$line" | jq -r '.time // ""')"
      eepoch="$(_sb_qg_iso_epoch "$etime" 2>/dev/null || true)"
      if [[ "$eepoch" =~ ^[0-9]+$ ]] && ((now - eepoch > max_s)); then
        printf 'approval %s: expired\n' "$ln"
      else
        printf 'approval %s: done\n' "$ln"
      fi
    fi
  done
  if [[ "$_SB_QG_VERDICT" == pass ]]; then printf 'verdict: complete\n'; else printf 'verdict: incomplete\n'; fi
  return 0
}
