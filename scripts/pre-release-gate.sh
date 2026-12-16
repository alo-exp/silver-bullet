#!/usr/bin/env bash
# Pre-release gate — fast local checks stay local; GitHub CI is checked once for
# exactly HEAD via scripts/check-release-github-ci.sh (single-shot, no polling).
# The full suite runs on GitHub CI, never locally here. See docs/RELEASE.md §2.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT" 2>/dev/null || true

if [[ "${SB_SKIP_PRE_RELEASE_GATE:-0}" == "1" ]]; then
  # shellcheck source=scripts/lib/release-bypass-audit.sh
  source "${SCRIPT_DIR}/lib/release-bypass-audit.sh"
  sb_release_bypass_audit SB_SKIP_PRE_RELEASE_GATE "$REPO_ROOT"
  echo "SKIP: SB_SKIP_PRE_RELEASE_GATE=1 — pre-release gate skipped (logged)" >&2
  exit 0
fi

for _arg in "$@"; do
  case "$_arg" in
    --stage-4b) ;;
    *) echo "ERROR: unknown argument: $_arg (usage: pre-release-gate.sh [--stage-4b])" >&2; exit 2 ;;
  esac
done
unset _arg

cat <<'EOF'
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  PRE-RELEASE GATE — CI green + site freshness required before tag/release
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF

COMMIT_SHA="${RELEASE_COMMIT_SHA_OVERRIDE:-}"
if [[ -z "$COMMIT_SHA" ]]; then
  COMMIT_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
fi
if [[ ! "$COMMIT_SHA" =~ ^[0-9a-f]{40,64}$ ]]; then
  echo "PRE-RELEASE GATE FAILED — cannot resolve candidate commit M for the GitHub CI check (got: ${COMMIT_SHA:-<empty>})." >&2
  exit 1
fi

# Stage-4b mode: delegate to the GitHub check with ledger recording. The P9
# recorder also records this exit code when the host delivers the check command.
for _arg in "$@"; do
  if [[ "$_arg" == "--stage-4b" ]]; then
    echo "  Stage 4b — fresh GitHub CI check for $COMMIT_SHA, recorded through the trusted ledger"
    exec bash "${SCRIPT_DIR}/check-release-github-ci.sh" --sha "$COMMIT_SHA" --require-fresh-after-stages --record-stage-4b
  fi
done
unset _arg

# Stage 4a — public site freshness (100% site/ scan per pre-release-quality-gate.md §4a)
cat <<'EOF'

  Stage 4a — Site content freshness (site/**)
  Running: test-site-content-freshness.sh + test-site-doc-freshness.sh
EOF

if ! bash "${REPO_ROOT}/tests/scripts/test-site-content-freshness.sh"; then
  echo "PRE-RELEASE GATE FAILED — site content freshness test failed." >&2
  exit 1
fi

if ! bash "${REPO_ROOT}/tests/scripts/test-site-doc-freshness.sh"; then
  echo "PRE-RELEASE GATE FAILED — site doc freshness test failed." >&2
  exit 1
fi

echo "✓ Site freshness tests passed."

cat <<EOF

  GitHub CI check (exact candidate commit $COMMIT_SHA, single-shot — no local suite, no polling)
EOF

gate_tmp="$(mktemp -d "${TMPDIR:-/tmp}/sb-prg.XXXXXX")"
trap 'rm -rf -- "$gate_tmp"' EXIT
# Freshness is enforced only once a stage is recorded for M: an earlier green
# run must not satisfy a later rerun, but the plain gate before any stage
# recorded simply checks green-for-M.
check_args=(--sha "$COMMIT_SHA")
ledger_file="${SB_RUNTIME_STATE_DIR:-}/quality-gate-ledger.jsonl"
if [[ -f "$ledger_file" && ! -L "$ledger_file" ]]; then
  if ! latest_stage="$(jq -r --arg sha "$COMMIT_SHA" '
    [ .[]? | select((.sha // "") == $sha and .type == "stage") | .time // "" | strings | select(length > 0) ]
    | if length == 0 then "" else max end' -s "$ledger_file" 2>/dev/null)"; then
    echo "PRE-RELEASE GATE FAILED — quality-gate ledger $ledger_file is unparsable; refusing to guess freshness from unreadable data." >&2
    exit 1
  fi
  if [[ -n "$latest_stage" ]]; then
    check_args+=(--require-fresh-after-stages)
  fi
fi
if ! bash "${SCRIPT_DIR}/check-release-github-ci.sh" "${check_args[@]}" >"$gate_tmp/ci.out" 2>"$gate_tmp/ci.err"; then
  if [[ -s "$gate_tmp/ci.out" ]]; then
    cat "$gate_tmp/ci.out"
  fi
  if [[ -s "$gate_tmp/ci.err" ]]; then
    cat "$gate_tmp/ci.err" >&2
  fi
  if [[ -s "$gate_tmp/ci.out" ]]; then
    cat "$gate_tmp/ci.out" >&2
  fi
  cat <<'EOF' >&2

PRE-RELEASE GATE FAILED — fix the failing GitHub CI above before bump/tag/release.
   Never cut a release on red CI (counterexample: v0.51.0 validate job failed
   on tests/hooks/test-completion-audit.sh — 44 enterprise-policy shadow failures).
EOF
  exit 1
fi
cat "$gate_tmp/ci.out"

echo "✓ Pre-release gate passed — GitHub CI checked green for $COMMIT_SHA (the full suite runs on GitHub, never locally here)."
echo "  (Counterexample kept: v0.51.0 shipped on red CI — never cut a release on red CI.)"

cat <<'EOF'

  RC validation matrix (codex/claude × fresh/upgrade — operator-local)
  Running: bash scripts/run-rc-validation-matrix.sh
EOF

if ! bash "${REPO_ROOT}/scripts/run-rc-validation-matrix.sh"; then
  echo "PRE-RELEASE GATE FAILED — RC validation matrix failed." >&2
  echo "   See docs/testing/RC-VALIDATION-MATRIX.md (bypass: SB_SKIP_RC_MATRIX=1)." >&2
  exit 1
fi

echo "✓ RC validation matrix passed."
