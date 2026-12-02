"""Score, sensitivity, variants, combinations and the gated headline from resolved cells.

inputs (see compile_run for how they are read from a run folder):
  checklist [{id, group, weight, item}], cells {slug: {id: cell}}, items {slug: {id: assess item}},
  quotes {slug: {id: quote result}} or None, licence {slug: class}, maturity {slug: {tier, tier_alt?}},
  dispositions {slug: ledger disposition}, addons {name: {base, lenient: {id: level}, strict: {id: level}}}.
"""
import datetime
import glob
import json
import os

from sr import combo, maturity as maturity_mod, provenance, quotes as quotes_mod, resolve as resolve_mod, rubric, sensitivity

ALLOWED_FOR_HEADLINE = ("strict", "lenient")


def _tier_rank(cfg, tier):
    order = cfg["maturity"]["tier_order"]
    return order.index(tier) if tier in order else -1


def _gated(cfg, tier):
    return _tier_rank(cfg, tier) >= _tier_rank(cfg, cfg["maturity"]["gate_tier"])


def _effective(slug, cl, cells, quote_results, pts):
    """({id: level}, evidence counts) after the quote re-check."""
    levels, ev = {}, {"verified": 0, "saved-text": 0, "failed": 0, "unchecked": 0}
    positive = rubric.positive_levels(pts)
    for c in cl:
        i = c["id"]
        cell = cells.get(i)
        if cell is None:
            levels[i] = "unverified"
            continue
        level = cell["level"]
        if level in positive:
            result = (quote_results or {}).get(slug, {}).get(i) if quote_results is not None else None
            if result is None:
                ev["unchecked"] += 1
            else:
                level, evidence = quotes_mod.effective_level(cell, result, pts)
                ev[evidence if evidence in ev else "failed"] += 1
        levels[i] = level
    return levels, ev


def _match(where, fields):
    wheres = where if isinstance(where, list) else [where]
    for w in wheres:
        f = w["field"]
        if f not in fields:
            continue
        v = fields[f]
        if ("equals" in w and v == w["equals"]) or ("not_equals" in w and v != w["not_equals"]) \
                or ("in" in w and v in w["in"]) or ("not_in" in w and v not in w["not_in"]):
            return True
    return False


def _raise(levels, overlay, pts):
    out = dict(levels)
    for i, lv in overlay.items():
        if pts[lv] > pts[out.get(i, "unverified")]:
            out[i] = lv
    return out


def _entry(cl, levels, pts, wts):
    s = rubric.score(cl, levels, pts, wts)
    return {"total": s["total"], "groups": s["groups"], "must_gaps": rubric.must_gaps(cl, levels, pts)}


def _params(cfg, variant, pool, eligible, pts):
    """(connectors, apis, engine_local, strict) of a combination variant."""
    comb = cfg["combination"]
    if variant == "raw":
        return {(p, m): True for p in eligible for m in pool}, {m: True for m in pool}, set(), False
    engine_local = set(cfg["engine_local_items"])
    if variant == "strict":
        return {}, {m: True for m in pool}, engine_local, True
    connectors = {}
    for p in cfg["connectors"]["pairs"]:
        pair = (p[0], p[1]) if isinstance(p, list) else (p["primary"], p["member"])
        if not (isinstance(p, dict) and p.get("found") is False):
            connectors[pair] = True
    item = comb.get("api_item")
    floor = pts[comb["api_min_level"]]
    apis = {m: (True if not item else pts.get(pool[m].get(item, "unverified"), 0) >= floor) for m in pool}
    return connectors, apis, engine_local, False


def _search(cl, pool, cfg, variant, fam, pts, wts):
    if not pool:
        return []
    comb = cfg["combination"]
    combo.guard(len(pool), comb["max_size"], comb["search_limit"])
    eligible = combo.eligible_primaries(pool, cfg)
    connectors, apis, engine_local, strict = _params(cfg, variant, pool, eligible, pts)
    found = combo.best_capped(cl, pool, comb["max_size"], eligible, connectors, apis, engine_local, strict, pts, wts,
                              allow=lambda members: len({fam(m) for m in members}) == len(members),
                              cap_level=comb["member_cap_level"])
    if variant == "raw":
        for c in found:
            c["primaries"] = [m for m in c["members"] if m in eligible]
    return found


