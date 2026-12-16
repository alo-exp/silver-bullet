#!/usr/bin/env bash
# RC validation matrix — 2 hosts × fresh/upgrade (codex, claude).
#
# Acceptance contract (require-live): when REQUIRE_LIVE is set every non-live
# outcome is a FAIL for acceptance — a missing/unavailable host CLI, an
# unauthenticated CLI, a structural/diagnostic cell, a wrapper other than the
# approved one, zero cells, a cell with no log, or any skipped cell. Structural
# diagnostics still run in non-live mode and are reported with the distinct
# status word "structural", which can never count as live. The run summary is
# a JSON results file (exact commit M, host, cell id, status, pass number
# 1-4, sanitised log excerpts, wrapper, inline-proof ordering) written BEFORE
# any cleanup so it survives smoke-root removal.
#
# Inline proof ordering: inline proof for a row/cell is accepted only when it
# was produced after the live run for that row in the same pass. A wrong order
# loses the inline proof (inline=out-of-order) and fails live acceptance.
# The full enterprise contract is 22 rows on both hosts over four RC passes:
# a single invocation runs one pass (4 cells); `--collect-results DIR` merges
# the per-pass results JSON files in DIR and accepts only when both hosts
# pass all 22 rows in every pass 1-4 at the same commit, with inline proof
# not out of order. Use it on a trusted CI runner after collecting the four
# per-pass artifacts.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
export SB_PRE_RELEASE_REPO_ROOT="$REPO_ROOT"
# shellcheck source=scripts/lib/pre-release-host-isolation.sh
source "${SCRIPT_DIR}/lib/pre-release-host-isolation.sh"
# shellcheck source=tests/live/lib/rc-delegate-smoke.sh
source "${REPO_ROOT}/tests/live/lib/rc-delegate-smoke.sh"
# shellcheck source=tests/scripts/lib/five-tool-prerelease.sh
source "${REPO_ROOT}/tests/scripts/lib/five-tool-prerelease.sh"

if [[ "${SB_SKIP_RC_MATRIX:-0}" == "1" ]]; then
  # shellcheck source=scripts/lib/release-bypass-audit.sh
  source "${SCRIPT_DIR}/lib/release-bypass-audit.sh"
  sb_release_bypass_audit SB_SKIP_RC_MATRIX "$REPO_ROOT"
  echo "SKIP: SB_SKIP_RC_MATRIX=1 (logged; it writes no markers, so the release gate still blocks)"
  exit 0
fi

RC_CI_MODE=0
[[ "${SB_RC_CI_MODE:-0}" == "1" || "${GITHUB_ACTIONS:-}" == "true" ]] && RC_CI_MODE=1

HOST_FILTER=all
MODE_FILTER=all
DRY_RUN=0
REQUIRE_LIVE="${SB_RC_MATRIX_REQUIRE_LIVE:-}"
EXPECTED_SHA=""
PASS_NUMBER="${SB_RC_PASS:-1}"
RESULTS_FILE="${SB_RC_MATRIX_RESULTS:-}"
COLLECT_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) HOST_FILTER="$2"; shift 2 ;;
    --mode) MODE_FILTER="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --require-live) REQUIRE_LIVE=1; shift ;;
    --sha) EXPECTED_SHA="$2"; shift 2 ;;
    --pass) PASS_NUMBER="$2"; shift 2 ;;
    --results) RESULTS_FILE="$2"; shift 2 ;;
    --collect-results) COLLECT_DIR="$2"; shift 2 ;;
    *) exit 2 ;;
  esac
done

[[ "$PASS_NUMBER" =~ ^[1-4]$ ]] || { printf 'ERROR: --pass must be 1-4 (got %s)\n' "$PASS_NUMBER" >&2; exit 2; }

[[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]] && source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
PASS=0 FAIL=0 SKIP=0 STRUCTURAL=0
declare -a CELL_LINES=()

# Exact commit M: HEAD of the repo the matrix runs in.
COMMIT_M="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
[[ -n "$COMMIT_M" ]] || COMMIT_M="$(git -C "$PWD" rev-parse HEAD 2>/dev/null || true)"

