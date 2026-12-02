"""Schema and semantic checks for agent output files (every output may also carry security_notes)."""
import datetime
import json
import os
import re

from sr import config, ledger, rubric, schema

_NOTES = {"security_notes": {"type": "array"}}
_ITEMS = {"type": "array", "items": {"type": "object", "required": ["id"]}}
SCHEMAS = {
    "assess": {"type": "object", "required": ["items"], "properties": dict(_NOTES, items={
        "type": "array", "items": {"type": "object", "required": ["id", "level"],
                                   "properties": {"id": {"type": "string"}, "level": {"type": "string"}}}})},
    "verify": {"type": "object", "required": ["items"], "properties": dict(_NOTES, items={
        "type": "array", "items": {"type": "object", "required": ["id", "verdict"]}})},
    "adjudicate": {"type": "object", "required": ["items"], "properties": dict(_NOTES, items={
        "type": "array", "items": {"type": "object", "required": ["slug", "id", "final_level"]}})},
    "discovery": {"type": "object", "properties": dict(_NOTES, candidates={"type": "array"}, excluded={"type": "array"})},
    "checklist-source": {"type": "object", "required": ["capabilities"],
                         "properties": dict(_NOTES, capabilities={"type": "array", "items": {
                             "type": "object", "required": ["cap_id", "text"]}})},
    "inventory": {"type": "object", "required": ["slug", "version_pin", "docs_toc"],
                  "properties": dict(_NOTES, version_pin={"type": "object"}, docs_toc={"type": "array"})},
    "facts": {"type": "object", "required": ["snapshot_date", "created_at"]},
    "licence": {"type": "object", "required": ["class"],
                "properties": {"class": {"enum": ["O", "P", "I", "Fail"]}}},
    "ledger-row": {"type": "object", "required": ["slug"],
                   "properties": {"disposition": {"type": "string",
                                                  "pattern": ledger._DISPOSITION.pattern}}},
}
_VERDICTS = ["confirmed", "changed", "uncertain"]
_RELATION = re.compile(r"^(product|fork-of:.+|module-of:.+)$")
_POSITIVE_NOTE = "positive level needs url and quote"


def detect_kind(data):
    if not isinstance(data, dict):
        return None
    items = data.get("items")
    if isinstance(items, list):
        first = items[0] if items and isinstance(items[0], dict) else {}
        if "verdict" in first:
            return "verify"
        if "final_level" in first:
            return "adjudicate"
        return "assess"
    if "capabilities" in data:
        return "checklist-source"
    if any(k in data for k in ("candidates", "excluded", "angle")):
        return "discovery"
    if "version_pin" in data or "docs_toc" in data:
        return "inventory"
    if "snapshot_date" in data and "created_at" in data:
        return "facts"
    if "class" in data and "pinned_ref" in data:
        return "licence"
    if "slug" in data and "key" in data:
        return "ledger-row"
    return None


def _expected(rng, checklist):
    ids = [c["id"] for c in checklist]
    if not rng or not ids or not all(re.match(r"[A-Z]", i) for i in ids):
        return None
    lo, hi = rng[0], rng[-1]
    return {i for i in ids if lo <= i[0] <= hi}


def _iso(s):
    try:
        datetime.date.fromisoformat(str(s)[:10])
        return True
    except ValueError:
        return False


def _positive(level, pts):
    return level in rubric.positive_levels(pts)


def _quote_errs(label, quote, limit):
    n = len((quote or "").split())
    return [f"{label}: quote is {n} words (limit {limit})"] if n > limit else []


def _rows(items, cfg, rng, checklist, key, level_key, label, verb):
    """Shared checks for assess/verify/adjudicate rows: duplicates, range coverage, evidence."""
    pts, limit = cfg["levels"], cfg["evidence"]["quote_max_words"]
    errs, seen = [], {}
    for it in items:
        if not isinstance(it, dict) or "id" not in it:
            continue
        name = label(it)
        seen[name] = seen.get(name, 0) + 1
        level = it.get(level_key)
        if level is not None and level not in pts:
            errs.append(f"{name}: unknown level {level!r}")
        elif level is not None and _positive(level, pts) and not (it.get("url") and it.get("quote")):
            errs.append(f"{name}: {_POSITIVE_NOTE}")
        errs.extend(_quote_errs(name, it.get("quote"), limit))
    errs.extend(f"{n}: appears {c} times" for n, c in seen.items() if c > 1)
    want = _expected(rng, checklist) if checklist and verb else None
    if want is not None:
        for i in sorted(want - set(seen)):
            errs.append(f"{i}: missing from range {rng}")
        for i in sorted(set(seen) - want):
            errs.append(f"{i}: not in range {rng}")
    return errs


