"""A small complete run folder (3 products x 12 items x 2 groups) used by the gate, CLI and end-to-end tests.

Hand-computed values (points native 3, partial 2, integration 1; weights must 3, should 2, nice 1; 36 weighted
points per group, 72 in all): alpha 31/36 + 4/36 = 35/72 = 48.6, beta 6/36 + 35/36 = 41/72 = 56.9,
gamma 24/36 + 24/36 = 48/72 = 66.7.
"""
import os
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import config, manifest, quotes

CHECKLIST = [
    {"id": "A1", "group": "Alpha-group", "weight": "must", "item": "a1"},
    {"id": "A2", "group": "Alpha-group", "weight": "must", "item": "a2"},
    {"id": "A3", "group": "Alpha-group", "weight": "should", "item": "a3"},
    {"id": "A4", "group": "Alpha-group", "weight": "should", "item": "a4"},
    {"id": "A5", "group": "Alpha-group", "weight": "nice", "item": "a5"},
    {"id": "A6", "group": "Alpha-group", "weight": "nice", "item": "a6"},
    {"id": "B1", "group": "Beta-group", "weight": "must", "item": "b1"},
    {"id": "B2", "group": "Beta-group", "weight": "must", "item": "b2"},
    {"id": "B3", "group": "Beta-group", "weight": "should", "item": "b3"},
    {"id": "B4", "group": "Beta-group", "weight": "should", "item": "b4"},
    {"id": "B5", "group": "Beta-group", "weight": "nice", "item": "b5"},
    {"id": "B6", "group": "Beta-group", "weight": "nice", "item": "b6"},
]
N, P, I, Z = "native", "partial", "integration", "none"
LEVELS = {
    "alpha": [N, N, N, P, N, Z, Z, Z, P, Z, Z, Z],
    "beta": [Z, P, Z, Z, Z, Z, N, N, N, N, P, N],
    "gamma": [P] * 12,
}
TIERS = {"alpha": "Established", "beta": "Maintained", "gamma": "Early"}
CONFIG = {
    "run": {"mode": "rigorous", "use_case": "own-business", "reference_product": "", "snapshot_date": "2026-11-29"},
    "primary_predicate": {"required_items": ["A1"], "min_level": "partial"},
    "connectors": {"pairs": [["alpha", "beta"]]},
    "combination": {"enabled": True, "max_size": 2, "top": 5},
    "calibration": {"reference_slug": "gamma", "items": ["A1", "B1"], "max_disagreement_share": 0.3},
}
RANGES = (("A", 0, 6), ("B", 6, 12))


def url(slug):
    return f"https://{slug}.test/docs"


def quote(slug, i):
    return f"{slug} {i} is supported"


def assess_items(slug, levels):
    out = []
    for c, lv in zip(CHECKLIST, levels):
        i = c["id"]
        out.append(fx.item(i, lv, url=url(slug), quote=quote(slug, i), addon=False,
                           note=None if lv != "none" else "searched the docs and the code, nothing found"))
    return out


def build(run, overrides=None, levels=None):
    """Write a complete, gate-passing run folder (before resolve, quotes and compile)."""
    cfg = dict(CONFIG, **(overrides or {}))
    fx.write_json(os.path.join(run, "run-config.json"), cfg)
    fx.write_text(os.path.join(run, "preregistration.md"), "# Preregistration\nMini run.\n")
    fx.write_json(os.path.join(run, "checklist.json"), CHECKLIST)
    rows = [{"slug": s, "name": s.title(), "key": f"{s}.test", "disposition": "rated"} for s in LEVELS]
    rows.append({"slug": "delta", "name": "Delta", "key": "delta.test", "disposition": "excluded:out-of-category",
                 "evidence": "a different product category"})
    fx.write_json(os.path.join(run, "ledger.json"), {"rows": rows})
    cal = {"A": [{"id": "A1", "level": P}], "B": [{"id": "B1", "level": P}]}
    for slug, lv in (levels or LEVELS).items():
        items = assess_items(slug, lv)
        lines = "\n".join(quote(slug, c["id"]) for c in CHECKLIST)
        quotes.write_page(run, slug, url(slug), lines, "2026-11-29T00:00:00Z")
        for rng, a, b in RANGES:
            fx.write_json(os.path.join(run, "assess", f"{slug}-{rng}.json"),
                          {"slug": slug, "range": rng, "calibration": cal[rng], "items": items[a:b],
                           "blocked": [], "security_notes": []})
            fx.write_json(os.path.join(run, "verify", f"{slug}-{rng}.json"), {"slug": slug, "range": rng, "items": [
                {"id": it["id"], "original_level": it["level"], "verdict": "confirmed", "url": None, "quote": None}
                for it in items[a:b]]})
        fx.write_json(os.path.join(run, "licence", f"{slug}.json"), {
            "class": "O", "quotes": [f"{slug} is released under an open licence"], "pinned_ref": "v1.0.0",
            "sublicence_scan": True})
        fx.write_json(os.path.join(run, "maturity", f"{slug}.json"), {"tier": TIERS[slug]})
    manifest.init(run, approved_by="tester")
    return config.load(run)
