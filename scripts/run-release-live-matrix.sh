#!/usr/bin/env bash
# Release live matrix wrapper. Binds the run to an exact commit with --sha,
# records a sanitised JSON results file (--results) BEFORE any cleanup, and
# forwards --sha/--results to the configured/bundled matrix. In require-live
# mode (SB_RC_MATRIX_REQUIRE_LIVE=1 or --require-live) a sha mismatch or a
# missing results file fails acceptance.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

EXPECTED_SHA=""
RESULTS_FILE="${SB_RC_MATRIX_RESULTS:-}"
REQUIRE_LIVE="${SB_RC_MATRIX_REQUIRE_LIVE:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sha) EXPECTED_SHA="$2"; shift 2 ;;
    --results) RESULTS_FILE="$2"; shift 2 ;;
    --require-live) REQUIRE_LIVE=1; shift ;;
    *) printf 'ERROR: unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done
export SB_RC_MATRIX_EXPECTED_SHA="$EXPECTED_SHA"
export SB_RC_MATRIX_RESULTS="$RESULTS_FILE"
[[ -n "$REQUIRE_LIVE" ]] && export SB_RC_MATRIX_REQUIRE_LIVE="$REQUIRE_LIVE"

if [[ -f "${REPO_ROOT}/hooks/lib/runtime-paths.sh" ]]; then
  # shellcheck source=hooks/lib/runtime-paths.sh
  source "${REPO_ROOT}/hooks/lib/runtime-paths.sh"
fi

HOST_VERIFY_TESTS_STATE_FILE="${SB_RUNTIME_STATE_DIR}/verify-tests-state"
HOST_VERIFY_TESTS_BACKUP_FILE=""

COMMIT_M="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"

write_results() { # <status> <exit_code_hint>
  local status="$1"
  [[ -n "$RESULTS_FILE" ]] || return 0
  mkdir -p "$(dirname "$RESULTS_FILE")"
  python3 - "$RESULTS_FILE" "$COMMIT_M" "$EXPECTED_SHA" "$status" "$REQUIRE_LIVE" "${HOSTNAME:-}" <<'PY'
import json, sys
path, commit, expected, status, require_live = sys.argv[1:6]
host = sys.argv[6] if len(sys.argv) > 6 else ""
doc = {"commit": commit, "expected_sha": expected, "status": status,
       "require_live": require_live == "1", "host": host, "cells": []}
with open(path, "w", encoding="utf-8") as fh:
    json.dump(doc, fh, indent=2, sort_keys=True)
PY
}

if [[ -n "$EXPECTED_SHA" && "$EXPECTED_SHA" != "$COMMIT_M" ]]; then
  printf 'ERROR: release live matrix sha mismatch: expected %s, HEAD is %s\n' "$EXPECTED_SHA" "$COMMIT_M" >&2
  write_results "sha-mismatch"
  exit 1
fi

if [[ ! -f "$HOST_VERIFY_TESTS_STATE_FILE" ]]; then
  printf 'ERROR: release live matrix requires a fresh verify-tests marker at %s. Run bash scripts/verify-tests.sh before this release gate.\n' "$HOST_VERIFY_TESTS_STATE_FILE" >&2
  write_results "missing-verify-tests-marker"
  exit 1
fi

# Stale results from a previous run must never mask this run: truncate the
# results file before any child runs, so "child wrote it" below only ever
# describes a file written by THIS run.
if [[ -n "$RESULTS_FILE" ]]; then
  mkdir -p "$(dirname "$RESULTS_FILE")"
  : >"$RESULTS_FILE"
fi

HOST_VERIFY_TESTS_BACKUP_FILE="$(mktemp "${TMPDIR:-/tmp}/sb-release-live-wrapper-verify-tests-state.XXXXXX")"
cp "$HOST_VERIFY_TESTS_STATE_FILE" "$HOST_VERIFY_TESTS_BACKUP_FILE"

restore_host_verify_tests_state() {
  local rc=$?
  if [[ -n "$HOST_VERIFY_TESTS_BACKUP_FILE" && -f "$HOST_VERIFY_TESTS_BACKUP_FILE" ]]; then
    mkdir -p "$(dirname "$HOST_VERIFY_TESTS_STATE_FILE")"
    cp "$HOST_VERIFY_TESTS_BACKUP_FILE" "$HOST_VERIFY_TESTS_STATE_FILE"
    rm -f "$HOST_VERIFY_TESTS_BACKUP_FILE"
  fi
  return "$rc"
}
trap restore_host_verify_tests_state EXIT

run_in_repo() {
  local description="$1"
  shift

  printf '[release-live-matrix] %s\n' "$description"
  (cd "$REPO_ROOT" && "$@")
}

status=0
MATRIX_DESC=""
MATRIX_CMD=()
if [[ -n "${SB_RELEASE_LIVE_MATRIX_CMD:-}" ]]; then
  MATRIX_DESC="Running configured command: ${SB_RELEASE_LIVE_MATRIX_CMD}"
  MATRIX_CMD=(bash -lc "${SB_RELEASE_LIVE_MATRIX_CMD}")
elif [[ -x "${REPO_ROOT}/scripts/release-live-matrix.sh" ]]; then
  MATRIX_DESC="Running repo-local override script: ${REPO_ROOT}/scripts/release-live-matrix.sh"
  MATRIX_CMD=(bash "${REPO_ROOT}/scripts/release-live-matrix.sh")
  if [[ -n "$EXPECTED_SHA" ]]; then MATRIX_CMD+=(--sha "$EXPECTED_SHA"); fi
  if [[ -n "$RESULTS_FILE" ]]; then MATRIX_CMD+=(--results "$RESULTS_FILE"); fi
elif [[ -x "${REPO_ROOT}/tests/live/run-live-tests.sh" ]]; then
  MATRIX_DESC="Running bundled live matrix: ${REPO_ROOT}/tests/live/run-live-tests.sh"
  MATRIX_CMD=(bash "${REPO_ROOT}/tests/live/run-live-tests.sh")
fi
if [[ -n "$MATRIX_DESC" ]]; then
  export SB_RC_MATRIX_EXPECTED_SHA="$EXPECTED_SHA"
  export SB_RC_MATRIX_RESULTS="$RESULTS_FILE"
  run_in_repo "$MATRIX_DESC" "${MATRIX_CMD[@]}" || status=$?
else
  printf 'ERROR: No release live matrix command is configured. Set SB_RELEASE_LIVE_MATRIX_CMD, add scripts/release-live-matrix.sh, or provide tests/live/run-live-tests.sh.\n' >&2
  write_results "not-configured"
  exit 1
fi

# Results survive cleanup: written here, before the EXIT trap restore runs.
# A child matrix that already wrote its own results file wins: never overwrite
# its cells with this wrapper's summary.
child_wrote=false
[[ -n "$RESULTS_FILE" && -s "$RESULTS_FILE" ]] && child_wrote=true
if [[ -z "$RESULTS_FILE" || "$child_wrote" != true ]]; then
  if [[ "$status" -eq 0 ]]; then write_results pass; else write_results fail; fi
fi
exit "$status"
