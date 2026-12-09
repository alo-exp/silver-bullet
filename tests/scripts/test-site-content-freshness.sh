#!/usr/bin/env bash
# Content freshness for the public website (site/, built with the Ālo Labs site kit).
#
# The kit's own tests and build (npm test, npm run build, npm run test:browser in site/, run by
# .github/workflows/pages.yml) check the rendered pages, links and headings. This test checks what
# only Silver Bullet knows: that the site's claims still match the product — the version source,
# the install commands, the workflow catalog and the counts it states — without Node.
set -euo pipefail

PASS=0
FAIL=0

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SITE="$REPO_ROOT/site"

pass() {
  echo "PASS: $1"
  PASS=$((PASS + 1))
}

fail() {
  echo "FAIL: $1"
  FAIL=$((FAIL + 1))
}

assert_contains() {
  local desc="$1" needle="$2" file="$3"
  if grep -qF -- "$needle" "$file"; then
    pass "$desc"
  else
    fail "$desc — missing [$needle] in ${file#"$REPO_ROOT"/}"
  fi
}

assert_not_contains() {
  local desc="$1" pattern="$2" hits
  shift 2
  hits="$(grep -n -E -- "$pattern" "$@" 2>/dev/null || true)"
  if [[ -z "$hits" ]]; then
    pass "$desc"
  else
    fail "$desc — unexpected matches:"
    printf '%s\n' "$hits" | sed "s|$REPO_ROOT/||; s/^/  /"
  fi
}

# The site's own source: the landing page, the Markdown pages and the config. Kit-managed files
# (AGENTS.md, CLAUDE.md, content/CONTRACT.md, playwright.config.js) are checked by `alo-site doctor`.
SOURCES=("$SITE/landing.html" "$SITE/site.config.yaml" "$SITE/project.css")
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$SITE/content" -name '*.md' ! -name CONTRACT.md | sort)
HELP_SOURCES=()
while IFS= read -r f; do HELP_SOURCES+=("$f"); done < <(find "$SITE/content/help" -name '*.md' | sort)

# --- Version: read from package.json at build time, never typed into a page ---------------
if grep -qE '^version:[[:space:]]*\{[[:space:]]*file:[[:space:]]*\.\./package\.json,[[:space:]]*key:[[:space:]]*version[[:space:]]*\}' "$SITE/site.config.yaml"; then
  pass "site version is read from package.json"
else
  fail "site version is read from package.json — site.config.yaml must say: version: { file: ../package.json, key: version }"
fi
assert_contains "homepage shows the built version" 'v{{version}}' "$SITE/landing.html"
DOCS_SOURCES=()
while IFS= read -r f; do DOCS_SOURCES+=("$f"); done < <(find "$SITE/content/docs" -name '*.md' | sort)
assert_not_contains "site source types no release version (use {{version}})" 'v?0\.[0-9]+\.[0-9]+' "$SITE/landing.html" "${HELP_SOURCES[@]}" "${DOCS_SOURCES[@]}"

# --- Install: the same marketplace commands on the homepage, the install page and the quick start
for cmd in \
  '/plugin marketplace add alo-labs/agent-plugins' \
  '/plugin install silver-bullet@alo-labs' \
  'codex plugin marketplace add alo-labs/agent-plugins --sparse .agents/plugins' \
  'codex plugin add silver-bullet@alo-labs-codex' \
  '/sb:init'; do
  for f in landing.html content/help/install.md content/help/quick-start.md; do
    assert_contains "install command in ${f}: ${cmd}" "$cmd" "$SITE/$f"
  done
done
assert_contains "package metadata includes supported host runtimes" "Claude Code and Codex" "$REPO_ROOT/package.json"
assert_not_contains "package metadata does not advertise a stale fixed-step Claude-only workflow" '20-step|24-step|for Claude Code\.' "$REPO_ROOT/package.json"

# --- Retired names and paths stay off the public site --------------------------------------
assert_not_contains "public site omits deprecated dependency-comparison language" \
  '[Aa]bsorbed|Dependency Boundary|dependency boundary|[Gg][Ss][Dd]|[Ss]uperpowers|[Aa]nthropic' "${SOURCES[@]}"
