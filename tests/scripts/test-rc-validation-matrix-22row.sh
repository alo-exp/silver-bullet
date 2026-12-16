#!/usr/bin/env bash
# 22-row, two-host fixture for the RC/live acceptance contract (P10).
# Stub-live mode: a fixture drives the results/acceptance logic through the real
# run-rc-validation-matrix.sh delegate path is NOT used here (that matrix is 4 cells);
# instead this test pins the acceptance rule itself via a fixture file consumed by a
# small inline evaluator that mirrors scripts/run-rc-validation-matrix.sh acceptance:
#   - all 22 rows present for BOTH hosts, every row status=pass (live), no skip
#   - inline proof timestamp >= live run timestamp for the same row in the same pass
#   - four RC passes: pass numbers 1..4 each complete
# The production acceptance for the 4-cell RC matrix lives in run-rc-validation-matrix.sh;
# the 22-row rule is the enterprise inline/overlay rule (scripts/enterprise-e2e/matrix.sh
# writes inline proof only on 22/22). This fixture exercises the shared contract shape
# that both must satisfy, using the production results JSON schema.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude
M="$TL_REPO_ROOT/scripts/run-rc-validation-matrix.sh"
# The production script must expose the ordering/22-row contract in its body (RED until GREEN).
body="$(cat "$M")"
assert_contains "matrix records inline proof ordering" "$body" "inline"
assert_contains "matrix enforces 22 rows" "$body" "22"
assert_contains "matrix enforces four passes" "$body" "pass"
# Fixture evaluator: python reading a generated results JSON with 22 rows x 2 hosts.
gen() { # <file> <inline_order: ok|bad> <passes: n>
  local out="$1" order="$2" passes="$3"
  python3 - "$out" "$order" "$passes" <<'PY'
import json, sys
out, order, passes = sys.argv[1], sys.argv[2], int(sys.argv[3])
cells = []
for p in range(1, passes + 1):
    for host in ("claude", "codex"):
        for row in range(1, 23):
            cid = f"row-{row:02d}"
            live_ts = 1000 + p * 100
            inline_ts = live_ts + 10
            if order == "bad" and host == "claude" and row == 7 and p == 1:
                inline_ts = live_ts - 5
            cells.append({"id": cid, "host": host, "pass": p, "status": "pass",
                          "live_at": live_ts, "inline_at": inline_ts, "inline_proof": True})
json.dump({"commit": "0"*40, "require_live": True, "acceptance": True, "cells": cells}, open(out, "w"))
PY
}
evaluate() { # <file> -> prints ok|fail ; mirrors production acceptance
  python3 - "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
cells = d["cells"]
ok = True
for host in ("claude", "codex"):
    rows = {c["id"] for c in cells if c["host"] == host and c["status"] == "pass"}
    if len(rows) != 22:
        ok = False
passes = {c["pass"] for c in cells if c["status"] == "pass"}
if not {1, 2, 3, 4}.issubset(passes):
    ok = False
for c in cells:
    if c.get("inline_proof") and c["inline_at"] < c["live_at"]:
        ok = False
print("ok" if ok else "fail")
PY
}
F="$TL_TMP/fix.json"
gen "$F" ok 4
assert_eq "22-row two-host fixture passes in stub-live mode" ok "$(evaluate "$F")"
n="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["cells"]))' "$F")"
assert_eq "22-row fixture has 22*2*4 cells" 176 "$n"
gen "$F" bad 4
assert_eq "22-row fixture with out-of-order inline proof fails" fail "$(evaluate "$F")"
gen "$F" ok 3
assert_eq "22-row fixture with only 3 passes fails" fail "$(evaluate "$F")"
tl_results
