import hashlib
import json
import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import checklist, config, licence

CFG = config.merge({"run": {"mode": "standard"}})


def cl(i, group="A Email", weight="must", item="Send a campaign"):
    return {"id": i, "group": group, "weight": weight, "item": item}


class Checklist(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()

    def put(self, items):
        fx.write_json(os.path.join(self.run, "checklist.json"), items)

    def test_valid_checklist_passes_and_prints_a_stable_hash(self):
        items = [cl("A1"), cl("A2", weight="nice"), cl("B1", group="B Data", weight="should")]
        self.put(items)
        errs, h = checklist.check(self.run, CFG)
        self.assertEqual(errs, [])
        self.assertEqual(h, hashlib.sha256(json.dumps(items, sort_keys=True, separators=(",", ":")).encode()).hexdigest())
        self.assertEqual(checklist.check(self.run, CFG)[1], h)

    def test_duplicate_ids_missing_group_and_unknown_weight_are_reported(self):
        self.put([cl("A1"), cl("A1"), dict(cl("A2"), group=""), cl("A3", weight="critical"),
                  {"id": "A4", "group": "A", "weight": "must"}])
        errs, _ = checklist.check(self.run, CFG)
        self.assertEqual(errs, ["A1: duplicate id", "A2: missing group", "A3: weight 'critical' not in ['must', 'should', 'nice']",
                                "A4: missing item text"])

    def test_missing_or_empty_checklist(self):
        self.assertEqual(checklist.check(self.run, CFG)[0], ["checklist.json not found"])
        self.put([])
        self.assertEqual(checklist.check(self.run, CFG)[0], ["checklist.json is empty"])

    def sources(self, slug, caps):
        fx.write_json(os.path.join(self.run, "checklist", "sources", f"{slug}.json"),
                      {"slug": slug, "capabilities": [{"cap_id": c, "text": c} for c in caps]})

    def mapping(self, entries):
        fx.write_json(os.path.join(self.run, "checklist", "mapping.json"), entries)

    def test_every_source_capability_must_be_placed_exactly_once(self):
        self.put([cl("A1"), cl("A2")])
        self.sources("p", ["p-001", "p-002", "p-003", "p-004"])
        self.mapping({"mappings": [
            {"cap_id": "p-001", "item": "A1"},
            {"cap_id": "p-001", "item": "A2"},
            {"cap_id": "p-002", "status": "absorbed", "item": "A1", "reason": "same job"},
            {"cap_id": "p-004", "status": "dropped"},
            {"cap_id": "zzz-1", "item": "A1"},
            {"cap_id": "p-005", "item": "Q9"}]})
        errs, _ = checklist.check(self.run, CFG)
        self.assertEqual(sorted(errs), sorted([
            "mapping: p-001 placed 2 times", "mapping: p-003 not placed", "mapping: p-004 dropped without a reason",
            "mapping: zzz-1 is not a source capability", "mapping: p-005 is not a source capability",
            "mapping: p-005 maps to unknown item Q9"]))

    def test_a_complete_mapping_passes_in_list_or_dict_form(self):
        self.put([cl("A1")])
        self.sources("p", ["p-001", "p-002"])
        self.mapping({"p-001": {"item": "A1"}, "p-002": {"status": "dropped", "reason": "vendor slogan"}})
        self.assertEqual(checklist.check(self.run, CFG)[0], [])

    def test_no_mapping_file_means_no_mapping_check(self):
        self.put([cl("A1")])
        self.sources("p", ["p-001"])
        self.assertEqual(checklist.check(self.run, CFG)[0], [])


def rec(**over):
    r = {"class": "O", "quotes": ["grant: GNU General Public License version 3"], "pinned_ref": "v1.2.0",
         "sublicence_scan": True, "notes": ""}
    r.update(over)
    return r


class Licence(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()

    def put(self, slug, record):
        fx.write_json(os.path.join(self.run, "licence", f"{slug}.json"), record)

    def test_complete_admitted_record_passes(self):
        self.put("a", rec())
        self.assertEqual(licence.check(self.run, "a", CFG), [])

    def test_missing_record(self):
        self.assertEqual(licence.check(self.run, "a", CFG), ["licence/a.json not found"])

    def test_class_quote_pinned_ref_and_scan_flag_are_required(self):
        self.put("a", rec(**{"class": "Z", "quotes": [], "pinned_ref": "main", "sublicence_scan": False}))
        errs = licence.check(self.run, "a", CFG)
        self.assertEqual(sorted(errs), sorted([
            "class 'Z' is not one of O, P, I, Fail", "no quote of the licence grant",
            "pinned_ref 'main' is not a pinned tag or commit", "sub-licence scan not done"]))

    def test_a_quote_over_the_word_limit_is_rejected(self):
        self.put("a", rec(quotes=[" ".join(["word"] * 31)]))
        self.assertEqual(licence.check(self.run, "a", CFG), ["quote 1 is 31 words (limit 30)"])

    def test_class_must_be_admitted_for_the_use_case(self):
        self.put("a", rec(**{"class": "I"}))
        cfg = config.merge({"run": {"mode": "standard", "use_case": "client-services"}})
        self.assertEqual(licence.check(self.run, "a", cfg), ["class I is not admitted for use case client-services"])
        self.assertEqual(licence.check(self.run, "a", CFG), [])

    def test_fail_class_is_never_rated(self):
        self.put("a", rec(**{"class": "Fail"}))
        self.assertEqual(licence.check(self.run, "a", CFG), ["class Fail: never rated (record excluded:licence-not-admitted)"])

    def test_disabled_licence_gate_passes_without_a_record(self):
        cfg = config.merge({"run": {"mode": "standard"}, "licence": {"enabled": False}})
        self.assertEqual(licence.check(self.run, "a", cfg), [])


if __name__ == "__main__":
    unittest.main()
