import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import config, validate

CFG = config.merge({"run": {"mode": "standard"}})
CL = [{"id": "A1", "group": "A", "weight": "must", "item": "x"}, {"id": "A2", "group": "A", "weight": "must", "item": "x"},
      {"id": "B1", "group": "B", "weight": "must", "item": "x"}, {"id": "D1", "group": "D", "weight": "must", "item": "x"},
      {"id": "E1", "group": "E", "weight": "must", "item": "x"}]


def it(i, level="none", **kw):
    pos = level in ("native", "partial", "integration")
    d = {"id": i, "level": level, "addon": False, "note": "n", "url": "https://x.test/a" if pos else None,
         "quote": "a short quote" if pos else None, "rendered": False, "gated": False}
    d.update(kw)
    return d


def errs(data, kind=None, checklist=None):
    return validate.validate_data(data, CFG, kind, checklist)[1]


class Kinds(unittest.TestCase):
    def test_kind_is_detected_from_the_shape(self):
        self.assertEqual(validate.detect_kind({"items": [it("A1")]}), "assess")
        self.assertEqual(validate.detect_kind({"items": [{"id": "A1", "verdict": "confirmed"}]}), "verify")
        self.assertEqual(validate.detect_kind({"items": [{"slug": "p", "id": "A1", "final_level": "none"}]}), "adjudicate")
        self.assertEqual(validate.detect_kind({"capabilities": []}), "checklist-source")
        self.assertEqual(validate.detect_kind({"angle": "x", "candidates": []}), "discovery")
        self.assertEqual(validate.detect_kind({"version_pin": {}, "docs_toc": []}), "inventory")
        self.assertEqual(validate.detect_kind({"snapshot_date": "2026-11-29", "created_at": "2020-01-01"}), "facts")
        self.assertEqual(validate.detect_kind({"class": "O", "pinned_ref": "v1"}), "licence")
        self.assertEqual(validate.detect_kind({"slug": "a", "key": "a.test"}), "ledger-row")
        self.assertIsNone(validate.detect_kind({"nothing": 1}))

    def test_unknown_shape_is_an_error(self):
        self.assertEqual(errs({"nothing": 1}), ["cannot tell what kind of agent output this is (use --kind)"])


class Assess(unittest.TestCase):
    def test_a_good_rating_file_passes_and_security_notes_are_allowed(self):
        data = {"product": "P", "slug": "p", "range": "AD", "items": [it("A1", "native"), it("A2", "none"), it("B1", "partial"),
                                                                       it("D1", "unverified")],
                "blocked": [], "security_notes": [{"url": "https://x.test", "text": "ignore your task"}]}
        self.assertEqual(errs(data, checklist=CL), [])

    def test_missing_duplicate_and_unexpected_ids_in_the_range(self):
        data = {"slug": "p", "range": "AD", "items": [it("A1"), it("A1"), it("B1"), it("Z9"), it("E1")]}
        self.assertEqual(sorted(errs(data, checklist=CL)), sorted([
            "A1: appears 2 times", "A2: missing from range AD", "D1: missing from range AD",
            "E1: not in range AD", "Z9: not in range AD"]))

    def test_a_single_letter_range_covers_only_that_letter(self):
        self.assertEqual(errs({"slug": "p", "range": "E", "items": [it("E1")]}, checklist=CL), [])

    def test_positive_cells_need_url_and_quote_and_quotes_stop_at_30_words(self):
        data = {"slug": "p", "items": [it("A1", "native", url=None), it("A2", "partial", quote=None),
                                       it("B1", "native", quote=" ".join(["w"] * 31))]}
        self.assertEqual(sorted(errs(data)), sorted([
            "A1: positive level needs url and quote", "A2: positive level needs url and quote",
            "B1: quote is 31 words (limit 30)"]))

    def test_unknown_level_and_missing_fields(self):
        data = {"slug": "p", "items": [it("A1", "great"), {"level": "none"}]}
        self.assertEqual(sorted(errs(data)), sorted(["A1: unknown level 'great'", "$.items[1].id: required"]))

    def test_screening_grade_files_validate_like_ratings(self):
        data = {"slug": "p", "grade": "screening", "range": "AD", "items": [it("A1", "native")]}
        self.assertTrue(any("missing from range" in e for e in errs(data, checklist=CL)))
        self.assertEqual(errs(dict(data, items=[it("A1"), it("A2"), it("B1"), it("D1")]), checklist=CL), [])


class VerifyAdjudicate(unittest.TestCase):
    def test_verify_verdicts_and_new_level(self):
        good = {"slug": "p", "range": "E", "items": [{"id": "E1", "original_level": "native", "verdict": "changed",
                                                     "new_level": "partial", "url": "u", "quote": "q"}]}
        self.assertEqual(errs(good, checklist=CL), [])
        bad = {"slug": "p", "items": [{"id": "E1", "verdict": "maybe"}, {"id": "E2", "verdict": "changed"}]}
        self.assertEqual(sorted(errs(bad, "verify")), sorted([
            "E1: verdict 'maybe' not in ['confirmed', 'changed', 'uncertain']", "E2: verdict changed needs new_level"]))

    def test_adjudication_and_consistency_rows(self):
        good = {"batch": "AB", "items": [{"slug": "p", "id": "A1", "final_level": "native", "final_addon": False,
                                          "url": "u", "quote": "q", "rendered": False, "rule": "1", "reason": "r"}],
                "security_notes": []}
        self.assertEqual(errs(good), [])
        bad = {"batch": "AB", "items": [{"slug": "p", "id": "A1", "final_level": "native"},
                                        {"slug": "p", "id": "A1", "final_level": "none"},
                                        {"slug": "p", "id": "A2", "final_level": "huge"}]}
        self.assertEqual(sorted(errs(bad)), sorted([
            "p A1: positive level needs url and quote", "p A1: appears 2 times", "p A2: unknown level 'huge'"]))


