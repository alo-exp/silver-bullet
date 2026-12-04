import unittest
import _bootstrap  # noqa: F401  (puts scripts/ on sys.path)
from sr import combo as c

CL = [{"id": "A1", "group": "A", "weight": "must"}, {"id": "A2", "group": "A", "weight": "nice"},
      {"id": "B1", "group": "B", "weight": "should"}]
LV = {"x": {"A1": "native", "A2": "none", "B1": "none"},
      "y": {"A1": "partial", "A2": "native", "B1": "integration"},
      "z": {"A1": "none", "A2": "none", "B1": "native"}}


class Merge(unittest.TestCase):
    def test_best_level_per_item(self):
        self.assertEqual(c.merge(LV, ["x", "y"]), {"A1": "native", "A2": "native", "B1": "integration"})

    def test_single_member_is_itself(self):
        self.assertEqual(c.merge(LV, ["z"]), LV["z"])


class Best(unittest.TestCase):
    def test_ranks_combinations_by_score_and_respects_size(self):
        res = c.best(CL, LV, max_size=2)
        self.assertTrue(all(len(r["members"]) <= 2 for r in res))
        self.assertEqual(res[0]["members"], ["x", "z"])  # 9+... x gives A1 native, z gives B1 native
        scores = [r["score"] for r in res]
        self.assertEqual(scores, sorted(scores, reverse=True))

    def test_marginal_gain_reported_per_member(self):
        res = c.best(CL, LV, max_size=2)
        top = res[0]
        self.assertEqual(set(top["gain_over_best_single"]) , {"score"})
        self.assertGreater(top["gain_over_best_single"]["score"], 0)

    def test_dominated_combos_dropped(self):
        # a combo whose score equals one of its subsets adds nothing and is dropped
        lv = {"p": {"A1": "native", "A2": "native", "B1": "native"}, "q": {"A1": "none", "A2": "none", "B1": "none"}}
        res = c.best(CL, lv, max_size=2)
        self.assertNotIn(["p", "q"], [r["members"] for r in res])


CAP_LV = {"p": {"A1": "none", "A2": "none", "B1": "none"},
          "m": {"A1": "native", "A2": "partial", "B1": "native"}}


class MergeCapped(unittest.TestCase):
    def test_connector_keeps_member_level_as_is(self):
        got = c.merge_capped(CAP_LV, ["p", "m"], "p", connectors={("p", "m"): True}, apis={},
                             engine_local=set(), strict=False)
        self.assertEqual(got, {"A1": "native", "A2": "partial", "B1": "native"})

    def test_api_without_connector_caps_to_integration(self):
        got = c.merge_capped(CAP_LV, ["p", "m"], "p", connectors={}, apis={"m": True},
                             engine_local=set(), strict=False)
        self.assertEqual(got, {"A1": "integration", "A2": "integration", "B1": "integration"})

    def test_no_connector_and_no_api_contributes_none(self):
        got = c.merge_capped(CAP_LV, ["p", "m"], "p", connectors={}, apis={"m": False},
                             engine_local=set(), strict=False)
        self.assertEqual(got, {"A1": "none", "A2": "none", "B1": "none"})

    def test_only_native_partial_integration_contribute(self):
        lv = {"p": {"A1": "none", "A2": "none"}, "m": {"A1": "none", "A2": "unverified"}}
        got = c.merge_capped(lv, ["p", "m"], "p", connectors={}, apis={"m": True},
                             engine_local=set(), strict=False)
        self.assertEqual(got, {"A1": "none", "A2": "none"})

    def test_engine_local_items_capped_even_with_connector(self):
        got = c.merge_capped(CAP_LV, ["p", "m"], "p", connectors={("p", "m"): True}, apis={"m": True},
                             engine_local={"A1"}, strict=False)
        self.assertEqual(got, {"A1": "integration", "A2": "partial", "B1": "native"})

    def test_strict_caps_every_contribution_to_integration(self):
        got = c.merge_capped(CAP_LV, ["p", "m"], "p", connectors={("p", "m"): True}, apis={"m": False},
                             engine_local=set(), strict=True)
        self.assertEqual(got, {"A1": "integration", "A2": "integration", "B1": "integration"})

    def test_primary_level_never_lowered(self):
        lv = {"p": {"A1": "native", "B1": "partial"}, "m": {"A1": "partial", "B1": "integration"}}
        for strict in (True, False):
            got = c.merge_capped(lv, ["p", "m"], "p", connectors={}, apis={"m": True},
                                 engine_local=set(), strict=strict)
            self.assertEqual(got, {"A1": "native", "B1": "partial"})

    def test_item_missing_from_primary_takes_member_contribution(self):
        lv = {"p": {"A1": "none"}, "m": {"A1": "none", "B1": "native"}}
        got = c.merge_capped(lv, ["p", "m"], "p", connectors={("p", "m"): True}, apis={},
                             engine_local=set(), strict=False)
        self.assertEqual(got, {"A1": "none", "B1": "native"})


class BestCapped(unittest.TestCase):
    def test_primary_is_the_eligible_member_with_highest_score(self):
        lv = {"p": {"A1": "native", "A2": "none", "B1": "none"},
              "q": {"A1": "none", "A2": "native", "B1": "native"}}
        res = c.best_capped(CL, lv, 2, ["p", "q"], connectors={("q", "p"): True}, apis={},
                            engine_local=set(), strict=False)
        self.assertEqual((res[0]["members"], res[0]["primary"], res[0]["score"]), (["p", "q"], "q", 100.0))

    def test_ties_between_primaries_go_to_alphabetically_first(self):
        lv = {"p": {"A1": "native", "A2": "none", "B1": "none"},
              "q": {"A1": "none", "A2": "native", "B1": "none"}}
        res = c.best_capped(CL, lv, 2, ["p", "q"], connectors={("p", "q"): True, ("q", "p"): True}, apis={},
                            engine_local=set(), strict=False)
        self.assertEqual((res[0]["members"], res[0]["primary"], res[0]["score"]), (["p", "q"], "p", 66.7))

    def test_combinations_without_eligible_primary_are_excluded(self):
        lv = {"p": {"A1": "none", "A2": "none", "B1": "none"},
              "q": {"A1": "native", "A2": "native", "B1": "native"},
              "r": {"A1": "native", "A2": "none", "B1": "none"}}
        res = c.best_capped(CL, lv, 2, ["p"], connectors={("p", "q"): True}, apis={},
                            engine_local=set(), strict=False)
        self.assertEqual([x["members"] for x in res], [["p", "q"], ["p"]])

    def test_member_adding_nothing_is_dropped(self):
        lv = {"p": {"A1": "native", "A2": "none", "B1": "none"},
              "r": {"A1": "none", "A2": "native", "B1": "native"}}
        res = c.best_capped(CL, lv, 2, ["p"], connectors={}, apis={}, engine_local=set(), strict=False)
        self.assertEqual([x["members"] for x in res], [["p"]])

    def test_capped_merge_drives_score_and_must_gaps(self):
        lv = {"p": {"A1": "none", "A2": "none", "B1": "none"},
              "r": {"A1": "native", "A2": "native", "B1": "native"}}
        res = c.best_capped(CL, lv, 2, ["p"], connectors={}, apis={"r": True}, engine_local=set(), strict=False)
        self.assertEqual(res[0], {"members": ["p", "r"], "primary": "p", "score": 33.3, "must_gaps": ["A1"]})


if __name__ == "__main__":
    unittest.main()
