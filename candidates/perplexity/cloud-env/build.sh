#!/usr/bin/env bash
# build.sh: generate cloud-env/setup-script.sh from the skill folder candidates/perplexity/perplexity/.
#
#   build.sh              rewrite setup-script.sh
#   build.sh --out FILE   write FILE instead
#   build.sh --check      exit 1 when setup-script.sh differs from what would be generated
#
# setup-script.sh is setup-script.tmpl with three values filled in:
#   @PAYLOAD@      the skill folder as a base64 bzip2 tar. The tar is deterministic: files sorted by relative path,
#                  fixed mtime (1980-01-01), owner and group 0, mode 0644 or 0755, ustar format, node_modules
#                  and *.skill left out; bzip2 at level 9. Inside a work tree the files are the tracked ones
#                  (git ls-files), so local junk never enters; otherwise every file except .DS_Store,
#                  __pycache__ and *.pyc.
#   @PAYLOAD_SHA@  sha256 of the bzip2 file (checked by the script before it unpacks anything).
#   @CONTENT_SHA@  sha256 over the same files sorted by relative path: path, NUL, file bytes, NUL (the rule of
#                  dev/solution-research/build.sh). The script stamps it into .content-sha256 and uses it
#                  to skip a reinstall.
# Exit codes: 0 ok, 1 --check found a difference, 2 usage error.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SRC="$HERE/../perplexity"
TMPL="$HERE/setup-script.tmpl"
DEST="$HERE/setup-script.sh"
OUT="$DEST"
CHECK=0

while [ $# -gt 0 ]; do
  case "$1" in
    --out)
      [ $# -ge 2 ] || { echo "build.sh: --out needs a file" >&2; exit 2; }
      OUT="$2"; shift 2 ;;
    --check) CHECK=1; shift ;;
    -h|--help) awk 'NR > 1 { if ($0 ~ /^#/) print substr($0, 3); else exit }' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "build.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
[ -f "$SRC/SKILL.md" ] || { echo "build.sh: $SRC/SKILL.md not found" >&2; exit 2; }
[ -f "$TMPL" ] || { echo "build.sh: $TMPL not found" >&2; exit 2; }

render() {
  python3 -B -I - "$SRC" "$TMPL" "$1" <<'PYEOF'
import base64, bz2, hashlib, io, os, sys, tarfile

src, tmpl, out = sys.argv[1:4]
import subprocess

JUNK_DIRS = {"node_modules", "__pycache__"}


def junk(rel):
    parts = rel.split("/")
    return (bool(JUNK_DIRS & set(parts[:-1])) or parts[-1] == ".DS_Store"
            or parts[-1].endswith((".pyc", ".skill")))


rels = None
try:
    listed = subprocess.run(["git", "-C", src, "ls-files", "-z", "--", "."], capture_output=True, check=True).stdout
    rels = [r for r in listed.decode().split("\0") if r and os.path.isfile(os.path.join(src, r))]
except (OSError, subprocess.CalledProcessError):
    rels = None
if not rels:
    rels = []
    for base, dirs, names in os.walk(src):
        dirs[:] = sorted(d for d in dirs if d not in JUNK_DIRS)
        rels.extend(os.path.relpath(os.path.join(base, n), src).replace(os.sep, "/") for n in names)
rels = sorted(r for r in rels if not junk(r))

content = hashlib.sha256()
buf = io.BytesIO()
with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as tar:
    for r in rels:
        full = os.path.join(src, r)
        data = open(full, "rb").read()
        content.update(r.encode() + b"\0" + data + b"\0")
        info = tarfile.TarInfo(r)
        info.size = len(data)
        info.mtime = 315532800
        info.uid = info.gid = 0
        info.uname = info.gname = ""
        info.mode = 0o755 if os.stat(full).st_mode & 0o111 else 0o644
        tar.addfile(info, io.BytesIO(data))
payload = bz2.compress(buf.getvalue(), 9)
b64 = base64.encodebytes(payload).decode().rstrip("\n")
text = open(tmpl).read()
text = (text.replace("@CONTENT_SHA@", content.hexdigest())
            .replace("@PAYLOAD_SHA@", hashlib.sha256(payload).hexdigest())
            .replace("@PAYLOAD@", b64))
with open(out, "w") as f:
    f.write(text)
PYEOF
}

if [ "$CHECK" = 1 ]; then
  tmp="$(mktemp)"
  trap 'rm -f "$tmp"' EXIT
  render "$tmp"
  if cmp -s "$tmp" "$DEST"; then
    echo "setup-script.sh is up to date"
  else
    echo "build.sh: setup-script.sh is stale: run candidates/perplexity/cloud-env/build.sh" >&2
    exit 1
  fi
else
  render "$OUT"
  chmod +x "$OUT" 2>/dev/null || true
  echo "wrote $OUT"
fi
