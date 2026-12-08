#!/usr/bin/env bash
# Shared checks for enterprise E2E validation overlay (user-outcome / claims layer).
# Sourced by scripts/run-enterprise-e2e-validation-overlay.sh — not executed directly.
set -euo pipefail

validation_overlay_sb_root() {
  printf '%s\n' "${SB_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
}

validation_overlay_pass() {
  echo "PASS: $1"
  VALIDATION_OVERLAY_PASS=$((VALIDATION_OVERLAY_PASS + 1))
}

validation_overlay_fail() {
  echo "FAIL: $1"
  VALIDATION_OVERLAY_FAIL=$((VALIDATION_OVERLAY_FAIL + 1))
}

validation_overlay_skip() {
  echo "SKIP: $1"
  VALIDATION_OVERLAY_SKIP=$((VALIDATION_OVERLAY_SKIP + 1))
}

validation_overlay_wf_help_slug() {
  local wf_id="$1"
  local base="${wf_id#WF-SILVER-}"
  base="${base#WF-}"
  base="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]' | tr '_' '-')"
  if [[ "$base" == agent-delegate-entry ]]; then
    printf 'silver-agent-delegate\n'
  elif [[ "$base" == router || "$base" == feature || "$base" == bugfix ]]; then
    printf 'silver-%s\n' "$base"
  elif [[ "$base" == post-exec-gates || "$base" == validate-substep ]]; then
    printf '\n'
  elif [[ "$base" == review-triad || "$base" == ship-readiness || "$base" == process-maintenance ]]; then
    printf 'silver-%s\n' "$base"
  else
    printf 'silver-%s\n' "$base"
  fi
}

validation_overlay_check_apo_catalog_counts() {
  local root="$1"
  local catalog="${root}/docs/apo-catalog.json"
  if [[ ! -f "$catalog" ]]; then
    validation_overlay_fail "apo-catalog.json missing"
    return
  fi
  if ! command -v jq >/dev/null 2>&1; then
    validation_overlay_skip "apo-catalog counts (jq missing)"
    return
  fi
  local wf_count af_count
  if ! wf_count="$(jq '.workflows | length' "$catalog" 2>/dev/null)" ||
    ! af_count="$(jq '.atomic_flows | length' "$catalog" 2>/dev/null)"; then
    validation_overlay_fail "apo-catalog.json unreadable (invalid JSON or unexpected shape)"
    return
  fi
  if [[ "$wf_count" -eq 22 ]]; then
    validation_overlay_pass "apo-catalog has 22 workflows"
  else
    validation_overlay_fail "apo-catalog workflows=${wf_count} (expected 22)"
  fi
  if [[ "$af_count" -eq 27 ]]; then
    validation_overlay_pass "apo-catalog has 27 atomic flows"
  else
    validation_overlay_fail "apo-catalog atomic_flows=${af_count} (expected 27)"
  fi
}

# The website is built by the Ālo Labs site kit: pages under site/content/, the landing page in
# site/landing.html, and the version from site/site.config.yaml, which reads package.json at build time.
validation_overlay_check_help_version_sync() {
  local root="$1"
  local config="${root}/site/site.config.yaml"
  local pkg_ver site_ver
  if ! command -v jq >/dev/null 2>&1; then
    validation_overlay_skip "help version sync (jq missing)"
    return
  fi
  pkg_ver="$(jq -r '.version // empty' "${root}/package.json" 2>/dev/null || true)"
  if grep -qE '^version:[[:space:]]*\{[[:space:]]*file:[[:space:]]*\.\./package\.json,[[:space:]]*key:[[:space:]]*version[[:space:]]*\}' "$config" 2>/dev/null; then
    site_ver="$pkg_ver"
  else
    site_ver="$(sed -nE 's/^version:[[:space:]]*"?v?([0-9]+\.[0-9]+\.[0-9]+)"?[[:space:]]*$/\1/p' "$config" 2>/dev/null | head -1 || true)"
  fi
  if [[ -z "$pkg_ver" || -z "$site_ver" ]]; then
    validation_overlay_fail "help version sync — could not read package ($pkg_ver) or site ($site_ver)"
    return
  fi
  if [[ "$pkg_ver" != "$site_ver" ]]; then
    validation_overlay_fail "site version ${site_ver} != package.json ${pkg_ver}"
    return
  fi
  # A release version typed into the landing page or a Help page drifts from the built {{version}}.
  local page typed stale=0
  while IFS= read -r page; do
    [[ -f "$page" ]] || continue
    while IFS= read -r typed; do
      [[ -n "$typed" && "$typed" != "$pkg_ver" ]] || continue
      validation_overlay_fail "${page#"$root"/} types version ${typed}, package.json is ${pkg_ver}"
      stale=1
    done < <(grep -oE '\bv[0-9]+\.[0-9]+\.[0-9]+\b' "$page" 2>/dev/null | sed 's/^v//' | sort -u || true)
  done < <({ printf '%s\n' "${root}/site/landing.html"; find "${root}/site/content/help" -name '*.md' 2>/dev/null | sort; } || true)
  ((stale == 0)) && validation_overlay_pass "site version matches package.json (${pkg_ver})"
  return 0
}

