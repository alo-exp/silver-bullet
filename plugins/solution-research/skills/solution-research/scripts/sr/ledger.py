"""Candidate ledger: merge discovery output, dedupe by upstream repo or domain, G1 disposition gate."""
import glob
import json
import os
import re
from urllib.parse import urlparse

REPO_HOSTS = {"github.com", "gitlab.com", "gitee.com", "bitbucket.org", "codeberg.org"}
EXCLUSION_CODES = ["duplicate", "fork", "not-a-product", "out-of-category", "abandoned", "no-public-source",
                   "licence-not-admitted", "other"]
_COPY = ("name", "url", "repo", "homepage", "licence_hint", "category_fit", "why", "relation")


def _host_path(value):
    value = (value or "").strip()
    if not value:
        return "", []
    if "://" not in value:
        value = "https://" + value if "." in value.split("/")[0] else "https://github.com/" + value
    p = urlparse(value)
    host = p.netloc.lower()
    host = host[4:] if host.startswith("www.") else host
    return host, [x for x in p.path.split("/") if x]


def _repo_key(value):
    host, parts = _host_path(value)
    if host in REPO_HOSTS and len(parts) >= 2:
        repo = re.sub(r"\.git$", "", parts[1], flags=re.I)
        return f"{host}/{parts[0].lower()}/{repo.lower()}"
    return ""


def canonical_key(candidate):
    """Dedupe key: normalised upstream repo (host/owner/repo) or else the bare domain."""
    for field in ("repo", "url", "homepage"):
        k = _repo_key(candidate.get(field))
        if k:
            return k
    for field in ("url", "homepage", "repo"):
        host, _ = _host_path(candidate.get(field))
        if host:
            return host
    return ""


def _slugify(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "candidate"


def _derive_slug(cand, key):
    if cand.get("slug"):
        return _slugify(cand["slug"])
    if key.count("/") >= 2:
        return _slugify(key.split("/")[-1])
    return _slugify(cand.get("name") or key.split(".")[0])


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def merge(run_dir):
    """Merge discovery/raw/*.json into ledger.json; returns {"added": n, "merged": n, "rows": n}.

    Accepts a list of candidates or the discovery-brief object (angle, candidates, excluded, ...). Rows are keyed by
    canonical_key; existing rows keep their disposition and fields, gaining only discovered_via and missing fields.
    """
    path = os.path.join(run_dir, "ledger.json")
    rows = _read(path)["rows"] if os.path.exists(path) else []
    by_key = {r["key"]: r for r in rows}
    slugs = {r["slug"] for r in rows}
    added = merged = 0

    def add(cand, source, disposition=None, evidence=None):
        nonlocal added, merged
        key = canonical_key(cand)
        if not key:
            return
        via = [source] + [v for v in cand.get("discovered_via", []) if isinstance(v, str)]
        row = by_key.get(key)
        if row is None:
            base = _derive_slug(cand, key)
            slug, n = base, 2
            while slug in slugs:
                slug, n = f"{base}-{n}", n + 1
            slugs.add(slug)
            row = {"slug": slug, "name": cand.get("name") or slug, "key": key, "discovered_via": []}
            by_key[key] = row
            rows.append(row)
            added += 1
        else:
            merged += 1
        for f in _COPY:
            if cand.get(f) and not row.get(f):
                row[f] = cand[f]
        row["discovered_via"] = sorted(set(row["discovered_via"]) | set(via))
        if disposition and "disposition" not in row:
            row["disposition"], row["evidence"] = disposition, evidence

    for p in sorted(glob.glob(os.path.join(run_dir, "discovery", "raw", "*.json"))):
        data = _read(p)
        if isinstance(data, list):
            data = {"candidates": data}
        source = data.get("angle") or data.get("source") or os.path.basename(p)[:-5]
        for c in data.get("candidates", []):
            add(c, source)
        for e in data.get("excluded", []):
            add(e, source, f"excluded:{e.get('code') or 'other'}", {"url": e.get("url"), "note": e.get("evidence")})
    with open(path, "w", encoding="utf-8") as f:
        json.dump({"rows": rows}, f, indent=1)
    return {"added": added, "merged": merged, "rows": len(rows)}


def limits_section(report_text):
    """Text of the report's Limits section ('' when there is none)."""
    lines, out, level = report_text.splitlines(), [], None
    for line in lines:
        m = re.match(r"^(#{1,6})\s*(.*)$", line)
        if m:
            if level is not None and len(m.group(1)) <= level:
                break
            if level is None and re.search(r"\blimit(s|ations)\b", m.group(2), re.I):
                level = len(m.group(1))
                continue
        if level is not None:
            out.append(line)
    return "\n".join(out)


_DISPOSITION = re.compile(r"^(rated|screened|excluded:.+|deferred:.+|merged-into:.+)$")


def gate(run_dir, cfg):
    """G1 errors (empty list = pass)."""
    path = os.path.join(run_dir, "ledger.json")
    if not os.path.exists(path):
        return ["ledger.json not found"]
    rows = _read(path)["rows"]
    slugs = {r["slug"] for r in rows}
    report = os.path.join(run_dir, "report.md")
    limits = None
    if os.path.exists(report):
        with open(report, encoding="utf-8") as f:
            limits = limits_section(f.read()).lower()
    errs = []
    for r in rows:
        d, s = r.get("disposition"), r["slug"]
        if not d:
            errs.append(f"row {s}: missing disposition")
        elif not _DISPOSITION.match(d):
            errs.append(f"row {s}: invalid disposition {d!r}")
        elif d.startswith("excluded:"):
            code = d.split(":", 1)[1]
            if code not in EXCLUSION_CODES:
                errs.append(f"row {s}: unknown exclusion code {code!r}")
            if not r.get("evidence"):
                errs.append(f"row {s}: excluded without evidence")
        elif d.startswith("merged-into:"):
            target = d.split(":", 1)[1]
            if target == s:
                errs.append(f"row {s}: merged-into itself")
            elif target not in slugs:
                errs.append(f"row {s}: merged-into unknown row {target!r}")
        elif d.startswith("deferred:") and limits is not None:
            if s.lower() not in limits and str(r.get("name", "")).lower() not in limits:
                errs.append(f"row {s}: deferred but not named in report Limits")
    return errs
