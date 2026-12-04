import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import config, resolve

CFG = config.merge({"run": {"mode": "standard"}})
ITEMS = [fx.item("A1", "native", url="u-o", quote="q-o"), fx.item("A2", "partial", url="u-o2", quote="q-o2"),
         fx.item("A3", "none")]


def ver(i, verdict, new_level=None, **extra):
    d = {"id": i, "verdict": verdict, "new_level": new_level, "url": None, "quote": None}
    d.update(extra)
    return d


def ruling(slug, i, level, url="u-a", quote="q-a", **extra):
    d = {"slug": slug, "id": i, "final_level": level, "final_addon": False, "url": url, "quote": quote,
         "rendered": False}
    d.update(extra)
    return d


class Precedence(unittest.TestCase):
    def test_confirmed_cell_keeps_the_original_and_prefers_verifier_evidence(self):
        v = [ver("A1", "confirmed", url="u-v", quote="q-v"), ver("A2", "confirmed"), ver("A3", "confirmed")]
        cells, warns = resolve.resolve_cells("p", ITEMS, v, {}, {})
        self.assertEqual((cells["A1"]["level"], cells["A1"]["url"], cells["A1"]["source"]),
                         ("native", "u-v", "original+verified"))
        self.assertEqual(cells["A2"]["url"], "u-o2")
        self.assertTrue(cells["A1"]["verified"])
        self.assertEqual(warns, [])

    def test_adjudication_beats_the_verifier_and_consistency_beats_adjudication(self):
        v = [ver("A1", "changed", "partial"), ver("A2", "uncertain", "none"), ver("A3", "confirmed")]
        adj = {("p", "A1"): ruling("p", "A1", "none", url=None, quote=None), ("p", "A2"): ruling("p", "A2", "partial")}
        cons = {("p", "A2"): ruling("p", "A2", "native", url="u-c", quote="q-c")}
        cells, _ = resolve.resolve_cells("p", ITEMS, v, adj, cons)
        self.assertEqual((cells["A1"]["level"], cells["A1"]["source"]), ("none", "adjudicated"))
        self.assertEqual((cells["A2"]["level"], cells["A2"]["source"], cells["A2"]["url"]), ("native", "consistency", "u-c"))
        self.assertEqual((cells["A2"]["original_level"], cells["A2"]["verifier_level"]), ("partial", "none"))

    def test_disputed_cell_without_a_ruling_is_an_error_naming_the_cell(self):
        v = [ver("A1", "changed", "partial"), ver("A2", "confirmed"), ver("A3", "confirmed")]
        with self.assertRaises(resolve.ResolveError) as cm:
            resolve.resolve_cells("p", ITEMS, v, {}, {})
        self.assertIn("p A1: disputed cell (changed) has no adjudication", cm.exception.errors)

    def test_cell_missing_from_the_verification_is_an_error(self):
        with self.assertRaises(resolve.ResolveError) as cm:
            resolve.resolve_cells("p", ITEMS, [ver("A1", "confirmed")], {}, {})
        self.assertIn("p A2: cell not verified", cm.exception.errors)

    def test_positive_level_without_evidence_becomes_unverified(self):
        v = [ver("A1", "changed", "partial")]
        adj = {("p", "A1"): ruling("p", "A1", "partial", url=None, quote=None)}
        cells, _ = resolve.resolve_cells("p", ITEMS[:1], v, adj, {})
        self.assertEqual(cells["A1"]["level"], "unverified")

    def test_screen_only_product_keeps_original_levels_and_is_not_verified(self):
        cells, _ = resolve.resolve_cells("p", ITEMS, None, {}, {})
        self.assertEqual({i: c["level"] for i, c in cells.items()}, {"A1": "native", "A2": "partial", "A3": "none"})
        self.assertFalse(any(c["verified"] for c in cells.values()))
        self.assertEqual(cells["A1"]["source"], "original")

    def test_level_outside_the_configured_levels_is_an_error(self):
        bad = [fx.item("A1", "excellent")]
        with self.assertRaises(resolve.ResolveError) as cm:
            resolve.resolve_cells("p", bad, [ver("A1", "confirmed")], {}, {}, points=CFG["levels"])
        self.assertIn("p A1: unknown level 'excellent'", cm.exception.errors)