assert_not_contains "help does not advertise retired runtime installer paths" 'forge-sb-install|silver-init|Forge Runtime' "${HELP_SOURCES[@]}"
assert_not_contains "public workflow docs do not route to the missing SB-local MultAI skill" 'sb:multai' "${SOURCES[@]}"

# --- Workflow pages follow the catalog ------------------------------------------------------
py_out="$(REPO_ROOT="$REPO_ROOT" python3 - <<'PY' || true

import json
import os
import re
import sys
from pathlib import Path

root = Path(os.environ["REPO_ROOT"])
site = root / "site"
catalog = json.loads((root / "docs" / "apo-catalog.json").read_text(encoding="utf-8"))
flows = {f["id"]: f for f in catalog["atomic_flows"]}
workflows = {w["id"]: w for w in catalog["workflows"]}
pages_dir = site / "content" / "help" / "workflows"
failures = 0
passes = 0


def result(ok: bool, name: str, detail: str = "") -> None:
    global failures, passes
    if ok:
        passes += 1
        print(f"PASS: {name}")
    else:
        failures += 1
        print(f"FAIL: {name}" + (f" — {detail}" if detail else ""))


# Internal components have no page of their own; every other workflow has one, named after its slug.
INTERNAL = {"WF-POST-EXEC-GATES", "WF-VALIDATE-SUBSTEP"}
PAGE_FOR = {"WF-SILVER-ROUTER": "silver-router", "WF-AGENT-DELEGATE-ENTRY": "silver-agent-delegate"}


def page_slug(wf: dict) -> str:
    if wf["id"] in PAGE_FOR:
        return PAGE_FOR[wf["id"]]
    slug = wf["slug"]
    return slug if slug.startswith("silver-") else f"silver-{slug}"


def chain_line(wf: dict) -> str:
    # An optional step is marked, so the line never reads as a fixed sequence of alternatives.
    refs = " → ".join(f"`{node['ref']}`" + (" (optional)" if node.get("optional") else "")
                      for node in wf["composition_tree"])
    return f"Catalog workflow `{wf['id']}`: {refs}."


for wf in catalog["workflows"]:
    if wf["id"] in INTERNAL:
        continue
    page = pages_dir / f"{page_slug(wf)}.md"
    if not page.is_file():
        result(False, f"help page for {wf['id']}", f"missing {page.relative_to(root)}")
        continue
    text = page.read_text(encoding="utf-8")
    result(chain_line(wf) in text, f"{page.name} lists the catalog composition of {wf['id']}",
           f"expected the line: {chain_line(wf)}")
    for flow_id in re.findall(r"^\| `(AF-[A-Z-]+)` \| (.+?) \|$", text, re.M):
        result(flow_id[0] in flows and flows[flow_id[0]]["work_product"] == flow_id[1],
               f"{page.name}: {flow_id[0]} work product matches the catalog")
    rows = [row[0] for row in re.findall(r"^\| `(AF-[A-Z-]+)` \| (.+?) \|$", text, re.M)]
    steps = [node["ref"] for node in wf["composition_tree"] if node["ref"].startswith("AF-")]
    result(rows == steps, f"{page.name}: the step table lists every atomic flow of {wf['id']}, in catalog order",
           f"page {rows}, catalog {steps}")

