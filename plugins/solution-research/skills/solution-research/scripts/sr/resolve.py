"""Resolve every cell from the original rating, the independent verification, adjudication and consistency rulings.

Precedence per cell: original < verifier (confirmed keeps the original, a dispute needs a ruling) < adjudication <
consistency. Every ruling is applied; a ruling on a verifier-confirmed cell is applied too and reported as a warning
(config adjudication_over_confirmed "ignore" restores the older rule of keeping the confirmed cell).
"""
import glob
import os
import re
from urllib.parse import urlparse

from sr import final, rubric


class ResolveError(Exception):
    def __init__(self, errors):
        self.errors = list(errors)
        super().__init__("; ".join(self.errors))


_FILE = re.compile(r"^(?P<slug>.+?)(?:-(?P<part>[A-Z][A-Z0-9]*))?$")
_CONSISTENCY = re.compile(r"^consistency.*\.out\.json$")


def _evidence_rule(cell):
    if cell["level"] in final.POSITIVE and not (cell.get("url") and cell.get("quote")):
        cell["level"] = "unverified"
    return cell


def _apply_consistency(cell, item):
    """Override a cell with a consistency ruling; evidence comes from the ruling when it supplies it."""
    cell = dict(cell, level=item["final_level"], source="consistency")
    if "final_addon" in item:
        cell["addon"] = bool(item["final_addon"])
    for k in ("url", "quote", "rendered"):
        if item.get(k) is not None:
            cell[k] = item[k]
    return _evidence_rule(cell)


def _verifier_level(v, original):
    if v.get("verdict") == "changed" or (v.get("verdict") == "uncertain" and v.get("new_level")):
        return v.get("new_level") or original
    return original


_FLAGS = (("entitlement_gated", "entitlement-gated (licence key, paywall or plan check)"),
          ("enterprise_path", "enterprise path (separate non-admitted licence)"))


def _licence_scope(cell, sources, patterns, entitlement="none"):
    """Hard rule: code behind an entitlement gate or under an enterprise path counts as none.

    With entitlement "keep" the entitlement flag is not applied: the level stands because a ruling already read the
    gate (for example a zero-price module that a free install switches on); resolve warns about every such cell.
    """
    reason = None
    for key, text in _FLAGS:
        if key == "entitlement_gated" and entitlement == "keep":
            continue
        if any(s and s.get(key) for s in sources):
            reason = text
            break
    if reason is None and cell.get("url"):
        path = urlparse(cell["url"]).path
        if any(re.search(p, path) for p in patterns):
            reason = f"enterprise path in evidence url ({path})"
    if reason and cell["level"] not in ("none", "unverified"):
        cell = dict(cell, level="none", source="licence-scope", scope_reason=reason)
    return cell


def _kept(cell, sources, slug, i, entitlement, warnings):
    """Warn about a positive cell whose entitlement flag was kept by the entitlement rule."""
    if entitlement == "keep" and cell["level"] not in ("none", "unverified") and \
            any(s and s.get("entitlement_gated") for s in sources):
        warnings.append({"slug": slug, "id": i, "kind": "entitlement-gated-kept", "level": cell["level"]})
    return cell


def resolve_cells(slug, items, verifier, rulings, consistency, mode="apply", points=None, scope_patterns=None,
                  entitlement="none"):
    """({id: cell}, [warning]) for one product. verifier None means screen-only (not verified)."""
    pts = points or rubric.POINTS
    vmap = {v["id"]: v for v in (verifier or [])}
    cells, warnings, errors = {}, [], []
    for o in items:
        i = o["id"]
        if o.get("level") not in pts:
            errors.append(f"{slug} {i}: unknown level {o.get('level')!r}")
            continue
        if verifier is None:
            cells[i] = {"level": o["level"], "addon": bool(o.get("addon")), "url": o.get("url"),
                        "quote": o.get("quote"), "rendered": o.get("rendered"), "source": "original",
                        "verified": False, "original_level": o["level"], "verifier_level": o["level"],
                        "adjudication_ignored": False}
            cells[i] = _kept(_licence_scope(cells[i], (o,), scope_patterns or [], entitlement), (o,), slug, i,
                             entitlement, warnings)
            continue
        v, a = vmap.get(i), rulings.get((slug, i))
        confirmed = bool(v) and v.get("verdict") == "confirmed"
        try:
            if confirmed and a is not None and mode == "apply":
                cell = final.resolve(o, dict(v, verdict="adjudicated-over-confirmed"), a)
                warnings.append({"slug": slug, "id": i, "kind": "adjudication-over-confirmed",
                                 "verifier_level": o["level"], "ruling_level": a["final_level"],
                                 "changes_level": a["final_level"] != o["level"]})
            else:
                cell = final.resolve(o, v, a)
        except ValueError as e:
            errors.append(f"{slug} {i}: {e}")
            continue
        ignored = bool(confirmed and a is not None and mode != "apply" and a.get("final_level") != cell["level"])
        if ignored:
            warnings.append({"slug": slug, "id": i, "kind": "adjudication-ignored", "verifier_level": o["level"],
                             "ruling_level": a["final_level"], "changes_level": True})
        cell.update(verified=True, original_level=o["level"], verifier_level=_verifier_level(v, o["level"]),
                    adjudication_ignored=ignored)
        c = consistency.get((slug, i))
        cell = _apply_consistency(cell, c) if c else cell
        cells[i] = _kept(_licence_scope(cell, (o, v, a, c), scope_patterns or [], entitlement), (o, v, a, c), slug, i,
                         entitlement, warnings)
    if errors:
        raise ResolveError(errors)
    return cells, warnings


