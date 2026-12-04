"""Quote evidence: word limit, page snapshots, offline and live re-checks.

Page snapshots live at pages/<slug>/<sha1(url)>.txt: line 1 the URL, line 2 fetched_at, line 3 the rendered flag
("rendered: true" or "rendered: false"), then the page text.
"""
import hashlib
import os

from sr import rubric
from sr.verify_quotes import quote_match

_GOOD = {"ok", "ok-loose"}
PASSING = _GOOD | {"saved-text"}      # results that satisfy the quote gate (saved-text is the offline match)


def word_count(quote):
    return len((quote or "").split())


def page_path(run_dir, slug, url):
    return os.path.join(run_dir, "pages", slug, hashlib.sha1(url.encode("utf-8")).hexdigest() + ".txt")


def write_page(run_dir, slug, url, text, fetched_at, rendered=False):
    path = page_path(run_dir, slug, url)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(f"{url}\n{fetched_at}\nrendered: {'true' if rendered else 'false'}\n{text}")
    return path


def read_page(run_dir, slug, url):
    path = page_path(run_dir, slug, url)
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    flag = lines[2].split(":")[-1].strip().lower() if len(lines) > 2 else ""
    return {"url": lines[0], "fetched_at": lines[1] if len(lines) > 1 else "",
            "rendered": flag in ("true", "1", "yes", "rendered"), "text": "\n".join(lines[3:])}


def check_text(quote, text, max_words=30, offline=True):
    """Result for one quote against page text: ok, ok-loose, saved-text, quote-not-found, quote-too-long, no-quote."""
    if not (quote or "").strip():
        return "no-quote"
    if word_count(quote) > max_words:
        return "quote-too-long"
    found = quote_match(quote, text)
    if found is None:
        return "quote-not-found"
    if offline:
        return "saved-text"
    return "ok" if found == "exact" else "ok-loose"


def check_cell(run_dir, slug, cell, max_words=30, offline=True, fetcher=None):
    """Result for one cell: as check_text plus no-saved-text and fetch-failed."""
    url, quote = cell.get("url"), cell.get("quote")
    if not url or not (quote or "").strip():
        return "no-quote"
    if word_count(quote) > max_words:
        return "quote-too-long"
    if offline:
        page = read_page(run_dir, slug, url)
        if page is None:
            return "no-saved-text"
        return check_text(quote, page["text"], max_words, True)
    text, _err = fetcher(url)
    if text is None:
        return "fetch-failed"
    import datetime
    write_page(run_dir, slug, url, text, datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))
    return check_text(quote, text, max_words, False)


def effective_level(cell, result, points=None):
    """(level, evidence) for a cell after its quote check (see rubric.effective)."""
    item = {"id": cell.get("id"), "level": cell["level"], "rendered": cell.get("rendered")}
    if result == "quote-too-long":  # rejected outright: rendered pages do not excuse an over-long quote
        item["rendered"] = False
    if result in _GOOD:
        return rubric.effective(item, result, False, points)
    return rubric.effective(item, None, result == "saved-text", points)


def check_run(run_dir, cells, cfg, offline=True, fetcher=None):
    """{"results": {slug: {id: result}}, "summary": {result: count}} for every positive cell."""
    positive = rubric.positive_levels(cfg["levels"])
    limit = cfg["evidence"]["quote_max_words"]
    results, summary = {}, {}
    for slug in sorted(cells):
        for i in sorted(cells[slug]):
            c = cells[slug][i]
            if c["level"] not in positive:
                continue
            res = check_cell(run_dir, slug, c, limit, offline, fetcher)
            results.setdefault(slug, {})[i] = res
            summary[res] = summary.get(res, 0) + 1
    return {"results": results, "summary": summary}


def run(run_dir, cfg, offline=True, fetcher=None):
    """Check every positive cell of results/latest/cells.json and write results/latest/quotes.json."""
    from sr import provenance
    cells = provenance.read_result(run_dir, "cells.json")
    if cells is None:
        raise FileNotFoundError("results/latest/cells.json not found: run resolve first")
    out = check_run(run_dir, cells["cells"], cfg, offline, fetcher)
    provenance.write_result(run_dir, "quotes.json", dict(out, mode="offline" if offline else "live"),
                            provenance.cells_sha(run_dir))
    return out
