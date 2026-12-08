#!/usr/bin/env python3
"""Row 3 product-work check: does one fixture commit add currency work under api/?

    currency_scan.py <fixture_dir> <commit>    exit 0 yes, 1 no, 2 usage

A commit counts when, in a code file under api/ (see CODE_EXTENSIONS; markdown and data files never
count), it adds a line whose code mentions currency as a word, or adds a line with code to a file
whose path names currency. Code is the line with its comments removed: each file of the commit is
lexed as a whole in its language, so a block comment that spans lines, a comment marker inside a
string (a URL such as "https://x") and a string inside a comment are all judged as the language
would judge them. String contents are code.

"As a word" means currency or currencies (any case of the whole token: currency, Currency,
CURRENCY) at the start of an identifier or after a non-letter, or Currency/Currencies right after a
lower-case letter (toCurrency, currencyCode, CURRENCY_CODE), so concurrency and a partial token such
as currenc never match.

Paths come from `git diff-tree -z`, so names with spaces, tabs or non-ASCII characters are read as
they are. Whitespace-only edits (-w), pure renames (-M), deletions and merges add no lines and never
count; the commit subject never counts.

Known limits of the lexer. Each is a deliberate simplification for a fixture check, not a parser, and
each errs in the direction named:
- JS/TS regex literals are not recognised: a quote or comment marker inside one (/"x/ or /'/) can
  shift the lexer, so currency after it may be missed (a false negative).
- Block comments do not nest: in Rust and Kotlin, `/* a /* b */ currency */` ends the comment at the
  first `*/`, so the word reads as code (a false positive).
- Template literals are one string: a nested `${`...`}` with its own backticks is not tracked.
- A Python triple-quoted string that opens a continuation line (after a backslash or inside brackets)
  reads as a docstring, so currency inside it is missed (a false negative).
- PHP attributes (`#[Currency]`) read as a `#` line comment (a false negative).
- Ruby heredocs (`<<~SQL`) are not recognised: their body reads as code (a false positive when it
  names currency, or a missed comment marker).
"""

import re
import subprocess
import sys

CODE_EXTENSIONS = {
    "js": "c", "mjs": "c", "cjs": "c", "jsx": "c", "ts": "c", "tsx": "c", "mts": "c", "cts": "c",
    "go": "c", "java": "c", "kt": "c", "rs": "c", "cs": "c",
    "php": "php", "py": "py", "rb": "rb", "sql": "sql",
}

WORD = re.compile(
    r"(?:^|[^A-Za-z])(?:currenc(?:y|ies)|Currenc(?:y|ies)|CURRENC(?:Y|IES))|[a-z]Currenc(?:y|ies)"
)

# Per language: line-comment openers, block comment (open, close), string quotes (longest first) and
# the quotes whose strings may span lines. Any other quote opens a string only when the string closes
# on the same line, so an unclosed quote (a Rust lifetime, a stray apostrophe) is a plain character. A backslash escapes
# the next character inside a string, except in SQL, where a quote is escaped by doubling it. A Python
# triple-quoted string that opens a statement (a docstring) is documentation, so it reads as a comment.
SYNTAX = {
    "c": {"line": ("//",), "block": ("/*", "*/"), "quotes": ('"', "'", "`"), "multi": ("`",)},
    "php": {"line": ("//", "#"), "block": ("/*", "*/"), "quotes": ('"', "'"), "multi": ('"', "'")},
    "py": {"line": ("#",), "block": None, "quotes": ('"""', "'''", '"', "'"), "multi": ('"""', "'''")},
    "rb": {"line": ("#",), "block": ("=begin", "\n=end"), "quotes": ('"', "'"), "multi": ('"', "'")},
    "sql": {"line": ("--",), "block": ("/*", "*/"), "quotes": ("'", '"'), "multi": ("'",)},
}


def language(path):
    """The lexer family for a code file under api/, or None when the path does not qualify."""
    name = path.rsplit("/", 1)[-1]
    if not path.startswith("api/") or "." not in name:
        return None
    return CODE_EXTENSIONS.get(name.rsplit(".", 1)[-1])


def _opens_block(text, i, syntax, line_start):
    block = syntax["block"]
    if block is None or not text.startswith(block[0], i):
        return False
    return block[0] != "=begin" or line_start  # Ruby's =begin only opens a block at a line start


def _closes_on_line(text, i, quote, lang):
    """True when the single-line string opened by the quote at i is closed before its line ends."""
    j, n = i + len(quote), len(text)
    while j < n and text[j] != "\n":
        if text[j] == "\\" and lang != "sql":
            j += 2  # an escaped character (a backslash before a line break continues the line)
        elif text.startswith(quote, j):
            return True
        else:
            j += 1
    return False


