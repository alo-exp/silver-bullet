#!/usr/bin/env bash
# Self-tests for the coverage tooling (tests/coverage/sbcov.py + bash-env.sh).
# Each case traces a fixture under BASH_ENV and checks exactly which statements
# the analyzer reports as covered, so the coverage numbers can be trusted.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SBCOV="${REPO_ROOT}/tests/coverage/sbcov.py"
ENV_FILE="${REPO_ROOT}/tests/coverage/bash-env.sh"
FIX_REL="tests/coverage/fixtures"
PASS=0
FAIL=0

if ! python3 -c 'import coverage, tree_sitter, tree_sitter_bash' 2>/dev/null; then
  echo "SKIP: coverage tooling requirements missing (pip install -r tests/coverage/requirements.txt)"
  echo "Results: 0 passed, 0 failed"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }
check_eq() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

# trace <cov-dir> <cwd> <script> [args...]: run script with the coverage tracer.
trace() {
  local cov="$1" cwd="$2"
  shift 2
  mkdir -p "$cov/raw"
  (cd "$cwd" && SB_COV_DIR="$cov" BASH_ENV="$ENV_FILE" bash "$@" >/dev/null 2>&1) || true
  python3 "$SBCOV" collect --cov-dir "$cov" >/dev/null
}

# field <cov-dir> <repo-relative file> <python expression over d>
field() {
  python3 "$SBCOV" annotate --cov-dir "$1" --json "$2" |
    python3 -c "import json,sys; d=json.load(sys.stdin); print($3)"
}

missing_expr="' '.join(f\"{m['line']}:{m['word']}\" for m in d['missing_statements'])"

# 1. Calibration fixture: only the statements marked MISS are uncovered.
cov="$TMP/cal"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/calibration.sh" hit
check_eq "calibration: uncovered statements are exactly the MISS lines" \
  "17:echo 30:echo 49:echo 53:echo 72:echo" "$(field "$cov" "$FIX_REL/calibration.sh" "$missing_expr")"
check_eq "calibration: every trace hit is attributed" \
  "0" "$(field "$cov" "$FIX_REL/calibration.sh" "len(d['orphan_hits'])")"
check_eq "calibration: uncalled function reported" \
  "unused_fn" "$(field "$cov" "$FIX_REL/calibration.sh" "' '.join(f['name'] for f in d['missing_functions'])")"
check_eq "calibration: fixture parses cleanly" \
  "[]" "$(field "$cov" "$FIX_REL/calibration.sh" "d['parse_errors']")"
check_eq "sourced library: unused function and error return uncovered" \
  "5:return 9:echo" "$(field "$cov" "$FIX_REL/lib/helper.sh" "$missing_expr")"

# 2. Same-word fallback on one line is only covered when it actually runs.
cov="$TMP/fallback-ok"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/fallback.sh" true
check_eq "fallback: '|| value=' not credited when the first command succeeds" \
  "5:=" "$(field "$cov" "$FIX_REL/fallback.sh" "$missing_expr")"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/fallback.sh" false
check_eq "fallback: credited once a run takes the error path" \
  "" "$(field "$cov" "$FIX_REL/fallback.sh" "$missing_expr")"

# 2b. Same-word statements separated by callee trace lines, process substitution
#     bodies and a braced || group across a continuation line are all credited.
cov="$TMP/callee"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/callee.sh"
check_eq "callee: only the unreachable branch body is uncovered" \
  "15::" "$(field "$cov" "$FIX_REL/callee.sh" "$missing_expr")"

# 2c. Substitutions nested in loops, case arms and continuation lines: no
#     statement is listed twice and exclusive `&& echo true || echo false` arms
#     are told apart by their literal arguments.
cov="$TMP/nested"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/nested.sh"
check_eq "nested: every statement credited" \
  "" "$(field "$cov" "$FIX_REL/nested.sh" "$missing_expr")"
check_eq "nested: the loop body's substitution is one statement" \
  "1" "$(python3 "$SBCOV" analyze "${REPO_ROOT}/${FIX_REL}/nested.sh" | awk -F'\t' '$1 == "15-15" && $3 == "echo"' | wc -l | tr -d ' ')"