def _read(path):
    import json
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _ruling_key(it):
    return (it.get("final_level"), bool(it.get("final_addon")), it.get("url"), it.get("quote"))


def _load_group(files, errors):
    out = {}
    for path in files:
        name = os.path.basename(path)
        for it in _read(path).get("items", []):
            key = (it["slug"], it["id"])
            if key in out and _ruling_key(out[key]) != _ruling_key(it):
                errors.append(f"conflicting rulings for {key[0]} {key[1]}: {out[key]['_file']} and {name}")
            else:
                out[key] = dict(it, _file=name)
    return out


def load_rulings(run_dir):
    """({(slug, id): ruling}, {(slug, id): ruling}) from adjudicate/*.out.json and consistency*.out.json.

    Raises ResolveError on conflicting duplicate rulings (identical duplicates are accepted).
    """
    files = sorted(glob.glob(os.path.join(run_dir, "adjudicate", "*.out.json")))
    cons = [p for p in files if _CONSISTENCY.match(os.path.basename(p))]
    adj = [p for p in files if p not in cons]
    errors = []
    rulings, consistency = _load_group(adj, errors), _load_group(cons, errors)
    if errors:
        raise ResolveError(errors)
    return rulings, consistency


def _parts(run_dir, folder):
    """{slug: [items]} merged over range parts (<slug>.json, <slug>-<RANGE>.json), later files overriding."""
    out = {}
    for path in sorted(glob.glob(os.path.join(run_dir, folder, "*.json"))):
        m = _FILE.match(os.path.basename(path)[:-5])
        merged = out.setdefault(m.group("slug"), {})
        for it in _read(path).get("items", []):
            merged[it["id"]] = it
    return {s: list(d.values()) for s, d in out.items()}


def resolve_run(run_dir, cfg):
    """Resolve every assessed product of the run folder; writes nothing. Raises ResolveError."""
    assessed, verified = _parts(run_dir, "assess"), _parts(run_dir, "verify")
    errors = []
    try:
        rulings, consistency = load_rulings(run_dir)
    except ResolveError as e:
        errors.extend(e.errors)
        rulings, consistency = {}, {}
    cells, warnings = {}, []
    for group in (rulings, consistency):
        for (slug, i), it in sorted(group.items()):
            if slug not in assessed:
                errors.append(f"ruling for unknown product {slug} ({i}) in {it['_file']}")
            elif i not in {x["id"] for x in assessed[slug]}:
                errors.append(f"ruling for unknown cell {slug} {i} in {it['_file']}")
    if errors:
        raise ResolveError(errors)
    for slug in sorted(assessed):
        try:
            cells[slug], w = resolve_cells(slug, assessed[slug], verified.get(slug), rulings, consistency,
                                           cfg["adjudication_over_confirmed"], cfg["levels"],
                                           cfg["licence"]["enterprise_path_patterns"],
                                           cfg["licence"]["entitlement_gated"])
            warnings.extend(w)
            if slug not in verified:
                warnings.extend({"slug": slug, "id": i, "kind": "ruling-on-unverified-product"}
                                for (s, i) in sorted(set(rulings) | set(consistency)) if s == slug)
        except ResolveError as e:
            errors.extend(e.errors)
    if errors:
        raise ResolveError(errors)
    return {"cells": cells, "warnings": warnings}


def run(run_dir, cfg):
    """Resolve the run and write results/latest/cells.json and warnings.json. Returns the result."""
    from sr import provenance
    res = resolve_run(run_dir, cfg)
    sha = provenance.resolve_inputs(run_dir)
    provenance.write_result(run_dir, "cells.json", {"cells": res["cells"]}, sha)
    provenance.write_result(run_dir, "warnings.json", {"warnings": res["warnings"]}, sha)
    return res