def _attach(cl, pool, cfg, variant, c, pts, wts):
    eligible = combo.eligible_primaries(pool, cfg)
    connectors, apis, engine_local, strict = _params(cfg, variant, pool, eligible, pts)
    c.update(combo.marginal(cl, pool, c["members"], eligible, connectors, apis, engine_local, strict,
                            cfg["tie_tolerance"], pts, wts, cfg["combination"]["member_cap_level"]))
    return c


def _pick(c):
    return {k: c[k] for k in ("members", "primary", "score", "must_gaps")}


def _best(found):
    return _pick(max(found, key=lambda c: c["score"])) if found else None


def compute(inputs, cfg):
    """(scores, combos, numbers) from in-memory inputs. combos is None when combinations are disabled."""
    cl, pts, wts = inputs["checklist"], cfg["levels"], cfg["weights"]
    ids = [c["id"] for c in cl]
    use = cfg["run"]["use_case"]
    admitted = cfg["licence"]["admitted_classes"].get(use)
    products, excluded, levels_by, bands, tiers, alts = {}, {}, {}, {}, {}, {}
    for slug in sorted(inputs["cells"]):
        cls = inputs["licence"].get(slug)
        if cls == "Fail":
            excluded[slug] = "licence class Fail"
            continue
        if cfg["licence"]["enabled"] and cls and admitted is not None and cls not in admitted:
            excluded[slug] = f"licence class {cls} not admitted for {use}"
            continue
        cells = inputs["cells"][slug]
        levels, ev = _effective(slug, cl, cells, inputs.get("quotes"), pts)
        verified = all(c.get("verified") for c in cells.values())
        disp = inputs["dispositions"].get(slug)
        pooled = (disp == "rated") if disp is not None else verified
        band = None
        if verified and cfg["sensitivity"]["rater_verifier_swap"]:
            band = sensitivity.band({i: c["original_level"] for i, c in cells.items()},
                                    {i: c["verifier_level"] for i, c in cells.items()}, levels, cl, pts, wts)
        m = inputs["maturity"].get(slug, {})
        tier, alt = m.get("tier"), m.get("tier_alt")
        e = _entry(cl, levels, pts, wts)
        if cfg["edition_rule"].get("addon_flag"):
            addon_ids = {i for i, c in cells.items() if c.get("addon")}
            e["base_total"] = rubric.score_base(cl, levels, addon_ids, pts, wts)["total"]
        e.update(verified=verified, pooled=pooled, band=band, maturity=tier, maturity_alt=alt,
                 gated=_gated(cfg, tier), gated_alt=_gated(cfg, alt or tier), evidence=ev,
                 licence_class=cls, disposition=disp,
                 adjudication_ignored=sorted(i for i, c in cells.items() if c.get("adjudication_ignored")))
        products[slug] = e
        levels_by[slug], bands[slug], tiers[slug], alts[slug] = levels, band or 0.0, tier, alt
    pooled = sorted(s for s, p in products.items() if p["pooled"])
    scores = {"params": {"tie_tolerance": cfg["tie_tolerance"], "beat_margin": cfg["beat_margin"], "points": pts,
                         "weights": wts},
              "checklist": {"items": len(cl)}, "products": products, "excluded": excluded,
              "screen_only": [{"product": s, "score": products[s]["total"],
                               "primary_eligible": bool(combo.eligible_primaries({s: levels_by[s]}, cfg))}
                              for s in sorted(products) if not products[s]["pooled"]]}

    bases, addons = {}, {}
    for name, ov in sorted(inputs["addons"].items()):
        base = ov["base"]
        if base not in products:
            continue
        bases[name] = base
        lv = {k: _raise(levels_by[base], ov.get(k, {}), pts) for k in ("lenient", "strict")}
        addons[name] = dict({"base": base}, **{k: _entry(cl, v, pts, wts) for k, v in lv.items()}, levels=lv)
        tiers[name], alts[name], bands[name] = tiers[base], alts[base], bands[base]
    scores["addons"] = {n: {k: v for k, v in a.items() if k != "levels"} for n, a in addons.items()}

    scores["variants"] = {}
    for v in cfg["variants"]:
        out = {}
        for slug in sorted(products):
            if v.get("products") and slug not in v["products"]:
                continue
            cells = inputs["cells"][slug]
            items = inputs["items"].get(slug, {})
            changed = sorted(i for i in ids if _match(v["where"], dict(cells.get(i, {}), **items.get(i, {}))))
            lv = dict(levels_by[slug], **{i: v.get("set_level", "none") for i in changed})
            e = _entry(cl, lv, pts, wts)
            e.update(delta=round(e["total"] - products[slug]["total"], 1), changed_items=changed)
            out[slug] = e
        scores["variants"][v["name"]] = out

    scores["weight_sensitivity"] = sensitivity.weight_sensitivity(
        cl, {s: levels_by[s] for s in pooled}, cfg["sensitivity"]["weight_schemes"], wts, pts) if pooled else {}
    scores["ranking"] = sorted(pooled, key=lambda s: (-products[s]["total"], s))

    combos = _combos(inputs, cfg, cl, pooled, levels_by, addons, bases, tiers, alts, bands, products) \
        if cfg["combination"]["enabled"] else None
    return scores, combos, _numbers(scores, combos, cfg)


