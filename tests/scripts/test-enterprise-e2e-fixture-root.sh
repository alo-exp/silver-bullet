#!/usr/bin/env bash
# Behaviour tests for scripts/lib/enterprise-e2e-fixture-root.sh: default fixture-root resolution
# (env precedence, then the one-level and two-level sibling layouts). Everything lives under $TL_TMP.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/enterprise-e2e-helpers.sh"
tl_init

LIB="$TL_REPO_ROOT/scripts/lib/enterprise-e2e-fixture-root.sh"
BASE=(-u SB_TEST_ENTERPRISE_APP_ROOT -u SB_TEST_TODO_APP_ROOT)
resolve() { e2e_call "$LIB" "${BASE[@]}" "$@" -- enterprise_e2e_default_fixture_root "$SB"; }

# The outcome library is reached through links. readlink follows one level: when the directory it
# names has no fixture-root library (a chain of staged links), the one next to the link is used.
OA_REAL="$TL_TMP/oa-real/lib"; OA_LINK="$TL_TMP/oa-link/lib"  # ".../lib/<file>" lets coverage map the trace
mkdir -p "$OA_REAL" "$OA_LINK"
ln -s "$TL_REPO_ROOT/scripts/lib/enterprise-e2e-outcome-assessment.sh" "$OA_REAL/enterprise-e2e-outcome-assessment.sh"
ln -s "$LIB" "$OA_LINK/enterprise-e2e-fixture-root.sh"
ln -s "$OA_REAL/enterprise-e2e-outcome-assessment.sh" "$OA_LINK/enterprise-e2e-outcome-assessment.sh"
e2e_script "source '$OA_LINK/enterprise-e2e-outcome-assessment.sh'; declare -F enterprise_e2e_default_fixture_root" "${BASE[@]}"
assert_eq "outcome library via a link: the fixture-root library next to the link is sourced" "enterprise_e2e_default_fixture_root" "$TL_OUT"
assert_eq "outcome library via a link: sourcing succeeds" 0 "$TL_STATUS"
# A relative link (as in scripts/enterprise-e2e/lib/deterministic/) is resolved against the link's
# own directory, not the caller's: no fixture-root library sits next to this link, so only the
# resolved real directory can supply it.
OA_REL="$TL_TMP/oa-rel/lib"
mkdir -p "$OA_REL"
ln -s "$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$TL_REPO_ROOT/scripts/lib/enterprise-e2e-outcome-assessment.sh" "$OA_REL")" "$OA_REL/enterprise-e2e-outcome-assessment.sh"
e2e_script "cd '$TL_TMP'; source '$OA_REL/enterprise-e2e-outcome-assessment.sh'; declare -F enterprise_e2e_default_fixture_root" "${BASE[@]}"
assert_eq "outcome library via a relative link: the fixture-root library next to the real file is sourced" "enterprise_e2e_default_fixture_root" "$TL_OUT"
assert_eq "outcome library via a relative link: sourcing succeeds" 0 "$TL_STATUS"

# The harness loads the scorer through the shipped link scripts/enterprise-e2e/lib/deterministic/: its
# sibling libraries (planning-clarify-path.sh) and the repo root come from the real file's directory.
DET="$TL_REPO_ROOT/scripts/enterprise-e2e/lib/deterministic/outcome-assessment.sh"
CW="$TL_TMP/clarify-work"; mkdir -p "$CW/.planning"; printf 'locked\n' >"$CW/.planning/CLARIFY.md"
e2e_script "cd '$TL_TMP'; source '$DET'; enterprise_e2e_outcome_find_clarify_doc '$CW'" "${BASE[@]}"
assert_eq "scorer via the deterministic link: the clarify doc is found" "$CW/.planning/CLARIFY.md" "$TL_OUT"
assert_not_contains "scorer via the deterministic link: no failed source" "$TL_ERR" "No such file"
e2e_script "cd '$TL_TMP'; source '$DET'; unset SB_ROOT; enterprise_e2e_outcome_repo_root" "${BASE[@]}"
assert_eq "scorer via the deterministic link: repo root is the checkout" "$(cd "$TL_REPO_ROOT" && pwd)" "$TL_OUT"

