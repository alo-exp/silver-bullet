import json
import os
import tempfile
import unittest
import _bootstrap  # noqa: F401
from sr import config


def write_cfg(obj):
    d = tempfile.mkdtemp()
    with open(os.path.join(d, "run-config.json"), "w") as f:
        json.dump(obj, f)
    return d


TEMPLATE = os.path.join(_bootstrap.SKILL, "assets", "run-config.template.json")


class Template(unittest.TestCase):
    @unittest.skipUnless(os.path.exists(TEMPLATE), "skill template not present")
    def test_the_shipped_template_loads_and_keeps_its_extra_keys(self):
        with open(TEMPLATE) as f:
            tpl = json.load(f)
        d = write_cfg(tpl)
        cfg = config.load(d)
        self.assertEqual(cfg["run"]["question_type"], "landscape")
        self.assertEqual(cfg["run"]["category"], "")
        self.assertEqual(cfg["availability_rule"]["counts"][0], "generally available")
        self.assertEqual(cfg["edition_rule"]["paid_or_gated_is"], "none")
        self.assertEqual(cfg["discovery"]["min_angles"], 4)
        self.assertEqual(cfg["licence"]["class_definitions"]["O"], "OSI-approved licence.")
        self.assertIsNone(cfg["combination"]["api_item"])
        self.assertEqual(cfg["combination"]["search_limit"], 100000)
        self.assertEqual(cfg["adjudication_over_confirmed"], "apply")
        self.assertEqual(cfg["variants"], [])

    def test_a_bare_config_still_has_discovery_and_edition_defaults(self):
        cfg = config.load(write_cfg({"run": {"mode": "quick"}}))
        self.assertEqual(cfg["discovery"]["min_angles"], 4)
        self.assertTrue(cfg["edition_rule"]["addon_flag"])

    def test_variant_entries_are_validated(self):
        good = {"name": "vendor-paid-none", "set_level": "none", "where": {"field": "vendor_paid", "equals": True}}
        self.assertEqual(config.validate(config.merge({"run": {"mode": "quick"}, "variants": [good]})), [])
        errs = config.validate(config.merge({"run": {"mode": "quick"}, "variants": [
            {"set_level": "none"}, dict(good, name="b", set_level="great"),
            dict(good, name="c", where={"field": "x"}), dict(good, name="b")]}))
        self.assertEqual(errs, ["variants[0]: name is required",
                                "variants[0].where: needs field and one of equals, not_equals, in, not_in",
                                "variants[1].set_level: 'great' is not a level",
                                "variants[2].where: needs field and one of equals, not_equals, in, not_in",
                                "variants[3].name: duplicate 'b'"])

    def test_entitlement_gated_rule_defaults_to_none_and_accepts_keep_only_besides(self):
        self.assertEqual(config.defaults()["licence"]["entitlement_gated"], "none")
        self.assertEqual(config.validate(config.merge({"run": {"mode": "quick"}, "licence": {"entitlement_gated": "keep"}})), [])
        errs = config.validate(config.merge({"run": {"mode": "quick"}, "licence": {"entitlement_gated": "maybe"}}))
        self.assertEqual(errs, ["licence.entitlement_gated: 'maybe' is not 'none' or 'keep'"])

    def test_connector_pairs_are_validated(self):
        ok = [["a", "b"], {"primary": "a", "member": "c", "found": False}]
        self.assertEqual(config.validate(config.merge({"run": {"mode": "quick"}, "connectors": {"pairs": ok}})), [])
        errs = config.validate(config.merge({"run": {"mode": "quick"}, "connectors": {"pairs": [["a"], {"primary": "a"}]}}))
        self.assertEqual(errs, ["connectors.pairs[0]: need [primary, member] or {primary, member}",
                                "connectors.pairs[1]: need [primary, member] or {primary, member}"])


class Load(unittest.TestCase):
    def test_minimal_config_gets_defaults_merged(self):
        cfg = config.load(write_cfg({"run": {"mode": "quick"}, "weights": {"must": 5, "should": 2, "nice": 1}}))
        self.assertEqual(cfg["weights"], {"must": 5, "should": 2, "nice": 1})
        self.assertEqual(cfg["levels"]["native"], 3)
        self.assertEqual(cfg["evidence"]["quote_max_words"], 30)
        self.assertEqual(cfg["maturity"]["established_age_months"], 24)
        self.assertEqual(cfg["mode_gates"]["quick"], ["G0", "G1", "G5", "G7", "G8"])

    def test_user_levels_replace_not_merge_with_default_levels(self):
        cfg = config.load(write_cfg({"run": {"mode": "standard"},
                                     "levels": {"full": 2, "none": 0, "unverified": 0},
                                     "primary_predicate": {"min_level": "full"},
                                     "combination": {"member_cap_level": "full"}}))
        self.assertEqual(cfg["levels"], {"full": 2, "none": 0, "unverified": 0})

    def test_unknown_mode_is_an_error(self):
        with self.assertRaises(config.ConfigError) as cm:
            config.load(write_cfg({"run": {"mode": "fast"}}))
        self.assertIn("run.mode: 'fast' not in ['quick', 'standard', 'rigorous']", cm.exception.errors)

    def test_levels_must_include_none_and_unverified(self):
        errs = config.validate(config.merge({"run": {"mode": "quick"}, "levels": {"native": 3}}))
        self.assertIn("levels: must define 'none' and 'unverified'", errs)

    def test_primary_predicate_must_use_known_level(self):
        errs = config.validate(config.merge({"run": {"mode": "quick"},
                                             "primary_predicate": {"required_items": ["A1"], "min_level": "great"}}))
        self.assertIn("primary_predicate.min_level: 'great' is not a level", errs)

    def test_negative_weight_is_an_error(self):
        errs = config.validate(config.merge({"run": {"mode": "quick"}, "weights": {"must": -1}}))
        self.assertTrue(any(e.startswith("weights.must") for e in errs), errs)

    def test_missing_file_is_an_error(self):
        with self.assertRaises(config.ConfigError):
            config.load(tempfile.mkdtemp())

    def test_defaults_are_independent_copies(self):
        a = config.defaults()
        a["weights"]["must"] = 99
        self.assertEqual(config.defaults()["weights"]["must"], 3)


if __name__ == "__main__":
    unittest.main()
