#!/usr/bin/env bash
# build.sh: build dist/solution-research.skill and lint the package.
#
#   build.sh                  build, lint, run the unit tests (exit 1 on any failure, and no package is left behind)
#   build.sh --out FILE       write the package to FILE instead of dist/solution-research.skill
#   build.sh --skip-tests     skip the unittest step (the lint still runs; used by the tests of this script)
#   build.sh --list [DIR]     print the shipped files of a skill folder (default: the skill folder), one per line
#   build.sh --sha256 [DIR]   print the content hash of a skill folder (the value install.sh stamps into a Codex copy)
#
# The skill folder is plugins/solution-research/skills/solution-research in this repository, or $SR_SKILL_DIR when set (tests use it).
# The package is a zip with one top-level folder, solution-research/. Shipped files are every file under the skill
# folder except: tests/ and __pycache__/ folders, .git/, *.pyc, .DS_Store, DESIGN.md and .content-sha256.
# The content hash is sha256 over the shipped files sorted by relative path; for each file it takes the relative path,
# a NUL byte, the file bytes and a NUL byte.
# Exit codes: 0 ok, 1 lint or test failure, 2 usage error.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
NAME="solution-research"
SKILL="${SR_SKILL_DIR:-$ROOT/../../plugins/$NAME/skills/$NAME}"
OUT="$ROOT/dist/$NAME.skill"
SKIP_TESTS=0
MODE=build
TARGET=""

usage() {
  awk 'NR > 1 { if ($0 ~ /^#/) print substr($0, 3); else exit }' "${BASH_SOURCE[0]}"
}

read -r -d '' PY <<'PYEOF' || true
import hashlib
import json
import os
import re
import sys
import zipfile

NAME = "solution-research"
EXCLUDED_DIRS = {"__pycache__", "tests", ".git"}
EXCLUDED_FILES = {".DS_Store", "DESIGN.md", ".content-sha256"}
FORBIDDEN = [
    ("machine path /Users/", re.compile(r"/Users/\S*")),
    ("machine path /private/tmp", re.compile(r"/private/tmp\S*")),
    ("machine path claude-501", re.compile(r"claude-501\S*")),
    ("model name", re.compile(r"\b(?:opus|sonnet|haiku)\b|gpt-\S*", re.I)),
]
REF = re.compile(r"(?<![\w./<{>-])((?:references|assets|scripts|stages|briefs)/[\w./-]*\.[A-Za-z0-9]+)(?![\w/<{>-])")
LINK = re.compile(r"\]\(([^)\s#]+)(?:#[^)]*)?\)")


def shipped(skill_dir):
    out = []
    for base, dirs, names in os.walk(skill_dir):
        dirs[:] = sorted(d for d in dirs if d not in EXCLUDED_DIRS)
        for n in sorted(names):
            if n in EXCLUDED_FILES or n.endswith(".pyc"):
                continue
            out.append(os.path.relpath(os.path.join(base, n), skill_dir).replace(os.sep, "/"))
    return sorted(out)


def digest(skill_dir):
    h = hashlib.sha256()
    for rel in shipped(skill_dir):
        h.update(rel.encode("utf-8") + b"\0")
        with open(os.path.join(skill_dir, rel), "rb") as f:
            h.update(f.read())
        h.update(b"\0")
    return h.hexdigest()


