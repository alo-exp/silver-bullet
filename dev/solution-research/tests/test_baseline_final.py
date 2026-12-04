import unittest
import _bootstrap  # noqa: F401  (puts scripts/ on sys.path)
from sr import final as f

O = {"level": "native", "addon": False, "url": "u0", "quote": "q0"}


class Resolve(unittest.TestCase):
    def test_confirmed_keeps_original(self):
        r = f.resolve(O, {"verdict": "confirmed"}, None)
        self.assertEqual((r["level"], r["addon"], r["url"], r["source"]), ("native", False, "u0", "original+verified"))

    def test_confirmed_with_better_evidence_uses_verifier_evidence(self):
        r = f.resolve(O, {"verdict": "confirmed", "url": "u1", "quote": "q1"}, None)
        self.assertEqual((r["level"], r["url"], r["quote"]), ("native", "u1", "q1"))

    def test_adjudication_wins_over_both(self):
        v = {"verdict": "changed", "new_level": "partial", "new_addon": True, "url": "u1", "quote": "q1"}
        a = {"final_level": "none", "final_addon": False, "url": None, "quote": None}
        r = f.resolve(O, v, a)
        self.assertEqual((r["level"], r["addon"], r["source"]), ("none", False, "adjudicated"))

    def test_disputed_without_adjudication_is_an_error(self):
        with self.assertRaises(ValueError):
            f.resolve(O, {"verdict": "changed", "new_level": "partial"}, None)
        with self.assertRaises(ValueError):
            f.resolve(O, {"verdict": "uncertain"}, None)

    def test_missing_verification_is_an_error(self):
        with self.assertRaises(ValueError):
            f.resolve(O, None, None)

    def test_positive_level_without_evidence_is_unverified(self):
        a = {"final_level": "partial", "final_addon": False, "url": None, "quote": None}
        r = f.resolve(O, {"verdict": "changed", "new_level": "partial"}, a)
        self.assertEqual(r["level"], "unverified")


if __name__ == "__main__":
    unittest.main()
