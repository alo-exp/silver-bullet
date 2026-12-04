"""Lay out a run folder for the sr tools from the 2026-11-29 OSS-vs-union run (read only), for the golden test.

The old run keeps its inputs in its own layout (checklist_union.json, assess/<slug>.json, verify/<slug>-AD|EK.json,
adjudicate/*.out.json, results/ledger.json) and Mautic's earlier verified cells in a sibling folder. The adapter below
only renames and restructures those files; it never changes a level, quote or ruling. Three conversions are needed:

* Mautic has no assess file in the old run: its swept cells become assess/mautic.json, with a verify file that
  confirms them, except where an adjudication or consistency ruling names the cell (verdict changed, to the same level)
  so that the ruling applies, which is what the old compile did for Mautic.
* The add-on overlays (mautic+plugins, odoo+oca) are the raise-only differences between the add-on columns and the
  base column of the old results/matrix_oss.csv; the old plugin and OCA selection logic is not ported.
* The old licence and maturity tiers come from results/ledger.json; Odoo's release-channel alternative tier is recorded
  as tier_alt, as the old compile did.
"""
import csv
import glob
import json
import os
import re
import shutil

import _fixtures as fx

# The old run folder is not part of the repository: the golden tests are skipped unless SR_GOLDEN_RUN names it.
GOLDEN = os.environ.get("SR_GOLDEN_RUN", "")
MAUTIC_RELATIVE = os.path.join("..", "2026-11-27-ma-feature-matrix", "union")
POINTS = {"native": 3, "partial": 2, "integration": 1, "none": 0, "unverified": 0}
ADDONS = {"mautic+plugins": "mautic", "odoo+oca": "odoo"}
MATURITY_ALT = {"odoo": "Maintained"}
NEEDED = ("checklist_union.json", "results/oss_scores.json", "results/combos.json", "results/matrix_oss.csv",
          "results/ledger.json", "assess", "verify", "adjudicate")


def problem():
    """None when SR_GOLDEN_RUN is unset (the golden tests skip) or names a complete old run; else what is wrong."""
    if not GOLDEN:
        return None
    if not os.path.isdir(GOLDEN):
        return f"SR_GOLDEN_RUN is set but {GOLDEN} is not a readable folder"
    needed = [p for p in NEEDED if not os.path.exists(os.path.join(GOLDEN, p))]
    needed += [] if os.path.exists(os.path.join(GOLDEN, MAUTIC_RELATIVE, "final_cells_swept.json")) \
        else [os.path.join(MAUTIC_RELATIVE, "final_cells_swept.json")]
    if needed:
        return f"SR_GOLDEN_RUN {GOLDEN} is missing: " + ", ".join(needed)
    return None


def available():
    return os.path.isdir(GOLDEN) and all(os.path.exists(os.path.join(GOLDEN, p)) for p in NEEDED) and \
        os.path.exists(os.path.join(GOLDEN, MAUTIC_RELATIVE, "final_cells_swept.json"))


def _read(*parts):
    with open(os.path.join(*parts), encoding="utf-8") as f:
        return json.load(f)


def old_scores():
    return _read(GOLDEN, "results", "oss_scores.json")


def old_combos():
    return _read(GOLDEN, "results", "combos.json")


def old_matrix():
    """{column: {id: level}} from results/matrix_oss.csv (the level columns only)."""
    with open(os.path.join(GOLDEN, "results", "matrix_oss.csv"), encoding="utf-8", newline="") as f:
        rows = list(csv.reader(f))
    head = rows[0]
    cols = [(n, h) for n, h in enumerate(head) if n >= 4 and not re.match(r"(url|quote|oca_plugin):", h)]
    return {h: {r[0]: r[n] for r in rows[1:]} for n, h in cols}


def _mautic_items():
    """(assess items, verify items) for Mautic from its swept cells and the rulings that name its cells."""
    swept = {k.partition("|")[2]: c for k, c in _read(GOLDEN, MAUTIC_RELATIVE, "final_cells_swept.json").items()
             if k.startswith("mautic|")}
    ruled, consistent = {}, set()
    for p in sorted(glob.glob(os.path.join(GOLDEN, "adjudicate", "*.out.json"))):
        for it in _read(p).get("items", []):
            if it["slug"] == "mautic":
                if os.path.basename(p) == "consistency.out.json":
                    consistent.add(it["id"])
                else:
                    ruled[it["id"]] = it
    assess, verify = [], []
    for i in dict.fromkeys(list(swept) + list(ruled) + sorted(consistent)):
        # a cell that no earlier cell names starts at its ruled level (adjudication) or unverified (consistency only),
        # as in the old compile
        c = swept.get(i) or ({"level": ruled[i]["final_level"], "addon": ruled[i].get("final_addon"),
                              "url": ruled[i].get("url"), "quote": ruled[i].get("quote"),
                              "rendered": ruled[i].get("rendered")} if i in ruled else {"level": "unverified"})
        assess.append({"id": i, "level": c["level"], "addon": bool(c.get("addon")), "url": c.get("url"),
                       "quote": c.get("quote"), "rendered": c.get("rendered"), "note": c.get("note")})
        verdict = "changed" if i in ruled else "confirmed"       # changed lets the adjudication apply
        verify.append({"id": i, "original_level": c["level"], "verdict": verdict,
                       "new_level": c["level"] if verdict == "changed" else None, "url": None, "quote": None})
    return assess, verify


