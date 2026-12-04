import unittest
import _bootstrap  # noqa: F401  (puts scripts/ on sys.path)
from sr import rubric as r

CL = [
    {"id": "A1", "group": "A Email", "weight": "must"},
    {"id": "A2", "group": "A Email", "weight": "should"},
    {"id": "B1", "group": "B Data", "weight": "nice"},
]


class Effective(unittest.TestCase):
    def it(self, level, rendered=False):
        return {"id": "A1", "level": level, "url": "u", "quote": "q", "rendered": rendered}

    def test_verified_keeps_level(self):
        self.assertEqual(r.effective(self.it("native"), "ok", False), ("native", "verified"))
        self.assertEqual(r.effective(self.it("partial"), "ok-loose", False), ("partial", "verified"))

    def test_saved_text_or_rendered_keeps_level_as_weaker_evidence(self):
        self.assertEqual(r.effective(self.it("native"), "fetch-failed", True), ("native", "saved-text"))
        self.assertEqual(r.effective(self.it("integration", True), "quote-not-found", False), ("integration", "saved-text"))

    def test_failed_evidence_becomes_unverified(self):
        self.assertEqual(r.effective(self.it("native"), "quote-not-found", False), ("unverified", "failed"))
        self.assertEqual(r.effective(self.it("native"), None, False), ("unverified", "failed"))

    def test_none_and_unverified_need_no_quote(self):
        self.assertEqual(r.effective({"id": "A1", "level": "none"}, None, False), ("none", "none"))
        self.assertEqual(r.effective({"id": "A1", "level": "unverified"}, None, False), ("unverified", "none"))

    def test_bad_level_rejected(self):
        with self.assertRaises(ValueError):
            r.effective({"id": "A1", "level": "yes"}, None, False)


class Score(unittest.TestCase):
    def test_weighted_score_out_of_100(self):
        # max = 3*3 + 2*3 + 1*3 = 18; got 3*3 + 2*2 + 1*0 = 13
        s = r.score(CL, {"A1": "native", "A2": "partial", "B1": "none"})
        self.assertAlmostEqual(s["total"], round(100 * 13 / 18, 1))
        self.assertAlmostEqual(s["groups"]["A Email"], round(100 * 13 / 15, 1))
        self.assertEqual(s["groups"]["B Data"], 0.0)

    def test_missing_item_scores_zero(self):
        s = r.score(CL, {"A1": "native"})
        self.assertAlmostEqual(s["total"], round(100 * 9 / 18, 1))

    def test_integration_and_unverified_points(self):
        self.assertEqual(r.POINTS["integration"], 1)
        self.assertEqual(r.POINTS["unverified"], 0)

    def test_must_gaps_are_must_items_below_partial(self):
        cl = CL + [{"id": "C1", "group": "C", "weight": "must"}]
        gaps = r.must_gaps(cl, {"A1": "integration", "C1": "partial", "A2": "none"})
        self.assertEqual(gaps, ["A1"])


class BaseScore(unittest.TestCase):
    def test_addon_items_count_zero_in_base_score(self):
        levels = {"A1": "native", "A2": "native", "B1": "native"}
        s = r.score_base(CL, levels, addons={"A2"})
        self.assertAlmostEqual(s["total"], round(100 * (9 + 3) / 18, 1))

    def test_no_addons_equals_full_score(self):
        levels = {"A1": "native", "A2": "partial"}
        self.assertEqual(r.score_base(CL, levels, addons=set()), r.score(CL, levels))


if __name__ == "__main__":
    unittest.main()
