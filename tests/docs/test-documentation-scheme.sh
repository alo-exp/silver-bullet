#!/usr/bin/env bash
set -euo pipefail

# Test suite for the Silver Bullet documentation scheme
# Validates structure, references, scalability, and non-redundancy

PASS=0
FAIL=0
TOTAL=0
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
# Newest monthly knowledge/learnings files. Requiring the *current* month would make
# the suite fail on the first day of every month until someone writes an entry.
latest_knowledge="$(ls docs/knowledge/2*.md 2>/dev/null | sort | tail -1)"
latest_learnings="$(ls docs/learnings/2*.md 2>/dev/null | sort | tail -1)"

pass() { PASS=$((PASS + 1)); TOTAL=$((TOTAL + 1)); printf "  ✓ %s\n" "$1"; }
fail() { FAIL=$((FAIL + 1)); TOTAL=$((TOTAL + 1)); printf "  ✗ %s\n" "$1"; }
section() { printf "\n━━━ %s ━━━\n" "$1"; }

# ─── Section 1: Required docs exist ───

section "Required docs exist"

for f in \
  docs/ARCHITECTURE.md \
  docs/ENFORCEMENT.md \
  docs/SDLC-MAP.md \
  docs/PLUGIN-BOUNDARIES.md \
  docs/SECURITY.md \
  docs/RELEASE.md \
  docs/TESTING.md \
  docs/tech-debt.md \
  docs/CHANGELOG.md \
  docs/task-doc-checklist.json \
  docs/PRD-Overview.md \
  docs/documentation-scheme.md \
  docs/project-documentation-scheme.md \
  docs/doc-scheme.md \
  docs/doc-scheme.json \
  docs/knowledge/INDEX.md \
  "${latest_knowledge:-docs/knowledge/YYYY-MM.md}" \
  "${latest_learnings:-docs/learnings/YYYY-MM.md}"; do
  if [[ -f "$f" ]]; then
    pass "$f exists"
  else
    fail "$f MISSING"
  fi
done

section "Documentation governance contract"

if jq -e '(.required_docs | map(.key) | length) == (.required_docs | map(.key) | unique | length)' docs/doc-scheme.json >/dev/null; then
  pass "doc-scheme required_docs keys are unique"
else
  fail "doc-scheme required_docs contains duplicate keys"
fi

if jq -e --slurpfile scheme docs/doc-scheme.json \
  '(.docs | keys | sort) == ($scheme[0].required_docs | map(.key) | sort)' \
  docs/task-doc-checklist.json >/dev/null; then
  pass "task checklist exactly covers the governed guidance inventory"
else
  fail "task checklist keys differ from doc-scheme required_docs"
fi

historical_required=$(jq -r '.required_docs[].key' docs/doc-scheme.json | \
  grep -E '^docs/(archive|audits|research[^/]*|sessions|silver-forensics|specs|superpowers)/' || true)
if [[ -z "$historical_required" ]]; then
  pass "historical evidence directories are excluded from live guidance governance"
else
  fail "historical evidence incorrectly listed as live guidance: $historical_required"
fi

# ─── Section 2: Required directories exist ───

section "Required directories exist"

# docs/sessions/ is created at runtime by hooks/session-log-init.sh in downstream projects;
# this repository does not commit session logs.
for d in docs/audits docs/internal docs/knowledge docs/learnings docs/specs docs/workflows; do
  if [[ -d "$d" ]]; then
    pass "$d/ exists"
  else
    fail "$d/ MISSING"
  fi
done

# ─── Section 3: Templates exist ───

section "Templates exist"

for f in \
  templates/knowledge/INDEX.md.base \
  templates/knowledge/YYYY-MM.md.base \
  templates/learnings/YYYY-MM.md.base \
  templates/task-doc-checklist.json.base \
  templates/doc-scheme.md.base \
  templates/doc-scheme.json.base \
  templates/CHANGELOG-project.md.base \
  templates/silver-bullet.md.base \
  templates/silver-bullet.config.json.default; do
  if [[ -f "$f" ]]; then
    pass "$f exists"
  else
    fail "$f MISSING"
  fi
done

# ─── Section 4: Old KNOWLEDGE.md removed ───

section "KNOWLEDGE.md migration complete"

if [[ ! -f docs/KNOWLEDGE.md ]]; then
  pass "docs/KNOWLEDGE.md deleted"
else
  fail "docs/KNOWLEDGE.md still exists — should be migrated to docs/knowledge/"
fi

