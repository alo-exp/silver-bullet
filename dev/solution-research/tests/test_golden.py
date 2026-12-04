"""Golden regression: the sr tools against the 2026-11-29 OSS-vs-union run.

The old run folder is read only; every output goes to a temporary folder. The tests are skipped when SR_GOLDEN_RUN is
unset. When it is set (to the old run's folder, for example <research-dir>/2026-11-29-oss-vs-union) the folder must
exist and be complete, otherwise GoldenRunConfiguration fails: a mistyped path never passes as a skip.
The adapter in _golden.py only restructures the old inputs (see its docstring); it changes no level, quote or ruling.

Result with adjudication_over_confirmed = "ignore" (the old compile's behaviour): the resolved level of every cell of
every product and add-on matches results/matrix_oss.csv; total, group scores and must gaps of every product, add-on
reading and the erxes vendor-paid-none variant match results/oss_scores.json; band, maturity tier, licence class and
adjudication_ignored match; the screen-only list, the headline blocks (strict, lenient) and the top-25 lists (strict,
lenient, raw, and the Mautic-primary lists) match results/combos.json.

Result with adjudication_over_confirmed = "apply" (the new default): no level and no score changes. The only two cells
the old compile marked adjudication_ignored are erxes D2 (verifier partial, ruling integration) and erxes I6 (verifier
native, ruling partial). The old compile kept the verifier's level on both and listed them as ignored; the new resolve
applies the adjudication, warns (adjudication-over-confirmed, changes_level true), and a later consistency ruling sets
both cells to the same levels (integration and partial), so every resolved level, score, band, headline and top list is
identical to the old run. The one visible difference is erxes' adjudication_ignored list, which is empty instead of
[D2, I6].

Differences not in the list above are failures. Known, deliberate departures from the old tools that this test does
not compare: erxes:core-only (it needs a product-specific text rule), the add-on selection logic (the overlays come
from the old matrix) and the old plugin-version freshness cut-off.
"""
import os
import shutil
import tempfile
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
import _golden as golden
from sr import compiler, config, provenance, resolve, rubric

HEAD_KEYS = {"best_non_mautic": "best_without_reference", "best_mautic_primary": "best_reference_primary",
             "best_gated": "best_gated", "best_gated_alt": "best_gated_alt",
             "best_gated_non_mautic": "best_gated_without_reference",
             "best_gated_alt_non_mautic": "best_gated_alt_without_reference", "best_single_gated": "best_single_gated"}
PICK = ("members", "primary", "score", "must_gaps")


def pick(c):
    return c and {k: c[k] for k in PICK}


def row(c, raw):
    return (tuple(c["members"]), tuple(c.get("primaries", [])) if raw else c["primary"], c["score"])


class Compiled:
    """Build, resolve and compile the golden run once per class."""
    mode = "ignore"

    @classmethod
    def setUpClass(cls):
        cls.root = fx.tmp_run()
        golden.build(cls.root, cls.mode)
        cls.cfg = config.load(cls.root)
        cls.resolved = resolve.run(cls.root, cls.cfg)
        cls.scores, cls.combos, cls.numbers = compiler.compile_run(cls.root, cls.cfg)
        cls.old, cls.old_c, cls.matrix = golden.old_scores(), golden.old_combos(), golden.old_matrix()
        cls.checklist = fx.read_json(os.path.join(cls.root, "checklist.json"))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.root, True)

    def levels(self, name):
        """Final levels of a product or add-on reading, from its own resolved cells or overlay."""
        if name in self.resolved["cells"]:
            return {i: c["level"] for i, c in self.resolved["cells"][name].items()}
        base, tag = name.split(":")
        a = fx.read_json(os.path.join(self.root, "addons", f"{base}.json"))
        lv = {i: c["level"] for i, c in self.resolved["cells"][a["base"]].items()}
        lv.update({i: l for i, l in a[tag].items() if rubric.POINTS[l] > rubric.POINTS[lv.get(i, "unverified")]})
        return lv