# Pages for single atomic-flow commands name a flow that exists and the workflows that use it.
workflow_pages = {f"{page_slug(w)}.md" for w in catalog["workflows"] if w["id"] not in INTERNAL}
for page in sorted(pages_dir.glob("silver-*.md")):
    text = page.read_text(encoding="utf-8")
    match = re.search(r"This command is the atomic flow `(AF-[A-Z-]+)`, whose work product is: (.+?)\n", text)
    if page.name not in workflow_pages:
        result(match is not None, f"{page.name}: a command page that is no catalog workflow names its atomic flow")
    if not match:
        continue
    flow = flows.get(match.group(1))
    result(flow is not None, f"{page.name}: atomic flow {match.group(1)} exists")
    if flow is None:
        continue
    expected = flow["work_product"][0].lower() + flow["work_product"][1:]
    result(match.group(2) == expected, f"{page.name}: {flow['id']} work product matches the catalog")
    users = sorted(w["id"] for w in catalog["workflows"]
                   if any(node.get("ref") == flow["id"] for node in w["composition_tree"]))
    listed = re.search(r"It is a step in (.+?)\.\n", text)
    named = sorted(re.findall(r"`(WF-[A-Z-]+)`", listed.group(1))) if listed else []
    result(named == users, f"{page.name}: the workflows that use {flow['id']} match the catalog",
           f"page {named}, catalog {users}")

# Workflow listings keep the SDLC order of silver-bullet.md section 8.2: entry/router, discovery/planning,
# primary delivery, fast/specialized, infrastructure, ship/release, shared post-delivery gates, operations.
SDLC = ["silver-router", "silver-clarify", "silver-ingest", "silver-spec", "silver-validate", "silver-deep-research",
        "silver-compare", "silver-deep-research-multi-ai", "silver-multi-ai-task", "silver-new-workflow",
        "silver-feature", "silver-ui", "silver-bugfix", "silver-fast", "silver-refactor", "silver-test",
        "silver-content", "silver-agent-delegate", "silver-devops", "silver-release", "silver-deploy",
        "silver-canary", "silver-review-triad", "silver-review-fix-ladder", "silver-ship-readiness", "silver-incident",
        "silver-forensics", "silver-retro", "silver-benchmark", "silver-process-maintenance"]
result(sorted(SDLC) == sorted(p.stem for p in pages_dir.glob("silver-*.md")),
       "every workflow page has an SDLC rank", "add the new page to SDLC in this test")
orders = {}
for page in pages_dir.glob("silver-*.md"):
    match = re.search(r"^order:\s*(\d+)\s*$", page.read_text(encoding="utf-8"), re.M)
    orders[page.stem] = int(match.group(1)) if match else -1
listed = [orders.get(slug, -1) for slug in SDLC]
result(-1 not in listed and listed == sorted(listed) and len(set(listed)) == len(listed), "Help sidebar lists workflow pages in SDLC order",
       ", ".join(f"{slug}={orders.get(slug)}" for slug in SDLC))


def in_order(label: str, text: str, markers: list[str]) -> None:
    positions = [text.find(marker) for marker in markers]
    missing = [m for m, p in zip(markers, positions) if p < 0]
    result(not missing and positions == sorted(positions), f"{label} keeps SDLC order",
           f"missing {missing}" if missing else "rows out of order")


in_order("workflows overview", (pages_dir / "index.md").read_text(encoding="utf-8"),
         ["## Start with /sb", "### /sb:deep-research", "### /sb:feature", "### /sb:devops", "### /sb:release", "### /sb:incident"])
landing_rows = re.findall(r"<td><code>(/sb[^<]*)</code></td>", (site / "landing.html").read_text(encoding="utf-8"))
expected_rows = ["/sb", "/sb:feature", "/sb:ui", "/sb:bugfix", "/sb:fast", "/sb:devops", "/sb:release"]
result(landing_rows == expected_rows, "homepage workflow table keeps SDLC order", f"rows {landing_rows}")

# Every workflow page is linked from the workflows overview.
overview = (pages_dir / "index.md").read_text(encoding="utf-8")
for page in sorted(pages_dir.glob("silver-*.md")):
    result(f"]({page.name})" in overview, f"workflows overview links {page.name}")

# Counts stated anywhere on the site match the catalog.
counts = {"atomic flows": len(flows), "flow steps": len(catalog.get("flow_steps", [])), "workflows": len(workflows)}
sources = [site / "landing.html", *sorted((site / "content").rglob("*.md"))]
for path in sources:
    if path.name == "CONTRACT.md":
        continue
    for number, noun in re.findall(r"\b(\d+) (atomic flows|flow steps|workflows)\b", path.read_text(encoding="utf-8")):
        result(int(number) == counts[noun], f"{path.relative_to(root)} states {number} {noun}",
               f"the catalog has {counts[noun]}")

