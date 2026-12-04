"""Configurable points and weights (generalised from the fixed 3/2/1/0 and 3/2/1 of the 2026-11-29 run)."""
import unittest
import _bootstrap  # noqa: F401
from sr import rubric as r

CL = [
    {"id": "A1", "group": "A", "weight": "must"},
    {"id": "A2", "group": "A", "weight": "should"},
    {"id": "B1", "group": "B", "weight": "nice"},
]
POINTS = {"native": 5, "partial": 3, "integration": 1, "none": 0, "unverified": 0}
WEIGHTS = {"must": 4, "should": 2, "nice": 1}


class ConfigurablePoints(unittest.TestCase):
    def test_score_uses_given_points_and_weights(self):
        # max per item = 5 * weight: A = 5*4 + 5*2 = 30, B = 5*1 = 5
        # got: A1 native 5*4 = 20, A2 partial 3*2 = 6, B1 integration 1*1 = 1
        s = r.score(CL, {"A1": "native", "A2": "partial", "B1": "integration"}, points=POINTS, weights=WEIGHTS)
        self.assertEqual(s["total"], round(100 * 27 / 35, 1))
        self.assertEqual(s["groups"], {"A": round(100 * 26 / 30, 1), "B": 20.0})

    def test_default_points_and_weights_unchanged(self):
        levels = {"A1": "native", "A2": "partial", "B1": "none"}
        self.assertEqual(r.score(CL, levels), r.score(CL, levels, points=r.POINTS, weights=r.WEIGHTS))

    def test_must_gap_threshold_follows_the_partial_points(self):
        pts = {"native": 5, "partial": 3, "integration": 2, "none": 0, "unverified": 0}
        # integration is 2 points, below partial (3): a gap; with default points 1 < 2: also a gap
        self.assertEqual(r.must_gaps(CL, {"A1": "integration"}, points=pts), ["A1"])
        # custom points where integration reaches the partial threshold: no gap
        pts2 = {"native": 5, "partial": 2, "integration": 2, "none": 0, "unverified": 0}
        self.assertEqual(r.must_gaps(CL, {"A1": "integration"}, points=pts2), [])

    def test_effective_needs_a_quote_for_every_positive_level_of_the_given_points(self):
        pts = {"gold": 2, "none": 0, "unverified": 0}
        self.assertEqual(r.effective({"id": "A1", "level": "gold", "url": "u", "quote": "q"}, "ok", False, points=pts),
                         ("gold", "verified"))
        self.assertEqual(r.effective({"id": "A1", "level": "gold"}, None, False, points=pts),
                         ("unverified", "failed"))
        with self.assertRaises(ValueError):
            r.effective({"id": "A1", "level": "native"}, None, False, points=pts)

    def test_score_base_honours_given_points(self):
        s = r.score_base(CL, {"A1": "native", "A2": "native", "B1": "native"}, {"A2"}, points=POINTS, weights=WEIGHTS)
        self.assertEqual(s["total"], round(100 * 25 / 35, 1))


if __name__ == "__main__":
    unittest.main()
