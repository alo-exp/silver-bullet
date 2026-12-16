#!/usr/bin/env bash
# 22-row, two-host, four-pass acceptance (P10): drives the PRODUCTION collector
# in scripts/run-rc-validation-matrix.sh (--collect-results) with fixture
# results files collected over four passes. The collector accepts only when:
#   - every host (claude, codex) has all 22 rows with status=pass in passes 1-4
#   - inline proof timestamp >= live timestamp for the same host+row+pass
#     (a wrong order loses that cell's inline proof and fails acceptance)
#   - every collected file names the same exact commit M and status=pass
# Fixtures are generated here; the pass/fail decision is production code.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
M="$TL_REPO_ROOT/scripts/run-rc-validation-matrix.sh"

gen() { # <dir> <inline_order: ok|bad> <passes: n> <commit>
  local dir="$1" order="$2" passes="$3" commit="$4"
  rm -f "$dir"/pass-*.json
  mkdir -p "$dir"
  python3 - "$dir" "$order" "$passes" "$commit" <<'PY'
import json, os, sys
out_dir, order, passes, commit = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
for p in range(1, passes + 1):
    cells = []
    for host in ("claude", "codex"):
        for row in range(1, 23):
            live_ts = 1000 + p * 100
            inline_ts = live_ts + 10
            if order == "bad" and host == "claude" and row == 7 and p == 1:
                inline_ts = live_ts - 5
            cells.append({"id": f"row-{row:02d}", "host": host, "pass": p,
                          "status": "pass", "live_at": live_ts,
                          "inline_at": inline_ts, "inline": "ok" if inline_ts >= live_ts else "out-of-order",
                          "log_excerpt": "RC_SMOKE_OK"})
    doc = {"commit": commit, "require_live": True, "acceptance": True,
           "pass": p, "cells": cells}
    with open(os.path.join(out_dir, f"pass-{p}.json"), "w") as fh:
        json.dump(doc, fh)
PY
}
collect() { # <dir> <commit> ; production exit status in TL_STATUS
  tl_run bash "$M" --collect-results "$1" --sha "$2" --results "$1/collected.json"
}

SHA="$(git -C "$TL_REPO_ROOT" rev-parse HEAD 2>/dev/null || echo 0000000000000000000000000000000000000000)"
D="$TL_TMP/rc22"
gen "$D" ok 4 "$SHA"
collect "$D" "$SHA"
assert_eq "22-row two-host four-pass fixture passes" 0 "$TL_STATUS"
assert_contains "collector records acceptance" "$(cat "$D/collected.json" 2>/dev/null)" '"acceptance": true'
n="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["cells"]))' "$D/collected.json" 2>/dev/null || echo 0)"
assert_eq "collector keeps 22*2*4 cells" 176 "$n"

gen "$D" bad 4 "$SHA"
collect "$D" "$SHA"
assert_eq "22-row fixture with out-of-order inline proof fails" 1 "$TL_STATUS"
bad="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); c=[x for x in d["cells"] if x["id"]=="row-07" and x["host"]=="claude" and x["pass"]==1][0]; print(str(c["inline_proof"]).lower())' "$D/collected.json" 2>/dev/null || echo NA)"
assert_eq "out-of-order row loses its inline proof" false "$bad"

gen "$D" ok 3 "$SHA"
collect "$D" "$SHA"
assert_eq "22-row fixture with only 3 passes fails" 1 "$TL_STATUS"

gen "$D" ok 4 "1111111111111111111111111111111111111111"
collect "$D" "$SHA"
assert_eq "22-row fixture at a different commit fails" 1 "$TL_STATUS"
# a stale collected.json from an earlier failing run must not mask a later
# verdict: re-running the collector on a good fixture passes again.
gen "$D" ok 4 "$SHA"
collect "$D" "$SHA"
assert_eq "collector re-run on good fixture passes after failures" 0 "$TL_STATUS"
# Stale collected.json from an earlier failing run must be excluded as input
# by the collector itself (not just deleted by the fixture): plant a poison
# collected.json naming a different commit, then collect a good fixture
# WITHOUT deleting it; acceptance must still be true.
gen "$D" ok 4 "$SHA"
printf '{"commit":"2222222222222222222222222222222222222222","acceptance":false,"cells":[]}\n' > "$D/collected.json"
collect "$D" "$SHA"
assert_eq "collector excludes stale collected.json output" 0 "$TL_STATUS"
assert_contains "collector acceptance true despite stale output" "$(cat "$D/collected.json" 2>/dev/null)" '"acceptance": true'
assert_contains "collector commit is fixture commit despite stale output" "$(cat "$D/collected.json" 2>/dev/null)" "$SHA"

tl_results