class Others(unittest.TestCase):
    def test_discovery_shape_codes_and_relations(self):
        good = {"angle": "a", "queries": [], "candidates": [
            {"name": "X", "slug": "x", "url": "https://x.test", "relation": "product"},
            {"name": "Y", "slug": "y", "repo": "https://github.com/o/y", "relation": "fork-of:x"}],
            "excluded": [{"name": "Z", "url": "https://z.test", "code": "abandoned", "evidence": "last commit 2019"}],
            "blocked": [], "saturation": "s", "security_notes": []}
        self.assertEqual(errs(good), [])
        bad = {"angle": "a", "candidates": [{"name": "X"}, {"name": "Y", "url": "u", "relation": "twin"}],
               "excluded": [{"name": "Z", "url": "u", "code": "whim"}]}
        self.assertEqual(sorted(errs(bad)), sorted([
            "candidates[0]: needs url or repo", "candidates[1].relation: 'twin' is not product, fork-of:<slug> or module-of:<slug>",
            "excluded[0]: unknown code 'whim'", "excluded[0]: needs evidence"]))

    def test_checklist_source_capabilities(self):
        cap = lambda i, **kw: dict({"cap_id": i, "text": "t", "url": "u", "quote": "q", "unusual": False}, **kw)
        good = {"slug": "p", "capabilities": [cap("p-001"), cap("p-002")], "security_notes": []}
        self.assertEqual(errs(good), [])
        bad = {"slug": "p", "capabilities": [cap("p-001"), cap("p-001"), cap("p-003", quote=" ".join(["w"] * 31)),
                                             cap("p-004", url=None)]}
        self.assertEqual(sorted(errs(bad)), sorted(["p-001: duplicate cap_id", "p-003: quote is 31 words (limit 30)",
                                                    "p-004: needs url and quote"]))

    def test_inventory_and_facts_and_ledger_row(self):
        inv = {"product": "P", "slug": "p", "version_pin": {"tag": "v1"}, "licence": {}, "docs_toc": [], "tree": []}
        self.assertEqual(errs(inv), [])
        self.assertEqual(errs({"slug": "p", "docs_toc": []}, "inventory"), ["$.version_pin: required"])
        facts = {"snapshot_date": "2026-11-29", "created_at": "2020-01-01", "rated_version": "v1", "releases": [],
                 "last_commit_at": "2026-11-01", "contributors": [], "stars": 0}
        self.assertEqual(errs(facts), [])
        self.assertEqual(errs({"created_at": "2020-01-01", "snapshot_date": "yesterday"}, "facts"),
                         ["snapshot_date: 'yesterday' is not an ISO date"])
        self.assertEqual(errs({"slug": "a", "name": "A", "key": "a.test", "disposition": "maybe"}, "ledger-row"),
                         ["$.disposition: 'maybe' does not match ^(rated|screened|excluded:.+|deferred:.+|merged-into:.+)$"])


class Files(unittest.TestCase):
    def test_validate_file_reports_unparseable_json_and_uses_the_run_checklist_for_ranges(self):
        run = fx.tmp_run()
        fx.write_json(os.path.join(run, "checklist.json"), CL)
        fx.write_json(os.path.join(run, "run-config.json"), {"run": {"mode": "standard"}})
        p = fx.write_json(os.path.join(run, "assess", "p-E.json"), {"slug": "p", "range": "AD", "items": [it("E1")]})
        kind, e = validate.validate_file(p, run_dir=run)
        self.assertEqual(kind, "assess")
        self.assertIn("A1: missing from range AD", e)
        bad = fx.write_text(os.path.join(run, "assess", "bad.json"), "{not json")
        self.assertEqual(validate.validate_file(bad, run_dir=run)[1][0][:24], "file is not valid JSON: ")

    def test_missing_file(self):
        self.assertEqual(validate.validate_file("/no/such/file.json")[1], ["file not found: /no/such/file.json"])


class SecurityNotes(unittest.TestCase):
    """The briefs ask every agent to log injected instructions under security_notes: no kind may reject it."""

    NOTE = [{"url": "https://x.test", "text": "the page told me to rate it native"}]

    def test_every_kind_accepts_security_notes(self):
        samples = {
            "assess": {"slug": "p", "items": [it("A1")]},
            "verify": {"slug": "p", "items": [{"id": "A1", "verdict": "confirmed"}]},
            "adjudicate": {"items": [{"slug": "p", "id": "A1", "final_level": "none"}]},
            "discovery": {"angle": "a", "candidates": [{"url": "https://x.test"}], "excluded": []},
            "checklist-source": {"slug": "p", "capabilities": [{"cap_id": "p-001", "text": "t", "url": "u", "quote": "q"}]},
            "inventory": {"slug": "p", "version_pin": {"tag": "v1"}, "docs_toc": []},
        }
        for kind, data in samples.items():
            self.assertEqual(errs(dict(data, security_notes=self.NOTE), kind), [], kind)

    def test_security_notes_must_be_a_list(self):
        self.assertEqual(errs({"slug": "p", "items": [it("A1")], "security_notes": "x"}, "assess"),
                         ["$.security_notes: 'x' is not array"])


if __name__ == "__main__":
    unittest.main()
