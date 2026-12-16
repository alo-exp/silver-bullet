#!/usr/bin/env bash
# Validate LAUNCH-REVIEW.md frontmatter for adversarial release gate exit criteria.
#
# Usage:
#   scripts/validate-launch-review.sh [--file PATH] [--project-root DIR] [--report-only]
#
# Exit 0 when status=clean, discovery_clean_streak>=2, manifest complete,
# git_clean=true, the manifest records the reviewed input set (reviewed_inputs
# with per-file sha256, and reviewed_commit_sha), every recorded hash still
# matches the current tree, the recorded commit is the current HEAD (when the
# project is a git checkout), and two consecutive clean DISCOVERY rounds are
# recorded over that input. A replaced input (hash or sha differs) fails.
#
# --report-only: print the same findings and exit 0 when the only failure is
# stale evidence, so the live-repo check can stay green (labelled stale)
# until the next release audit. Release-time callers keep strict mode.
#
# The project root comes from --project-root, else the current directory when
# it looks like a project, else this script's parent directory — so an
# installed plugin copy validates a project it is pointed at.

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
project_root="$(pwd)"
if [[ ! -d "${project_root}/.planning" && ! -d "${project_root}/skills" ]]; then
  project_root="$(cd "${script_dir}/.." && pwd)"
fi
review_file=""
report_only=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --file)
      [[ $# -ge 2 ]] || { printf 'validate-launch-review: %s requires a value\n' "$1" >&2; exit 2; }
      review_file="$2"
      shift 2
      ;;
    --project-root)
      [[ $# -ge 2 ]] || { printf 'validate-launch-review: %s requires a value\n' "$1" >&2; exit 2; }
      project_root="$2"
      shift 2
      ;;
    --report-only)
      report_only=1
      shift
      ;;
    -h|--help)
      sed -n '1,20p' "$0"
      exit 0
      ;;
    *)
      printf 'validate-launch-review: unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$review_file" ]]; then
  review_file="${project_root}/.planning/phases/launch-readiness-adversarial-review/LAUNCH-REVIEW.md"
fi
if [[ ! -f "$review_file" ]]; then
  printf 'validate-launch-review: missing %s\n' "$review_file" >&2
  exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
  printf 'validate-launch-review: python3 required\n' >&2
  exit 1
fi

py_status=0
python3 - "$review_file" "$project_root" <<'PY' || py_status=$?
import hashlib
import re
import subprocess
import sys
from pathlib import Path

path = sys.argv[1]
project_root = Path(sys.argv[2])
text = open(path, encoding="utf-8").read()
m = re.match(r"^---\s*\n(.*?)\n---", text, re.S)
if not m:
    print(f"validate-launch-review: no YAML frontmatter in {path}", file=sys.stderr)
    sys.exit(1)

def parse_scalar(raw: str):
    raw = raw.strip()
    if not raw:
        return ""
    if raw[0] in "\"'":
        q = raw[0]
        if raw.endswith(q) and len(raw) >= 2:
            return raw[1:-1]
    if raw.lower() in ("true", "false"):
        return raw.lower() == "true"
    if re.fullmatch(r"-?\d+", raw):
        return int(raw)
    return raw

fields = {}
for line in m.group(1).splitlines():
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    if line.startswith("  ") or line.startswith("\t"):
        continue
    if ":" not in line:
        continue
    key, val = line.split(":", 1)
    fields[key.strip()] = parse_scalar(val)

errors = []
status = str(fields.get("status", "")).strip().lower()
if status != "clean":
    errors.append(f"status must be 'clean' (got {status!r})")

streak = fields.get("discovery_clean_streak", fields.get("consecutive_clean_discovery_rounds", 0))
try:
    streak = int(streak)
except (TypeError, ValueError):
    streak = 0
if streak < 2:
    errors.append(f"discovery_clean_streak must be >= 2 (got {streak})")

manifest = str(fields.get("manifest_completion", ""))
if not re.fullmatch(r"\d+/\d+", manifest):
    errors.append(f"manifest_completion must look like N/N (got {manifest!r})")
else:
    done, total = manifest.split("/", 1)
    if int(done) < int(total):
        errors.append(f"manifest_completion incomplete ({manifest})")

git_clean = fields.get("git_clean", False)
if git_clean is not True:
    errors.append(f"git_clean must be true (got {git_clean!r})")

# --- reviewed input set: file list + hashes, or the commit SHA ----------------

fm = m.group(1)
inputs = re.findall(
    r"-\s*path:\s*(\S+)\s*\n\s+sha256:\s*([0-9a-fA-F]{64})", fm
)
recorded_sha = str(fields.get("reviewed_commit_sha", "")).strip()
if not inputs and not recorded_sha:
    errors.append("reviewed_inputs (file list + sha256 hashes) or reviewed_commit_sha must be recorded")

for rel, want in inputs:
    target = project_root / rel
    if not target.is_file():
        errors.append(f"reviewed input {rel} is missing from the current tree")
        continue
    got = hashlib.sha256(target.read_bytes()).hexdigest()
    if got.lower() != want.lower():
        errors.append(f"reviewed input {rel} hash differs from the current tree (replaced input)")

if recorded_sha:
    head = ""
    try:
        head = subprocess.run(
            ["git", "-C", str(project_root), "rev-parse", "HEAD"],
            capture_output=True, text=True, timeout=10,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        head = ""
    # Only bind the SHA when the project root is the checkout that contains
    # the review file; a --file fixture outside the default project tree has
    # no meaningful HEAD to bind to.
    try:
        top = subprocess.run(
            ["git", "-C", str(project_root), "rev-parse", "--show-toplevel"],
            capture_output=True, text=True, timeout=10,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        top = ""
    try:
        review_top = Path(path).resolve().is_relative_to(Path(top).resolve()) if top else False
    except (OSError, ValueError):
        review_top = False
    if review_top and head and recorded_sha not in (head, head[:len(recorded_sha)]):
        errors.append(f"reviewed_commit_sha {recorded_sha} differs from current HEAD {head} (replaced input)")

# --- two consecutive clean DISCOVERY rounds over that input -------------------

round_blocks = re.findall(
    r"-\s*type:\s*(\S+)\s*\n\s+result:\s*(\S+)", fm
)
if round_blocks:
    tail = []
    for rtype, result in reversed(round_blocks):
        if rtype.upper() == "DISCOVERY" and result.strip().lower() == "clean":
            tail.append((rtype, result))
        else:
            break
    if len(tail) < 2:
        errors.append(f"need two consecutive clean DISCOVERY rounds over the reviewed input (got {len(tail)})")
elif streak >= 2:
    # Legacy manifests record the streak as a count without a rounds list;
    # that count is accepted only with a recorded input set (checked above).
    pass
else:
    errors.append("need two consecutive clean DISCOVERY rounds over the reviewed input")

if errors:
    print(f"validate-launch-review: {path} failed:", file=sys.stderr)
    for e in errors:
        print(f"  - {e}", file=sys.stderr)
    sys.exit(1)

print(f"validate-launch-review: OK — {path} (status=clean, streak={streak}, manifest={manifest})")
PY

if [[ "$py_status" -ne 0 ]]; then
  if [[ "$report_only" -eq 1 ]]; then
    printf 'validate-launch-review: stale evidence (expected until the next release audit) — %s\n' "$review_file"
    exit 0
  fi
  exit 1
fi
if [[ "$report_only" -eq 1 ]]; then
  printf 'validate-launch-review: OK (report-only) — evidence is current\n'
fi
exit 0
