#!/usr/bin/env bash
# Tests for hooks/lib/rtk-compat.sh: Silver Bullet no longer installs or wires RTK (removed in
# 0.55.0), so its harness and install scripts always run with RTK's documented bypass. Sourcing the
# library exports SILVER_BULLET=1 and RTK_DISABLED=1 whatever the project config, the old
# SB_RTK_COMPAT_MODE switch, or an RTK opt-in left in .silver-bullet.json.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib.sh"
tl_init claude

COMPAT_LIB="$TL_REPO_ROOT/hooks/lib/rtk-compat.sh"

# Hermetic RTK stand-in: rewrites a command unless RTK_DISABLED=1 is set or prefixed.
tl_stub rtk 'if [[ "${1:-}" == hook ]]; then
  input="$(cat)"
  if [[ "${RTK_DISABLED:-}" == 1 || "$input" == *"RTK_DISABLED=1"* ]]; then printf "{}"; exit 0; fi
  printf "%s" "{\"updatedInput\":{\"command\":\"rtk git status\"}}"; exit 0
fi
[[ "${1:-}" == git ]] && exec git "${@:2}"
exit 1'

# compat_env [VAR=val...]: source the library in a clean shell and print the two exports
compat_env() {
  env -u SILVER_BULLET -u RTK_DISABLED -u SB_RTK_COMPAT_MODE "$@" \
    bash -c 'source "$1"; printf "%s|%s" "${SILVER_BULLET:-unset}" "${RTK_DISABLED:-unset}"' _ "$COMPAT_LIB"
}

P="$TL_TMP/proj"; mkdir -p "$P"; touch "$P/silver-bullet.md"
assert_eq "no project: both exported" "1|1" "$(compat_env)"
printf '{"recommended_tools":{"rtk":{"enabled_by_user":false}}}\n' >"$P/.silver-bullet.json"
assert_eq "RTK declined in the project: both exported" "1|1" "$(compat_env SILVER_BULLET_PROJECT_ROOT="$P")"
printf '{"recommended_tools":{"rtk":{"enabled_by_user":true,"enforcement_suspended":false}}}\n' >"$P/.silver-bullet.json"
assert_eq "a leftover RTK opt-in no longer lifts the bypass" "1|1" "$(compat_env SILVER_BULLET_PROJECT_ROOT="$P")"
assert_eq "the old verbatim switch changes nothing" "1|1" "$(compat_env SB_RTK_COMPAT_MODE=verbatim)"
assert_eq "the old opted-in switch changes nothing" "1|1" "$(compat_env SB_RTK_COMPAT_MODE=opted-in)"
assert_eq "an outer RTK_DISABLED=0 is overridden" "1|1" "$(compat_env RTK_DISABLED=0)"

# The library defines no functions any more (sb_rtk_compat_verbatim went with the RTK support).
assert_eq "no helper functions" "" "$(env -i PATH="$PATH" bash -c 'source "$1"; declare -F' _ "$COMPAT_LIB")"

# What the bypass buys: with the library sourced, RTK neither rewrites nor filters git.
out="$(bash -c 'source "$1"; printf "%s" "{\"tool_input\":{\"command\":\"git status\"}}" | rtk hook claude' _ "$COMPAT_LIB")"
assert_eq "the RTK hook does not rewrite under the bypass" "{}" "$out"
out="$(env -u RTK_DISABLED bash -c 'printf "%s" "{\"tool_input\":{\"command\":\"git status\"}}" | rtk hook claude')"
assert_contains "without the bypass the stand-in rewrites (control)" "$out" "rtk git status"
G="$TL_TMP/repo"; git init -q "$G"
tl_run bash -c 'source "$1"; cd "$2" && rtk git status --porcelain' _ "$COMPAT_LIB" "$G"
assert_eq "native git runs through the bypass" "0" "$TL_STATUS"

tl_results