def _overlays(matrix):
    out = {}
    for name, base in ADDONS.items():
        out[name] = {"base": base}
        for tag in ("lenient", "strict"):
            col, ref = matrix[f"{name}:{tag}"], matrix[base]
            out[name][tag] = {i: lv for i, lv in col.items() if POINTS[lv] > POINTS[ref[i]]}
    return out


def build(dst, over_confirmed="ignore"):
    """Write the run folder under dst and return its config dict. over_confirmed: 'ignore' (old compile) or 'apply'."""
    cl = _read(GOLDEN, "checklist_union.json")
    fx.write_json(os.path.join(dst, "checklist.json"), cl)
    cfg = {
        "run": {"mode": "rigorous", "use_case": "own-business", "reference_product": "mautic",
                "snapshot_date": "2026-11-29"},
        "primary_predicate": {"required_items": ["A1", "B1"], "min_level": "partial"},
        "engine_local_items": sorted(c["id"] for c in cl if c["group"].split()[0] == "C"),
        "combination": {"enabled": True, "max_size": 4, "top": 25, "api_item": "I1", "api_min_level": "partial"},
        "adjudication_over_confirmed": over_confirmed,
        "licence": {"entitlement_gated": "keep"},          # the old run's lead ruling: the gate is read once, per product
        "variants": [{"name": "vendor-paid-none", "products": ["erxes"], "set_level": "none",
                      "where": {"field": "vendor_paid", "equals": True}}],
    }
    fx.write_json(os.path.join(dst, "run-config.json"), cfg)
    ledger = {p["slug"]: p for p in _read(GOLDEN, "results", "ledger.json")["products"]}
    slugs = sorted(n[:-5] for n in os.listdir(os.path.join(GOLDEN, "assess"))
                   if n.endswith(".json") and not re.search(r"-(AD|EK)\.json$", n))
    rows = []
    for slug in slugs:
        os.makedirs(os.path.join(dst, "assess"), exist_ok=True)
        shutil.copy(os.path.join(GOLDEN, "assess", f"{slug}.json"), os.path.join(dst, "assess", f"{slug}.json"))
        verified = bool(glob.glob(os.path.join(GOLDEN, "verify", f"{slug}-*.json")))
        for p in glob.glob(os.path.join(GOLDEN, "verify", f"{slug}-*.json")):
            os.makedirs(os.path.join(dst, "verify"), exist_ok=True)
            shutil.copy(p, os.path.join(dst, "verify", os.path.basename(p)))
        rows.append({"slug": slug, "name": slug, "key": slug, "disposition": "rated" if verified else "screened"})
    mautic_assess, mautic_verify = _mautic_items()
    fx.write_json(os.path.join(dst, "assess", "mautic.json"), {"slug": "mautic", "items": mautic_assess})
    fx.write_json(os.path.join(dst, "verify", "mautic-AD.json"), {"slug": "mautic", "items": mautic_verify})
    rows.append({"slug": "mautic", "name": "mautic", "key": "mautic", "disposition": "rated"})
    fx.write_json(os.path.join(dst, "ledger.json"), {"rows": rows})
    os.makedirs(os.path.join(dst, "adjudicate"), exist_ok=True)
    for p in glob.glob(os.path.join(GOLDEN, "adjudicate", "*.out.json")):
        shutil.copy(p, os.path.join(dst, "adjudicate", os.path.basename(p)))
    for row in rows:
        entry = ledger.get(row["slug"], {})
        fx.write_json(os.path.join(dst, "licence", f"{row['slug']}.json"),
                      {"class": (entry.get("licence") or {}).get("class")})
        tier = (entry.get("maturity") or {}).get("tier")
        rec = {"tier": tier}
        if row["slug"] in MATURITY_ALT:
            rec["tier_alt"] = MATURITY_ALT[row["slug"]]
        fx.write_json(os.path.join(dst, "maturity", f"{row['slug']}.json"), rec)
    for name, overlay in _overlays(old_matrix()).items():
        fx.write_json(os.path.join(dst, "addons", f"{name}.json"), overlay)
    return cfg