validation_overlay_check_help_workflow_coverage() {
  local root="$1"
  local catalog="${root}/docs/apo-catalog.json"
  local help_dir="${root}/site/content/help/workflows"
  if [[ ! -f "$catalog" || ! -d "$help_dir" ]]; then
    validation_overlay_fail "help workflow coverage — missing catalog or help dir"
    return
  fi
  if ! command -v jq >/dev/null 2>&1; then
    validation_overlay_skip "help workflow coverage (jq missing)"
    return
  fi
  local missing=0
  local wf_id slug
  while IFS= read -r wf_id; do
    [[ -z "$wf_id" ]] && continue
    slug="$(validation_overlay_wf_help_slug "$wf_id")"
    if [[ -z "$slug" ]]; then
      validation_overlay_pass "help optional for internal workflow ${wf_id}"
      continue
    fi
    if [[ -f "${help_dir}/${slug}.md" ]]; then
      validation_overlay_pass "help page exists for ${wf_id} -> ${slug}.md"
    else
      validation_overlay_fail "help page missing for ${wf_id} (expected ${slug}.md)"
      missing=$((missing + 1))
    fi
  done < <(jq -r '.workflows[].id' "$catalog")
  if [[ "$missing" -eq 0 ]]; then
    validation_overlay_pass "all user-facing catalog workflows have help pages"
  fi
}

validation_overlay_check_host_install_surface() {
  local root="$1"
  local script="${root}/scripts/validate-host-install-surface.sh"
  if [[ ! -x "$script" ]]; then
    validation_overlay_fail "validate-host-install-surface.sh missing"
    return
  fi
  if bash "$script" --repo-root "$root" >/dev/null 2>&1; then
    validation_overlay_pass "host install surface isolation (validate-host-install-surface)"
  else
    validation_overlay_fail "host install surface isolation failed (validate-host-install-surface)"
  fi
}

validation_overlay_check_tri_host_install() {
  local root="$1"
  local ok=1
  for script in install-claude.sh install-codex.sh; do
    if [[ -x "${root}/scripts/${script}" || -f "${root}/scripts/${script}" ]]; then
      validation_overlay_pass "tri-host script exists: ${script}"
    else
      validation_overlay_fail "tri-host script missing: ${script}"
      ok=0
    fi
  done
  if [[ "$ok" -eq 1 ]]; then
    validation_overlay_pass "tri-host install surface complete"
  fi
}

validation_overlay_check_hook_surface() {
  local root="$1"
  local hooks_dir="${root}/hooks"
  local count=0
  if [[ ! -d "$hooks_dir" ]]; then
    validation_overlay_fail "hooks/ directory missing"
    return
  fi
  count="$(find "$hooks_dir" -maxdepth 1 -name '*.sh' -type f 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "$count" -ge 12 ]]; then
    validation_overlay_pass "hooks/ has ${count} top-level hook scripts (>= 12)"
  else
    validation_overlay_fail "hooks/ has ${count} scripts (expected >= 12)"
  fi
}

validation_overlay_check_sb_diagnostics() {
  local root="$1"
  if [[ -x "${root}/scripts/sb-diagnostics.sh" ]]; then
    validation_overlay_pass "sb-diagnostics.sh executable"
  else
    validation_overlay_fail "sb-diagnostics.sh missing or not executable"
  fi
}

validation_overlay_check_help_catalog_sot() {
  local root="$1"
  if grep -qF 'docs/apo-catalog.json' "${root}/site/content/help/index.md" 2>/dev/null; then
    validation_overlay_pass "help index references docs/apo-catalog.json"
  else
    validation_overlay_fail "help index missing docs/apo-catalog.json reference"
  fi
}

validation_overlay_check_help_tri_host() {
  local root="$1"
  local found=0
  for host in Claude Codex; do
    if grep -q "$host" "${root}/site/content/help/index.md" 2>/dev/null; then
      found=$((found + 1))
    fi
  done
  if [[ "$found" -ge 2 ]]; then
    validation_overlay_pass "help index mentions Claude and Codex"
  else
    validation_overlay_fail "help index host mentions incomplete (${found}/2)"
  fi
}