def build_zip(skill_dir, out):
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for rel in shipped(skill_dir):
            full = os.path.join(skill_dir, rel)
            info = zipfile.ZipInfo(f"{NAME}/{rel}", date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = ((0o755 if os.stat(full).st_mode & 0o111 else 0o644) | 0o100000) << 16
            with open(full, "rb") as f:
                z.writestr(info, f.read())


def frontmatter(text):
    m = re.match(r"---\r?\n(.*?)\r?\n---[ \t]*(?:\r?\n|$)", text, re.S)
    if not m:
        return None
    fm = {}
    for line in m.group(1).split("\n"):
        kv = re.match(r"([A-Za-z_][\w-]*):[ \t]*(.*)$", line)
        if not kv:
            continue
        value = kv.group(2).strip()
        if value.startswith('"'):
            try:
                value = json.loads(value)
            except ValueError:
                value = value.strip('"')
        elif len(value) > 1 and value.startswith("'") and value.endswith("'"):
            value = value[1:-1]
        fm[kv.group(1)] = value
    return fm


def lint(zip_path):
    ok, bad = [], []
    z = zipfile.ZipFile(zip_path)
    names = [n for n in z.namelist() if not n.endswith("/")]
    nameset = set(names)
    tops = {n.split("/")[0] for n in names}

    # layout
    if tops != {NAME}:
        bad.append(f"layout: the package must have one top-level folder {NAME}/, found {sorted(tops)}")
    leaked = [n for n in names if set(n.split("/")[:-1]) & EXCLUDED_DIRS
              or n.rsplit("/", 1)[-1] in EXCLUDED_FILES or n.endswith(".pyc")]
    if leaked:
        bad.append("layout: files that must not ship: " + ", ".join(leaked[:5]))
    if f"{NAME}/SKILL.md" not in nameset:
        bad.append("layout: SKILL.md is missing")
        return ok, bad, names
    if tops == {NAME} and not leaked:
        ok.append(f"layout ok: one top-level folder {NAME}/, {len(names)} files, no tests, caches or DESIGN.md")

    skill = z.read(f"{NAME}/SKILL.md").decode("utf-8")

    # frontmatter and description
    fm = frontmatter(skill)
    if fm is None:
        bad.append("frontmatter: SKILL.md must start with a --- block holding name and description")
    else:
        name, desc = fm.get("name"), fm.get("description")
        if name is None:
            bad.append("frontmatter: name is missing")
        elif name != NAME:
            bad.append(f"frontmatter: name {name!r} does not equal the folder name {NAME!r}")
        else:
            ok.append(f"frontmatter ok: name {name!r} equals the folder name")
        if desc is None:
            bad.append("description: missing from the frontmatter")
        else:
            problems = []
            if len(desc) > 1024:
                problems.append(f"description is {len(desc)} characters, the limit is 1024")
            if "<" in desc or ">" in desc:
                problems.append("description contains an angle bracket (< or >)")
            bad.extend(problems)
            if not problems:
                ok.append(f"description ok: {len(desc)} characters (limit 1024), no angle brackets")

    # length
    n_lines = len(skill.rstrip("\n").split("\n"))
    if n_lines >= 500:
        bad.append(f"SKILL.md has {n_lines} lines, it must be under 500")
    else:
        ok.append(f"lines ok: SKILL.md has {n_lines} lines (under 500)")

    # relative references from SKILL.md and references/
    checked, missing = 0, []
    docs = [n for n in names if n == f"{NAME}/SKILL.md" or (n.startswith(f"{NAME}/references/") and n.endswith(".md"))]
    for doc in sorted(docs):
        text = z.read(doc).decode("utf-8", "replace")
        targets = set(REF.findall(text))
        targets |= {t for t in LINK.findall(text) if "://" not in t and not t.startswith(("mailto:", "/", "#"))}
        for target in sorted(targets):
            checked += 1
            bases = [os.path.dirname(doc), f"{NAME}", f"{NAME}/references"]
            if not any(os.path.normpath(os.path.join(b, target)).replace(os.sep, "/") in nameset for b in bases):
                missing.append(f"{doc[len(NAME) + 1:]}: {target}")
    if missing:
        bad.extend(f"references: missing file referenced from {m}" for m in missing)
    else:
        ok.append(f"references ok: {checked} relative file references resolve")

    # forbidden strings
    hits, scanned = [], 0
    for n in sorted(names):
        try:
            text = z.read(n).decode("utf-8")
        except UnicodeDecodeError:
            continue
        scanned += 1
        for number, line in enumerate(text.split("\n"), 1):
            for label, pattern in FORBIDDEN:
                for m in pattern.finditer(line):
                    hits.append(f"forbidden: {n[len(NAME) + 1:]}:{number}: {label} {m.group(0)!r}")
    if hits:
        bad.extend(hits[:20])
        if len(hits) > 20:
            bad.append(f"forbidden: {len(hits) - 20} more")
    else:
        ok.append(f"forbidden strings ok: no machine paths or model names in {scanned} text files")
    return ok, bad, names


def main(argv):
    mode = argv[0]
    if mode == "list":
        print("\n".join(shipped(argv[1])))
    elif mode == "sha256":
        print(digest(argv[1]))
    elif mode == "package":
        skill_dir, part = argv[1], argv[2]
        build_zip(skill_dir, part)
        ok, bad, _ = lint(part)
        for line in ok:
            print("lint " + line)
        for line in bad:
            print("lint FAIL " + line)
        return 1 if bad else 0
    elif mode == "summary":
        path = argv[1]
        with zipfile.ZipFile(path) as z:
            names = [n for n in z.namelist() if not n.endswith("/")]
        counts = {}
        for n in names:
            parts = n.split("/")
            key = "/".join(parts[1:3]) + "/" if len(parts) > 3 else ("/".join(parts[1:2]) + "/" if len(parts) > 2 else "(root)")
            counts[key] = counts.get(key, 0) + 1
        with open(path, "rb") as f:
            sha = hashlib.sha256(f.read()).hexdigest()
        print(f"zip listing: {len(names)} files under {NAME}/: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))
        print(f"zip size: {os.path.getsize(path)} bytes, sha256 {sha}")
    return 0


sys.exit(main(sys.argv[1:]))
PYEOF

py() { python3 -B -I -c "$PY" "$@"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --out)
      [ $# -ge 2 ] || { echo "build.sh: --out needs a file" >&2; exit 2; }
      OUT="$2"; shift 2 ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --list|--sha256)
      MODE="${1#--}"; shift
      if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then TARGET="$1"; shift; fi ;;
    -h|--help) usage; exit 0 ;;
    *) echo "build.sh: unknown option $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$MODE" = list ] || [ "$MODE" = sha256 ]; then
  dir="${TARGET:-$SKILL}"
  [ -d "$dir" ] || { echo "build.sh: not a folder: $dir" >&2; exit 2; }
  py "$MODE" "$dir"
  exit 0
fi

[ -f "$SKILL/SKILL.md" ] || { echo "build.sh: $SKILL/SKILL.md not found" >&2; exit 2; }
mkdir -p "$(dirname "$OUT")"
PART="$OUT.partial"
rm -f "$PART"
rc=0

echo "build: $NAME -> $OUT"
py package "$SKILL" "$PART" || rc=1

if [ "$SKIP_TESTS" = 1 ]; then
  echo "unittest: SKIPPED (--skip-tests); a release build must not skip it"
elif [ ! -d "$ROOT/tests" ]; then
  echo "unittest FAIL: no tests/ folder next to build.sh"
  rc=1
else
  log="$(mktemp)"
  if (cd "$ROOT" && PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests) >"$log" 2>&1; then
    echo "unittest ok: $(grep -E '^Ran ' "$log" | head -n 1), $(grep -E '^OK' "$log" | head -n 1)"
  else
    echo "unittest FAIL: the suite did not pass; last lines follow"
    tail -n 40 "$log"
    rc=1
  fi
  rm -f "$log"
fi

if [ "$rc" -ne 0 ]; then
  rm -f "$PART" "$OUT"
  echo "build FAILED: no package written"
  exit 1
fi
mv "$PART" "$OUT"
py summary "$OUT"
echo "build ok: $OUT"