# Links from the landing page go to pages the site builds.
config = (site / "site.config.yaml").read_text(encoding="utf-8")
external = set(re.findall(r"^\s+slug:\s*([a-z0-9-]+)\s*$", config, re.M))
for href in sorted(set(re.findall(r'href="(?:{{asset}})?((?:help|docs)/[^"#]*)', (site / "landing.html").read_text(encoding="utf-8")))):
    section, _, rest = href.partition("/")
    rest = rest.strip("/")
    target = site / "content" / section / (f"{rest}.md" if rest else "index.md")
    nested = site / "content" / section / rest / "index.md"
    ok = target.is_file() or (rest and nested.is_file()) or (rest in external)
    result(bool(ok), f"landing link {href} has a page")

# Every relative Markdown link on a page resolves to a page of the site or to an external doc of the section it points into.
external_by_section: dict[str, set[str]] = {}
for block in re.findall(r"^  - file:.*?(?=^  - file:|^\S|\Z)", config, re.M | re.S):
    sec = re.search(r"^\s+section:\s*(\w+)", block, re.M)
    slug = re.search(r"^\s+slug:\s*([a-z0-9-]+)", block, re.M)
    if sec and slug:
        external_by_section.setdefault(sec.group(1), set()).add(slug.group(1))
content = site / "content"
for path in sorted(content.rglob("*.md")):
    if path.name == "CONTRACT.md":
        continue
    for href in re.findall(r"\]\(([^)#\s]+\.md)(?:#[^)]*)?\)", path.read_text(encoding="utf-8")):
        if "://" in href:
            continue
        target = (path.parent / href).resolve()
        try:
            parts = target.relative_to(content.resolve()).parts
        except ValueError:
            parts = ()
        ok = len(parts) > 1 and target.is_file()
        if not ok and len(parts) == 2:
            ok = target.stem in external_by_section.get(parts[0], set())
        result(ok, f"{path.relative_to(root)} link {href} resolves")
for href in sorted(set(re.findall(r'href="(?:{{asset}})?((?:help|docs)/[^"#]*)', (site / "landing.html").read_text(encoding="utf-8")))):
    section, _, rest = href.partition("/")
    rest = rest.strip("/")
    if rest in external:
        result(rest in external_by_section.get(section, set()), f"landing link {href} is an external doc of its own section")

# Every /sb command the site names is a real command.
commands = {p.name for p in (root / "agents" / "claude").iterdir() if p.name == "sb" or p.name.startswith("sb:")}
for path in [site / "landing.html", *sorted(content.rglob("*.md"))]:
    if path.name == "CONTRACT.md":
        continue
    for cmd in sorted(set(re.findall(r"/(sb(?::[a-z0-9-]+)?)(?![a-z0-9:-])", path.read_text(encoding="utf-8")))):
        result(cmd in commands, f"{path.relative_to(root)} names a real command: /{cmd}")

# The planning floor the gates page states is the one the default config enforces.
template = json.loads((root / "templates" / "silver-bullet.config.json.default").read_text(encoding="utf-8"))
floor = ", ".join(f"`/sb:{name.removeprefix('silver-')}`" for name in template["skills"]["required_planning"])
floor = floor.rsplit(", ", 1)
floor = " and ".join(floor)
result(f"By default it needs {floor}." in (content / "help" / "gates.md").read_text(encoding="utf-8"),
       "gates page states the default planning floor from the config template", f"expected: By default it needs {floor}.")

print(f"COUNTS {passes} {failures}")
PY
)"
printf '%s\n' "$py_out" | grep -v '^COUNTS '
read -r _ py_pass py_fail < <(printf '%s\n' "$py_out" | grep '^COUNTS ' || echo "COUNTS 0 1")
PASS=$((PASS + py_pass))
FAIL=$((FAIL + py_fail))

assert_contains "pre-release gate script runs site freshness" "test-site-content-freshness.sh" "$REPO_ROOT/scripts/pre-release-gate.sh"

echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
