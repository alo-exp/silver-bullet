"""Run-folder level: resolve -> quotes -> compile write results with input hashes; stale catches old and orphan files."""
import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import compiler, config, provenance, quotes, resolve

CL = [{"id": "A1", "group": "A", "weight": "must", "item": "a1"},
      {"id": "A2", "group": "A", "weight": "should", "item": "a2"},
      {"id": "B1", "group": "B", "weight": "must", "item": "b1"},
      {"id": "B2", "group": "B", "weight": "nice", "item": "b2"}]


def product(run, slug, levels):
    items = [fx.item(i, lv, url=f"https://{slug}.test/{i}", quote=f"{slug} {i} text")
             for i, lv in zip(("A1", "A2", "B1", "B2"), levels)]
    fx.write_json(os.path.join(run, "assess", f"{slug}-AB.json"), {"slug": slug, "items": items[:2]})
    fx.write_json(os.path.join(run, "assess", f"{slug}-CD.json"), {"slug": slug, "items": items[2:]})
    fx.write_json(os.path.join(run, "verify", f"{slug}-AB.json"), {"slug": slug, "items": [
        {"id": i["id"], "verdict": "confirmed", "url": None, "quote": None} for i in items]})


class RunLevel(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        fx.write_json(os.path.join(self.run, "run-config.json"),
                      {"run": {"mode": "standard"}, "combination": {"enabled": False}})
        fx.write_json(os.path.join(self.run, "checklist.json"), CL)
        product(self.run, "alpha", ("native", "partial", "none", "none"))
        product(self.run, "beta", ("none", "none", "native", "native"))
        fx.write_json(os.path.join(self.run, "ledger.json"), {"rows": [
            {"slug": "alpha", "disposition": "rated"}, {"slug": "beta", "disposition": "rated"}]})
        self.cfg = config.load(self.run)

    def pipeline(self):
        resolve.run(self.run, self.cfg)
        return compiler.compile_run(self.run, self.cfg)

    def test_resolve_writes_cells_and_warnings_with_the_resolve_input_hash(self):
        resolve.run(self.run, self.cfg)
        cells = provenance.read_result(self.run, "cells.json")
        self.assertEqual(cells["inputs_sha256"], provenance.resolve_inputs(self.run))
        self.assertEqual(cells["cells"]["alpha"]["A1"]["level"], "native")
        self.assertEqual(provenance.read_result(self.run, "warnings.json")["warnings"], [])

    def test_compile_writes_scores_numbers_and_hashes_and_stale_passes(self):
        scores, _, _ = self.pipeline()
        self.assertEqual(scores["products"]["alpha"]["total"], round(100 * (9 + 4) / 27, 1))
        for name in ("scores.json", "numbers.json"):
            data = provenance.read_result(self.run, name)
            self.assertEqual(data["inputs_sha256"], provenance.compile_inputs(self.run))
        self.assertEqual(provenance.read_result(self.run, "numbers.json")["numbers"]["score.alpha.total"], 48.1)
        self.assertEqual(provenance.stale(self.run), [])

    def test_quotes_results_feed_the_compile(self):
        resolve.run(self.run, self.cfg)
        quotes.run(self.run, self.cfg, offline=True)   # no saved pages: positive cells are no-saved-text -> unverified
        scores, _, _ = compiler.compile_run(self.run, self.cfg)
        self.assertEqual(scores["products"]["alpha"]["total"], 0.0)
        self.assertEqual(provenance.read_result(self.run, "quotes.json")["inputs_sha256"], provenance.cells_sha(self.run))
        self.assertEqual(provenance.stale(self.run), [])

    def test_stale_detects_an_old_hash_after_an_input_changes(self):
        self.pipeline()
        fx.write_json(os.path.join(self.run, "licence", "alpha.json"), {"class": "O"})
        errs = provenance.stale(self.run)
        self.assertEqual(errs, ["stale results/latest/numbers.json: inputs changed since it was written",
                                "stale results/latest/scores.json: inputs changed since it was written"])

    def test_stale_detects_changed_assessments_and_an_orphan_file(self):
        self.pipeline()
        path = os.path.join(self.run, "assess", "alpha-AB.json")
        data = fx.read_json(path)
        data["items"][0]["level"] = "none"
        fx.write_json(path, data)
        fx.write_text(os.path.join(self.run, "results", "latest", "summary-old.md"), "old")
        fx.write_text(os.path.join(self.run, "results", "summary.md"), "loose")
        errs = provenance.stale(self.run)
        self.assertIn("stale results/latest/cells.json: inputs changed since it was written", errs)
        self.assertIn("orphan results file results/latest/summary-old.md: not part of the current inputs", errs)
        self.assertIn("orphan results file results/summary.md: results belong in results/latest or results/archive", errs)

    def test_compile_archives_the_previous_results(self):
        self.pipeline()
        fx.write_json(os.path.join(self.run, "licence", "beta.json"), {"class": "O"})
        compiler.compile_run(self.run, self.cfg)
        archived = os.listdir(os.path.join(self.run, "results", "archive"))
        self.assertEqual(len(archived), 1)
        self.assertEqual(sorted(os.listdir(os.path.join(self.run, "results", "archive", archived[0]))),
                         ["numbers.json", "scores.json"])
        self.assertEqual(provenance.stale(self.run), [])

    def test_compile_needs_resolved_cells(self):
        with self.assertRaises(compiler.CompileError) as cm:
            compiler.compile_run(self.run, self.cfg)
        self.assertIn("run resolve first", str(cm.exception))

    def test_maturity_is_read_from_a_record_or_computed_from_facts(self):
        resolve.run(self.run, self.cfg)
        fx.write_json(os.path.join(self.run, "maturity", "alpha.json"), {"tier": "Established", "tier_alt": "Maintained"})
        fx.write_json(os.path.join(self.run, "maturity", "beta.facts.json"), {
            "snapshot_date": "2026-11-29", "created_at": "2015-01-01", "rated_version": "v2.0",
            "last_commit_at": "2026-11-01",
            "releases": [{"tag": "v2.0", "published_at": "2026-10-01", "prerelease": False}],
            "contributors": [{"login": f"c{i}", "commits_12m": 30} for i in range(12)], "stars": 900,
            "outside_authors_12m": 40})
        scores, _, _ = compiler.compile_run(self.run, self.cfg)
        self.assertEqual((scores["products"]["alpha"]["maturity"], scores["products"]["alpha"]["maturity_alt"]),
                         ("Established", "Maintained"))
        self.assertEqual(scores["products"]["beta"]["maturity"], "Established")

    def test_addon_overlay_files_and_licence_records_are_read(self):
        fx.write_json(os.path.join(self.run, "addons", "alpha+x.json"),
                      {"base": "alpha", "lenient": {"B1": "native"}, "strict": {"B1": "integration"}})
        fx.write_json(os.path.join(self.run, "licence", "beta.json"), {"class": "Fail"})
        resolve.run(self.run, self.cfg)
        scores, _, _ = compiler.compile_run(self.run, self.cfg)
        self.assertEqual(scores["excluded"], {"beta": "licence class Fail"})
        self.assertEqual(scores["addons"]["alpha+x"]["lenient"]["total"], round(100 * (9 + 4 + 9) / 27, 1))


if __name__ == "__main__":
    unittest.main()
