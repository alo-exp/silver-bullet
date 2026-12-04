"""Best-of combinations of products on the union checklist."""
from itertools import combinations
from math import comb
from sr import rubric as r


def merge(lv, members):
    ids = lv[members[0]].keys()
    return {i: max((lv[m].get(i, "unverified") for m in members), key=lambda x: r.POINTS[x]) for i in ids}


def best(cl, lv, max_size=4):
    single = {p: r.score(cl, lv[p])["total"] for p in lv}
    out, seen = [], {}
    for k in range(1, max_size + 1):
        for members in combinations(sorted(lv), k):
            s = r.score(cl, merge(lv, list(members)))["total"]
            seen[members] = s
            if k > 1 and any(seen[sub] >= s for sub in combinations(members, k - 1)):
                continue  # adding a member gained nothing
            out.append({"members": list(members), "score": s,
                        "gain_over_best_single": {"score": round(s - max(single[m] for m in members), 1)}})
    return sorted(out, key=lambda x: -x["score"])


CONTRIBUTING = ("native", "partial", "integration")


def _contribution(primary, m, item, level, connectors, apis, engine_local, strict, cap_level="integration"):
    """What member m (with supported level) adds to one item of the primary's merge."""
    if strict:
        return cap_level
    if connectors.get((primary, m)) is True and item not in engine_local:
        return level
    return cap_level if apis.get(m) is True else "none"


def merge_capped(lv, members, primary, connectors, apis, engine_local, strict, points=None, cap_level="integration"):
    """Primary's own levels, raised by what other members add. Only native/partial/integration items count.

    A connector from the primary carries a member's level as-is unless the item is engine-local; otherwise
    the member contributes integration when it has an API, else none. strict makes every contribution
    integration. The primary's own level is never lowered.
    """
    pts = points or r.POINTS
    out = {}
    for i in dict.fromkeys(i for m in members for i in lv[m]):
        level = lv[primary].get(i, "unverified")
        for m in members:
            if m != primary and pts.get(lv[m].get(i, "unverified"), 0) > 0 and lv[m].get(i, "unverified") in pts:
                contrib = _contribution(primary, m, i, lv[m][i], connectors, apis, engine_local, strict, cap_level)
                if pts[contrib] > pts[level]:
                    level = contrib
        out[i] = level
    return out


def _best_primary(cl, lv, members, eligible, connectors, apis, engine_local, strict, points=None, weights=None,
                  cap_level="integration"):
    """(score, primary, levels) under the eligible member scoring highest, or None when none is eligible."""
    trials = []
    for p in members:  # sorted, so equal scores keep the alphabetically first primary
        if p in eligible:
            levels = merge_capped(lv, list(members), p, connectors, apis, engine_local, strict, points, cap_level)
            trials.append((r.score(cl, levels, points, weights)["total"], p, levels))
    return max(trials, key=lambda t: t[0]) if trials else None


def best_capped(cl, lv, max_size, primaries, connectors, apis, engine_local, strict, points=None, weights=None,
                allow=None, cap_level="integration"):
    """best() over combinations that contain an eligible primary, each merged with merge_capped.

    A combination is scored under its best eligible primary (alphabetically first on ties). A combination of
    size k > 1 is dropped when a size k-1 sub-combination with an eligible primary scores at least as much.
    """
    eligible, seen, out = set(primaries), {}, []
    for k in range(1, max_size + 1):
        for members in combinations(sorted(lv), k):
            if allow is not None and not allow(members):
                continue
            found = _best_primary(cl, lv, members, eligible, connectors, apis, engine_local, strict, points, weights,
                                  cap_level)
            if found is None:
                continue
            s, p, levels = found
            seen[members] = s
            if k > 1 and any(seen[sub] >= s for sub in combinations(members, k - 1) if sub in seen):
                continue  # adding a member gained nothing
            out.append({"members": list(members), "primary": p, "score": s,
                        "must_gaps": r.must_gaps(cl, levels, points)})
    return sorted(out, key=lambda x: -x["score"])




class SearchSpaceError(Exception):
    """The combination search would exceed the configured limit."""


def eligible_primaries(levels_by_product, cfg):
    """Products whose levels satisfy the primary predicate in cfg (every product when no item is required)."""
    pts = cfg["levels"]
    need = cfg["primary_predicate"]["required_items"]
    floor = pts[cfg["primary_predicate"]["min_level"]]
    return [p for p, lv in levels_by_product.items()
            if all(pts.get(lv.get(i, "unverified"), 0) >= floor for i in need)]


def family_of(cfg, name, bases=None):
    """Family of a product: config families, then the base of an add-on variant, else the name itself."""
    if name in cfg["families"]:
        return cfg["families"][name]
    return (bases or {}).get(name, name)


def space_size(n, max_size):
    """Number of combinations of 1..max_size products out of n."""
    return sum(comb(n, k) for k in range(1, max_size + 1))


def guard(n, max_size, limit):
    """Raise SearchSpaceError when the search space for n products exceeds limit."""
    size = space_size(n, max_size)
    if size > limit:
        raise SearchSpaceError(
            f"combination search space {size:,} (n={n} products, max_size={max_size}) exceeds limit {limit}; "
            "lower combination.max_size, drop products from the pool, or raise combination.search_limit")


def marginal(cl, pool, members, eligible, connectors, apis, engine_local, strict, tolerance, points=None, weights=None,
             cap_level="integration"):
    """Per-member marginal contribution to a combination, with tie flags.

    The marginal of member m is the combination's score minus the best score of the combination without m
    (zero when no eligible primary remains). A marginal within `tolerance` is reported as 0.0 and its member
    listed in tie_members; the combination is a tie when any member is listed.
    """
    members = sorted(members)
    full = _best_primary(cl, pool, members, eligible, connectors, apis, engine_local, strict, points, weights,
                         cap_level)
    top = full[0] if full else 0.0
    out, ties = {}, []
    for m in members:
        rest = [x for x in members if x != m]
        found = _best_primary(cl, pool, rest, eligible, connectors, apis, engine_local, strict, points, weights,
                              cap_level) if rest else None
        drop = round(top - (found[0] if found else 0.0), 1)
        if len(members) > 1 and drop <= tolerance:
            out[m], ties = 0.0, ties + [m]
        else:
            out[m] = drop
    return {"marginal": out, "tie": bool(ties), "tie_members": ties}