def _has_primary_in(c, fam, family):
    """True when the combination's primary, or in the raw variant any eligible primary, is in the family."""
    return any(fam(p) == family for p in c.get("primaries") or [c["primary"]])


def _combos(inputs, cfg, cl, pooled, levels_by, addons, bases, tiers, alts, bands, products):
    pts, wts, comb = cfg["levels"], cfg["weights"], cfg["combination"]
    fam = lambda n: combo.family_of(cfg, n, bases)
    ref = cfg["run"].get("reference_product") or ""
    ref_fam = fam(ref) if ref else None

    def pool_for(tag):
        pool = {s: levels_by[s] for s in pooled}
        pool.update({n: a["levels"][tag] for n, a in addons.items() if bases[n] in pooled})
        return pool

    pools = {"strict": pool_for("strict"), "lenient": pool_for("lenient"), "raw": pool_for("lenient")}
    out = {"variants": {}, "headline": {}, "params": {
        "max_size": comb["max_size"], "top": comb["top"], "connectors": cfg["connectors"]["pairs"],
        "engine_local": sorted(cfg["engine_local_items"]), "pool": sorted(pools["lenient"])}}
    for variant in comb["variants"]:
        found = _search(cl, pools[variant], cfg, variant, fam, pts, wts)
        ranked = sorted(found, key=lambda c: -c["score"])
        top = [_attach(cl, pools[variant], cfg, variant, c, pts, wts) for c in ranked[:comb["top"]]]
        entry = {"top": top}
        if ref_fam:
            entry["reference"] = [_attach(cl, pools[variant], cfg, variant, c, pts, wts)
                                  for c in [x for x in ranked if _has_primary_in(x, fam, ref_fam)][:comb["top"]]]
        out["variants"][variant] = entry
    for variant in (v for v in ALLOWED_FOR_HEADLINE if v in comb["variants"]):
        pool = pools[variant]

        def search(names):
            return _search(cl, {n: pool[n] for n in sorted(names)}, cfg, variant, fam, pts, wts)

        def gated(tier_of):
            return [n for n in pool if _gated(cfg, tier_of(n))]
        g, ga = gated(lambda n: tiers.get(n)), gated(lambda n: alts.get(n) or tiers.get(n))
        prim = set(combo.eligible_primaries({n: pool[n] for n in g}, cfg))
        singles = [{"members": [n], "primary": n if n in prim else None, "score": rubric.score(cl, pool[n], pts, wts)["total"],
                    "must_gaps": rubric.must_gaps(cl, pool[n], pts)} for n in sorted(g)]
        h = {"best_all": _best(search(pool)),
             "best_gated": _best(search(g)), "best_gated_alt": _best(search(ga)),
             "best_single_gated": _best(singles)}
        if ref_fam:
            non = lambda names: [n for n in names if fam(n) != ref_fam]
            h["best_without_reference"] = _best(search(non(pool)))
            h["best_reference_primary"] = _best([c for c in search(pool) if fam(c["primary"]) == ref_fam])
            h["best_gated_without_reference"] = _best(search(non(g)))
            h["best_gated_alt_without_reference"] = _best(search(non(ga)))
        for k, c in h.items():
            if c is not None:
                _attach(cl, pool, cfg, variant, c, pts, wts)
        single = h["best_single_gated"]
        for k in ("best_gated", "best_gated_alt"):
            c = h[k]
            if c and single:
                band = max([bands.get(m, 0.0) for m in c["members"] + single["members"]])
                threshold = max(cfg["beat_margin"], band)
                c["vs_best_single_gated"] = {"diff": round(c["score"] - single["score"], 1), "threshold": threshold,
                                             "verdict": sensitivity.beat_claim(c["score"], single["score"],
                                                                               cfg["beat_margin"], band)}
        out["headline"][variant] = h
    return out


