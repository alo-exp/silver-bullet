#!/usr/bin/env bash
# Secret Scan workflow: the gitleaks job scans the full history on main, on release-* branches and
# on tags. That scan measured about 21-35 minutes in CI, so the job limit must leave headroom (the
# old 30-minute limit cancelled it) while staying inside GitHub's 360-minute job maximum, and the
# limit must keep an explanatory comment so nobody lowers it without knowing why.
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

# 1 when the line directly above the gitleaks job's timeout-minutes is a comment, else 0.
job_timeout_has_comment() {
  awk '
    /^  [A-Za-z0-9_-]+:/ { injob = ($0 ~ /^  gitleaks:/) ; prev = $0; next }
    injob && /^    timeout-minutes:/ { print (prev ~ /^    #/) ? 1 : 0; exit }
    { prev = $0 }
  ' "$1"
}

t="$(job_timeout "$WF")"
assert_match "gitleaks job sets a numeric timeout-minutes" '^[0-9]+$' "$t"
assert_eq "gitleaks job limit is $EXPECTED_MINUTES minutes (full-history scan measured ~21-35 minutes in CI)" \
  "$EXPECTED_MINUTES" "$t"
if [[ "$t" =~ ^[0-9]+$ ]] && (( t > 35 )); then
  tl_pass "gitleaks limit leaves headroom over the longest measured full-history scan (got $t)"
else
  tl_fail "gitleaks limit leaves headroom over the longest measured full-history scan (got '${t}')"
fi
if [[ "$t" =~ ^[0-9]+$ ]] && (( t <= 360 )); then
  tl_pass "gitleaks timeout is within GitHub's 360-minute job maximum"
else
  tl_fail "gitleaks timeout is within GitHub's 360-minute job maximum (got '${t}')"
fi
assert_eq "gitleaks timeout-minutes keeps its explanatory comment" 1 "$(job_timeout_has_comment "$WF")"

# The parsers themselves: they must read the gitleaks job, not another job's limit.
FIX="$TL_TMP/wf.yml"
printf 'jobs:\n  other:\n    timeout-minutes: 300\n  gitleaks:\n    runs-on: x\n    timeout-minutes: 30  # note\n' > "$FIX"
assert_eq "parser reads the gitleaks job's own timeout" "30" "$(job_timeout "$FIX")"
assert_eq "comment check is false without a comment line above" 0 "$(job_timeout_has_comment "$FIX")"
printf 'jobs:\n  gitleaks:\n    # why\n    timeout-minutes: 30\n' > "$FIX"
assert_eq "comment check is true with a comment line above" 1 "$(job_timeout_has_comment "$FIX")"

tl_results