def validate_data(data, cfg, kind=None, checklist=None):
    """(kind, errors) for a parsed agent output."""
    kind = kind or detect_kind(data)
    if kind is None:
        return None, ["cannot tell what kind of agent output this is (use --kind)"]
    errs = schema.validate(data, SCHEMAS[kind])
    if kind in ("assess", "verify", "adjudicate", "checklist-source"):
        key = "capabilities" if kind == "checklist-source" else "items"
        if not isinstance(data.get(key), list):
            return kind, errs
        need = {"adjudicate": ("slug", "id"), "checklist-source": ("cap_id",)}.get(kind, ("id",))
        data = dict(data, **{key: [r for r in data[key] if isinstance(r, dict) and all(k in r for k in need)]})
    elif errs:
        return kind, errs
    pts, limit = cfg["levels"], cfg["evidence"]["quote_max_words"]
    rng = data.get("range")
    if kind == "assess":
        errs += _rows(data["items"], cfg, rng, checklist, "id", "level", lambda it: it["id"], True)
    elif kind == "verify":
        errs += _rows(data["items"], cfg, rng, checklist, "id", "new_level", lambda it: it["id"], True)
        for it in data["items"]:
            if it.get("verdict") not in _VERDICTS:
                errs.append(f"{it['id']}: verdict {it.get('verdict')!r} not in {_VERDICTS}")
            elif it["verdict"] == "changed" and not it.get("new_level"):
                errs.append(f"{it['id']}: verdict changed needs new_level")
    elif kind == "adjudicate":
        errs += _rows(data["items"], cfg, None, None, "id", "final_level", lambda it: f"{it['slug']} {it['id']}", False)
    elif kind == "discovery":
        for n, c in enumerate(data.get("candidates", [])):
            if not (c.get("url") or c.get("repo")):
                errs.append(f"candidates[{n}]: needs url or repo")
            if c.get("relation") and not _RELATION.match(c["relation"]):
                errs.append(f"candidates[{n}].relation: {c['relation']!r} is not product, fork-of:<slug> or module-of:<slug>")
        for n, e in enumerate(data.get("excluded", [])):
            if e.get("code") not in ledger.EXCLUSION_CODES:
                errs.append(f"excluded[{n}]: unknown code {e.get('code')!r}")
            if not e.get("evidence"):
                errs.append(f"excluded[{n}]: needs evidence")
    elif kind == "checklist-source":
        seen = set()
        for c in data["capabilities"]:
            cid = c["cap_id"]
            if cid in seen:
                errs.append(f"{cid}: duplicate cap_id")
            seen.add(cid)
            if not (c.get("url") and c.get("quote")):
                errs.append(f"{cid}: needs url and quote")
            errs.extend(_quote_errs(cid, c.get("quote"), limit))
    elif kind == "facts":
        for k in ("snapshot_date", "created_at", "last_commit_at"):
            if k in data and not _iso(data[k]):
                errs.append(f"{k}: {data[k]!r} is not an ISO date")
    return kind, errs


def validate_file(path, cfg=None, run_dir=None, kind=None):
    """(kind, errors) for an agent output file."""
    if not os.path.exists(path):
        return kind, [f"file not found: {path}"]
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except ValueError as e:
        return kind, [f"file is not valid JSON: {e}"]
    checklist = None
    if run_dir:
        if cfg is None and os.path.exists(os.path.join(run_dir, "run-config.json")):
            cfg = config.load(run_dir)
        cl = os.path.join(run_dir, "checklist.json")
        if os.path.exists(cl):
            with open(cl, encoding="utf-8") as f:
                checklist = json.load(f)
    return validate_data(data, cfg or config.defaults(), kind, checklist)
