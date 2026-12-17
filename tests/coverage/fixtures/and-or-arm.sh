#!/usr/bin/env bash
# A && x=1 || x=2 with literal assignment arms (classify.sh line 195 shape):
# the arm that runs is traced as its literal text (ca_release_ok=false), so it
# must credit its own statement, not the first same-name assignment on the line.
set -uo pipefail
rd_ok="${1:-false}"
[[ "$rd_ok" == "true" ]] && ca_release_ok=true || ca_release_ok=false
: "$ca_release_ok"
never_ran() {
  : never
}