def _numbers(scores, combos, cfg):
    n = {"tie_tolerance": cfg["tie_tolerance"], "beat_margin": cfg["beat_margin"],
         "count.items": scores["checklist"]["items"], "count.products": len(scores["products"]),
         "count.pooled": len(scores["ranking"])}
    for s, p in scores["products"].items():
        n[f"score.{s}.total"] = p["total"]
        for g, v in p["groups"].items():
            n[f"score.{s}.group.{g}"] = v
        if p["band"] is not None:
            n[f"band.{s}"] = p["band"]
        if "base_total" in p:
            n[f"score.{s}.base_total"] = p["base_total"]
    for name, a in scores["addons"].items():
        for tag in ("lenient", "strict"):
            n[f"score.{name}.{tag}.total"] = a[tag]["total"]
    rank = scores["ranking"]
    for a_i, a in enumerate(rank):
        for b in rank[a_i + 1:]:
            n[f"diff.{a}.{b}"] = round(scores["products"][a]["total"] - scores["products"][b]["total"], 1)
    for v, per in scores["variants"].items():
        for s, e in per.items():
            n[f"variant.{v}.{s}.total"] = e["total"]
            n[f"variant.{v}.{s}.delta"] = e["delta"]
    for scheme, e in scores["weight_sensitivity"].get("schemes", {}).items():
        for s, sc in e["scores"].items():
            n[f"weights.{scheme}.{s}.score"] = sc
    if combos:
        for variant, h in combos["headline"].items():
            for k, c in h.items():
                if not c:
                    continue
                n[f"headline.{variant}.{k}.score"] = c["score"]
                for m, v in c.get("marginal", {}).items():
                    n[f"headline.{variant}.{k}.marginal.{m}"] = v
                if "vs_best_single_gated" in c:
                    n[f"headline.{variant}.{k}.diff_vs_single"] = c["vs_best_single_gated"]["diff"]
                    n[f"headline.{variant}.{k}.threshold"] = c["vs_best_single_gated"]["threshold"]
        for variant, e in combos["variants"].items():
            for i, c in enumerate(e["top"], 1):
                n[f"combo.{variant}.{i}.score"] = c["score"]
    return n


class CompileError(Exception):
    pass


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _gather(run_dir, cfg):
    """Read every compile input from the run folder."""
    cells = provenance.read_result(run_dir, "cells.json")
    if cells is None:
        raise CompileError("results/latest/cells.json not found: run resolve first")
    qpath = provenance.read_result(run_dir, "quotes.json")
    ledger = os.path.join(run_dir, "ledger.json")
    dispositions = {r["slug"]: r.get("disposition") for r in _read(ledger)["rows"]} if os.path.exists(ledger) else {}
    items = {s: {it["id"]: it for it in v} for s, v in resolve_mod._parts(run_dir, "assess").items()}
    licence = {os.path.basename(p)[:-5]: _read(p).get("class")
               for p in glob.glob(os.path.join(run_dir, "licence", "*.json"))}
    maturity_rec = {}
    for slug in cells["cells"]:
        rec = os.path.join(run_dir, "maturity", f"{slug}.json")
        facts = os.path.join(run_dir, "maturity", f"{slug}.facts.json")
        if os.path.exists(rec):
            maturity_rec[slug] = _read(rec)
        elif os.path.exists(facts):
            r = maturity_mod.assess(_read(facts), cfg["maturity"])
            maturity_rec[slug] = {"tier": r["tier"]}
    addons = {}
    for p in sorted(glob.glob(os.path.join(run_dir, "addons", "*.json"))):
        a = _read(p)
        addons[a.get("name") or os.path.basename(p)[:-5]] = a
    return {"checklist": _read(os.path.join(run_dir, "checklist.json")), "cells": cells["cells"], "items": items,
            "quotes": qpath["results"] if qpath else None, "licence": licence, "maturity": maturity_rec,
            "dispositions": dispositions, "addons": addons}


def compile_run(run_dir, cfg):
    """Read the run folder, archive earlier results, write scores/combos/numbers. Returns (scores, combos, numbers)."""
    inputs = _gather(run_dir, cfg)
    scores, combos, numbers = compute(inputs, cfg)
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    provenance.archive_compile_outputs(run_dir, stamp)
    sha = provenance.compile_inputs(run_dir)
    provenance.write_result(run_dir, "scores.json", scores, sha)
    if combos is not None:
        provenance.write_result(run_dir, "combos.json", combos, sha)
    provenance.write_result(run_dir, "numbers.json", {"numbers": numbers}, sha)
    return scores, combos, numbers
