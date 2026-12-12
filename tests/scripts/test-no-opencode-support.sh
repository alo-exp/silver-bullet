#!/usr/bin/env bash
# Silver Bullet does not support OpenCode in any form (v0.55): no runtime detection, no agent
# delegation, no OpenCode-Go (OCG) multi-AI pool, no toolstack installer target, and no
# mention in the product. Historical records are exempt: .planning/, research/, .agentmemory/,
# graphify-out/ (regenerated, not hand-edited), CHANGELOG.md (released entries) and
# .gitleaks-baseline.json (fingerprints of past commits, whose messages cannot change).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SELF="tests/scripts/test-no-opencode-support.sh"
PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "  ok: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

echo "[no-opencode-support]"

# OpenCode itself, and the OpenCode-Go pool's short name as a whole word (ocg, ocg-pool, --ocg-pool).
PATTERN='opencode|(^|[^a-z0-9])ocg([^a-z0-9]|$)'

# exempt PATH: 0 when PATH is a historical record or this test.
exempt() {
  case "$1" in
    .planning/* | research/* | .agentmemory/* | graphify-out/* | CHANGELOG.md | .gitleaks-baseline.json | "$SELF") return 0 ;;
  esac
  return 1
}

# scan DIR: tracked files under DIR (a git checkout) whose content or path matches PATTERN.
scan() {
  local dir="$1" files content rc path
  files="$(git -C "$dir" ls-files)" || return 2
  [[ -n "$files" ]] || return 2
  while IFS= read -r path; do
    exempt "$path" || printf 'name: %s\n' "$path"
  done < <(printf '%s\n' "$files" | grep -iE "$PATTERN" || true)
  # git grep exits 1 when nothing matches; anything above 1 is a scanner failure.
  rc=0
  content="$(git -C "$dir" grep -l -I -i -E "$PATTERN" -- .)" || rc=$?
  (( rc <= 1 )) || return 2
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    exempt "$path" || printf 'content: %s\n' "$path"
  done <<<"$content"
}

# The scanner must find planted references, or an empty result means nothing.
canary="$(mktemp -d)"
trap 'rm -rf "$canary"' EXIT
git -C "$canary" init -q
mkdir -p "$canary/scripts" "$canary/.planning"
printf 'run OpenCode here\n' >"$canary/scripts/a.sh"
printf 'pool = "ocg-lite"\n' >"$canary/scripts/b.py"
printf 'clean\n' >"$canary/scripts/opencode-x.sh"
printf 'opencode history\n' >"$canary/.planning/old.md"
printf '{"Message": "OpenCode fix"}\n' >"$canary/.gitleaks-baseline.json"
printf 'rocgold is fine\n' >"$canary/scripts/c.sh"
git -C "$canary" add -A
canary_hits="$(scan "$canary" || true)"
if [[ "$canary_hits" == *"content: scripts/a.sh"* && "$canary_hits" == *"content: scripts/b.py"* \
  && "$canary_hits" == *"name: scripts/opencode-x.sh"* && "$canary_hits" != *".planning/old.md"* && "$canary_hits" != *".gitleaks-baseline.json"* \
  && "$canary_hits" != *"scripts/c.sh"* ]]; then
  pass "scanner finds planted references and skips exempt history"
else
  fail "scanner finds planted references and skips exempt history"
  printf '%s\n' "$canary_hits" | sed 's/^/    /'
fi

if hits="$(scan "$REPO_ROOT")"; then
  if [[ -z "$hits" ]]; then
    pass "no OpenCode reference or OpenCode-named file in the product"
  else
    count="$(printf '%s\n' "$hits" | wc -l | tr -d ' ')"
    fail "OpenCode references or OpenCode-named files remain ($count files)"
    printf '%s\n' "$hits" | head -60 | sed 's/^/    /'
  fi
else
  fail "could not list tracked files in $REPO_ROOT (git ls-files failed)"
fi

# Runtime detection: OpenCode's environment no longer selects a runtime, and an explicit
# SILVER_BULLET_RUNTIME=opencode is an unknown runtime (falls back to claude).
runtime_for() {   # runtime_for VAR=VALUE...: SB_RUNTIME_NAME and home root after sourcing runtime-paths.sh
  env -i HOME="$canary/home" PATH="$PATH" "$@" bash -c '
    source "$1/hooks/lib/runtime-paths.sh"
    printf "%s %s\n" "$SB_RUNTIME_NAME" "$SB_RUNTIME_HOME_ROOT"' _ "$REPO_ROOT"
}
mkdir -p "$canary/home"
for case_env in OPENCODE=1 OPENCODE_PID=4242 SILVER_BULLET_RUNTIME=opencode; do
  got="$(runtime_for "$case_env" || true)"
  if [[ "$got" == "claude $canary/home/.claude" ]]; then
    pass "$case_env resolves the claude runtime"
  else
    fail "$case_env resolves the claude runtime (got: $got)"
  fi
done

# Pi delegation is not pinned to a provider or model: PI_PROVIDER / PI_MODEL have no built-in
# default value anywhere in the shipped code (an empty default, ${PI_MODEL:-}, is fine).
pi_pins="$(git -C "$REPO_ROOT" grep -n -E 'PI_(PROVIDER|MODEL):-[^}]' -- scripts hooks skills || true)"
if [[ -z "$pi_pins" ]]; then
  pass "no built-in PI_PROVIDER / PI_MODEL default"
else
  fail "built-in PI_PROVIDER / PI_MODEL defaults remain"
  printf '%s\n' "$pi_pins" | head -20 | sed 's/^/    /'
fi

echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
