#!/usr/bin/env bash
# Workflow shape for rc-validation.yml and e2e-live.yml (P10): contents:read only,
# no delivery tokens, results artifact uploaded with if: always() before any cleanup,
# and --sha passed to the matrix.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init
R="$TL_REPO_ROOT"
RC="$R/.github/workflows/rc-validation.yml"
E2E="$R/.github/workflows/e2e-live.yml"
assert_file_exists "rc-validation workflow exists" "$RC"
assert_file_exists "e2e-live workflow exists" "$E2E"
for f in "$RC" "$E2E"; do
  body="$(cat "$f")"
  name="$(basename "$f")"
  assert_contains "$name has contents: read permission" "$body" "contents: read"
  assert_not_contains "$name has no contents: write" "$body" "contents: write"
  assert_not_contains "$name has no id-token write" "$body" "id-token: write"
  assert_not_contains "$name passes no release token" "$body" "RELEASE_TOKEN"
  assert_not_contains "$name passes no marketplace token" "$body" "MARKETPLACE_TOKEN"
  assert_not_contains "$name passes no GH_TOKEN for delivery" "$body" "GH_TOKEN"
  assert_contains "$name uploads an artifact" "$body" "actions/upload-artifact"
  assert_contains "$name uploads with if: always()" "$body" "if: always()"
done
# rc-validation specific
rc="$(cat "$RC")"
assert_contains "rc-validation job name kept" "$rc" "rc-matrix:"
assert_contains "rc-validation env carries github.sha" "$rc" 'COMMIT_SHA: ${{ github.sha }}'
assert_contains "rc-validation passes --sha from env" "$rc" '--sha "$COMMIT_SHA"'
assert_not_contains "rc-validation no expression in run block" "$rc" '--sha ${{ github.sha }}'
assert_contains "rc-validation uploads results json" "$rc" "rc-validation-results.json"
assert_not_contains "rc-validation has no continue-on-error" "$rc" "continue-on-error"
# ordering: upload step appears before any cleanup/remove step, and after the matrix run step
run_line="$(grep -n "Run RC matrix" "$RC" | cut -d: -f1 | head -1)"
up_line="$(grep -n "upload-artifact" "$RC" | cut -d: -f1 | head -1)"
assert_eq "rc upload exists after run" 0 "$([[ -n "$run_line" && -n "$up_line" && "$up_line" -gt "$run_line" ]] && echo 0 || echo 1)"
# Upload must precede any step whose name/run mentions cleanup (comments ignored).
clean_line="$(grep -n -E '^[[:space:]]*- name:.*[Cc]leanup|run:.*(sb_smoke_cleanup|rm -rf.*sb-rc)' "$RC" | cut -d: -f1 | head -1 || true)"
if [[ -n "$clean_line" ]]; then
  assert_eq "rc upload before cleanup" 0 "$([[ "$up_line" -lt "$clean_line" ]] && echo 0 || echo 1)"
else
  assert_contains "rc upload present (no cleanup step)" "$rc" "actions/upload-artifact"
fi
# e2e specific
e2e="$(cat "$E2E")"
assert_contains "e2e-live job name kept" "$e2e" "e2e-live:"
assert_contains "e2e-live env carries github.sha" "$e2e" 'COMMIT_SHA: ${{ github.sha }}'
assert_contains "e2e-live passes --sha from env" "$e2e" '--sha "$COMMIT_SHA"'
assert_not_contains "e2e-live no expression in run block" "$e2e" '--sha ${{ github.sha }}'
assert_not_contains "e2e-live does not run the operator release gate" "$e2e" "run-release-live-matrix"
assert_not_contains "e2e-live has no id-token permission at all" "$e2e" "id-token:"
assert_not_contains "rc-validation has no id-token permission at all" "$rc" "id-token:"
cell_line="$(grep -n 'Cell results' "$RC" | cut -d: -f1 | head -1)"
assert_eq "rc upload before Cell results step" 0 "$([[ -n "$cell_line" && "$up_line" -lt "$cell_line" ]] && echo 0 || echo 1)"
assert_contains "e2e-live passes --results" "$e2e" '--results'
assert_contains "e2e-live uploads results json" "$e2e" "e2e-live-results.json"
up2="$(grep -n "upload-artifact" "$E2E" | cut -d: -f1 | head -1)"
run2="$(grep -n "Run live E2E suite\|run-e2e-live-tests" "$E2E" | cut -d: -f1 | head -1)"
assert_eq "e2e upload after run" 0 "$([[ -n "$run2" && -n "$up2" && "$up2" -gt "$run2" ]] && echo 0 || echo 1)"
tl_results
