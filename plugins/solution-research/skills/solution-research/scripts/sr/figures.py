"""G8: every decimal figure in a report must come from numbers.json or sit inside a nocheck span.

A nocheck span opens with `<!-- nocheck: reason -->` and closes at `<!-- /nocheck -->`; without a closing marker it
runs to the end of the paragraph (the next blank line). Version numbers, URLs and link targets are not figures.
"""
import re

_OPEN = re.compile(r"<!--\s*nocheck:(.*?)-->", re.S)
_CLOSE = re.compile(r"<!--\s*/nocheck\s*-->")
_FIGURE = re.compile(r"(?<![\w.])(\d+\.\d+)(?![\w]|\.\d)")


def _blank(text, a, b):
    return text[:a] + re.sub(r"[^\n]", " ", text[a:b]) + text[b:]


def _line(text, pos):
    return text.count("\n", 0, pos) + 1


def strip_nocheck(text):
    """(text with nocheck spans blanked, [errors])."""
    errs, opens = [], list(_OPEN.finditer(text))
    for n, m in enumerate(opens):
        if not m.group(1).strip():
            errs.append(f"line {_line(text, m.start())}: nocheck without a reason")
            text = _blank(text, m.start(), m.end())
            continue
        nxt = opens[n + 1].start() if n + 1 < len(opens) else len(text)
        close = _CLOSE.search(text, m.end())
        if close and close.start() < nxt:
            end = close.end()
        else:
            para = text.find("\n\n", m.end())
            end = len(text) if para < 0 else para
        text = _blank(text, m.start(), end)
    return text, errs


def flatten_numbers(obj):
    """All numeric leaves of a numbers.json 'numbers' object."""
    if isinstance(obj, bool):
        return []
    if isinstance(obj, (int, float)):
        return [obj]
    if isinstance(obj, dict):
        return [n for v in obj.values() for n in flatten_numbers(v)]
    if isinstance(obj, list):
        return [n for v in obj for n in flatten_numbers(v)]
    return []


def check(report_text, numbers):
    """Errors for decimal figures not found in numbers (a list of numbers)."""
    text, errs = strip_nocheck(report_text)
    text = re.sub(r"<!--.*?-->", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
    text = re.sub(r"https?://[^\s)>\]]+", " ", text)
    text = re.sub(r"\]\([^)]*\)", "] ", text)
    text = re.sub(r"(?<=\d),(?=\d{3}\b)", "", text)
    values = [abs(v) for v in numbers]
    for n, line in enumerate(text.split("\n"), 1):
        for m in _FIGURE.finditer(line):
            s = m.group(1)
            d, f = len(s.split(".")[1]), float(s)
            if not any(abs(round(v, d) - f) < 1e-9 for v in values):
                errs.append(f"line {n}: figure {s} is not in numbers.json")
    return errs