# Layout A (current): <projects>/sb and <projects>/enterprise-grade-test-app
A="$TL_TMP/a"
mkdir -p "$A/sb" "$A/enterprise-grade-test-app"
# Layout B (legacy): <projects>/outer/silver-bullet/repo and <projects>/outer/enterprise-grade-test-app
B="$TL_TMP/b"
mkdir -p "$B/silver-bullet/repo" "$B/enterprise-grade-test-app"
# Both present: the one-level sibling wins
C="$TL_TMP/c"
mkdir -p "$C/x/sb" "$C/x/enterprise-grade-test-app" "$C/enterprise-grade-test-app"
# Neither present
D="$TL_TMP/d"
mkdir -p "$D/x/sb"

SB="$A/sb"
resolve
assert_eq "one-level sibling layout" "$A/enterprise-grade-test-app" "$TL_OUT"
SB="$B/silver-bullet/repo"
resolve
assert_eq "two-level sibling layout (legacy)" "$B/enterprise-grade-test-app" "$TL_OUT"
SB="$C/x/sb"
resolve
assert_eq "one-level sibling beats two-level" "$C/x/enterprise-grade-test-app" "$TL_OUT"
SB="$D/x/sb"
resolve
assert_eq "no clone: first candidate (one-level) for error messages" "$D/x/enterprise-grade-test-app" "$TL_OUT"
assert_eq "no clone: still exits 0" 0 "$TL_STATUS"

SB="$A/sb"
resolve SB_TEST_ENTERPRISE_APP_ROOT=/explicit/app SB_TEST_TODO_APP_ROOT=/legacy/app
assert_eq "SB_TEST_ENTERPRISE_APP_ROOT wins" "/explicit/app" "$TL_OUT"
resolve SB_TEST_TODO_APP_ROOT=/legacy/app
assert_eq "legacy SB_TEST_TODO_APP_ROOT is second" "/legacy/app" "$TL_OUT"
resolve SB_TEST_ENTERPRISE_APP_ROOT= SB_TEST_TODO_APP_ROOT=/legacy/app
assert_eq "empty primary env falls through to legacy" "/legacy/app" "$TL_OUT"

e2e_script "source '$LIB'; SB_ROOT='$A/sb' enterprise_e2e_default_fixture_root" "${BASE[@]}"
assert_eq "defaults the SB root argument from SB_ROOT" "$A/enterprise-grade-test-app" "$TL_OUT"
e2e_script "source '$LIB'; unset SB_ROOT; enterprise_e2e_default_fixture_root ''" "${BASE[@]}"
assert_eq "empty SB root and no env: fails" 1 "$TL_STATUS"
assert_eq "empty SB root and no env: prints nothing (no //enterprise-grade-test-app)" "" "$TL_OUT"
e2e_script "source '$LIB'; unset SB_ROOT; enterprise_e2e_default_fixture_root ''" "${BASE[@]}" SB_TEST_ENTERPRISE_APP_ROOT=/explicit/app
assert_eq "empty SB root with an explicit env root still resolves" "/explicit/app" "$TL_OUT"

# --- evidence changed since the baseline ------------------------------------
# Fresh fixture: evidence paths that already exist at the baseline (ui/src/App.jsx, docs/WORKFLOW_E2E_MATRIX.md)
# only count once they differ from the baseline; paths absent at the baseline count as new.
EV="$TL_TMP/ev-app"
e2e_git_app "$EV"
mkdir -p "$EV/ui/src" "$EV/docs" "$EV/dir"
echo base >"$EV/ui/src/App.jsx"
echo base >"$EV/docs/WORKFLOW_E2E_MATRIX.md"
echo base >"$EV/dir/a.txt"
git -C "$EV" add -A
git -C "$EV" commit -q -m "fixture baseline"
EV_BASE="$(git -C "$EV" rev-parse HEAD)"
changed() { e2e_call "$LIB" "${BASE[@]}" -- enterprise_e2e_evidence_changed_since_baseline "$EV" "$@"; }
changed ui/src/App.jsx "$EV_BASE"
assert_eq "evidence at baseline and unchanged does not count" 1 "$TL_STATUS"
e2e_call "$LIB" "${BASE[@]}" -- enterprise_e2e_evidence_changed_since_baseline "" ui/src/App.jsx "$EV_BASE"
assert_eq "no work dir: cannot judge, fails closed" 1 "$TL_STATUS"
changed "" "$EV_BASE"
assert_eq "no evidence path: cannot judge, fails closed" 1 "$TL_STATUS"
for p in ./ / .//; do
  changed "$p" "$EV_BASE"
  assert_eq "evidence path '$p' collapses to nothing: cannot judge, fails closed" 1 "$TL_STATUS"
