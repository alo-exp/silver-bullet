#!/usr/bin/env bash
# scripts/pre-release-gate.sh in a temp tree whose stage scripts are stubs that log their name.
# The full suite is a trap stub (exit 99 + log): any local launch fails this test.
set -euo pipefail
# shellcheck source=../lib/testlib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

T="$TL_TMP/tree"
mkdir -p "$T/scripts/lib" "$T/tests/scripts" "$T/hooks/lib"
cp "$TL_REPO_ROOT/scripts/pre-release-gate.sh" "$T/scripts/"
if [[ -f "$TL_REPO_ROOT/scripts/check-release-github-ci.sh" ]]; then
  cp "$TL_REPO_ROOT/scripts/check-release-github-ci.sh" "$T/scripts/"
fi
cp "$TL_REPO_ROOT/scripts/lib/release-bypass-audit.sh" "$T/scripts/lib/"
cp -a "$TL_REPO_ROOT/hooks/lib/." "$T/hooks/lib/"
LOG="$TL_TMP/stages.log"; FULLLOG="$TL_TMP/fullsuite.log"
mk_stub() { # path label
  cat >"$1" <<EOS
#!/usr/bin/env bash
echo "$2" >>"$LOG"
[[ "\${FAIL_STAGE:-}" == "$2" ]] && exit 1
exit 0
EOS
  chmod +x "$1"
}
mk_stub "$T/tests/scripts/test-site-content-freshness.sh" content
mk_stub "$T/tests/scripts/test-site-doc-freshness.sh" doc
mk_stub "$T/scripts/run-rc-validation-matrix.sh" rcmatrix
cat >"$T/tests/run-all-tests.sh" <<EOS
#!/usr/bin/env bash
echo "fullsuite" >>"$LOG"
echo "fullsuite launched" >>"$FULLLOG"
exit 99
EOS
chmod +x "$T/tests/run-all-tests.sh"
# fake make on PATH: the gate must never shell out to it either
cat >"$TL_BIN/make" <<EOS
#!/usr/bin/env bash
echo "make launched: \$*" >>"$FULLLOG"
exit 99
EOS
chmod +x "$TL_BIN/make"
export GH_STUB_LOG="$TL_TMP/gh.calls" GH_FX="$TL_TMP/fx"
mkdir -p "$GH_FX"
cat >"$TL_BIN/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"${GH_STUB_LOG:?}"
endpoint=""
for a in "$@"; do case "$a" in api) ;; -*) ;; *) endpoint="$a" ;; esac; done
case "$endpoint" in
  *actions/runs\?head_sha=*) cat "$GH_FX/runs.json" ;;
  *actions/runs/*/jobs*)
    id="${endpoint#*actions/runs/}"; id="${id%%/*}"
    cat "$GH_FX/jobs-$id.json" ;;
  *) echo "stub gh: unhandled endpoint: $endpoint" >&2; exit 1 ;;
esac
EOF
chmod +x "$TL_BIN/gh"
git -C "$T" init -q -b main
git -C "$T" config user.email "test@example.com"
git -C "$T" config user.name "Test"
git -C "$T" config commit.gpgsign false
git -C "$T" add -A
git -C "$T" commit -q -m fixture
M="$(git -C "$T" rev-parse HEAD)"
mk_run() { # id path status conclusion sha created updated
  jq -cn --argjson id "$1" --arg p "$2" --arg st "$3" --arg cc "$4" --arg sha "$5" --arg ca "$6" --arg ua "$7" \
    '{id:$id, name:"CI", path:$p, event:"push", status:$st,
      conclusion:(if $cc=="" then null else $cc end), head_branch:"main", head_sha:$sha,
      created_at:$ca, updated_at:$ua, run_attempt:1,
      html_url:("https://github.com/o/r/actions/runs/"+($id|tostring)),
      repository:{full_name:"o/r"}}'
}
green_jobs() {
  jq -n '{total_count:5, jobs:[{name:"validate",status:"completed",conclusion:"success"},{name:"test (claude)",status:"completed",conclusion:"success"},{name:"test (codex)",status:"completed",conclusion:"success"},{name:"test-macos",status:"completed",conclusion:"success"},{name:"coverage",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-101.json"
  jq -n '{total_count:1, jobs:[{name:"gitleaks",status:"completed",conclusion:"success"}]}' >"$GH_FX/jobs-102.json"
}
serve_green() {
  jq -n --argjson runs "[$(mk_run 101 .github/workflows/ci.yml completed success "$M" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M" 2026-05-07T00:00:02Z 2026-05-07T00:00:02Z)]" \
    '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
  green_jobs
}
G="$T/scripts/pre-release-gate.sh"
run() { : >"$LOG"; : >"$FULLLOG"; tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main "$@" bash "$G"; }
stages() { awk '{printf "%s%s", (NR>1?" ":""), $1}' "$LOG"; }

# bypass
run SB_SKIP_PRE_RELEASE_GATE=1
assert_eq "bypass exits 0" 0 "$TL_STATUS"
assert_contains "bypass notice" "$TL_ERR" "SB_SKIP_PRE_RELEASE_GATE=1 — pre-release gate skipped"
assert_contains "R13-20: the bypass is announced as an audit line" "$TL_ERR" "AUDIT: release gate bypass SB_SKIP_PRE_RELEASE_GATE=1"
assert_contains "R13-20: the bypass is logged" "$(cat "$SB_RUNTIME_STATE_DIR/release-bypass-log.jsonl")" '"switch":"SB_SKIP_PRE_RELEASE_GATE"'
assert_eq "bypass runs nothing" "" "$(cat "$LOG")"
assert_eq "bypass launches no suite" "" "$(cat "$FULLLOG")"

# all green
serve_green
run
assert_eq "all stages pass" 0 "$TL_STATUS"
assert_eq "stage order" "content doc rcmatrix" "$(stages)"
assert_contains "banner" "$TL_OUT" "PRE-RELEASE GATE — CI green + site freshness required"
assert_contains "site ok" "$TL_OUT" "✓ Site freshness tests passed."
assert_not_contains "no five-tool stage (it was Cursor-only)" "$TL_OUT" "Five-tool"
assert_contains "github ci ok" "$TL_OUT" "GitHub CI for $M is green"
assert_contains "matrix ok" "$TL_OUT" "✓ RC validation matrix passed."
assert_eq "full suite never launched" "" "$(cat "$FULLLOG")"

# each stage failing stops the gate with its own message
chk_fail() { # stage message stages-run
  run FAIL_STAGE="$1"
  assert_eq "$1 failure -> exit 1" 1 "$TL_STATUS"
  assert_contains "$1 failure message" "$TL_ERR" "$2"
  assert_eq "$1 failure stops later stages" "$3" "$(stages)"
}
chk_fail content "site content freshness test failed" "content"
chk_fail doc "site doc freshness test failed" "content doc"
chk_fail rcmatrix "RC validation matrix failed" "content doc rcmatrix"
assert_contains "rc matrix bypass hint" "$TL_ERR" "bypass: SB_SKIP_RC_MATRIX=1"

# github CI red stops the gate before the RC matrix, with the run named
jq -n --argjson runs "[$(mk_run 101 .github/workflows/ci.yml completed failure "$M" 2026-05-07T00:00:01Z 2026-05-07T00:00:01Z), $(mk_run 102 .github/workflows/secret-scan.yml completed success "$M" 2026-05-07T00:00:02Z 2026-05-07T00:00:02Z)]" \
  '{total_count:($runs|length), workflow_runs:$runs}' >"$GH_FX/runs.json"
: >"$LOG"; : >"$FULLLOG"
tl_run env GITHUB_REPOSITORY=o/r RELEASE_CI_BRANCH=main bash "$G"
assert_eq "github red -> exit 1" 1 "$TL_STATUS"
assert_contains "github red message" "$TL_ERR" "GitHub CI is not green for $M"
assert_eq "github red stops the rc matrix" "content doc" "$(stages)"
assert_eq "github red launches no suite" "" "$(cat "$FULLLOG")"

tl_results