# 2d. Process substitutions inside a function are traced at an unrelated line;
#     they are matched to their substitution by function and words. The
#     `|| true` of the first one never ran, the second loop body and helper
#     never ran, skipped() never ran at all, and in gather() the three
#     substitutions with the same words run but their loop bodies do not.
cov="$TMP/procsub"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/procsub.sh"
check_eq "procsub: only statements that did not run are missing" \
  "11:true 13:= 16:: 21:local 22:read 23:: 24:emit 24:true 29:= 32:= 36::" "$(field "$cov" "$FIX_REL/procsub.sh" "$missing_expr")"

# 2g. A multi-assignment line before an if without else (classify.sh 175-176/250
#     shape): tree-sitter merges the assignments into the if line, inventing
#     then/fi command statements bash never traces. The false arm credits the
#     condition and the assignments, the if body stays missing while it never
#     runs, and no statement word is then/fi (guard: never credit unrun code).
cov="$TMP/if-false-arm"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/if-false-arm.sh" helper_unavailable
check_eq "if-false-arm: false condition credits condition, body stays missing" \
  "14::" "$(field "$cov" "$FIX_REL/if-false-arm.sh" "$missing_expr")"
check_eq "if-false-arm: no phantom then/fi statements are reported" \
  "0" "$(field "$cov" "$FIX_REL/if-false-arm.sh" "sum(1 for m in d['missing_statements'] if m['word'] in ('then', 'fi'))")"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/if-false-arm.sh" ok
check_eq "if-false-arm: taken condition credits the whole if" \
  "" "$(field "$cov" "$FIX_REL/if-false-arm.sh" "$missing_expr")"

# 2h. A && x=1 || x=2 with literal arms (classify.sh 195 shape): each run credits
#     the arm it took by its traced literal text; the arm that never ran and a
#     never-called function stay missing (guard: never credit unrun code).
cov="$TMP/and-or-arm"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/and-or-arm.sh" false
check_eq "and-or-arm: '|| x=false' arm credited when it runs" \
  "7:= 10::" "$(field "$cov" "$FIX_REL/and-or-arm.sh" "$missing_expr")"
cov="$TMP/and-or-arm-true"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/and-or-arm.sh" true
check_eq "and-or-arm: '||' arm stays missing when only the '&&' arm ran" \
  "7:= 10::" "$(field "$cov" "$FIX_REL/and-or-arm.sh" "$missing_expr")"
trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/and-or-arm.sh" false
check_eq "and-or-arm: both arms credited once each has run" \
  "10::" "$(field "$cov" "$FIX_REL/and-or-arm.sh" "$missing_expr")"
check_eq "and-or-arm: never-called function stays missing" \
  "never_ran" "$(field "$cov" "$FIX_REL/and-or-arm.sh" "' '.join(f['name'] for f in d['missing_functions'])")"

# 2e. bash reports the `|| true` after a multi-line program inside $(...) several
#     lines late, at another function's `true`; and a pipeline-stage printf and
#     its fallback printf run in different processes. Both are credited.
cov="$TMP/skew"
for args in "build 1" "build not-json" "clear" 'field {"x":1} ev' 'field {"hook_event_name":"PreToolUse"} ev' \
  'field {"x":1} tn' 'field {"tool_name":"Edit"} tn'; do
  read -r -a argv <<<"$args"
  trace "$cov" "$TMP" "${REPO_ROOT}/${FIX_REL}/skew.sh" "${argv[@]}"
done
check_eq "skew: every statement credited" \
  "" "$(field "$cov" "$FIX_REL/skew.sh" "$missing_expr")"

