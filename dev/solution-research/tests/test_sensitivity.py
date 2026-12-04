import unittest
import _bootstrap  # noqa: F401
from sr import sensitivity as s

CL = [{"id": "A1", "group": "A", "weight": "must"}, {"id": "A2", "group": "A", "weight": "should"},
      {"id": "B1", "group": "B", "weight": "nice"}]
W = {"must": 3, "should": 2, "nice": 1}


class Band(unittest.TestCase):
    def test_band_is_the_larger_gap_to_the_original_or_verifier_score(self):
        final = {"A1": "native", "A2": "native", "B1": "native"}                 # 18/18 = 100.0
        original = {"A1": "native", "A2": "native", "B1": "none"}                # 15/18 = 83.3
        verifier = {"A1": "native", "A2": "native", "B1": "integration"}         # 16/18 = 88.9
        self.assertEqual(s.band(original, verifier, final, CL), 16.7)
        self.assertEqual(s.band(verifier, original, final, CL), 16.7)

    def test_band_is_zero_when_all_three_agree(self):
        lv = {"A1": "native", "A2": "none", "B1": "none"}
        self.assertEqual(s.band(lv, lv, lv, CL), 0.0)


class BeatClaim(unittest.TestCase):
    def test_beats_only_above_the_larger_of_margin_and_band(self):
        self.assertEqual(s.beat_claim(60.1, 57.0, 3.0, 1.0), "beats")   # diff 3.1 > 3.0
        self.assertEqual(s.beat_claim(60.0, 57.0, 3.0, 1.0), "tie")     # diff 3.0 is not above the margin
        self.assertEqual(s.beat_claim(60.0, 57.0, 1.0, 3.0), "tie")     # the band is the larger threshold
        self.assertEqual(s.beat_claim(60.1, 57.0, 1.0, 3.0), "beats")

    def test_trails_is_the_mirror_and_small_gaps_are_ties(self):
        self.assertEqual(s.beat_claim(50.0, 54.0, 3.0, 0.0), "trails")
        self.assertEqual(s.beat_claim(50.0, 51.0, 3.0, 0.0), "tie")
        self.assertEqual(s.beat_claim(50.0, 50.0, 0.0, 0.0), "tie")


class WeightSchemes(unittest.TestCase):
    def test_must_only_keeps_the_heaviest_class_and_uniform_equalises(self):
        self.assertEqual(s.weight_scheme("must-only", W), {"must": 1, "should": 0, "nice": 0})
        self.assertEqual(s.weight_scheme("uniform", W), {"must": 1, "should": 1, "nice": 1})

    def test_unknown_scheme_is_an_error(self):
        with self.assertRaises(ValueError):
            s.weight_scheme("whim", W)


class RankStability(unittest.TestCase):
    LV = {"a": {"A1": "native", "A2": "none", "B1": "none"},
          "b": {"A1": "integration", "A2": "native", "B1": "native"}}

    def test_reports_ranking_top_and_shift_for_each_scheme(self):
        # default weights: a 9/18 = 50.0, b 12/18 = 66.7 -> b, a
        # must-only: a 3/3 = 100.0, b 1/3 = 33.3 -> a, b ; uniform: a 3/9 = 33.3, b 7/9 = 77.8 -> b, a
        res = s.weight_sensitivity(CL, self.LV, ["must-only", "uniform"], W)
        self.assertEqual(res["baseline"]["ranking"], ["b", "a"])
        mo, un = res["schemes"]["must-only"], res["schemes"]["uniform"]
        self.assertEqual(mo["scores"], {"a": 100.0, "b": 33.3})
        self.assertEqual(mo["ranking"], ["a", "b"])
        self.assertFalse(mo["top_same"])
        self.assertFalse(mo["order_same"])
        self.assertEqual(mo["max_rank_shift"], 1)
        self.assertEqual(un["ranking"], ["b", "a"])
        self.assertTrue(un["top_same"] and un["order_same"])
        self.assertEqual(un["max_rank_shift"], 0)
        self.assertFalse(res["rank_stable"])

    def test_stable_when_every_scheme_keeps_the_order(self):
        lv = {"a": {"A1": "native", "A2": "native", "B1": "native"}, "b": {"A1": "none", "A2": "none", "B1": "none"}}
        res = s.weight_sensitivity(CL, lv, ["must-only", "uniform"], W)
        self.assertTrue(res["rank_stable"])

    def test_ties_rank_alphabetically(self):
        lv = {"b": {"A1": "native", "A2": "none", "B1": "none"}, "a": {"A1": "native", "A2": "none", "B1": "none"}}
        res = s.weight_sensitivity(CL, lv, ["uniform"], W)
        self.assertEqual(res["baseline"]["ranking"], ["a", "b"])


if __name__ == "__main__":
    unittest.main()
