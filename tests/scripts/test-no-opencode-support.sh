#!/usr/bin/env bash
# Silver Bullet does not support OpenCode in any form (v0.55): no runtime detection, no agent
# delegation, no OpenCode-Go (OCG) multi-AI pool, no toolstack installer target, and no
# mention in the product. Historical records are exempt: .planning/, research/, .agentmemory/,
# graphify-out/ (regenerated, not hand-edited), CHANGELOG.md (the whole file) and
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
# Joined spellings (no separator before the following letter): ocgPool, defaultOcgPool, OcgPool.
JOINED_PATTERN='ocg[A-Z]|Ocg[A-Z]|[a-z]Ocg'
# The base64 blob in this candidate setup script contains glued letter runs that look like the
# joined spellings above; it is data, not a pool name, so it stays exempt from that one check
# (and only from that check: exempt() does not cover it).
JOINED_EXEMPT='candidates/perplexity/cloud-env/setup-script.sh'
# Pi delegation must not pin a provider/model: a literal assignment (PI_MODEL="x", export
# PI_PROVIDER=x) or a non-empty ${PI_X-literal} / ${PI_X:-literal} default anywhere in the
# shipped code. The "pi default" display label in scripts/agent-pi-delegate.sh is not a pin.
PI_ASSIGN_PATTERN='PI_(PROVIDER|MODEL)[[:space:]]*=[[:space:]]*"?[A-Za-z0-9]'
PI_DEFAULT_PATTERN='PI_(PROVIDER|MODEL):-"?[A-Za-z0-9]|PI_(PROVIDER|MODEL)-"?[A-Za-z0-9]'
PI_LABEL='pi default'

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
  # Joined spellings glued to a following letter (ocgPool, xOcgY): a separate pass so the
  # base64 allow-list above applies only here, never to the whole-word PATTERN.
  rc=0
  content="$(git -C "$dir" grep -l -I -E "$JOINED_PATTERN" -- .)" || rc=$?
  (( rc <= 1 )) || return 2
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    [[ "$path" == "$JOINED_EXEMPT" ]] && continue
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
printf 'flag = ocgPool\n' >"$canary/scripts/d.sh"
printf 'PI_MODEL="retired-model"\n' >"$canary/scripts/e.sh"
# shellcheck disable=SC2016  # the ${...} text is a pattern subject, not an expansion
printf 'x = "${PI_PROVIDER:-retired-provider}"\n' >"$canary/scripts/f.sh"
git -C "$canary" add -A
canary_hits="$(scan "$canary" || true)"
if [[ "$canary_hits" == *"content: scripts/a.sh"* && "$canary_hits" == *"content: scripts/b.py"* \
  && "$canary_hits" == *"name: scripts/opencode-x.sh"* && "$canary_hits" != *".planning/old.md"* && "$canary_hits" != *".gitleaks-baseline.json"* \
  && "$canary_hits" == *"content: scripts/d.sh"* \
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

# Pi delegation is not pinned to a provider or model: PI_PROVIDER / PI_MODEL have no literal
# assignment and no non-empty default anywhere in the shipped code (an empty default,
# ${PI_MODEL:-}, is fine; the "pi default" display label is not a pin).
pi_assign_hits="$(git -C "$REPO_ROOT" grep -n -E "$PI_ASSIGN_PATTERN" -- scripts hooks skills | grep -vF "$PI_LABEL" || true)"
pi_default_hits="$(git -C "$REPO_ROOT" grep -n -E "$PI_DEFAULT_PATTERN" -- scripts hooks skills | grep -vF "$PI_LABEL" || true)"
pi_pins="${pi_assign_hits}${pi_default_hits:+$'\n'}${pi_default_hits}"
if [[ -z "$pi_pins" ]]; then
  pass "no built-in PI_PROVIDER / PI_MODEL pin"
else
  fail "built-in PI_PROVIDER / PI_MODEL pins remain"
  printf '%s\n' "$pi_pins" | head -20 | sed 's/^/    /'
fi

# The Pi-pin patterns must catch the canary pins, or the check above means nothing.
# shellcheck disable=SC2016  # the ${...} texts below are pattern subjects, not expansions
if [[ "$(printf '%s' 'PI_MODEL="retired-model"' | grep -cE "$PI_ASSIGN_PATTERN")" == "1" \
  && "$(printf '%s' 'export PI_PROVIDER=x' | grep -cE "$PI_ASSIGN_PATTERN")" == "1" \
  && "$(printf '%s' 'model="${PI_MODEL:-retired-model}"' | grep -cE "$PI_DEFAULT_PATTERN")" == "1" \
  && "$(printf '%s' 'model="${PI_MODEL-retired-model}"' | grep -cE "$PI_DEFAULT_PATTERN")" == "1" \
  && "$(printf '%s' 'model="${PI_MODEL:-}"' | grep -cE "$PI_DEFAULT_PATTERN")" == "0" \
  && "$(printf '%s' 'provider=${PI_PROVIDER-pi default}' | grep -vF "$PI_LABEL" | grep -cE "$PI_DEFAULT_PATTERN")" == "0" ]]; then
  pass "Pi-pin patterns catch planted assignments and defaults"
else
  fail "Pi-pin patterns catch planted assignments and defaults"
fi

echo "Results: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