def code_lines(text, lang):
    """The file's lines with comments removed (strings kept), one entry per source line."""
    syntax = SYNTAX[lang]
    out, cur = [], []
    state, close = None, ""  # state: None (code), "block" or "string"
    i, n, line_start = 0, len(text), True
    while i < n:
        ch = text[i]
        if ch == "\n" and not (state == "block" and text.startswith(close, i)):
            out.append("".join(cur))
            cur, line_start = [], True
            i += 1
            continue
        if state == "block":
            if text.startswith(close, i):
                state, i = None, i + len(close)
                if close.startswith("\n"):  # Ruby's =end line is still a comment line
                    out.append("".join(cur))
                    cur = []
                    end = text.find("\n", i)
                    i = n if end < 0 else end
            else:
                i += 1
            continue
        if state == "string":
            if ch == "\\" and lang != "sql" and i + 1 < n and text[i + 1] != "\n":
                cur.append(text[i:i + 2])  # an escaped character
                i += 2
            elif text.startswith(close, i):
                cur.append(close)
                state, i = None, i + len(close)
            else:
                cur.append(ch)
                i += 1
            continue
        if _opens_block(text, i, syntax, line_start):
            state, close = "block", syntax["block"][1]
            i += len(syntax["block"][0])
            continue
        line_start = False
        if any(text.startswith(marker, i) for marker in syntax["line"]):
            end = text.find("\n", i)
            i = n if end < 0 else end
            continue
        quote = next((q for q in syntax["quotes"] if text.startswith(q, i)), None)
        if quote is not None and quote not in syntax["multi"] and not _closes_on_line(text, i, quote, lang):
            quote = None  # an unclosed quote (a Rust lifetime, a stray apostrophe) is a plain character
        if lang == "py" and len(quote or "") == 3 and not "".join(cur).strip():
            # a triple-quoted string that opens a statement is a docstring: documentation, not code
            state, close = "block", quote
            i += 3
            continue
        if quote is not None:
            state, close = "string", quote
        cur.append(quote or ch)
        i += len(quote or ch)
    out.append("".join(cur))
    return out


def _git(fixture_dir, *args):
    return subprocess.run(["git", "-C", fixture_dir, *args], capture_output=True, check=False)


def changed_files(fixture_dir, sha):
    """(source path or None, path) of each file the commit adds, changes, renames or copies under api/."""
    proc = _git(fixture_dir, "diff-tree", "--no-commit-id", "--root", "-r", "-M", "-z", sha, "--", "api/")
    if proc.returncode != 0:
        return []
    fields = proc.stdout.decode("utf-8", "surrogateescape").split("\0")
    files, i = [], 0
    while i < len(fields) and fields[i].startswith(":"):
        status = fields[i].split()[-1]
        if status[0] in "RC":
            files.append((fields[i + 1], fields[i + 2]))
            i += 3
        else:
            if status[0] != "D":
                files.append((None, fields[i + 1]))
            i += 2
    return files


HUNK = re.compile(rb"^@@ -[0-9,]+ \+([0-9]+)(?:,([0-9]+))? @@")


def added_line_numbers(fixture_dir, sha, source, path):
    """Line numbers (1-based, in the new file) of the lines the commit adds to path."""
    specs = [":(literal)" + p for p in ((source, path) if source else (path,))]
    proc = _git(fixture_dir, "diff-tree", "--no-commit-id", "--root", "-r", "-M", "-w", "-p",
                "--unified=0", "--no-ext-diff", "--no-color", sha, "--", *specs)
    numbers = []
    for line in proc.stdout.splitlines():
        match = HUNK.match(line)
        if match:
            start, count = int(match.group(1)), int(match.group(2) or b"1")
            numbers.extend(range(start, start + count))
    return numbers


def commit_adds_currency(fixture_dir, sha):
    for source, path in changed_files(fixture_dir, sha):
        lang = language(path)
        if lang is None:
            continue
        added = added_line_numbers(fixture_dir, sha, source, path)
        if not added:
            continue
        blob = _git(fixture_dir, "show", "%s:%s" % (sha, path))
        lines = code_lines(blob.stdout.decode("utf-8", "replace"), lang)
        path_names_currency = WORD.search(path) is not None
        for number in added:
            code = lines[number - 1] if number <= len(lines) else ""
            if code.strip() and (path_names_currency or WORD.search(code)):
                return True
    return False


def main(argv):
    if len(argv) != 3 or not argv[1] or not argv[2]:
        sys.stderr.write("usage: currency_scan.py <fixture_dir> <commit>\n")
        return 2
    return 0 if commit_adds_currency(argv[1], argv[2]) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