# 2f. Pipeline stages share the trace descriptor and bash flushes a long record in
#     several writes, so a stage's short record can land inside another stage's
#     long one (seen on main CI: `head` inside its pipeline's `printf` record).
#     The embedded record must still be counted.
cov="$TMP/interleave"
mkdir -p "$cov/raw"
(cd "$TMP" && SB_COV_DIR="$cov" BASH_ENV="$ENV_FILE" bash "${REPO_ROOT}/${FIX_REL}/interleave.sh" >/dev/null 2>&1) || true
spliced="$(python3 - "$cov/raw" "${REPO_ROOT}/${FIX_REL}/interleave.sh" <<'PY'
import pathlib, re, sys
raw, src = pathlib.Path(sys.argv[1]), sys.argv[2].encode()
head = re.compile(rb"^\++\x1f" + re.escape(src) + rb"\x1f6\x1f[^\n]*\x1fhead -c 10$")
printf = re.compile(rb"^\++\x1f" + re.escape(src) + rb"\x1f6\x1f[^\n]*\x1fprintf ")
for trace in raw.glob("*.trace"):
    lines = trace.read_bytes().split(b"\n")
    hi = [i for i, line in enumerate(lines) if head.match(line)]
    pi = [i for i, line in enumerate(lines) if printf.match(line)]
    if len(hi) == 1 and len(pi) == 1 and len(lines[pi[0]]) > 5000:
        record = lines.pop(hi[0])
        p = pi[0] - (1 if hi[0] < pi[0] else 0)
        lines[p] = lines[p][:4096] + record + b"\n" + lines[p][4096:]
        trace.write_bytes(b"\n".join(lines))
        print("spliced")
PY
)"
check_eq "interleave: the fixture trace holds the embedded record" "spliced" "$spliced"
python3 "$SBCOV" collect --cov-dir "$cov" >/dev/null
check_eq "interleave: a record written inside another record is still counted" \
  "" "$(field "$cov" "$FIX_REL/interleave.sh" "$missing_expr")"

# 3. Relative invocation from the repo root maps back to the source file.
cov="$TMP/relative"
trace "$cov" "$REPO_ROOT" "${FIX_REL}/fallback.sh" false
check_eq "relative BASH_SOURCE resolved against the starting directory" \
  "" "$(field "$cov" "$FIX_REL/fallback.sh" "$missing_expr")"

# 4. A staged copy outside the repo maps back by path suffix.
cov="$TMP/copy"
mkdir -p "$TMP/stage/${FIX_REL}"
cp "${REPO_ROOT}/${FIX_REL}/fallback.sh" "$TMP/stage/${FIX_REL}/fallback.sh"
trace "$cov" "$TMP" "$TMP/stage/${FIX_REL}/fallback.sh" false
check_eq "copy outside the repo attributed to the source file" \
  "" "$(field "$cov" "$FIX_REL/fallback.sh" "$missing_expr")"

# 4b. An edited copy (lines shifted) must not credit the source file.
cov="$TMP/edited"
mkdir -p "$TMP/edited-stage/${FIX_REL}"
{ printf '#!/usr/bin/env bash\n:\n:\n:\n'; tail -n +2 "${REPO_ROOT}/${FIX_REL}/fallback.sh"; } >"$TMP/edited-stage/${FIX_REL}/fallback.sh"
trace "$cov" "$TMP" "$TMP/edited-stage/${FIX_REL}/fallback.sh" false
check_eq "edited staged copy is ignored, not credited" \
  "0" "$(field "$cov" "$FIX_REL/fallback.sh" "d['statements_covered']")"

# 5. No tracing without SB_COV_DIR (tests outside coverage runs are unaffected).
# (env -u: inside a coverage run the runner exports SB_COV_DIR to every test.)
out="$(env -u SB_COV_DIR BASH_ENV="$ENV_FILE" bash -c 'printf "%s" "$-"')"
if [[ "$out" == *x* ]]; then fail "tracer stays off without SB_COV_DIR"; else pass "tracer stays off without SB_COV_DIR"; fi

# 6. The tracer must not change a script's stdout or stderr.
mkdir -p "$TMP/io/raw"
got="$(SB_COV_DIR="$TMP/io" BASH_ENV="$ENV_FILE" bash -c 'echo out; echo err >&2' 2>&1)"
check_eq "traced script output is unchanged" "out
err" "$got"
got="$(SB_COV_DIR="$TMP/io" BASH_ENV="$ENV_FILE" bash -c 'set -u; f() { echo in-f; }; f; echo top' 2>&1)"
check_eq "tracing a set -u script adds no errors" "in-f
top" "$got"

# 7. Python subprocesses are measured through the sitecustomize bootstrap.
cov="$TMP/py"
cat >"$TMP/py-test.sh" <<EOF
#!/usr/bin/env bash
python3 "${REPO_ROOT}/hooks/lib/tool-input/tool_command_string.py" '{"tool_input":{"command":"ls"}}' >/dev/null
EOF
bash "${REPO_ROOT}/tests/coverage/run-coverage.sh" --cov-dir "$cov" --no-report "$TMP/py-test.sh" >/dev/null 2>&1 || true
py_cov="$(python3 "$SBCOV" report --cov-dir "$cov" --only 'hooks/lib/tool-input/tool_command_string.py' 2>/dev/null |
  awk '/^Python +files/ {print $5}')"