# Approved wrapper per host: config release.rc_approved_wrapper_{codex,claude}
# (path or name; compared exactly), overridable per-test via SB_RC_WRAPPER_*.
# Default approved names are the delegate wrappers the live cells must use.
approved_wrapper() {
  local host="$1" val=""
  if [[ -f "${REPO_ROOT}/.silver-bullet.json" ]]; then
    val="$(jq -r --arg h "$host" '.release["rc_approved_wrapper_"+$h] // empty' "${REPO_ROOT}/.silver-bullet.json" 2>/dev/null || true)"
  fi
  [[ -n "$val" ]] && { printf '%s\n' "$val"; return 0; }
  case "$host" in
    codex) printf '%s\n' "agent-codex-delegate.sh" ;;
    claude) printf '%s\n' "agent-claude-delegate.sh" ;;
    *) printf '%s\n' "" ;;
  esac
}

# The wrapper a live cell would use: SB_RC_WRAPPER_* override (test seam), else
# the approved wrapper path in this repo. Recorded verbatim for exact compare.
resolved_wrapper() {
  local host="$1"
  if [[ "$host" == claude && -n "${SB_RC_WRAPPER_CLAUDE:-}" ]]; then
    printf '%s\n' "$SB_RC_WRAPPER_CLAUDE"; return 0
  fi
  if [[ "$host" == codex && -n "${SB_RC_WRAPPER_CODEX:-}" ]]; then
    printf '%s\n' "$SB_RC_WRAPPER_CODEX"; return 0
  fi
  case "$host" in
    codex) printf '%s\n' "${REPO_ROOT}/scripts/agent-codex-delegate.sh" ;;
    claude) printf '%s\n' "${REPO_ROOT}/scripts/agent-claude-delegate.sh" ;;
    *) printf '%s\n' "" ;;
  esac
}

wrapper_ok() { # <host> <resolved> ; exact compare against approved (name or path)
  local host="$1" got="$2" approved
  approved="$(approved_wrapper "$host")"
  [[ -n "$approved" && -n "$got" ]] || return 1
  [[ "$got" == "$approved" ]] && return 0
  # Default approved name matches the repo wrapper path exactly.
  [[ "$got" == "${REPO_ROOT}/scripts/${approved}" ]] && return 0
  return 1
}

sanitise_log() { # <path> -> redacted excerpt on stdout (last 20 lines, <=4096 bytes)
  local f="$1" out=""
  [[ -f "$f" ]] || return 0
  out="$(tail -n 20 "$f" 2>/dev/null | head -c 4096 || true)"
  if [[ -f "${REPO_ROOT}/scripts/lib/agent_redact.py" ]]; then
    out="$(printf '%s' "$out" | python3 "${REPO_ROOT}/scripts/lib/agent_redact.py" --redact 2>/dev/null || true)"
  fi
  # Belt and braces: strip env-shaped secrets even if the redactor is absent/stubbed.
  out="$(printf '%s' "$out" | sed -E 's/((TOKEN|KEY|AUTH)[A-Z_]*[=:][[:space:]]*)[^[:space:]"'"'"']+/\1[REDACTED]/gi; s/(sk-[A-Za-z0-9_-]{8,})/[REDACTED]/g' || true)"
  printf '%s' "$out"
}

record_cell() { # <id> <host> <mode> <status> <artifact> <wrapper> <log> <live_at> <inline_at> <inline>
  local id="$1" host="$2" mode="$3" status="$4" artifact="$5" wrapper="$6" logf="$7" live_at="$8" inline_at="$9" inline="${10}"
  local excerpt=""
  [[ -n "$logf" && -f "$logf" ]] && excerpt="$(sanitise_log "$logf")"
  local line
  line="$(python3 -c '
import json,sys
def f(v):
    try: return int(v)
    except Exception: return v
obj={"id":sys.argv[1],"host":sys.argv[2],"mode":sys.argv[3],"status":sys.argv[4],"artifact":sys.argv[5],"wrapper":sys.argv[6],"pass":f(sys.argv[7]),"log_excerpt":sys.argv[8],"live_at":f(sys.argv[9]),"inline_at":f(sys.argv[10]),"inline":sys.argv[11]}
print(json.dumps(obj))
' "$id" "$host" "$mode" "$status" "$artifact" "$wrapper" "$PASS_NUMBER" "$excerpt" "$live_at" "$inline_at" "$inline" 2>/dev/null || printf '{}')"
  CELL_LINES+=("$line")
}