done
changed dir "$EV_BASE"
assert_eq "directory evidence at baseline and unchanged does not count" 1 "$TL_STATUS"
e2e_script "source '$LIB'; unset SB_E2E_TEST_APP_BASELINE_SHA; enterprise_e2e_evidence_changed_since_baseline '$EV' ui/src/App.jsx ''" "${BASE[@]}"
assert_eq "no baseline anywhere: the default baseline is not in this repo, tracked evidence fails closed" 1 "$TL_STATUS"
e2e_script "source '$LIB'; enterprise_e2e_fixture_default_baseline_sha() { echo '$EV_BASE'; }; unset SB_E2E_TEST_APP_BASELINE_SHA; enterprise_e2e_evidence_changed_since_baseline '$EV' ui/src/App.jsx" "${BASE[@]}"
assert_eq "no arg or env baseline: falls back to the default baseline (unchanged evidence does not count)" 1 "$TL_STATUS"
e2e_script "source '$LIB'; unset SB_E2E_TEST_APP_BASELINE_SHA; enterprise_e2e_fixture_default_baseline_sha" "${BASE[@]}"
assert_eq "default baseline is the fresh fixture commit" "c1b59ba0a706324cc55642348cfe3e99abbf2d68" "$TL_OUT"
changed ui/src/App.jsx deadbeefdeadbeef
assert_eq "unresolvable baseline: tracked evidence fails closed" 1 "$TL_STATUS"
echo untracked >"$EV/docs/untracked-evidence.md"
changed docs/untracked-evidence.md deadbeefdeadbeef
assert_eq "unresolvable baseline: untracked evidence fails closed too" 1 "$TL_STATUS"
assert_contains "unresolvable baseline: stderr names the untracked evidence" "$TL_ERR" "docs/untracked-evidence.md"
rm -f "$EV/docs/untracked-evidence.md"
e2e_script "source '$LIB'; enterprise_e2e_evidence_changed_since_baseline '$TL_TMP/plain' x '$EV_BASE'" "${BASE[@]}"
assert_eq "non-git work dir: cannot judge, fails closed" 1 "$TL_STATUS"
assert_contains "non-git work dir: stderr says why" "$TL_ERR" "not a git work tree"
echo changed >>"$EV/ui/src/App.jsx"
changed ui/src/App.jsx "$EV_BASE"
assert_eq "uncommitted edit is not a change since the baseline commit range" 1 "$TL_STATUS"
git -C "$EV" commit -q -am "row 5: ui change"
changed ui/src/App.jsx "$EV_BASE"
assert_eq "committed edit counts" 0 "$TL_STATUS"
changed docs/WORKFLOW_E2E_MATRIX.md "$EV_BASE"
assert_eq "other unchanged evidence still does not count" 1 "$TL_STATUS"
mkdir -p "$EV/docs/new"
echo new >"$EV/docs/new/x.md"
git -C "$EV" add -A
git -C "$EV" commit -q -m "add"
changed docs/new/x.md "$EV_BASE"
assert_eq "evidence newly added since the baseline counts" 0 "$TL_STATUS"
changed dir/a.txt "$EV_BASE"
assert_eq "other path at baseline still unchanged" 1 "$TL_STATUS"
e2e_script "source '$LIB'; SB_E2E_TEST_APP_BASELINE_SHA='$EV_BASE' enterprise_e2e_evidence_changed_since_baseline '$EV' docs/WORKFLOW_E2E_MATRIX.md" "${BASE[@]}"
assert_eq "baseline defaults from SB_E2E_TEST_APP_BASELINE_SHA" 1 "$TL_STATUS"

# the default baseline resolves (env unset): committed new evidence counts, unchanged evidence does not
DEFAULT_RESOLVES="source '$LIB'; enterprise_e2e_fixture_default_baseline_sha() { echo '$EV_BASE'; }; unset SB_E2E_TEST_APP_BASELINE_SHA;"
e2e_script "$DEFAULT_RESOLVES enterprise_e2e_evidence_changed_since_baseline '$EV' ui/src/App.jsx" "${BASE[@]}"
assert_eq "default baseline resolves: committed change to baseline evidence counts" 0 "$TL_STATUS"
e2e_script "$DEFAULT_RESOLVES enterprise_e2e_evidence_changed_since_baseline '$EV' docs/new/x.md" "${BASE[@]}"
assert_eq "default baseline resolves: evidence added since the baseline counts" 0 "$TL_STATUS"
e2e_script "$DEFAULT_RESOLVES enterprise_e2e_evidence_changed_since_baseline '$EV' docs/WORKFLOW_E2E_MATRIX.md" "${BASE[@]}"
assert_eq "default baseline resolves: unchanged baseline evidence does not count" 1 "$TL_STATUS"

