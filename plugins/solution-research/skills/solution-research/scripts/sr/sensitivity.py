"""Score sensitivity: rater/verifier band, weight schemes and the beat-claim rule."""
from sr import rubric as r


def band(original_levels, verifier_levels, final_levels, cl, points=None, weights=None):
    """Score band: the larger gap between the final score and the original or verifier-applied score."""
    f = r.score(cl, final_levels, points, weights)["total"]
    gaps = [abs(r.score(cl, lv, points, weights)["total"] - f) for lv in (original_levels, verifier_levels)]
    return round(max(gaps), 1)


def beat_claim(score_a, score_b, margin, band_value):
    """'beats' only when a - b > max(margin, band); 'trails' when b beats a the same way; else 'tie'."""
    diff = round(score_a - score_b, 1)
    threshold = max(margin, band_value)
    if diff > threshold:
        return "beats"
    if -diff > threshold:
        return "trails"
    return "tie"


def weight_scheme(name, weights):
    """Weights for a named scheme: 'must-only' (top weight class 1, others 0) or 'uniform' (all 1)."""
    if name == "uniform":
        return {k: 1 for k in weights}
    if name == "must-only":
        top = max(weights.values())
        return {k: (1 if v == top else 0) for k, v in weights.items()}
    raise ValueError(f"unknown weight scheme {name!r} (use 'must-only' or 'uniform')")


def _rank(scores):
    return sorted(scores, key=lambda p: (-scores[p], p))


def weight_sensitivity(cl, levels_by_product, schemes, weights, points=None):
    """Rank stability of products under alternative weight schemes.

    Returns {"baseline": {"scores", "ranking"}, "schemes": {name: {"scores", "ranking", "top_same", "order_same",
    "max_rank_shift"}}, "rank_stable": bool}. Ties rank alphabetically.
    """
    def scores_for(w):
        return {p: r.score(cl, lv, points, w)["total"] for p, lv in levels_by_product.items()}

    base = scores_for(weights)
    base_rank = _rank(base)
    out = {}
    for name in schemes:
        sc = scores_for(weight_scheme(name, weights))
        rk = _rank(sc)
        shift = max((abs(rk.index(p) - base_rank.index(p)) for p in rk), default=0)
        out[name] = {"scores": sc, "ranking": rk, "top_same": rk[:1] == base_rank[:1],
                     "order_same": rk == base_rank, "max_rank_shift": shift}
    return {"baseline": {"scores": base, "ranking": base_rank}, "schemes": out,
            "rank_stable": all(v["order_same"] for v in out.values())}