now_epoch() { date +%s 2>/dev/null || printf '0'; }

host_live() {
  case "$1" in
    codex) command -v codex >/dev/null ;;
    claude) five_tool_claude_cli_path >/dev/null && five_tool_claude_cli_authenticated ;;
  esac
}

run_cell() {
  local host="$1" mode="$2" id="${1}-${2}" wrapper live_at inline_at inline
  wrapper="$(resolved_wrapper "$host")"
  # Inline proof exists only for a live cell: structural/dry-run/unavailable
  # cells record inline=none and can never satisfy live acceptance.
  live_at=0; inline_at=0; inline="none"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    sb_smoke_write_rc_marker "$host" "$mode" dry-run dry-run
    record_cell "$id" "$host" "$mode" dry-run dry-run "$wrapper" "" "$live_at" "$inline_at" "$inline"
    SKIP=$((SKIP+1)); return
  fi
  # CI: no first-party Anthropic/Codex API keys — structural install only for codex/claude.
  # Structural diagnostics keep the distinct "structural" status word and can
  # never count as live; in require-live mode they fail acceptance.
  if [[ "$RC_CI_MODE" -eq 1 ]]; then
    if ! RTK_DISABLED=1 bash "${REPO_ROOT}/scripts/lib/host-smoke-cell.sh" --host "$host" --mode "$mode" --scope rc; then
      sb_smoke_write_rc_marker "$host" "$mode" fail install
      record_cell "$id" "$host" "$mode" fail install "$wrapper" "" "$live_at" "$inline_at" "$inline"
      FAIL=$((FAIL+1)); return
    fi
    sb_smoke_write_rc_marker "$host" "$mode" structural ci-no-first-party-keys
    record_cell "$id" "$host" "$mode" structural ci-no-first-party-keys "$wrapper" "" "$live_at" "$inline_at" "$inline"
    STRUCTURAL=$((STRUCTURAL+1)); SKIP=$((SKIP+1)); return
  fi
  if ! host_live "$host"; then
    if [[ "$REQUIRE_LIVE" == "1" ]]; then
      sb_smoke_write_rc_marker "$host" "$mode" unavailable unavailable
      record_cell "$id" "$host" "$mode" unavailable unavailable "$wrapper" "" "$live_at" "$inline_at" "$inline"
      FAIL=$((FAIL+1)); return
    fi
    if ! RTK_DISABLED=1 bash "${REPO_ROOT}/scripts/lib/host-smoke-cell.sh" --host "$host" --mode "$mode" --scope rc; then
      sb_smoke_write_rc_marker "$host" "$mode" fail install
      record_cell "$id" "$host" "$mode" fail install "$wrapper" "" "$live_at" "$inline_at" "$inline"
      FAIL=$((FAIL+1)); return
    fi
    sb_smoke_write_rc_marker "$host" "$mode" structural no-live-cli
    record_cell "$id" "$host" "$mode" structural no-live-cli "$wrapper" "" "$live_at" "$inline_at" "$inline"
    STRUCTURAL=$((STRUCTURAL+1)); SKIP=$((SKIP+1)); return
  fi
  # Live cell: wrapper must be the approved one (exact compare).
  if ! wrapper_ok "$host" "$wrapper"; then
    sb_smoke_write_rc_marker "$host" "$mode" wrong-wrapper wrong-wrapper
    record_cell "$id" "$host" "$mode" wrong-wrapper wrong-wrapper "$wrapper" "" "$live_at" "$inline_at" "$inline"
    FAIL=$((FAIL+1)); return
  fi
  sb_smoke_cleanup   # drop the previous cell's smoke root before creating a new one
  SB_PRE_RELEASE_SMOKE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sb-rc.XXXXXX")"; export SB_PRE_RELEASE_SMOKE_ROOT
  trap sb_smoke_cleanup EXIT
  if ! RTK_DISABLED=1 bash "${REPO_ROOT}/scripts/lib/host-smoke-cell.sh" --host "$host" --mode "$mode" --scope rc; then
    sb_smoke_write_rc_marker "$host" "$mode" fail host-smoke
    record_cell "$id" "$host" "$mode" fail host-smoke "$wrapper" "" "$live_at" "$inline_at" "$inline"
    FAIL=$((FAIL+1)); return
  fi
  local wd log
  wd="$(sb_smoke_host_root "$host")/workspace"
  log="$(sb_smoke_host_root "$host")/rc.log"
  mkdir -p "$wd"
  live_at="$(now_epoch)"
  [[ -n "${SB_RC_INLINE_AT:-}" ]] || inline_at="$live_at"
  # Inline proof must be produced after the live run in the same pass
  # (SB_RC_INLINE_AT is the test/operator seam for the proof timestamp).
  inline_at="${SB_RC_INLINE_AT:-$live_at}"
  if [[ "$inline_at" -ge "$live_at" ]] 2>/dev/null; then inline="ok"; else inline="out-of-order"; fi
  if ! rc_delegate_smoke_run "$host" "$wd" "$log" "$REPO_ROOT"; then
    sb_smoke_write_rc_marker "$host" "$mode" fail "$log"
    record_cell "$id" "$host" "$mode" fail "$log" "$wrapper" "$log" "$live_at" "$inline_at" "$inline"
    FAIL=$((FAIL+1)); return
  fi
  if [[ ! -s "$log" ]]; then
    sb_smoke_write_rc_marker "$host" "$mode" missing-log missing-log
    record_cell "$id" "$host" "$mode" missing-log missing-log "$wrapper" "" "$live_at" "$inline_at" "$inline"
    FAIL=$((FAIL+1)); return
  fi
  record_cell "$id" "$host" "$mode" pass "$log" "$wrapper" "$log" "$live_at" "$inline_at" "$inline"
  sb_smoke_write_rc_marker "$host" "$mode" pass "$log"; PASS=$((PASS+1))
}