# non-canonical spellings of the same path judge like the canonical one
changed ./ui/src/App.jsx "$EV_BASE"
assert_eq "path ./ui/src/App.jsx: committed change counts" 0 "$TL_STATUS"
changed ./docs/WORKFLOW_E2E_MATRIX.md "$EV_BASE"
assert_eq "path ./docs/...: unchanged baseline evidence does not count" 1 "$TL_STATUS"
changed docs//WORKFLOW_E2E_MATRIX.md "$EV_BASE"
assert_eq "path docs//...: unchanged baseline evidence does not count" 1 "$TL_STATUS"
changed docs/./WORKFLOW_E2E_MATRIX.md "$EV_BASE"
assert_eq "path docs/./...: unchanged baseline evidence does not count" 1 "$TL_STATUS"
changed dir/ "$EV_BASE"
assert_eq "path dir/ (trailing slash): unchanged directory evidence does not count" 1 "$TL_STATUS"

# an unresolvable baseline is explained on stderr and stays fail-closed
changed ui/src/App.jsx deadbeefdeadbeef
assert_eq "unresolvable baseline stays fail-closed" 1 "$TL_STATUS"
assert_contains "unresolvable baseline: stderr names the baseline" "$TL_ERR" "deadbeefdeadbeef"
assert_contains "unresolvable baseline: stderr says a full clone is needed" "$TL_ERR" "full clone"
assert_not_contains "complete repository: no shallow hint" "$TL_ERR" "shallow"
SH="$TL_TMP/ev-depth1"
git clone -q --depth 1 "file://$EV" "$SH"
e2e_script "source '$LIB'; enterprise_e2e_evidence_changed_since_baseline '$SH' docs/new/x.md '$EV_BASE'" "${BASE[@]}"
assert_eq "shallow clone missing the baseline: committed evidence fails closed" 1 "$TL_STATUS"
assert_contains "shallow clone: stderr names the baseline" "$TL_ERR" "$EV_BASE"
assert_contains "shallow clone: stderr says it is shallow" "$TL_ERR" "shallow"
assert_contains "shallow clone: stderr says a full clone is needed" "$TL_ERR" "full clone"
echo untracked >"$SH/untracked.md"
e2e_script "source '$LIB'; enterprise_e2e_evidence_changed_since_baseline '$SH' untracked.md '$EV_BASE'" "${BASE[@]}"
assert_eq "shallow clone missing the baseline: untracked evidence fails closed too" 1 "$TL_STATUS"

# HEAD must descend from the baseline: evidence on a branch cut from elsewhere is judged against
# the wrong tree, so it fails closed even when it differs from the baseline
SIDE="$TL_TMP/ev-side"
e2e_git_app "$SIDE"
mkdir -p "$SIDE/ui/src"
echo base >"$SIDE/ui/src/App.jsx"
git -C "$SIDE" add -A
git -C "$SIDE" commit -q -m "baseline"
SIDE_BASE="$(git -C "$SIDE" rev-parse HEAD)"
git -C "$SIDE" checkout -q --orphan unrelated
echo other >"$SIDE/ui/src/App.jsx"
echo new >"$SIDE/ui/src/New.jsx"
git -C "$SIDE" add -A
git -C "$SIDE" commit -q -m "unrelated history"
for p in ui/src/App.jsx ui/src/New.jsx; do
  e2e_script "source '$LIB'; enterprise_e2e_evidence_changed_since_baseline '$SIDE' '$p' '$SIDE_BASE'" "${BASE[@]}"
  assert_eq "HEAD not descended from the baseline: $p fails closed" 1 "$TL_STATUS"
  assert_contains "HEAD not descended from the baseline: stderr says so ($p)" "$TL_ERR" "does not descend from baseline"
done
git -C "$SIDE" checkout -q -b descended "$SIDE_BASE"
echo changed >"$SIDE/ui/src/App.jsx"
git -C "$SIDE" commit -q -am "row work"
e2e_script "source '$LIB'; enterprise_e2e_evidence_changed_since_baseline '$SIDE' ui/src/App.jsx '$SIDE_BASE'" "${BASE[@]}"
assert_eq "HEAD descended from the baseline: a committed change counts" 0 "$TL_STATUS"

tl_results
