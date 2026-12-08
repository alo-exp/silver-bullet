import copy
import unittest
import _bootstrap  # noqa: F401
from sr import combo, compiler, config

CL = [{"id": "A1", "group": "A", "weight": "must", "item": "a1"},
      {"id": "A2", "group": "A", "weight": "should", "item": "a2"},
      {"id": "B1", "group": "B", "weight": "must", "item": "b1"},
      {"id": "B2", "group": "B", "weight": "nice", "item": "b2"}]


def cells(a1, a2, b1, b2, **orig):
    out = {}
    for i, lv in zip(("A1", "A2", "B1", "B2"), (a1, a2, b1, b2)):
        out[i] = {"level": lv, "addon": False, "url": "u" if lv in ("native", "partial", "integration") else None,
                  "quote": "q" if lv in ("native", "partial", "integration") else None, "rendered": False,
                  "source": "original+verified", "verified": True, "original_level": orig.get(i, lv),
                  "verifier_level": orig.get(i, lv), "adjudication_ignored": False}
    return out


def make_inputs():
    return {
        "checklist": copy.deepcopy(CL),
        "cells": {
            "p1": cells("native", "native", "none", "none", A2="partial"),   # 15/27 = 55.6, band 7.5
            "p2": cells("none", "none", "native", "native"),                  # 12/27 = 44.4
            "p3": cells("partial", "none", "partial", "none"),                # 12/27 = 44.4
            "p4": cells("native", "native", "native", "native"),              # 100.0
            "p5": dict((i, dict(c, verified=False)) for i, c in
                       cells("partial", "partial", "partial", "partial").items()),   # screened: 18/27 = 66.7
            "p6": cells("native", "native", "native", "native"),              # licence Fail
        },
        "items": {"p1": {"A1": {"id": "A1"}, "A2": {"id": "A2", "vendor_paid": True}}},
        "quotes": None,
        "licence": {"p6": "Fail", "p1": "O"},
        "maturity": {"p1": {"tier": "Established"}, "p2": {"tier": "Maintained"}, "p3": {"tier": "Early"},
                     "p4": {"tier": "Dormant"}, "p5": {"tier": "Maintained"}},
        "dispositions": {"p1": "rated", "p2": "rated", "p3": "rated", "p4": "rated", "p5": "screened", "p6": "rated"},
        "addons": {},
    }


def make_cfg(**over):
    base = {"run": {"mode": "standard", "reference_product": ""},
            "primary_predicate": {"required_items": ["A1"], "min_level": "partial"},
            "combination": {"enabled": True, "max_size": 3, "top": 5},
            "variants": []}
    for k, v in over.items():
        if isinstance(v, dict) and isinstance(base.get(k), dict):
            base[k].update(v)
        else:
            base[k] = v
    return config.merge(base)


class Scores(unittest.TestCase):
    def setUp(self):
        self.scores, self.combos, self.numbers = compiler.compute(make_inputs(), make_cfg())

    def test_totals_groups_and_must_gaps_by_hand(self):
        p = self.scores["products"]
        self.assertEqual((p["p1"]["total"], p["p2"]["total"], p["p3"]["total"], p["p4"]["total"]),
                         (55.6, 44.4, 44.4, 100.0))
        self.assertEqual(p["p3"]["groups"], {"A": 40.0, "B": 50.0})
        self.assertEqual(p["p1"]["must_gaps"], ["B1"])
        self.assertEqual(p["p3"]["must_gaps"], [])

    def test_band_is_the_rater_verifier_swap_gap(self):
        p = self.scores["products"]
        self.assertEqual(p["p1"]["band"], 7.5)
        self.assertEqual(p["p2"]["band"], 0.0)

    def test_failed_licence_is_never_scored_or_pooled_and_screened_products_stay_out_of_the_pool(self):
        self.assertNotIn("p6", self.scores["products"])
        self.assertEqual(self.scores["excluded"], {"p6": "licence class Fail"})
        self.assertFalse(self.scores["products"]["p5"]["pooled"])
        self.assertEqual([s["product"] for s in self.scores["screen_only"]], ["p5"])
        self.assertEqual(self.scores["screen_only"][0]["score"], 66.7)
        self.assertNotIn("p5", self.combos["params"]["pool"])
        self.assertNotIn("p6", self.combos["params"]["pool"])

    def test_maturity_and_gating_are_reported_beside_scores(self):
        p = self.scores["products"]
        self.assertEqual((p["p1"]["maturity"], p["p1"]["gated"], p["p3"]["gated"], p["p4"]["gated"]),
                         ("Established", True, False, False))
        self.assertTrue(p["p2"]["gated"])

    def test_weight_sensitivity_reports_rank_stability_for_pooled_products(self):
        ws = self.scores["weight_sensitivity"]
        self.assertEqual(ws["baseline"]["ranking"], ["p4", "p1", "p2", "p3"])
        self.assertEqual(sorted(ws["schemes"]), ["must-only", "uniform"])
        self.assertEqual(ws["schemes"]["must-only"]["ranking"][0], "p4")
        self.assertIn("rank_stable", ws)

    def test_numbers_hold_every_reported_figure(self):
        n = self.numbers
        self.assertEqual(n["score.p1.total"], 55.6)
        self.assertEqual(n["score.p3.group.B"], 50.0)
        self.assertEqual(n["band.p1"], 7.5)
        self.assertEqual(n["diff.p4.p1"], 44.4)
        self.assertEqual(n["tie_tolerance"], 0.5)
        self.assertEqual(n["beat_margin"], 3.0)


