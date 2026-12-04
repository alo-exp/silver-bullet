#!/usr/bin/env bash
# Secret Scan workflow: the gitleaks job scans the full history on main, on release-* branches and
# on tags. The workflow's own comment records the cost: 16 minutes on a fast machine and over 30 on a
# hosted runner. So the job limit must be 90 (headroom over 30 minutes, inside GitHub's 360-minute job
# maximum), and the limit must keep that explanatory comment so nobody lowers it without knowing why.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init

# SB_SECRET_SCAN_WORKFLOW lets a mutation check point the test at a modified copy.
WF="${SB_SECRET_SCAN_WORKFLOW:-$TL_REPO_ROOT/.github/workflows/secret-scan.yml}"
EXPECTED_MINUTES=90

# The timeout-minutes value of the gitleaks job (job keys are indented two spaces).
job_timeout() {
  awk '
    /^  [A-Za-z0-9_-]+:/ { injob = ($0 ~ /^  gitleaks:/) ; next }
    injob && /^    timeout-minutes:/ { sub(/^    timeout-minutes:[ ]*/, ""); sub(/[ ]*#.*/, ""); print; exit }
  ' "$1"
}

# The comment block (consecutive 4-space-indented # lines) directly above the gitleaks job's timeout-minutes.
job_timeout_comment() {
  awk '
    /^  [A-Za-z0-9_-]+:/ { injob = ($0 ~ /^  gitleaks:/) ; block = ""; next }
    injob && /^    #/ { block = block $0 "\n"; next }
    injob && /^    timeout-minutes:/ { printf "%s", block; exit }
    { block = "" }
  ' "$1"
}

t="$(job_timeout "$WF")"
assert_match "gitleaks job sets a numeric timeout-minutes" '^[0-9]+$' "$t"
assert_eq "gitleaks job limit is $EXPECTED_MINUTES minutes (the full-history scan takes over 30 on a hosted runner)" \
  "$EXPECTED_MINUTES" "$t"
if [[ "$t" =~ ^[0-9]+$ ]] && (( t > 30 )); then
  tl_pass "gitleaks limit leaves headroom over the longest measured full-history scan (got $t)"
else
  tl_fail "gitleaks limit leaves headroom over the longest measured full-history scan (got '${t}')"
fi
if [[ "$t" =~ ^[0-9]+$ ]] && (( t <= 360 )); then
  tl_pass "gitleaks timeout is within GitHub's 360-minute job maximum"
else
  tl_fail "gitleaks timeout is within GitHub's 360-minute job maximum (got '${t}')"
fi
comment="$(job_timeout_comment "$WF")"
assert_contains "gitleaks timeout-minutes keeps its comment about the full history" "$comment" "full history"
assert_contains "the comment records the measured cost" "$comment" "hosted runner"

# The parsers themselves: they must read the gitleaks job, not another job's limit.
FIX="$TL_TMP/wf.yml"
printf 'jobs:\n  other:\n    timeout-minutes: 300\n  gitleaks:\n    runs-on: x\n    timeout-minutes: 30  # note\n' > "$FIX"
assert_eq "parser reads the gitleaks job's own timeout" "30" "$(job_timeout "$FIX")"
assert_eq "comment reader is empty without a comment block" "" "$(job_timeout_comment "$FIX")"
printf 'jobs:\n  gitleaks:\n    # scans the full history\n    # twice\n    timeout-minutes: 30\n' > "$FIX"
assert_contains "comment reader returns the whole block above the limit" "$(job_timeout_comment "$FIX")" "full history"

tl_results