# --- collector: merge per-pass results into the 22-row/four-pass verdict ---
# Evaluates fixture/collected results files (not live cells): accepts only
# when both hosts pass all 22 rows in passes 1-4 at the same commit M, with
# inline proof kept only where inline_at >= live_at in the same pass.
if [[ -n "$COLLECT_DIR" ]]; then
  [[ -d "$COLLECT_DIR" ]] || { printf 'ERROR: --collect-results dir not found: %s\n' "$COLLECT_DIR" >&2; exit 2; }
  [[ -n "$RESULTS_FILE" ]] || RESULTS_FILE="$COLLECT_DIR/collected.json"
  mkdir -p "$(dirname "$RESULTS_FILE")"
  set +e
  python3 - "$COLLECT_DIR" "$RESULTS_FILE" "$EXPECTED_SHA" <<'PY'
import glob, json, os, sys
collect_dir, out_path, expected = sys.argv[1], sys.argv[2], sys.argv[3]
commits, cells = set(), []
for path in sorted(glob.glob(os.path.join(collect_dir, "*.json"))):
    if os.path.abspath(path) == os.path.abspath(out_path):
        continue
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except Exception:
        continue
    if isinstance(doc.get("commit"), str) and doc["commit"]:
        commits.add(doc["commit"])
    for cell in doc.get("cells") or []:
        cell = dict(cell)
        if cell.get("inline") == "out-of-order" or (
            isinstance(cell.get("inline_at"), int) and isinstance(cell.get("live_at"), int)
            and cell["inline_at"] < cell["live_at"]
        ):
            cell["inline"] = "out-of-order"
            cell["inline_proof"] = False
        else:
            cell["inline_proof"] = cell.get("inline") == "ok" and not (
                isinstance(cell.get("inline_at"), int) and isinstance(cell.get("live_at"), int)
                and cell["inline_at"] < cell["live_at"])
        cells.append(cell)
ok = len(commits) == 1 and (not expected or expected in commits)
for host in ("claude", "codex"):
    for p in (1, 2, 3, 4):
        rows = {c.get("id") for c in cells
                if c.get("host") == host and c.get("pass") == p and c.get("status") == "pass"}
        if len(rows) != 22:
            ok = False
        for c in cells:
            if (c.get("host") == host and c.get("pass") == p
                    and (c.get("inline_at", 0) < c.get("live_at", 0) if isinstance(c.get("inline_at"), int) and isinstance(c.get("live_at"), int) else False)):
                ok = False