class AdjudicationOverConfirmed(unittest.TestCase):
    V = [ver("A1", "confirmed"), ver("A2", "confirmed"), ver("A3", "confirmed")]

    def test_ruling_on_a_verifier_confirmed_cell_is_applied_and_warned_about(self):
        adj = {("p", "A1"): ruling("p", "A1", "none", url=None, quote=None)}
        cells, warns = resolve.resolve_cells("p", ITEMS, self.V, adj, {})
        self.assertEqual((cells["A1"]["level"], cells["A1"]["source"]), ("none", "adjudicated"))
        self.assertEqual(len(warns), 1)
        w = warns[0]
        self.assertEqual((w["slug"], w["id"], w["kind"], w["changes_level"]),
                         ("p", "A1", "adjudication-over-confirmed", True))
        self.assertEqual((w["verifier_level"], w["ruling_level"]), ("native", "none"))

    def test_same_level_ruling_still_warns_but_does_not_change_the_level(self):
        adj = {("p", "A2"): ruling("p", "A2", "partial")}
        cells, warns = resolve.resolve_cells("p", ITEMS, self.V, adj, {})
        self.assertEqual(cells["A2"]["level"], "partial")
        self.assertEqual([(w["id"], w["changes_level"]) for w in warns], [("A2", False)])

    def test_ignore_mode_keeps_the_confirmed_cell_and_flags_it(self):
        adj = {("p", "A1"): ruling("p", "A1", "none", url=None, quote=None)}
        cells, warns = resolve.resolve_cells("p", ITEMS, self.V, adj, {}, mode="ignore")
        self.assertEqual(cells["A1"]["level"], "native")
        self.assertTrue(cells["A1"]["adjudication_ignored"])
        self.assertEqual(warns[0]["kind"], "adjudication-ignored")


def write_product(run, slug, items, verify=None, ranges=("",)):
    fx.write_json(os.path.join(run, "assess", f"{slug}.json"), {"slug": slug, "items": items})
    if verify is not None:
        fx.write_json(os.path.join(run, "verify", f"{slug}-AD.json"), {"slug": slug, "items": verify})


