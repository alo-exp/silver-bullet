"""Rubric scoring for the marketing-automation feature matrix.

Levels: native 3, partial 2, integration 1, none 0, unverified 0.
Item weights: must 3, should 2, nice 1. Scores are percentages of the weighted maximum.
"""
POINTS = {"native": 3, "partial": 2, "integration": 1, "none": 0, "unverified": 0}
WEIGHTS = {"must": 3, "should": 2, "nice": 1}
NEEDS_QUOTE = {"native", "partial", "integration"}
GOOD = {"ok", "ok-loose"}


def positive_levels(points=None):
    """Levels worth more than zero points: they need a quote."""
    return {k for k, v in (points or POINTS).items() if v > 0}


def effective(item, check_result, saved_match, points=None):
    """(level, evidence) where evidence is verified | saved-text | failed | none."""
    points = points or POINTS
    lv = item.get("level")
    if lv not in points:
        raise ValueError(f"unknown level {lv!r} for {item.get('id')}")
    if lv not in positive_levels(points):
        return lv, "none"
    if check_result in GOOD:
        return lv, "verified"
    if saved_match or item.get("rendered"):
        return lv, "saved-text"
    return "unverified", "failed"


def score(checklist, levels, points=None, weights=None):
    points, weights = points or POINTS, weights or WEIGHTS
    best = max(points.values())
    got, top = {}, {}
    for c in checklist:
        w = weights[c["weight"]]
        g = c["group"]
        top[g] = top.get(g, 0) + best * w
        got[g] = got.get(g, 0) + points[levels.get(c["id"], "unverified")] * w
    pct = lambda a, b: round(100 * a / b, 1) if b else 0.0
    return {"total": pct(sum(got.values()), sum(top.values())),
            "groups": {g: pct(got[g], top[g]) for g in top}}


def must_gaps(checklist, levels, points=None):
    points = points or POINTS
    return [c["id"] for c in checklist
            if c["weight"] == "must" and points[levels.get(c["id"], "unverified")] < points["partial"]]


def score_base(checklist, levels, addons, points=None, weights=None):
    """Score with every paid add-on item set to none (what the base edition alone delivers)."""
    return score(checklist, {k: ("none" if k in addons else v) for k, v in levels.items()}, points, weights)


def qualifies(cand, health, quote_ok, compat_ok, cutoff):
    """Free, not archived, pushed on or after cutoff (ISO date), feature and compat quotes verified."""
    if not cand.get("free") or not health or health.get("archived"):
        return False
    return bool(quote_ok and compat_ok and (health.get("pushed_at") or "")[:10] >= cutoff)


def upgrade(levels, plugins, ok, strict=False):
    """Raise each item to the best qualifying plugin level; never lower. strict caps plugin levels at integration."""
    new, chosen = dict(levels), {}
    for item_id, cands in plugins.items():
        cur = new.get(item_id, "unverified")
        for c in cands:
            lv = c.get("level_with_plugin")
            if lv not in ("native", "partial") or not ok(item_id, c):
                continue
            if strict:
                lv = "integration"
            if POINTS[lv] > POINTS[new.get(item_id, cur)]:
                new[item_id], chosen[item_id] = lv, c["name"]
    return new, chosen
