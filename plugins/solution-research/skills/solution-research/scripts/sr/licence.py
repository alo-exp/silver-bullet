"""G3: licence records (licence/<slug>.json)."""
import json
import os

CLASSES = ["O", "P", "I", "Fail"]
_MOVING_REFS = {"main", "master", "head", "trunk", "develop", "default", "latest"}


def check(run_dir, slug, cfg):
    """Errors for licence/<slug>.json (empty list = admitted and complete)."""
    if not cfg["licence"]["enabled"]:
        return []
    path = os.path.join(run_dir, "licence", f"{slug}.json")
    if not os.path.exists(path):
        return [f"licence/{slug}.json not found"]
    with open(path, encoding="utf-8") as f:
        rec = json.load(f)
    errs, cls = [], rec.get("class")
    if cls not in CLASSES:
        errs.append(f"class {cls!r} is not one of {', '.join(CLASSES)}")
    quotes = [q if isinstance(q, str) else (q or {}).get("quote", "") for q in rec.get("quotes", [])]
    if not any(q.strip() for q in quotes):
        errs.append("no quote of the licence grant")
    limit = cfg["evidence"]["quote_max_words"]
    for n, q in enumerate(quotes, 1):
        if len(q.split()) > limit:
            errs.append(f"quote {n} is {len(q.split())} words (limit {limit})")
    ref = str(rec.get("pinned_ref") or "").strip()
    if not ref or ref.lower() in _MOVING_REFS:
        errs.append(f"pinned_ref {ref!r} is not a pinned tag or commit")
    if not (rec.get("sublicence_scan") is True or rec.get("sub_licences")):
        errs.append("sub-licence scan not done")
    if cls == "Fail":
        errs.append("class Fail: never rated (record excluded:licence-not-admitted)")
    elif cls in CLASSES:
        use = cfg["run"]["use_case"]
        if cls not in cfg["licence"]["admitted_classes"].get(use, CLASSES[:3]):
            errs.append(f"class {cls} is not admitted for use case {use}")
    return errs
