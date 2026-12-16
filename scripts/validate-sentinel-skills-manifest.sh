#!/usr/bin/env bash
# Validate docs/audits/sentinel-skills/manifest.json for release gate completion.
#
# Usage:
#   scripts/validate-sentinel-skills-manifest.sh [--manifest PATH] [--project-root DIR]
#       [--expected-count N] [--release-tag TAG] [--report-only]
#
# Strict mode (the release gate): the manifest skill set must EQUAL the set of
# skills/*/SKILL.md in the project (missing, extra, duplicated and renamed
# rows all fail with a named reason). Every row must be status=clean with
# findings_open=0, its content_sha256 must match the live SKILL.md, and its
# audit_report must exist, name that same skill and hash, be clean, and record
# the current audit policy version (scripts/sentinel-audit-policy.json next to
# this script). An unchanged skill with a valid referenced prior report passes
# without a re-audit; a report made under an older policy version fails, so a
# policy change invalidates affected cached proof.
#
# --report-only: print the same findings and exit 0 when the only failure is
# stale evidence, so the live-repo check can stay green (labelled stale)
# until the next release audit. Release-time callers keep strict mode.
#
# The project root comes from --project-root, else the current directory when
# it holds skills/, else this script's parent directory — so an installed
# plugin copy validates a project it is pointed at.

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(pwd)"
if [[ ! -d "${project_root}/skills" ]]; then
  project_root="$(cd "${script_dir}/.." && pwd)"