if [[ ! -f templates/KNOWLEDGE.md.base ]]; then
  pass "templates/KNOWLEDGE.md.base deleted"
else
  fail "templates/KNOWLEDGE.md.base still exists — should be replaced by templates/knowledge/"
fi

# No KNOWLEDGE.md references in active source files
# Excludes: worktrees, specs (point-in-time), site HTML, sessions, internal, CHANGELOG (historical),
# test fixtures, test scripts, superpowers plans, hooks that log session metadata, templates for session logs
# Excludes all archived/historical dirs: specs (point-in-time designs), sessions (logs),
# internal (superseded), superpowers (completed plans), tests, .planning, .claude, site,
# graphify-out/raw (generated Graphify index), plus CHANGELOG files (historical entries) and session-log templates
stale_refs=$(grep -rl "KNOWLEDGE\.md" --include="*.md" --include="*.sh" --include="*.json" --include="*.base" \
  --exclude-dir=".claude" --exclude-dir="site" --exclude-dir="specs" --exclude-dir="sessions" \
  --exclude-dir="internal" --exclude-dir="superpowers" --exclude-dir="tests" \
  --exclude-dir=".planning" --exclude-dir="graphify-out" --exclude-dir="raw" . 2>/dev/null | \
  grep -v "CHANGELOG" | grep -v "session-log" | grep -v "skills/silver-init" || true)
if [[ -z "$stale_refs" ]]; then
  pass "No stale KNOWLEDGE.md references in active source files"
else
  fail "Stale KNOWLEDGE.md references found in: $stale_refs"
fi

# ─── Section 5: No stale doc name references ───

section "No stale doc name references"

for pattern in "Architecture-and-Design" "Testing-Strategy-and-Plan" "Master-PRD"; do
  # Exclude: worktrees, archived docs (specs, sessions, internal, superpowers), test fixtures,
  # .planning (historical), CHANGELOG, README (updated during release Stage 3)
  hits=$(grep -rl "$pattern" --include="*.md" --include="*.sh" --include="*.json" --include="*.base" \
    --exclude-dir=".claude" --exclude-dir="internal" --exclude-dir="specs" \
    --exclude-dir="sessions" --exclude-dir="superpowers" --exclude-dir="tests" \
    --exclude-dir=".planning" --exclude-dir="site" --exclude-dir="graphify-out" --exclude-dir="raw" . 2>/dev/null | \
    grep -v "CHANGELOG" | grep -v "README" | grep -v "skills/silver-init" || true)
  if [[ -z "$hits" ]]; then
    pass "No references to '$pattern' in active files"
  else
    fail "'$pattern' still referenced in: $hits"
  fi
done

# ─── Section 6: Doc size caps ───

section "Doc size caps (docs/ files < 500 lines)"

over_cap=0
for f in docs/*.md; do
  if grep -q "Generated from" "$f"; then
    continue
  fi
  lines=$(wc -l < "$f")
  if (( lines > 500 )); then
    fail "$f has $lines lines (cap: 500)"
    over_cap=$((over_cap + 1))
  fi
done
if (( over_cap == 0 )); then
  pass "All docs/ files under 500-line cap"
fi

section "Knowledge/learnings file size caps (< 300 lines)"

for f in docs/knowledge/*.md docs/learnings/*.md; do
  [[ -f "$f" ]] || continue
  lines=$(wc -l < "$f")
  if (( lines > 300 )); then
    fail "$f has $lines lines (cap: 300)"
  else
    pass "$f is $lines lines (under 300)"
  fi
done

# ─── Section 7: Knowledge file frontmatter ───

section "Knowledge file frontmatter validation"

for f in docs/knowledge/2*.md; do
  [[ -f "$f" ]] || continue
  if grep -q "^---" < <(head -1 "$f"); then
    pass "$f has frontmatter"
  else
    fail "$f missing frontmatter"
  fi
  if grep -q "^type: knowledge" "$f"; then
    pass "$f has type: knowledge"
  else
    fail "$f missing type: knowledge"
  fi
  if grep -q "^period:" "$f"; then
    pass "$f has period field"
  else
    fail "$f missing period field"
  fi
done

# ─── Section 8: Learnings file frontmatter and portability ───

section "Learnings file frontmatter validation"

for f in docs/learnings/2*.md; do
  [[ -f "$f" ]] || continue
  if grep -q "^---" < <(head -1 "$f"); then
    pass "$f has frontmatter"
  else
    fail "$f missing frontmatter"
  fi
  if grep -q "^type: learnings" "$f"; then
    pass "$f has type: learnings"
  else
    fail "$f missing type: learnings"
  fi
  if grep -q "^categories:" "$f"; then
    pass "$f has categories field"
  else
    fail "$f missing categories field"
  fi
done

section "Learnings portability check (no project-specific leakage)"

for f in docs/learnings/2*.md; do
  [[ -f "$f" ]] || continue
  # Check for project-specific references that shouldn't be in portable learnings
  leaks=$(grep -n "silver-bullet\|\.silver-bullet\|silver_bullet\|\.planning/" "$f" 2>/dev/null || true)
  if [[ -z "$leaks" ]]; then
    pass "$f has no project-specific references"
  else
    fail "$f contains project-specific references: $leaks"
  fi
done

# ─── Section 9: INDEX.md accuracy ───

section "Knowledge INDEX.md accuracy"

# Every doc path in INDEX.md should point to an existing file
while IFS= read -r line; do
  # Extract paths like `docs/ARCHITECTURE.md` from markdown table
  path=$(echo "$line" | sed -n 's/.*`\(docs\/[^`]*\)`.*/\1/p' || true)
  [[ -z "$path" ]] && continue
  # Skip directory references and URLs
  [[ "$path" == */ ]] && continue
  if [[ -f "$path" ]]; then
    pass "INDEX.md → $path exists"
  else
    fail "INDEX.md → $path MISSING"
  fi