class Evidence(unittest.TestCase):
    def test_failed_quote_check_turns_the_cell_unverified_and_saved_text_keeps_it(self):
        inp = make_inputs()
        inp["quotes"] = {"p1": {"A1": "quote-not-found", "A2": "saved-text"}, "p4": {"A1": "ok"}}
        scores, _, _ = compiler.compute(inp, make_cfg())
        p = scores["products"]
        self.assertEqual(p["p1"]["total"], round(100 * 6 / 27, 1))   # A1 lost (9 points), A2 native stays
        self.assertEqual(p["p1"]["evidence"], {"verified": 0, "saved-text": 1, "failed": 1, "unchecked": 0})
        self.assertEqual(p["p4"]["total"], 100.0)

    def test_licence_class_not_admitted_for_the_use_case_is_excluded(self):
        inp = make_inputs()
        inp["licence"]["p2"] = "I"
        cfg = make_cfg(run={"use_case": "client-services"})
        scores, _, _ = compiler.compute(inp, cfg)
        self.assertEqual(scores["excluded"]["p2"], "licence class I not admitted for client-services")


class AddonsAndVariants(unittest.TestCase):
    def test_addon_overlays_raise_levels_and_report_lenient_and_strict(self):
        inp = make_inputs()
        inp["addons"] = {"p1+x": {"base": "p1", "lenient": {"B1": "partial", "A1": "none"}, "strict": {"B1": "integration"}}}
        scores, combos, _ = compiler.compute(inp, make_cfg())
        a = scores["addons"]["p1+x"]
        self.assertEqual((a["base"], a["lenient"]["total"], a["strict"]["total"]), ("p1", 77.8, 66.7))
        self.assertEqual(a["lenient"]["must_gaps"], [])
        self.assertIn("p1+x", combos["params"]["pool"])

    def test_an_addon_and_its_base_never_share_a_combination(self):
        inp = make_inputs()
        inp["addons"] = {"p1+x": {"base": "p1", "lenient": {"B1": "native"}, "strict": {"B1": "integration"}}}
        _, combos, _ = compiler.compute(inp, make_cfg())
        for var in combos["variants"].values():
            for c in var["top"]:
                self.assertFalse({"p1", "p1+x"} <= set(c["members"]), c["members"])

    def test_variant_readings_rescore_with_matching_items_set_to_none(self):
        cfg = make_cfg(variants=[{"name": "vendor-paid-none", "products": ["p1"], "set_level": "none",
                                  "where": {"field": "vendor_paid", "equals": True}}])
        scores, _, numbers = compiler.compute(make_inputs(), cfg)
        v = scores["variants"]["vendor-paid-none"]["p1"]
        self.assertEqual((v["total"], v["delta"], v["changed_items"]), (round(100 * 9 / 27, 1), -22.3, ["A2"]))
        self.assertEqual(numbers["variant.vendor-paid-none.p1.total"], 33.3)
        self.assertNotIn("p2", scores["variants"]["vendor-paid-none"])

    def test_variant_operators_in_not_in_not_equals_and_or_lists(self):
        inp = make_inputs()
        inp["items"]["p2"] = {"B1": {"id": "B1", "plugin_tier": "community"}, "B2": {"id": "B2", "plugin_tier": "core"}}
        cfg = make_cfg(variants=[
            {"name": "core-only", "products": ["p2"], "where": {"field": "plugin_tier", "not_equals": "core"}},
            {"name": "in-set", "products": ["p2"], "where": {"field": "plugin_tier", "in": ["core"]}},
            {"name": "either", "products": ["p2"], "where": [{"field": "plugin_tier", "equals": "core"},
                                                              {"field": "plugin_tier", "not_in": ["core", "zzz"]}]}])
        scores, _, _ = compiler.compute(inp, cfg)
        self.assertEqual(scores["variants"]["core-only"]["p2"]["changed_items"], ["B1"])
        self.assertEqual(scores["variants"]["in-set"]["p2"]["changed_items"], ["B2"])
        self.assertEqual(scores["variants"]["either"]["p2"]["changed_items"], ["B1", "B2"])


