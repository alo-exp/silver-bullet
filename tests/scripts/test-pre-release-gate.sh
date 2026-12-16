#!/usr/bin/env bash
# Smoke tests for scripts/pre-release-gate.sh (P11: no local full suite; GitHub CI checked once).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="$REPO_ROOT/scripts/pre-release-gate.sh"
PASS=0
FAIL=0
SKIPN=0

note_skip() { echo "SKIP: $1"; SKIPN=$((SKIPN + 1)); }

assert_pass() {
  local name="$1"
  shift
  if "$@"; then
    echo "PASS: $name"
    PASS=$((PASS + 1))
  else
    echo "FAIL: $name"
    FAIL=$((FAIL + 1))
  fi
}

assert_contains() {
  local name="$1" hay="$2" needle="$3"
  if grep -qF -- "$needle" <<<"$hay"; then
    echo "PASS: $name"; PASS=$((PASS + 1))
  else
    echo "FAIL: $name (missing [$needle])"; FAIL=$((FAIL + 1))
  fi
}

assert_not_contains() {
  local name="$1" hay="$2" needle="$3"
  if grep -qF -- "$needle" <<<"$hay"; then
    echo "FAIL: $name (found [$needle])"; FAIL=$((FAIL + 1))
  else
    echo "PASS: $name"; PASS=$((PASS + 1))
  fi
}

[[ -x "$GATE" ]] || chmod +x "$GATE"

assert_pass "skip env exits 0" \
  env SB_SKIP_PRE_RELEASE_GATE=1 bash "$GATE"

assert_pass "gate script is executable" test -x "$GATE"

# Run the gate in a bare tree where the full suite is a tripwire: any local
# launch fails. GH_RUN_LIST_OVERRIDE supplies the GitHub runs payload.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sb-prg-smoke.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/scripts/lib" "$TMP/hooks/lib" "$TMP/tests/scripts"
cp "$GATE" "$TMP/scripts/pre-release-gate.sh"
cp "$REPO_ROOT/scripts/lib/release-bypass-audit.sh" "$TMP/scripts/lib/"
for lib in runtime-paths.sh ci-decision.sh github-run-list.sh hook-subproc-timeout.sh cert-bypass.sh quality-gate-ledger.sh; do
  cp "$REPO_ROOT/hooks/lib/$lib" "$TMP/hooks/lib/" 2>/dev/null || true
done
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/tests/scripts/test-site-content-freshness.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/tests/scripts/test-site-doc-freshness.sh"
chmod +x "$TMP"/tests/scripts/*.sh
printf '#!/usr/bin/env bash\necho "TRIPWIRE full suite launched locally" >&2\nexit 99\n' >"$TMP/tests/run-all-tests.sh"
chmod +x "$TMP/tests/run-all-tests.sh"
mkdir -p "$TMP/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/scripts/run-rc-validation-matrix.sh"
chmod +x "$TMP/scripts/run-rc-validation-matrix.sh"
jq -n '{version:"1.0.0"}' >"$TMP/package.json"
git -C "$TMP" init -q -b main
git -C "$TMP" config user.email "test@example.com"
git -C "$TMP" config user.name "Test"
git -C "$TMP" config commit.gpgsign false
git -C "$TMP" remote add origin https://github.com/alo-exp/silver-bullet.git
git -C "$TMP" add -A
git -C "$TMP" commit -q -m init
SHA="$(git -C "$TMP" rev-parse HEAD)"

runs_of() { # extra-json
  jq -cn --arg sha "$SHA" --argjson x "${1:-{\}}" \
    '[{id:101,name:"CI",path:".github/workflows/ci.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:01Z",run_attempt:1,html_url:"https://example.test/runs/101",repository:{full_name:"alo-exp/silver-bullet"}} + $x,
      {id:102,name:"Secret Scan",path:".github/workflows/secret-scan.yml",event:"push",status:"completed",conclusion:"success",head_branch:"main",head_sha:$sha,created_at:"2026-05-07T00:00:02Z",run_attempt:1,html_url:"https://example.test/runs/102",repository:{full_name:"alo-exp/silver-bullet"}}]'
}

gate_out=""
run_gate() { # runs-json
  gate_out="$(cd "$TMP" && GH_RUN_LIST_OVERRIDE="$1" SB_RUNTIME_STATE_DIR="$TMP/state" SB_RUNTIME_HOME_ROOT="$TMP" GITHUB_REPOSITORY=alo-exp/silver-bullet SB_GH_TIMEOUT_SECONDS=5 bash "$TMP/scripts/pre-release-gate.sh" 2>&1)" && gate_rc=0 || gate_rc=$?
}

if command -v jq >/dev/null 2>&1 && [[ -f "$TMP/hooks/lib/ci-decision.sh" ]]; then
  run_gate "$(runs_of)"
  assert_pass "gate passes on green GitHub CI for HEAD without launching the local suite" test "$gate_rc" -eq 0
  assert_contains "gate reports the checked CI" "$gate_out" "GitHub CI checked"
  assert_not_contains "gate never launches the local full suite" "$gate_out" "TRIPWIRE"
  assert_not_contains "gate does not run the local suite banner" "$gate_out" "bash tests/run-all-tests.sh"
  assert_contains "gate documents v0.51.0 counterexample" "$gate_out" "v0.51.0"
else
  note_skip "jq/ci-decision unavailable for the GitHub-check smoke"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
