#!/usr/bin/env python3
"""Strip rendering noise from a scraped Perplexity answer.

Two kinds of line are dropped, and nothing else:
- citation chips: a short lowercase line that is a domain ("cdc.gov",
  "en.wikipedia.org"), or a name or domain followed by a count
  ("artificialanalysis +2", "nature.com +1"). File names such as
  "package.json" are kept.
- KaTeX glyph runs: Perplexity renders math with KaTeX, which scrapes as one
  glyph per line. A run of three or more consecutive lines of one or two
  characters is dropped when one of its lines is a math operator ("=", "+",
  "^" ...). Lone short lines, and runs without an operator (closing braces,
  "fi", numbers), are kept.

Fenced code blocks are copied verbatim. Outside them the paragraph structure is
kept: blank lines between paragraphs stay (a run of three or more becomes one),
and markdown links are left as they are. Leading and trailing blank lines are
removed.

usage: python3 clean.py <raw_answer.md> [> cleaned.md]
"""
import re
import sys

USAGE = "usage: python3 clean.py <raw_answer.md> [> cleaned.md]"

FENCE = re.compile(r" {0,3}(`{3,}|~{3,})(.*)")
DOMAIN_CHIP = re.compile(r"[a-z0-9-]+(?:\.[a-z0-9-]+)*\.([a-z]{2,24})")
COUNT_CHIP = re.compile(r"(?=[a-z0-9.-]*[a-z])[a-z0-9.-]+\s*\+\d+")
MAX_CHIP_CHARS = 64
# A "domain" ending in one of these is a file name, not a citation chip.
FILE_EXTENSIONS = {
    "json", "js", "mjs", "cjs", "ts", "tsx", "jsx", "md", "txt", "py", "sh", "yml", "yaml", "toml", "lock", "html",
    "htm", "css", "csv", "xml", "pdf", "png", "jpg", "jpeg", "gif", "svg", "log", "cfg", "ini", "conf", "rb", "go",
    "rs", "java", "kt", "swift", "cpp", "hpp", "sql", "env", "zip", "gz", "tar", "docx", "xlsx", "pptx",
}
MATH_GLYPHS = set("=+-−×÷±·⋅^<>≤≥≠≈→∑∏∫√∞∂∈/")


def is_chip(s):
    if len(s) > MAX_CHIP_CHARS:
        return False
    if COUNT_CHIP.fullmatch(s):
        return True
    m = DOMAIN_CHIP.fullmatch(s)
    return bool(m) and m.group(1) not in FILE_EXTENSIONS


def classify(lines):
    """Returns (kind, line) pairs; kind is "code" inside a fenced block (fence lines included), else "blank" or "text".

    An unclosed fence runs to the end of the text, as in CommonMark.
    """
    items = []
    fence = None
    for line in lines:
        m = FENCE.match(line)
        if fence:
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence) and m.group(2).strip() == "":
                fence = None
            items.append(("code", line))
        elif m and not (m.group(1)[0] == "`" and "`" in m.group(2)):
            fence = m.group(1)
            items.append(("code", line))
        elif line.strip() == "":
            items.append(("blank", line))
        else:
            items.append(("text", line))
    return items


def katex_runs(items):
    """Returns the indexes of the lines in KaTeX glyph runs."""

    def is_glyph(item):
        return item[0] == "text" and len(item[1].strip()) <= 2

    drop = set()
    i = 0
    while i < len(items):
        if not is_glyph(items[i]):
            i += 1
            continue
        j = i
        while j < len(items) and is_glyph(items[j]):
            j += 1
        if j - i >= 3 and any(set(line.strip()) <= MATH_GLYPHS for _, line in items[i:j]):
            drop.update(range(i, j))
        i = j
    return drop


def main(argv):
    if len(argv) != 2:
        print(USAGE, file=sys.stderr)
        return 2
    with open(argv[1], encoding="utf-8") as f:
        text = f.read()
    lines = text.split("\n")
    if lines and lines[-1] == "":  # the newline that ends the file does not start a line of its own
        lines.pop()

    items = classify(lines)
    glyphs = katex_runs(items)
    kept = [
        (kind, line)
        for k, (kind, line) in enumerate(items)
        if k not in glyphs and not (kind == "text" and is_chip(line.strip()))
    ]

    out = []
    blank_run = 0
    for kind, line in kept:
        if kind == "blank":
            blank_run += 1
            continue
        if out and blank_run:  # between two paragraphs; blank lines before the first or after the last are dropped
            out.extend([""] * (1 if blank_run >= 3 else blank_run))
        blank_run = 0
        out.append(line)
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
