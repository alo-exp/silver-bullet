"""Generalised combination behaviour: primary predicate, families, search guard, marginal contribution."""
import unittest
import _bootstrap  # noqa: F401
from sr import combo as c
from sr import config

CL = [{"id": "A1", "group": "A", "weight": "must"}, {"id": "A2", "group": "A", "weight": "nice"},
      {"id": "B1", "group": "B", "weight": "should"}]


def cfg_with(**over):
    return config.merge(dict({"run": {"mode": "quick"}}, **over))


class PrimaryPredicate(unittest.TestCase):
    POOL = {"x": {"A1": "native", "B1": "partial"},
            "y": {"A1": "native", "B1": "integration"},
            "z": {"A1": "none", "B1": "native"}}

    def test_required_items_all_at_min_level(self):
        cfg = cfg_with(primary_predicate={"required_items": ["A1", "B1"], "min_level": "partial"})
        self.assertEqual(c.eligible_primaries(self.POOL, cfg), ["x"])

    def test_min_level_is_configurable(self):
        cfg = cfg_with(primary_predicate={"required_items": ["A1", "B1"], "min_level": "native"})
        self.assertEqual(c.eligible_primaries(self.POOL, cfg), [])
        cfg = cfg_with(primary_predicate={"required_items": ["A1"], "min_level": "native"})
        self.assertEqual(c.eligible_primaries(self.POOL, cfg), ["x", "y"])

    def test_no_required_items_makes_every_product_eligible(self):
        self.assertEqual(c.eligible_primaries(self.POOL, cfg_with()), ["x", "y", "z"])

    def test_missing_item_counts_as_unverified(self):
        cfg = cfg_with(primary_predicate={"required_items": ["Q9"], "min_level": "partial"})
        pool = dict(self.POOL, w={"Q9": "native"})
        self.assertEqual(c.eligible_primaries(pool, cfg), ["w"])


class Families(unittest.TestCase):
    def test_config_family_then_variant_base_then_self(self):
        cfg = cfg_with(families={"p-ent": "p"})
        self.assertEqual(c.family_of(cfg, "p-ent"), "p")
        self.assertEqual(c.family_of(cfg, "p+addons", bases={"p+addons": "p"}), "p")
        self.assertEqual(c.family_of(cfg, "q"), "q")

    def test_allow_predicate_excludes_combinations_before_scoring(self):
        lv = {"p": {"A1": "native", "A2": "none", "B1": "none"},
              "p+x": {"A1": "none", "A2": "native", "B1": "none"},
              "q": {"A1": "none", "A2": "none", "B1": "native"}}
        fam = lambda members: len({m.split("+")[0] for m in members}) == len(members)
        res = c.best_capped(CL, lv, 3, ["p", "p+x", "q"], {}, {"p": True, "p+x": True, "q": True}, set(), False,
                            allow=fam)
        self.assertTrue(all(fam(x["members"]) for x in res))
        self.assertNotIn(["p", "p+x"], [x["members"] for x in res])
        self.assertIn(["p+x", "q"], [x["members"] for x in res])


class SearchGuard(unittest.TestCase):
    def test_space_size_counts_combinations_up_to_max_size(self):
        self.assertEqual(c.space_size(14, 4), 14 + 91 + 364 + 1001)
        self.assertEqual(c.space_size(3, 4), 3 + 3 + 1)

    def test_guard_raises_over_the_limit_and_names_both_numbers(self):
        with self.assertRaises(c.SearchSpaceError) as cm:
            c.guard(40, 4, 1000)
        self.assertIn("102090", str(cm.exception).replace(",", ""))  # 40 + 780 + 9880 + 91390
        self.assertIn("1000", str(cm.exception))

    def test_guard_passes_at_or_under_the_limit(self):
        self.assertIsNone(c.guard(14, 4, 1470))
        with self.assertRaises(c.SearchSpaceError):
            c.guard(14, 4, 1469)


class Marginal(unittest.TestCase):
    LV = {"x": {"A1": "native", "A2": "none", "B1": "none"},
          "y": {"A1": "none", "A2": "none", "B1": "partial"},
          "z": {"A1": "none", "A2": "none", "B1": "native"}}
    OPEN = {(p, m): True for p in "xyz" for m in "xyz"}

    def run_marginal(self, tolerance):
        return c.marginal(CL, self.LV, ["x", "y", "z"], ["x", "y", "z"], self.OPEN, {}, set(), False, tolerance)

    def test_marginal_is_score_drop_when_the_member_is_removed(self):
        # all three: A1 native 9 + B1 native 6 = 15 / 18 = 83.3; without y 83.3 (y adds nothing),
        # without z: 9 + 4 = 13 / 18 = 72.2, without x: 6 / 18 = 33.3
        got = self.run_marginal(0.5)
        self.assertEqual(got["marginal"], {"x": 50.0, "y": 0.0, "z": 11.1})
        self.assertTrue(got["tie"])
        self.assertEqual(got["tie_members"], ["y"])

    def test_removal_within_tolerance_counts_as_zero_and_flags_a_tie(self):
        got = self.run_marginal(12.0)
        self.assertEqual(got["marginal"], {"x": 50.0, "y": 0.0, "z": 0.0})
        self.assertEqual(got["tie_members"], ["y", "z"])

    def test_no_tie_when_every_member_matters(self):
        got = c.marginal(CL, self.LV, ["x", "z"], ["x", "z"], self.OPEN, {}, set(), False, 0.5)
        self.assertEqual(got["marginal"], {"x": 50.0, "z": 33.3})
        self.assertFalse(got["tie"])
        self.assertEqual(got["tie_members"], [])

    def test_removing_the_only_eligible_primary_leaves_score_zero(self):
        got = c.marginal(CL, self.LV, ["x", "z"], ["x"], self.OPEN, {}, set(), False, 0.5)
        self.assertEqual(got["marginal"]["x"], 83.3)  # {x, z}: A1 9 + B1 6 = 15 / 18; without x nothing is eligible
        self.assertEqual(got["marginal"]["z"], 33.3)

    def test_singleton_combination_marginal_is_its_score(self):
        got = c.marginal(CL, self.LV, ["x"], ["x"], self.OPEN, {}, set(), False, 0.5)
        self.assertEqual(got["marginal"], {"x": 50.0})
        self.assertFalse(got["tie"])


if __name__ == "__main__":
    unittest.main()
