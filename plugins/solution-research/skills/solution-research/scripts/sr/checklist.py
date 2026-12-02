"""G2: checklist structure and the source-capability mapping.

checklist.json is a list of {id, group, weight, item}. checklist/sources/<slug>.json lists capabilities with a cap_id.
checklist/mapping.json places each capability: {"mappings": [{cap_id, item}|{cap_id, status, item?, reason?}]} or the
same as a dict keyed by cap_id. status absorbed needs an item; dropped needs a reason.
"""
import glob
import hashlib
import json
import os


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def checklist_hash(items):
    return hashlib.sha256(json.dumps(items, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def _mapping_entries(raw):
    if isinstance(raw, dict) and "mappings" in raw:
        return list(raw["mappings"])
    if isinstance(raw, dict):
        return [dict(v, cap_id=k) for k, v in raw.items()]
    return list(raw)


def check(run_dir, cfg):
    """(errors, sha256 of the canonical checklist)."""
    path = os.path.join(run_dir, "checklist.json")
    if not os.path.exists(path):
        return ["checklist.json not found"], ""
    items = _read(path)
    if not items:
        return ["checklist.json is empty"], ""
    errs, seen = [], set()
    weights = list(cfg["weights"])
    for c in items:
        i = c.get("id")
        if not i:
            errs.append("item without id")
            continue
        if i in seen:
            errs.append(f"{i}: duplicate id")
        seen.add(i)
        if not c.get("group"):
            errs.append(f"{i}: missing group")
        if c.get("weight") not in cfg["weights"]:
            errs.append(f"{i}: weight {c.get('weight')!r} not in {weights}")
        if not (c.get("item") or "").strip():
            errs.append(f"{i}: missing item text")
    mpath = os.path.join(run_dir, "checklist", "mapping.json")
    if os.path.exists(mpath):
        caps = {}
        for p in sorted(glob.glob(os.path.join(run_dir, "checklist", "sources", "*.json"))):
            for cap in _read(p).get("capabilities", []):
                caps[cap["cap_id"]] = p
        placed = {}
        for e in _mapping_entries(_read(mpath)):
            cid = e.get("cap_id")
            placed[cid] = placed.get(cid, 0) + 1
            if cid not in caps:
                errs.append(f"mapping: {cid} is not a source capability")
            if e.get("item") and e["item"] not in seen:
                errs.append(f"mapping: {cid} maps to unknown item {e['item']}")
            status = e.get("status")
            if status == "dropped" and not (e.get("reason") or "").strip():
                errs.append(f"mapping: {cid} dropped without a reason")
            elif status == "absorbed" and not e.get("item"):
                errs.append(f"mapping: {cid} absorbed without an item")
            elif status not in ("absorbed", "dropped") and not e.get("item"):
                errs.append(f"mapping: {cid} has no item")
        for cid in caps:
            if placed.get(cid, 0) == 0:
                errs.append(f"mapping: {cid} not placed")
            elif placed[cid] > 1:
                errs.append(f"mapping: {cid} placed {placed[cid]} times")
    return errs, checklist_hash(items)