class GoldenRunConfiguration(unittest.TestCase):
    """SR_GOLDEN_RUN unset skips the golden tests; set but missing, unreadable or incomplete is a failure."""

    def setUp(self):
        self.saved = golden.GOLDEN
        self.addCleanup(setattr, golden, "GOLDEN", self.saved)

    def test_the_configured_run_is_usable(self):
        self.assertIsNone(golden.problem(), "SR_GOLDEN_RUN is set but does not name a usable old run")

    def test_unset_is_not_a_problem_and_skips(self):
        golden.GOLDEN = ""
        self.assertIsNone(golden.problem())
        self.assertFalse(golden.available())

    def test_a_missing_folder_is_a_problem(self):
        golden.GOLDEN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "no-such-golden-run")
        self.assertIn("no-such-golden-run", golden.problem())

    def test_an_incomplete_folder_is_a_problem(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        golden.GOLDEN = d
        self.assertIn("checklist_union.json", golden.problem())


@unittest.skipUnless(golden.available(), "SR_GOLDEN_RUN is not set")
class GoldenIgnoreMode(Compiled, unittest.TestCase):
    def test_resolved_levels_match_the_old_matrix_for_every_cell(self):
        for name in self.matrix:
            levels = self.levels(name)
            self.assertEqual({i: levels.get(i, "unverified") for i in self.matrix[name]}, self.matrix[name], name)

    def test_product_scores_match(self):
        for key, old in self.old.items():
            if key == "erxes:core-only":
                continue
            if key == "erxes:vendor-paid-none":
                new = self.scores["variants"]["vendor-paid-none"]["erxes"]
            elif ":" in key:
                name, tag = key.split(":")
                new = self.scores["addons"][name][tag]
            else:
                new = self.scores["products"][key]
                for f in ("band", "adjudication_ignored", "maturity", "licence_class"):
                    self.assertEqual(new[f], old[f], f"{key} {f}")
                self.assertEqual(new["verified"], old["verified"], f"{key} verified")
            for f in ("total", "groups", "must_gaps"):
                self.assertEqual(new[f], old[f], f"{key} {f}")

    def test_the_alternative_maturity_tier_and_the_pool_match(self):
        self.assertEqual(self.scores["products"]["odoo"]["maturity_alt"], "Maintained")
        self.assertEqual(self.combos["params"]["pool"], self.old_c["params"]["pool"])
        self.assertEqual(self.scores["screen_only"], self.old_c["screen_only"])
        self.assertEqual(self.scores["excluded"], {})

    def test_headline_blocks_match(self):
        for variant in ("strict", "lenient"):
            for old_key, new_key in HEAD_KEYS.items():
                self.assertEqual(pick(self.combos["headline"][variant][new_key]),
                                 pick(self.old_c["headline"][variant][old_key]), f"{variant} {old_key}")

    def test_top_lists_match(self):
        for variant in ("strict", "lenient", "raw"):
            for old_key, new_key in (("top", "top"), ("mautic", "reference")):
                raw = variant == "raw"
                self.assertEqual([row(c, raw) for c in self.combos["variants"][variant][new_key]],
                                 [row(c, raw) for c in self.old_c["variants"][variant][old_key]], f"{variant} {old_key}")

    def test_warnings_are_the_two_ignored_cells_and_the_kept_entitlement_cells(self):
        kinds = {}
        for w in self.resolved["warnings"]:
            kinds.setdefault(w["kind"], []).append((w["slug"], w["id"]))
        self.assertEqual(sorted(kinds["adjudication-ignored"]), [("erxes", "D2"), ("erxes", "I6")])
        self.assertEqual({s for s, _ in kinds["entitlement-gated-kept"]}, {"hivemtk"})
        self.assertEqual(set(kinds), {"adjudication-ignored", "entitlement-gated-kept"})

    def test_the_compiled_results_are_fresh(self):
        self.assertEqual(provenance.stale(self.root), [])


@unittest.skipUnless(golden.available(), "SR_GOLDEN_RUN is not set")
class GoldenApplyMode(Compiled, unittest.TestCase):
    mode = "apply"
    IGNORED = {("erxes", "D2"): ("partial", "integration"), ("erxes", "I6"): ("native", "partial")}

    def test_every_resolved_level_still_matches_the_old_matrix(self):
        for slug, cells in self.resolved["cells"].items():
            self.assertEqual({i: c["level"] for i, c in cells.items()},
                             {i: self.matrix[slug].get(i, "unverified") for i in cells}, slug)

    def test_the_two_formerly_ignored_cells_warn_and_a_consistency_ruling_settles_them(self):
        w = {(x["slug"], x["id"]): x for x in self.resolved["warnings"] if x["kind"] == "adjudication-over-confirmed"}
        for key, (verifier, ruling) in self.IGNORED.items():
            self.assertEqual((w[key]["verifier_level"], w[key]["ruling_level"], w[key]["changes_level"]),
                             (verifier, ruling, True), key)
            cell = self.resolved["cells"][key[0]][key[1]]
            self.assertEqual((cell["source"], cell["level"]), ("consistency", ruling), key)

    def test_scores_bands_and_combinations_are_identical_to_the_old_run(self):
        for key, new in self.scores["products"].items():
            for f in ("total", "groups", "must_gaps", "band"):
                self.assertEqual(new[f], self.old[key][f], f"{key} {f}")
        for variant in ("strict", "lenient"):
            for old_key, new_key in HEAD_KEYS.items():
                self.assertEqual(pick(self.combos["headline"][variant][new_key]),
                                 pick(self.old_c["headline"][variant][old_key]), f"{variant} {old_key}")

    def test_the_only_difference_is_the_empty_ignored_list(self):
        self.assertEqual(self.scores["products"]["erxes"]["adjudication_ignored"], [])
        self.assertEqual(self.old["erxes"]["adjudication_ignored"], ["D2", "I6"])
        self.assertTrue(all(p["adjudication_ignored"] == [] for p in self.scores["products"].values()))


if __name__ == "__main__":
    unittest.main()
