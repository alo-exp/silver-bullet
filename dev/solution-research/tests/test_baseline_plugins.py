import unittest
import _bootstrap  # noqa: F401  (puts scripts/ on sys.path)
from sr import rubric as r

CUT = "2025-11-27"


def cand(level="native", free=True, name="v/p"):
    return {"name": name, "repo_url": f"https://github.com/{name}", "free": free, "level_with_plugin": level}


def health(pushed="2026-10-01", archived=False):
    return {"pushed_at": pushed, "archived": archived}


class Qualifies(unittest.TestCase):
    def test_free_recent_verified_plugin_qualifies(self):
        self.assertTrue(r.qualifies(cand(), health(), True, True, CUT))

    def test_paid_archived_stale_or_unverified_fail(self):
        self.assertFalse(r.qualifies(cand(free=False), health(), True, True, CUT))
        self.assertFalse(r.qualifies(cand(), health(archived=True), True, True, CUT))
        self.assertFalse(r.qualifies(cand(), health(pushed="2025-06-01"), True, True, CUT))
        self.assertFalse(r.qualifies(cand(), health(), False, True, CUT))
        self.assertFalse(r.qualifies(cand(), health(), True, False, CUT))

    def test_missing_health_fails(self):
        self.assertFalse(r.qualifies(cand(), None, True, True, CUT))


class Upgrade(unittest.TestCase):
    def test_takes_best_qualifying_candidate_and_never_downgrades(self):
        levels = {"A1": "none", "A2": "partial", "A3": "native"}
        plugins = {"A1": [cand("partial", name="a/x"), cand("native", name="a/y")],
                   "A2": [cand("partial", name="b/x")],
                   "A3": [cand("partial", name="c/x")]}
        ok = lambda item_id, c: True
        new, chosen = r.upgrade(levels, plugins, ok)
        self.assertEqual(new, {"A1": "native", "A2": "partial", "A3": "native"})
        self.assertEqual(chosen["A1"], "a/y")
        self.assertNotIn("A3", chosen)
        self.assertNotIn("A2", chosen)

    def test_non_qualifying_candidates_are_ignored(self):
        new, chosen = r.upgrade({"A1": "none"}, {"A1": [cand("native")]}, lambda i, c: False)
        self.assertEqual(new, {"A1": "none"})
        self.assertEqual(chosen, {})

    def test_strict_mode_caps_plugin_levels_at_integration(self):
        new, _ = r.upgrade({"A1": "none", "A2": "partial"},
                           {"A1": [cand("native")], "A2": [cand("native")]}, lambda i, c: True, strict=True)
        self.assertEqual(new, {"A1": "integration", "A2": "partial"})

    def test_plugin_level_none_does_not_count(self):
        new, chosen = r.upgrade({"A1": "none"}, {"A1": [cand("none")]}, lambda i, c: True)
        self.assertEqual((new, chosen), ({"A1": "none"}, {}))


if __name__ == "__main__":
    unittest.main()
