#!/usr/bin/env bash
# Scaffold docs/audits/sentinel-skills/manifest.json from skills/*/SKILL.md inventory.
#
# Usage:
#   scripts/generate-sentinel-skills-manifest.sh [--out-dir PATH] [--project-root DIR]
#       [--release-tag TAG] [--list-stale]
#
# A row is written clean ONLY when a valid report backs it: the report named by
# the row exists under the project, names that skill and its live content
# hash, is clean, and records the current audit policy version
# (scripts/sentinel-audit-policy.json). Every other skill is written pending
# and listed by --list-stale — the path to refresh. --list-stale writes
# nothing and names every stale or missing skill.
#
# The out-dir defaults to <project-root>/docs/audits/sentinel-skills; the
# default project root is the current directory when it holds skills/, else
# this script's parent directory, so an installed plugin copy can generate
# for a project it is pointed at with --project-root.

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(pwd)"
if [[ ! -d "${project_root}/skills" ]]; then
  project_root="$(cd "${script_dir}/.." && pwd)"
fi
out_dir=""
release_tag=""
list_stale=0
py_status=0
today="$(date -u +%Y-%m-%d)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir)
      [[ $# -ge 2 ]] || { printf 'generate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      out_dir="$2"
      shift 2
      ;;
    --project-root)
      [[ $# -ge 2 ]] || { printf 'generate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      project_root="$2"
      shift 2
      ;;
    --release-tag)
      [[ $# -ge 2 ]] || { printf 'generate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      release_tag="$2"
      shift 2
      ;;
    --list-stale)
      list_stale=1
      shift
      ;;
    -h|--help)
      sed -n '1,18p' "$0"
      exit 0
      ;;
    *)
      printf 'generate-sentinel-skills-manifest: unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$out_dir" ]]; then
  out_dir="${project_root}/docs/audits/sentinel-skills"
fi

if ! command -v jq >/dev/null 2>&1; then
  printf 'generate-sentinel-skills-manifest: jq required\n' >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  printf 'generate-sentinel-skills-manifest: python3 required\n' >&2
  exit 1
fi

skills=()
while IFS= read -r skill_md; do
  skills+=("$(basename "$(dirname "$skill_md")")")
done < <(find "${project_root}/skills" -mindepth 2 -maxdepth 2 -name 'SKILL.md' -print 2>/dev/null | LC_ALL=C sort)

if [[ ${#skills[@]} -eq 0 ]]; then
  printf 'generate-sentinel-skills-manifest: no skills found under skills/\n' >&2
  exit 1
fi

policy_file="${script_dir}/sentinel-audit-policy.json"
if [[ ! -f "$policy_file" && -f "${project_root}/scripts/sentinel-audit-policy.json" ]]; then
  policy_file="${project_root}/scripts/sentinel-audit-policy.json"
fi
# A copied generator without its policy sibling (a temp fixture tree) has no
# project of its own: fall back to the policy shipped beside the source copy
# so the generator still scaffolds rows (all pending without valid reports).
if [[ ! -f "$policy_file" ]]; then
  policy_file="$(cd "${script_dir}/.." && pwd)/scripts/sentinel-audit-policy.json"
fi
if [[ ! -f "$policy_file" ]]; then
  printf 'generate-sentinel-skills-manifest: missing audit policy file (expected %s or %s)\n' "${script_dir}/sentinel-audit-policy.json" "${project_root}/scripts/sentinel-audit-policy.json" >&2
  exit 1
fi

mkdir -p "$out_dir"
manifest_file="${out_dir}/manifest.json"
existing='[]'
if [[ -f "$manifest_file" ]]; then
  existing=$(jq -c '.' "$manifest_file" 2>/dev/null || echo '[]')
fi

skills_json="$(printf "%s\n" "${skills[@]}" | jq -R . | jq -s .)"
cur_sentinel_probe="$(jq -r .sentinel_version "$policy_file")"
cur_policy_probe="$(jq -r .audit_policy_version "$policy_file")"

if [[ "$list_stale" -eq 1 ]]; then
  set +e
  python3 - "$project_root" "$policy_file" "$existing" "$skills_json" <<'PY'
import hashlib
import json
import re
import sys
from pathlib import Path

project_root = Path(sys.argv[1])
policy = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
cur_policy = str(policy.get("audit_policy_version", ""))
cur_sentinel = str(policy.get("sentinel_version", ""))
existing = json.loads(sys.argv[3])
skills = json.loads(sys.argv[4])
by_skill = {r.get("skill"): r for r in existing if isinstance(r, dict)}

def field(text, label):
    m = re.search(rf"^\*\*{re.escape(label)}:\*\*\s*`?([^`\n]+)`?", text, re.M)
    return m.group(1).strip() if m else ""

def stale_reason(name):
    live = hashlib.sha256((project_root / "skills" / name / "SKILL.md").read_bytes()).hexdigest()
    row = by_skill.get(name)
    if row is None:
        return "missing row"
    recorded = str(row.get("content_sha256") or "")
    if recorded != live:
        return "content_sha256 mismatch (skill changed or never recorded)"
    report_rel = str(row.get("audit_report") or "")
    report_path = project_root / report_rel if report_rel else None
    if not report_rel or report_path is None or not report_path.is_file():
        return "missing report"
    text = report_path.read_text(encoding="utf-8", errors="replace")
    if name not in field(text, "Skill"):
        return "report names another skill"
    if field(text, "Content-SHA256").lower() != live.lower():
        return "report hash differs"
    if field(text, "Audit policy version") != cur_policy:
        return "report audit_policy_version is stale"
    if field(text, "SENTINEL version") != cur_sentinel:
        return "report sentinel_version is stale"
    verdict = field(text, "Verdict")
    if not verdict or verdict.lower().startswith("block"):
        return "report is not clean"
    if str(row.get("status") or "") != "clean" or str(row.get("findings_open")) != "0":
        return "row is not clean"
    return ""

stale = [(n, stale_reason(n)) for n in skills]
stale = [(n, r) for n, r in stale if r]
if not stale:
    print("generate-sentinel-skills-manifest: all skills fresh")
else:
    for name, reason in stale:
        print(f"stale: {name} ({reason})")
PY
  py_status=$?
  set -e
  exit "$py_status"
fi

fresh_json="$(python3 - "$project_root" "$policy_file" "$existing" "$skills_json" <<'PY'
import hashlib
import json
import re
import sys
from pathlib import Path

project_root = Path(sys.argv[1])
policy = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
cur_policy = str(policy.get("audit_policy_version", ""))
cur_sentinel = str(policy.get("sentinel_version", ""))
existing = json.loads(sys.argv[3])
skills = json.loads(sys.argv[4])
by_skill = {r.get("skill"): r for r in existing if isinstance(r, dict)}

def field(text, label):
    m = re.search(rf"^\*\*{re.escape(label)}:\*\*\s*`?([^`\n]+)`?", text, re.M)
    return m.group(1).strip() if m else ""

def is_fresh(name):
    live = hashlib.sha256((project_root / "skills" / name / "SKILL.md").read_bytes()).hexdigest()
    row = by_skill.get(name)
    if row is None:
        return False
    if str(row.get("content_sha256") or "") != live:
        return False
    report_rel = str(row.get("audit_report") or "")
    report_path = project_root / report_rel if report_rel else None
    if not report_rel or report_path is None or not report_path.is_file():
        return False
    text = report_path.read_text(encoding="utf-8", errors="replace")
    if name not in field(text, "Skill"):
        return False
    if field(text, "Content-SHA256").lower() != live.lower():
        return False
    if field(text, "Audit policy version") != cur_policy:
        return False
    if field(text, "SENTINEL version") != cur_sentinel:
        return False
    verdict = field(text, "Verdict")
    if not verdict or verdict.lower().startswith("block"):
        return False
    return str(row.get("status") or "") == "clean" and str(row.get("findings_open")) == "0"

print(json.dumps([n for n in skills if is_fresh(n)]))
PY
)"

jq -n \
  --argjson existing "$existing" \
  --arg today "$today" \
  --arg tag "$release_tag" \
  --arg sentinel_version "$cur_sentinel_probe" \
  --arg policy_version "$cur_policy_probe" \
  --argjson skills "$skills_json" \
  --argjson fresh "$fresh_json" \
  '
  ($existing | map({key: .skill, value: .})) as $by_skill
  | ($fresh) as $fresh_list
  | [
      $skills[] as $name
      | {
          skill: $name,
          path: ("skills/" + $name + "/SKILL.md"),
          sentinel_version: $sentinel_version,
          audit_policy_version: (if ($fresh_list | index($name)) then $policy_version else "" end),
          audit_report: ("docs/audits/sentinel-skills/SENTINEL-audit-" + $name + ".md"),
          status: (if ($fresh_list | index($name)) then "clean" else "pending" end),
          verdict: (if ($fresh_list | index($name)) then ($by_skill[] | select(.key == $name) | .value.verdict // "") else "" end),
          audited_at: (if ($fresh_list | index($name)) then ($by_skill[] | select(.key == $name) | .value.audited_at // "") else "" end),
          release_tag: (if ($tag | length) > 0 then $tag elif ($by_skill | map(.key) | index($name)) then ($by_skill[] | select(.key == $name) | .value.release_tag // "") else "" end),
          findings_open: (if ($fresh_list | index($name)) then 0 else 1 end),
          agent_bundles_parity: (if ($fresh_list | index($name)) then ($by_skill[] | select(.key == $name) | .value.agent_bundles_parity // "pending") else "pending" end),
          content_sha256: (if ($fresh_list | index($name)) then ($by_skill[] | select(.key == $name) | .value.content_sha256 // "") else "" end),
          evidence_note: (if ($fresh_list | index($name)) then ($by_skill[] | select(.key == $name) | .value.evidence_note // "") else "" end)
        }
    ]
  ' > "${manifest_file}.tmp"
mv "${manifest_file}.tmp" "$manifest_file"
printf 'generate-sentinel-skills-manifest: wrote %s (%s skills)\n' "$manifest_file" "${#skills[@]}"