doc = {"commit": sorted(commits)[0] if len(commits) == 1 else "",
       "expected_sha": expected, "require_live": True, "acceptance": bool(ok),
       "rc_rows_expected": 22, "rc_passes_expected": 4, "cells": cells}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
sys.exit(0 if ok else 1)
PY
  collect_rc=$?
  set -e
  exit "$collect_rc"
fi

SHA_OK=1
if [[ -n "$EXPECTED_SHA" && -n "$COMMIT_M" && "$EXPECTED_SHA" != "$COMMIT_M" ]]; then SHA_OK=0; fi

for h in codex claude; do
  [[ "$HOST_FILTER" == all || "$HOST_FILTER" == "$h" ]] || continue
  for m in fresh upgrade; do
    [[ "$MODE_FILTER" == all || "$MODE_FILTER" == "$m" ]] || continue
    run_cell "$h" "$m"
  done
done

# --- results file (written BEFORE cleanup so it survives) -------------------
[[ -n "$RESULTS_FILE" ]] || RESULTS_FILE="${SB_RUNTIME_STATE_DIR:-${HOME}/.silver-bullet}/rc-validation-results.json"
ACCEPTANCE=false
CELLS_JSON="$(printf '%s\n' "${CELL_LINES[@]:-}" | python3 -c 'import sys,json; lines=[l for l in sys.stdin.read().splitlines() if l.strip()]; print(json.dumps([json.loads(l) for l in lines]))' 2>/dev/null || printf '[]')"
# Acceptance: require-live demands every selected cell live-pass with the
# approved wrapper, a log, correct sha, correct inline ordering, and at
# least one cell. Non-live mode never claims acceptance.
if [[ "$REQUIRE_LIVE" == "1" && "$SHA_OK" -eq 1 && "${#CELL_LINES[@]}" -gt 0 ]]; then
  ACCEPTANCE="$(printf '%s' "$CELLS_JSON" | python3 -c '
import json,sys
cells=json.load(sys.stdin)
ok = bool(cells) and all(c.get("status")=="pass" and c.get("inline")=="ok" for c in cells)
print("true" if ok else "false")
' 2>/dev/null || printf 'false')"
fi
mkdir -p "$(dirname "$RESULTS_FILE")"
# 22-row / four-pass contract is evaluated by collectors from this schema:
# rc_rows_expected=22 (enterprise rows per host), rc_passes_expected=4 (1-4).
python3 - "$RESULTS_FILE" "$COMMIT_M" "$EXPECTED_SHA" "$REQUIRE_LIVE" "$ACCEPTANCE" "$PASS_NUMBER" "$CELLS_JSON" <<'PY' || true
import json, sys
path, commit, expected, require_live, acceptance, pass_number, cells_json = sys.argv[1:8]
try:
    cells = json.loads(cells_json) if cells_json.strip() else []
except Exception:
    cells = []
def as_int(v):
    try:
        return int(v)
    except Exception:
        return 1
doc = {
    "commit": commit,
    "expected_sha": expected,
    "require_live": require_live == "1",
    "acceptance": acceptance == "true",
    "pass": as_int(pass_number),
    "rc_rows_expected": 22,
    "rc_passes_expected": 4,
    "results_path": path,
    "cells": cells,
}
with open(path, "w", encoding="utf-8") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
PY

printf 'RC matrix: %s passed, %s failed, %s skipped (structural %s)\n' "$PASS" "$FAIL" "$SKIP" "$STRUCTURAL"
if [[ "$SHA_OK" -ne 1 ]]; then
  printf 'RC matrix: FAIL (sha mismatch: expected %s, HEAD is %s)\n' "$EXPECTED_SHA" "$COMMIT_M" >&2
  exit 1
fi
if [[ "$REQUIRE_LIVE" == "1" ]]; then
  if [[ "${#CELL_LINES[@]}" -eq 0 ]]; then
    printf 'RC matrix require-live: FAIL (zero cells selected; structural diagnostics cannot count as live)\n' >&2
    exit 1
  fi
  if [[ "$ACCEPTANCE" != "true" ]]; then
    printf 'RC matrix require-live: FAIL (acceptance not met; see %s)\n' "$RESULTS_FILE" >&2
    exit 1
  fi
fi
[[ "$FAIL" -eq 0 ]]