done < docs/knowledge/INDEX.md

# ─── Section 10: Workflow Documentation step references ───

section "Workflow files reference knowledge/learnings (not KNOWLEDGE.md)"

for f in docs/workflows/full-dev-cycle.md docs/workflows/devops-cycle.md; do
  if grep -q "docs/knowledge/YYYY-MM.md" "$f"; then
    pass "$f references docs/knowledge/"
  else
    fail "$f missing docs/knowledge/ reference"
  fi
  if grep -q "docs/learnings/YYYY-MM.md" "$f"; then
    pass "$f references docs/learnings/"
  else
    fail "$f missing docs/learnings/ reference"
  fi
done

# ─── Section 11: Template parity (workflow files) ───

section "Workflow template parity"

for wf in full-dev-cycle.md devops-cycle.md; do
  if diff -q "docs/workflows/$wf" "templates/workflows/$wf" > /dev/null 2>&1; then
    pass "docs/workflows/$wf matches templates/workflows/$wf"
  else
    fail "docs/workflows/$wf differs from templates/workflows/$wf"
  fi
done

# ─── Section 12: Scalability enforcement documented ───

section "Scalability enforcement in silver-bullet.md"

if grep -q "Scalability Enforcement" silver-bullet.md; then
  pass "silver-bullet.md contains Scalability Enforcement section"
else
  fail "silver-bullet.md missing Scalability Enforcement section"
fi

if grep -q "Scalability Enforcement" templates/silver-bullet.md.base; then
  pass "templates/silver-bullet.md.base contains Scalability Enforcement section"
else
  fail "templates/silver-bullet.md.base missing Scalability Enforcement section"
fi

# ─── Section 13: REVIEW-ROUNDS.md rotation documented ───

section "Review loop scalability"

if grep -q "Rotation at Milestone Completion" skills/artifact-reviewer/rules/review-loop.md; then
  pass "review-loop.md has rotation section"
else
  fail "review-loop.md missing rotation section"
fi

if grep -q "count_lines.*200" skills/artifact-reviewer/rules/review-loop.md; then
  pass "review-loop.md has 200-line rotation cap"
else
  fail "review-loop.md missing 200-line cap"
fi

if grep -q "STOP — surface to user for decision and exit review loop without success commit/clear" skills/artifact-reviewer/rules/review-loop.md; then
  pass "review-loop.md safety cap exits without success path"
else
  fail "review-loop.md safety cap can fall through to success path"
fi

# ─── Section 14: Consolidated docs in audits/ ───

section "SENTINEL audits archived"