if [[ -n "$py_cov" && "${py_cov%%/*}" -gt 0 ]]; then
  pass "python subprocess coverage recorded ($py_cov statements)"
else
  fail "python subprocess coverage recorded (got '$py_cov')"
fi

# 8. --fail-under turns a shortfall into a non-zero exit.
rc=0
python3 "$SBCOV" report --cov-dir "$cov" --only 'hooks/lib/tool-input/tool_command_string.py' --fail-under 100 >/dev/null 2>&1 || rc=$?
check_eq "report --fail-under exits 2 when coverage is short" "2" "$rc"

# 9. JS/TS LCOV from Node's test runner is merged per line/function/branch.
# The records name a real in-scope file: the report only counts files that exist in scope.
cov="$TMP/js"
mkdir -p "$cov/js"
printf 'SF:scripts/minimax-openai-proxy.mjs\nFN:2,setIconState\nFNDA:1,setIconState\nDA:2,1\nDA:3,0\nBRDA:5,0,0,1\nBRDA:5,0,1,-\nend_of_record\n' >"$cov/js/a.info"
printf 'SF:%s/scripts/minimax-openai-proxy.mjs\nFN:2,setIconState\nFNDA:0,setIconState\nDA:2,0\nDA:3,4\nBRDA:5,0,0,0\nBRDA:5,0,1,-\nend_of_record\n' "$REPO_ROOT" >"$cov/js/b.info"
js_line="$(python3 "$SBCOV" report --cov-dir "$cov" --only 'scripts/minimax-openai-proxy.mjs' | grep '^JS/TS ')"
check_eq "lcov merged across runs (lines, functions, branches)" \
  "JS/TS      files 1: lines 2/2 (100.00%), functions 1/1 (100.00%), branches 1/2 (50.00%)" "$js_line"

# 10. An in-scope Python file the analyzer cannot parse is a failure, never 0/0 (100%).
mkdir -p "$TMP/pyscope"
printf 'def f(:\n    pass\n' >"$TMP/pyscope/bad.py"
printf 'def g():\n    return 1\n' >"$TMP/pyscope/good.py"
cov="$TMP/parse-fail"
mkdir -p "$cov"
probe() {
  python3 - "$SBCOV" "$cov" "$TMP/pyscope/$1" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("sbcov", sys.argv[1])
m = importlib.util.module_from_spec(spec)
sys.modules["sbcov"] = m
spec.loader.exec_module(m)
from pathlib import Path
rel = sys.argv[3]
m.load_scope = lambda: ({}, {"bash": [], "python": [rel], "javascript": []})
m.load_known_limits = lambda *a: ([], [])
sys.exit(m.report(Path(sys.argv[2]), None, False, None))
PY
}
rc=0
probe bad.py >"$TMP/parse-fail.out" 2>"$TMP/parse-fail.err" || rc=$?
check_eq "report exits 4 when an in-scope Python file cannot be parsed" "4" "$rc"
if grep -q 'could not be parsed' "$TMP/parse-fail.out" && grep -q 'bad.py: cannot be analysed' "$TMP/parse-fail.err"; then
  pass "the unparseable file is named in the report"
else
  fail "the unparseable file is named in the report"
fi
check_eq "the unparseable file counts as an uncovered statement" "0/1" \
  "$(jq -r '.python | to_entries[0].value | "\(.statements_covered)/\(.statements)"' "$cov/coverage-summary.json")"
check_eq "the summary records the parse error" "1" \
  "$(jq -r '.summary.python_parse_errors | length' "$cov/coverage-summary.json")"
rc=0
probe good.py >/dev/null 2>&1 || rc=$?
check_eq "a parseable file that no test ran still reports normally (uncovered statements, no parse error)" "0" "$rc"
check_eq "and counts its statements" "0/2" \
  "$(jq -r '.python | to_entries[0].value | "\(.statements_covered)/\(.statements)"' "$cov/coverage-summary.json")"

echo
echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