validation_overlay_check_claims_audit() {
  local root="$1"
  if RTK_DISABLED=1 bash "${root}/scripts/claims-audit.sh" >/dev/null 2>&1; then
    validation_overlay_pass "claims-audit.sh green"
  else
    validation_overlay_fail "claims-audit.sh failed"
  fi
}

validation_overlay_check_apo_invariants() {
  local root="$1"
  local checker="${root}/scripts/check-apo-invariants.py"
  if [[ ! -f "$checker" ]]; then
    validation_overlay_skip "check-apo-invariants.py missing"
    return
  fi
  local check
  for check in site-doc-freshness apo-hierarchy-integrity; do
    if python3 "$checker" "$check" >/dev/null 2>&1; then
      validation_overlay_pass "check-apo-invariants.py ${check} green"
    else
      validation_overlay_fail "check-apo-invariants.py ${check} failed"
    fi
  done
}

validation_overlay_check_registry() {
  local root="$1"
  local registry="${root}/docs/testing/validation-claims-registry.json"
  if [[ ! -f "$registry" ]]; then
    validation_overlay_fail "validation-claims-registry.json missing"
    return
  fi
  if ! command -v jq >/dev/null 2>&1; then
    validation_overlay_skip "validation registry parse (jq missing)"
    return
  fi
  local claim_count gate_count backlog telemetry_only excluded
  if ! claim_count="$(jq '.claims | length' "$registry" 2>/dev/null)" ||
    ! gate_count="$(jq '[.claims[] | select((.validation_scope // "gate") == "gate" and (.status // "active") != "excluded")] | length' "$registry" 2>/dev/null)" ||
    ! backlog="$(jq '[.claims[] | select(.status == "backlog" and ((.validation_scope // "gate") == "gate" or (.validation_scope // "gate") == "live"))] | length' "$registry" 2>/dev/null)" ||
    ! telemetry_only="$(jq '[.claims[] | select(.validation_scope == "telemetry_only")] | length' "$registry" 2>/dev/null)" ||
    ! excluded="$(jq '[.claims[] | select(.validation_scope == "excluded")] | length' "$registry" 2>/dev/null)"; then
    validation_overlay_fail "validation-claims-registry.json unreadable (invalid JSON or unexpected shape)"
    return
  fi
  if [[ "$gate_count" -ge 4 ]]; then
    validation_overlay_pass "validation registry has ${gate_count} outcome claims (${claim_count} total incl. telemetry/backlog)"
  else
    validation_overlay_fail "validation registry outcome claims too few (${gate_count})"
  fi
  validation_overlay_pass "validation registry gate backlog items: ${backlog}"
  if [[ "$telemetry_only" -gt 0 || "$excluded" -gt 0 ]]; then
    validation_overlay_pass "validation registry out-of-gate scope: telemetry_only=${telemetry_only} excluded=${excluded}"
  fi
}

validation_overlay_check_help_ship_readiness_page() {
  local root="$1"
  if [[ -f "${root}/site/content/help/workflows/silver-ship-readiness.md" ]]; then
    validation_overlay_pass "help page exists: silver-ship-readiness.md"
  else
    validation_overlay_fail "help page missing: silver-ship-readiness.md"
  fi
}

validation_overlay_check_evidence_gates_surface() {
  local root="$1"
  if grep -qF 'blocks unsafe commits' "${root}/site/landing.html" 2>/dev/null; then
    validation_overlay_pass "homepage documents evidence-gates outcome"
  else
    validation_overlay_fail "homepage missing evidence-gates outcome copy"
  fi
}

validation_overlay_matrix_row_claims() {
  local root="$1"
  local ledger="${SB_E2E_LEDGER_FILE:-}"
  [[ -n "$ledger" && -f "$ledger" ]] || return 0
  if ! command -v jq >/dev/null 2>&1; then
    validation_overlay_skip "matrix row claim overlay (jq missing)"
    return
  fi
  local registry="${root}/docs/testing/validation-claims-registry.json"
  [[ -f "$registry" ]] || return 0
  local row_map
  row_map="$(jq -r '.matrix_row_claim_map | keys[]' "$registry" 2>/dev/null || true)"
  local row
  for row in $row_map; do
    if grep -qE "^\\| ${row} \\|" "$ledger" 2>/dev/null && grep -qE "^\\| ${row} \\|.*Pass" "$ledger" 2>/dev/null; then
      validation_overlay_pass "matrix row ${row} Pass — linked validation claims satisfied by row evidence"
    else
      validation_overlay_skip "matrix row ${row} not Pass in ledger — claim overlay deferred"
    fi
  done
}