class RunLevel(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        fx.write_json(os.path.join(self.run, "checklist.json"),
                      [{"id": i, "group": "G", "weight": "must", "item": "x"} for i in ("A1", "A2", "A3")])
        write_product(self.run, "p", ITEMS, [ver("A1", "changed", "partial"), ver("A2", "confirmed"),
                                              ver("A3", "confirmed")])

    def adj_file(self, name, items):
        fx.write_json(os.path.join(self.run, "adjudicate", name), {"batch": name, "items": items})

    def test_rulings_from_files_are_applied_and_consistency_file_is_separate(self):
        self.adj_file("one.out.json", [ruling("p", "A1", "partial")])
        self.adj_file("consistency.out.json", [ruling("p", "A1", "native", url="u-c", quote="q-c")])
        res = resolve.resolve_run(self.run, CFG)
        self.assertEqual(res["cells"]["p"]["A1"]["source"], "consistency")
        self.assertEqual(res["cells"]["p"]["A1"]["level"], "native")

    def test_conflicting_duplicate_rulings_raise_an_error(self):
        self.adj_file("one.out.json", [ruling("p", "A1", "partial")])
        self.adj_file("two.out.json", [ruling("p", "A1", "none", url=None, quote=None)])
        with self.assertRaises(resolve.ResolveError) as cm:
            resolve.resolve_run(self.run, CFG)
        msg = " ".join(cm.exception.errors)
        self.assertIn("conflicting rulings for p A1", msg)
        self.assertIn("one.out.json", msg)
        self.assertIn("two.out.json", msg)

    def test_identical_duplicate_rulings_are_accepted(self):
        self.adj_file("one.out.json", [ruling("p", "A1", "partial")])
        self.adj_file("two.out.json", [ruling("p", "A1", "partial")])
        self.assertEqual(resolve.resolve_run(self.run, CFG)["cells"]["p"]["A1"]["level"], "partial")

    def test_ruling_on_an_unknown_product_raises_an_error(self):
        self.adj_file("one.out.json", [ruling("p", "A1", "partial"), ruling("ghost", "A1", "none", url=None, quote=None)])
        with self.assertRaises(resolve.ResolveError) as cm:
            resolve.resolve_run(self.run, CFG)
        self.assertIn("ruling for unknown product ghost (A1) in one.out.json", cm.exception.errors)

    def test_ruling_on_an_unknown_cell_raises_an_error(self):
        self.adj_file("one.out.json", [ruling("p", "A1", "partial"), ruling("p", "Z9", "none", url=None, quote=None)])
        with self.assertRaises(resolve.ResolveError) as cm:
            resolve.resolve_run(self.run, CFG)
        self.assertIn("ruling for unknown cell p Z9 in one.out.json", cm.exception.errors)

    def test_config_mode_ignore_is_honoured_and_verify_parts_are_merged(self):
        write_product(self.run, "p", ITEMS, [ver("A1", "confirmed")])
        fx.write_json(os.path.join(self.run, "verify", "p-EK.json"),
                      {"slug": "p", "items": [ver("A2", "confirmed"), ver("A3", "confirmed")]})
        self.adj_file("one.out.json", [ruling("p", "A1", "none", url=None, quote=None)])
        res = resolve.resolve_run(self.run, config.merge({"run": {"mode": "standard"},
                                                          "adjudication_over_confirmed": "ignore"}))
        self.assertEqual(res["cells"]["p"]["A1"]["level"], "native")
        self.assertEqual([w["kind"] for w in res["warnings"]], ["adjudication-ignored"])

    def test_range_parts_of_assessment_are_merged(self):
        fx.write_json(os.path.join(self.run, "assess", "q.json"), {"slug": "q", "items": ITEMS[:1]})
        fx.write_json(os.path.join(self.run, "assess", "q-EK.json"), {"slug": "q", "items": ITEMS[1:]})
        self.adj_file("one.out.json", [ruling("p", "A1", "partial")])  # p's disputed cell
        res = resolve.resolve_run(self.run, CFG)
        self.assertEqual(sorted(res["cells"]["q"]), ["A1", "A2", "A3"])
        self.assertFalse(res["cells"]["q"]["A1"]["verified"])



class LicenceScope(unittest.TestCase):
    PATTERNS = CFG["licence"]["enterprise_path_patterns"]

    def one(self, **over):
        o = fx.item("A1", "native", **over)
        cells, _ = resolve.resolve_cells("p", [o], [ver("A1", "confirmed")], {}, {}, scope_patterns=self.PATTERNS)
        return cells["A1"]

    def test_enterprise_directory_in_the_evidence_url_resolves_to_none(self):
        for url in ("https://github.com/o/r/blob/abc/ee/billing.ts", "https://github.com/o/r/blob/abc/enterprise/sso.py",
                    "https://github.com/o/r/blob/abc/src/audit.ee.ts"):
            c = self.one(url=url)
            self.assertEqual((c["level"], c["source"]), ("none", "licence-scope"), url)
            self.assertIn("enterprise path", c["scope_reason"])

    def test_entitlement_gated_flag_resolves_to_none(self):
        c = self.one(entitlement_gated=True)
        self.assertEqual((c["level"], c["source"]), ("none", "licence-scope"))
        self.assertIn("entitlement", c["scope_reason"])
        c = self.one(enterprise_path=True)
        self.assertEqual(c["level"], "none")

    def test_entitlement_keep_leaves_a_ruled_cell_and_warns_but_still_zeroes_enterprise_paths(self):
        o = fx.item("A1", "partial", entitlement_gated=True, note="lead ruling: the gate is open in a free install")
        cells, warns = resolve.resolve_cells("p", [o], [ver("A1", "confirmed")], {}, {}, scope_patterns=self.PATTERNS,
                                             entitlement="keep")
        self.assertEqual((cells["A1"]["level"], cells["A1"]["source"]), ("partial", "original+verified"))
        self.assertEqual(warns, [{"slug": "p", "id": "A1", "kind": "entitlement-gated-kept", "level": "partial"}])
        o = fx.item("A1", "native", url="https://github.com/o/r/blob/abc/ee/x.ts", entitlement_gated=True)
        cells, warns = resolve.resolve_cells("p", [o], [ver("A1", "confirmed")], {}, {}, scope_patterns=self.PATTERNS,
                                             entitlement="keep")
        self.assertEqual((cells["A1"]["level"], warns), ("none", []))

    def test_entitlement_keep_is_read_from_the_config_by_resolve_run(self):
        run = fx.tmp_run()
        write_product(run, "p", [fx.item("A1", "native", entitlement_gated=True)], [ver("A1", "confirmed")])
        self.assertEqual(resolve.resolve_run(run, CFG)["cells"]["p"]["A1"]["level"], "none")
        cfg = config.merge({"run": {"mode": "standard"}, "licence": {"entitlement_gated": "keep"}})
        res = resolve.resolve_run(run, cfg)
        self.assertEqual(res["cells"]["p"]["A1"]["level"], "native")
        self.assertEqual([w["kind"] for w in res["warnings"]], ["entitlement-gated-kept"])

    def test_ordinary_paths_are_untouched(self):
        for url in ("https://github.com/o/r/blob/abc/committee/notes.md", "https://docs.x.test/guide/employee-ee"):
            self.assertEqual(self.one(url=url)["level"], "native", url)

    def test_a_consistency_ruling_cannot_lift_a_gated_cell_back(self):
        o = fx.item("A1", "native", url="https://github.com/o/r/blob/abc/ee/x.ts")
        cons = {("p", "A1"): ruling("p", "A1", "native", url="https://github.com/o/r/blob/abc/ee/x.ts")}
        cells, _ = resolve.resolve_cells("p", [o], [ver("A1", "confirmed")], {}, cons, scope_patterns=self.PATTERNS)
        self.assertEqual(cells["A1"]["level"], "none")

    def test_run_level_resolution_uses_the_configured_patterns(self):
        run = fx.tmp_run()
        write_product(run, "p", [fx.item("A1", "native", url="https://x.test/vendor/ee/x")], [ver("A1", "confirmed")])
        self.assertEqual(resolve.resolve_run(run, CFG)["cells"]["p"]["A1"]["level"], "none")
        cfg = config.merge({"run": {"mode": "standard"}, "licence": {"enterprise_path_patterns": []}})
        self.assertEqual(resolve.resolve_run(run, cfg)["cells"]["p"]["A1"]["level"], "native")


class DocumentedFileShapes(unittest.TestCase):
    """The file names and fields the stage documents and briefs use."""

    def setUp(self):
        self.run = fx.tmp_run()
        fx.write_json(os.path.join(self.run, "checklist.json"),
                      [{"id": i, "group": "G", "weight": "must", "item": "x"} for i in ("A1", "A2", "B1")])
        for slug, rng, ids in (("p", "A", ("A1", "A2")), ("p", "B", ("B1",))):
            fx.write_json(os.path.join(self.run, "assess", f"{slug}-{rng}.json"), {"slug": slug, "range": rng, "items": [
                fx.item(i, "native", url="u", quote="q", addon=(i == "A2")) for i in ids]})
            fx.write_json(os.path.join(self.run, "verify", f"{slug}-{rng}.json"), {"slug": slug, "range": rng, "items": [
                ver(i, "confirmed") for i in ids]})

    def adj(self, name, items):
        fx.write_json(os.path.join(self.run, "adjudicate", name), {"items": items})

    def test_upper_case_range_files_are_merged_and_addon_is_carried_from_the_rating(self):
        cells = resolve.resolve_run(self.run, CFG)["cells"]["p"]
        self.assertEqual(sorted(cells), ["A1", "A2", "B1"])
        self.assertEqual([cells[i]["addon"] for i in ("A1", "A2", "B1")], [False, True, False])

    def test_final_addon_of_an_adjudication_and_a_consistency_ruling_replaces_the_flag(self):
        self.adj("batch-1.out.json", [ruling("p", "A2", "native", final_addon=False)])
        self.assertFalse(resolve.resolve_run(self.run, CFG)["cells"]["p"]["A2"]["addon"])
        self.adj("consistency-addons.out.json", [ruling("p", "A1", "native", final_addon=True)])
        self.assertTrue(resolve.resolve_run(self.run, CFG)["cells"]["p"]["A1"]["addon"])

    def test_consistency_slug_files_are_consistency_rulings(self):
        self.adj("batch-1.out.json", [ruling("p", "B1", "partial")])
        self.adj("consistency-parenthetical-lists.out.json", [ruling("p", "B1", "none", url=None, quote=None)])
        cell = resolve.resolve_run(self.run, CFG)["cells"]["p"]["B1"]
        self.assertEqual((cell["source"], cell["level"]), ("consistency", "none"))

    def test_a_screening_grade_product_without_verification_does_not_break_resolve(self):
        fx.write_json(os.path.join(self.run, "assess", "q-A.json"), {
            "slug": "q", "grade": "screening", "range": "A", "items": [fx.item("A1", "partial", url="u", quote="q")]})
        res = resolve.resolve_run(self.run, CFG)
        self.assertEqual(sorted(res["cells"]), ["p", "q"])
        self.assertFalse(res["cells"]["q"]["A1"]["verified"])
        self.assertTrue(res["cells"]["p"]["A1"]["verified"])
        self.assertEqual(res["warnings"], [])


if __name__ == "__main__":
    unittest.main()