audit_count=$(ls -1 docs/audits/*.md 2>/dev/null | wc -l)
if (( audit_count >= 7 )); then
  pass "docs/audits/ has $audit_count audit files (expected >= 7)"
else
  fail "docs/audits/ has only $audit_count files (expected >= 7)"
fi

if [[ -f docs/SECURITY.md ]]; then
  if grep -q "docs/audits/" docs/SECURITY.md; then
    pass "SECURITY.md references docs/audits/"
  else
    fail "SECURITY.md doesn't reference docs/audits/"
  fi
fi

# ─── Section 15: Internal docs moved ───

section "Non-SDLC docs in internal/"

for f in help-center-guidelines.md site-content-audit.md site-qa-report.md; do
  if [[ -f "docs/internal/$f" ]]; then
    pass "docs/internal/$f exists"
  else
    fail "docs/internal/$f MISSING"
  fi
  if [[ -f "docs/$f" ]]; then
    fail "docs/$f still in top-level (should be in internal/)"
  fi
done

# ─── Section 16: Release decision documented ───

section "Mandatory release decision in the rule files"

for f in silver-bullet.md templates/silver-bullet.md.base; do
  if grep -qF "mandatory release decision" "$f"; then
    pass "$f names the mandatory release decision"
  else
    fail "$f missing mandatory release decision rule"
  fi
  if grep -qF 'git push origin vX.Y.Z' "$f" && grep -qF 'refs/tags/vX.Y.Z' "$f"; then
    pass "$f names the literal tag-push shapes"
  else
    fail "$f missing literal tag-push shapes"
  fi
  if grep -qF 'gh release create' "$f" && grep -qF 'sync-release-marketplace-versions.sh' "$f" && grep -qF 'sync-marketplace-version.sh' "$f" && grep -qF 'sync-codex-marketplace-version.sh' "$f"; then
    pass "$f names all three release-delivery kinds"
  else
    fail "$f missing a release-delivery kind (tag push, Release create or marketplace publish)"
  fi
  if grep -qF '"$TAG"' "$f" && grep -qF '$(cat VERSION)' "$f" && grep -qF -- '--tags' "$f"; then
    pass "$f names computed tag names as blocked"
  else
    fail "$f does not name computed tag names as blocked"
  fi
  if grep -qF 'sb_quality_gate_verify' "$f" && grep -qF 'required_deploy' "$f" && grep -qF 'required_release' "$f" && grep -qF '/sb:update' "$f"; then
    pass "$f lists the shared release-decision inputs"
  else
    fail "$f missing shared release-decision inputs"
  fi
  if grep -qF -- '--verify-tag' "$f" && grep -qF 'target_commitish' "$f" && grep -qF 'non-draft' "$f"; then
    pass "$f lists the stage-specific release-decision inputs"
  else
    fail "$f missing stage-specific release-decision inputs"
  fi
  if grep -qF 'docs/ENFORCEMENT.md' "$f" && grep -qF 'Release Gates' "$f"; then
    pass "$f links to the ENFORCEMENT.md Release Gates section"
  else
    fail "$f does not link to docs/ENFORCEMENT.md Release Gates"
  fi
done

rd_line="$(awk '/\*\*Release decision/{print NR; exit}' silver-bullet.md)"
ci_line="$(awk '/CI status check/{print NR; exit}' silver-bullet.md)"
further_line="$(awk '/Further gates run beside these layers/{print NR; exit}' silver-bullet.md)"
if [[ -n "$rd_line" && -n "$ci_line" && -n "$further_line" ]] && (( rd_line > ci_line && rd_line < further_line )); then
  pass "release decision rule sits with the delivery gates in section 1"
else
  fail "release decision rule is not placed with the delivery gates in section 1"
fi

section "Pre-release quality gate deploy-tier state"

if grep -qF "Until that" docs/internal/pre-release-quality-gate.md; then
  fail "pre-release-quality-gate.md still has the stale until-that-switch paragraph"
else
  pass "pre-release-quality-gate.md stale until-that-switch paragraph removed"
fi
if grep -qF "must replace its marker greps" docs/internal/pre-release-quality-gate.md; then
  fail "pre-release-quality-gate.md still tells the deploy tier to replace its marker greps"
else
  pass "pre-release-quality-gate.md no longer tells the deploy tier to replace its marker greps"
fi
if grep -qF 'calls `sb_quality_gate_verify` for the release commit' docs/internal/pre-release-quality-gate.md && grep -qF 'diagnostics only' docs/internal/pre-release-quality-gate.md && grep -qF 'ca_release_decision' docs/internal/pre-release-quality-gate.md; then
  pass "pre-release-quality-gate.md states the deploy tier release decision calls sb_quality_gate_verify"
else
  fail "pre-release-quality-gate.md missing release-decision sb_quality_gate_verify state"
fi

# ─── Results ───

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "Results: %d passed, %d failed, %d total\n" "$PASS" "$FAIL" "$TOTAL"
printf "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"

if (( FAIL > 0 )); then
  exit 1
else
  printf "\nAll documentation scheme tests passed.\n"
  exit 0
fi