fi
manifest_file=""
expected_count=""
release_tag=""
report_only=0
explicit_project_root=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --manifest)
      [[ $# -ge 2 ]] || { printf 'validate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      manifest_file="$2"
      shift 2
      ;;
    --project-root)
      [[ $# -ge 2 ]] || { printf 'validate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      project_root="$2"
      explicit_project_root=1
      shift 2
      ;;
    --expected-count)
      [[ $# -ge 2 ]] || { printf 'validate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      expected_count="$2"
      shift 2
      ;;
    --release-tag)
      [[ $# -ge 2 ]] || { printf 'validate-sentinel-skills-manifest: %s requires a value\n' "$1" >&2; exit 2; }
      release_tag="$2"
      shift 2
      ;;
    --report-only)
      report_only=1
      shift
      ;;
    -h|--help)
      sed -n '1,24p' "$0"
      exit 0
      ;;
    *)
      printf 'validate-sentinel-skills-manifest: unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$manifest_file" ]]; then
  manifest_file="${project_root}/docs/audits/sentinel-skills/manifest.json"
fi
if [[ ! -f "$manifest_file" ]]; then
  printf 'validate-sentinel-skills-manifest: missing %s\n' "$manifest_file" >&2
  exit 1
fi

# When only --manifest was given, derive the project root from the manifest
# path (.../docs/audits/sentinel-skills/manifest.json) so the skill-set and
# hash checks run against that project, not the cwd or the plugin tree.
if [[ "$explicit_project_root" != "1" && "$manifest_file" == */docs/audits/sentinel-skills/manifest.json ]]; then
  derived_root="${manifest_file%/docs/audits/sentinel-skills/manifest.json}"
  if [[ -d "${derived_root}/skills" ]]; then
    project_root="$derived_root"
  fi
fi

policy_file="${script_dir}/sentinel-audit-policy.json"
if [[ ! -f "$policy_file" ]]; then
  policy_file="${project_root}/scripts/sentinel-audit-policy.json"
fi
if [[ ! -f "$policy_file" ]]; then
  printf 'validate-sentinel-skills-manifest: missing audit policy file (expected %s or %s)\n' "${script_dir}/sentinel-audit-policy.json" "${project_root}/scripts/sentinel-audit-policy.json" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  printf 'validate-sentinel-skills-manifest: jq required\n' >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  printf 'validate-sentinel-skills-manifest: python3 required\n' >&2
  exit 1
fi
if ! jq empty "$manifest_file" >/dev/null 2>&1; then
  printf 'validate-sentinel-skills-manifest: invalid JSON in %s\n' "$manifest_file" >&2
  exit 1
fi
if ! jq empty "$policy_file" >/dev/null 2>&1; then
  printf 'validate-sentinel-skills-manifest: invalid JSON in %s\n' "$policy_file" >&2
  exit 1
fi

py_status=0
python3 - "$project_root" "$manifest_file" "$policy_file" "$expected_count" "$release_tag" <<'PY' || py_status=$?
import hashlib
import json
import re
import sys
from collections import Counter
from pathlib import Path

project_root = Path(sys.argv[1])
manifest_file = Path(sys.argv[2])
policy_file = Path(sys.argv[3])
expected_count = sys.argv[4]
release_tag = sys.argv[5]

policy = json.loads(policy_file.read_text(encoding="utf-8"))
cur_policy = str(policy.get("audit_policy_version", ""))
cur_sentinel = str(policy.get("sentinel_version", ""))

_raw = json.loads(manifest_file.read_text(encoding="utf-8"))
if isinstance(_raw, dict):
    # legacy object form {key: row}: each value is a row; the key is the skill
    # name when the row itself carries no skill field.
    rows = []
    for _k, _v in _raw.items():
        if isinstance(_v, dict):
            _r = dict(_v)
            _r.setdefault("skill", _k)
            rows.append(_r)
        else:
            rows.append({"skill": _k})
elif isinstance(_raw, list):
    rows = _raw
else:
    rows = []

errors = []
stale = []

def err(skill, msg):
    errors.append(f"{skill}: {msg}")

actual = sorted(
    p.parent.name
    for p in (project_root / "skills").glob("*/SKILL.md")
) if (project_root / "skills").is_dir() else []

names = [(r.get("skill") if isinstance(r, dict) else None) for r in rows]
counts = Counter(n for n in names if n)
for name in sorted(counts):
    if counts[name] > 1:
        err(name, f"duplicated row ({counts[name]} rows for one skill)")
for name in sorted(set(actual) - counts.keys()):
    err(name, "missing row for existing skill")
for name in sorted(counts.keys() - set(actual)):
    err(name, "extra row: no such skill (renamed?)")
if expected_count != "" and len(rows) != int(expected_count):
    err("manifest", f"expected {expected_count} rows, found {len(rows)}")

def field(report_text, label):
    m = re.search(rf"^\*\*{re.escape(label)}:\*\*\s*`?([^`\n]+)`?", report_text, re.M)
    return m.group(1).strip() if m else ""

for row in rows:
    if not isinstance(row, dict):
        continue
    skill = str(row.get("skill") or "?")
    status = str(row.get("status") or "")
    if status != "clean":
        err(skill, f"status is {status!r}, not clean")
    try:
        findings_open = int(row.get("findings_open"))
    except (TypeError, ValueError):
        findings_open = None
    if findings_open != 0:
        err(skill, f"findings_open is {row.get('findings_open')!r}, not 0")
    if release_tag and str(row.get("release_tag") or "") != release_tag:
        err(skill, f"release_tag is {row.get('release_tag')!r}, not {release_tag!r}")
    skill_md = project_root / "skills" / skill / "SKILL.md"
    if not skill_md.is_file():
        continue  # already reported as an extra row
    live_hash = hashlib.sha256(skill_md.read_bytes()).hexdigest()
    recorded = str(row.get("content_sha256") or "")
    if recorded != live_hash:
        err(skill, f"content_sha256 mismatch (recorded {recorded[:12] or 'empty'}…, live {live_hash[:12]}…)")
        continue
    report_rel = str(row.get("audit_report") or "")
    report_path = project_root / report_rel if report_rel else None
    if not report_rel or report_path is None or not report_path.is_file():
        err(skill, f"missing report file {report_rel or '(no audit_report)'}")
        continue
    text = report_path.read_text(encoding="utf-8", errors="replace")
    named = field(text, "Skill")
    if skill not in named:
        err(skill, f"report {report_rel} names skill {named!r}, not this skill")
        continue
    rep_hash = field(text, "Content-SHA256")
    if rep_hash.lower() != live_hash.lower():
        err(skill, f"report {report_rel} records a different content hash")
        continue
    rep_policy = field(text, "Audit policy version")
    if rep_policy != cur_policy:
        err(skill, f"report audit_policy_version is {rep_policy!r}, current policy is {cur_policy!r}")
        continue
    rep_sentinel = field(text, "SENTINEL version")
    if rep_sentinel != cur_sentinel:
        err(skill, f"report sentinel_version is {rep_sentinel!r}, current is {cur_sentinel!r}")
        continue
    verdict = field(text, "Verdict")
    if not verdict or verdict.lower().startswith("block"):
        err(skill, f"report is not clean (verdict {verdict!r})")
        continue

# Legacy sweep lines (kept for callers that grep the old summary format):
for row in rows:
    if isinstance(row, dict):
        _st = str(row.get("status") or "missing")
        _fo = row.get("findings_open")
        _tag = str(row.get("release_tag") or "")
        if _st != "clean" or str(_fo) != "0" or (release_tag and _tag != release_tag):
            print(f"validate-sentinel-skills-manifest: {row.get('skill') or '?'}: status={_st} findings_open={_fo if _fo is not None else 'missing'} release_tag={_tag}", file=sys.stderr)

for e in errors:
    print(f"validate-sentinel-skills-manifest: {e}", file=sys.stderr)
if errors:
    sys.exit(1)
print(
    f"validate-sentinel-skills-manifest: OK — {len(rows)}/{len(actual)} clean rows in {manifest_file}"
)
PY

if [[ "$py_status" -ne 0 ]]; then
  if [[ "$report_only" -eq 1 ]]; then
    printf 'validate-sentinel-skills-manifest: stale evidence (expected until the next release audit) — %s\n' "$manifest_file"
    exit 0
  fi
  exit 1
fi
if [[ "$report_only" -eq 1 ]]; then
  printf 'validate-sentinel-skills-manifest: OK (report-only) — evidence is current\n'
fi
exit 0