class Combinations(unittest.TestCase):
    def run_compute(self, **over):
        return compiler.compute(make_inputs(), make_cfg(**over))

    def test_headline_uses_the_gated_pool_only(self):
        _, combos, _ = self.run_compute()
        h = combos["headline"]["strict"]
        self.assertEqual(h["best_all"]["members"], ["p4"])
        self.assertEqual(h["best_all"]["score"], 100.0)
        self.assertEqual(h["best_gated"]["members"], ["p1", "p2"])
        self.assertTrue(set(h["best_gated"]["members"]) <= {"p1", "p2"})   # p4 is Dormant, p3 Early
        self.assertEqual((h["best_gated"]["primary"], h["best_gated"]["score"], h["best_gated"]["must_gaps"]),
                         ("p1", 70.4, ["B1"]))
        self.assertEqual(h["best_single_gated"]["members"], ["p1"])

    def test_connector_pairs_lift_the_lenient_reading_only(self):
        _, combos, _ = self.run_compute(connectors={"pairs": [["p1", "p2"]]})
        self.assertEqual(combos["headline"]["lenient"]["best_gated"]["score"], 100.0)
        self.assertEqual(combos["headline"]["lenient"]["best_gated"]["must_gaps"], [])
        self.assertEqual(combos["headline"]["strict"]["best_gated"]["score"], 70.4)

    def test_reference_product_headlines(self):
        _, combos, _ = self.run_compute(run={"reference_product": "p1"})
        h = combos["headline"]["strict"]
        self.assertEqual(h["best_without_reference"]["members"], ["p4"])
        self.assertEqual(h["best_reference_primary"]["members"], ["p1", "p2"])
        self.assertIsNone(h["best_gated_without_reference"])   # only p2 is left and it cannot hold the primary role

    def test_raw_reference_list_holds_every_combination_that_has_a_reference_primary(self):
        """In the raw variant every eligible member may take the primary role, so a combination counts as the
        reference's when any of its eligible primaries is in the reference family, not only the best one."""
        _, combos, _ = self.run_compute(run={"reference_product": "p3"}, combination={"top": 50})
        raw = [c["members"] for c in combos["variants"]["raw"]["reference"]]
        self.assertIn(["p1", "p3"], raw)             # p1 is the chosen primary, p3 is also eligible
        lenient = [c["members"] for c in combos["variants"]["lenient"]["reference"]]
        self.assertNotIn(["p1", "p3"], lenient)      # elsewhere only the chosen primary counts
        self.assertTrue(all("p3" in m for m in raw))

    def test_marginal_contribution_is_attached_to_headline_and_top_combinations(self):
        _, combos, _ = self.run_compute()
        best = combos["headline"]["strict"]["best_gated"]
        self.assertEqual(best["marginal"], {"p1": 70.4, "p2": 14.8})
        self.assertFalse(best["tie"])
        top = combos["variants"]["strict"]["top"][0]
        self.assertIn("marginal", top)
        self.assertIn("tie_members", top)

    def test_a_member_within_tie_tolerance_gets_marginal_zero_and_flags_the_combination(self):
        _, combos, _ = self.run_compute(tie_tolerance=15.0)
        best = combos["headline"]["strict"]["best_gated"]
        self.assertEqual(best["marginal"], {"p1": 70.4, "p2": 0.0})
        self.assertTrue(best["tie"])
        self.assertEqual(best["tie_members"], ["p2"])

    def test_a_beat_claim_needs_a_difference_above_the_larger_of_margin_and_band(self):
        _, combos, numbers = self.run_compute()
        claim = combos["headline"]["strict"]["best_gated"]["vs_best_single_gated"]
        self.assertEqual(claim, {"diff": 14.8, "threshold": 7.5, "verdict": "beats"})
        self.assertEqual(numbers["headline.strict.best_gated.diff_vs_single"], 14.8)
        _, combos, _ = self.run_compute(beat_margin=20.0)
        claim = combos["headline"]["strict"]["best_gated"]["vs_best_single_gated"]
        self.assertEqual((claim["threshold"], claim["verdict"]), (20.0, "tie"))

    def test_search_space_guard_stops_an_oversized_search(self):
        with self.assertRaises(combo.SearchSpaceError):
            self.run_compute(combination={"search_limit": 5})

    def test_combinations_disabled_gives_no_combos(self):
        _, combos, _ = self.run_compute(combination={"enabled": False})
        self.assertIsNone(combos)

    def test_raw_variant_lists_every_eligible_primary(self):
        _, combos, _ = self.run_compute()
        top = combos["variants"]["raw"]["top"][0]
        self.assertIn("primaries", top)


if __name__ == "__main__":
    unittest.main()
