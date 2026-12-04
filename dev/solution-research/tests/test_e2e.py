"""End to end on the mini run (3 products x 12 items x 2 groups), driven only through the sr.py command line.

Every expected number below was computed by hand (see _minirun.py), not taken from the code under test.
Points native 3, partial 2, integration 1, none 0; weights must 3, should 2, nice 1; 36 weighted points per group.
"""
import io
import os
import shutil
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
import _minirun as mini
from sr import cli

HEALTHY = {"snapshot_date": "2026-11-29", "rated_version": "v2.0", "last_commit_at": "2026-11-01",
           "releases": [{"tag": "v2.0", "published_at": "2026-10-01", "prerelease": False}],
           "contributors": [{"login": f"c{i}", "commits_12m": 30} for i in range(12)], "stars": 900,
           "outside_authors_12m": 40}
FACTS = {"alpha": dict(HEALTHY, created_at="2015-01-01"),     # 11 years old, M1 to M5 pass: Established
         "beta": dict(HEALTHY, created_at="2025-06-01"),      # 17 months: older than 12, younger than 24: Maintained
         "gamma": dict(HEALTHY, created_at="2026-06-01")}     # 5 months: M1 fails: Early


def sr(*argv):
    out, err = io.StringIO(), io.StringIO()
    code = cli.main(list(argv), out, err)
    return code, out.getvalue() + err.getvalue()


class EndToEnd(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        self.addCleanup(shutil.rmtree, self.run, True)

    def ok(self, *argv):
        code, out = sr(*argv, "--run", self.run)
        self.assertEqual(code, 0, f"{argv}: {out}")
        return out

    def numbers(self):
        return fx.read_json(os.path.join(self.run, "results", "latest", "numbers.json"))["numbers"]

    def lay_out_the_agent_outputs(self):
        """What the subagents would write: everything except ledger.json, maturity records and manifest.json."""
        mini.build(self.run)
        for rel in ("ledger.json", "manifest.json"):
            os.remove(os.path.join(self.run, rel))
        for slug in mini.LEVELS:
            os.remove(os.path.join(self.run, "maturity", f"{slug}.json"))
            fx.write_json(os.path.join(self.run, "maturity", f"{slug}.facts.json"), FACTS[slug])

    def test_the_whole_pipeline(self):
        self.lay_out_the_agent_outputs()
        run = self.run

        # stage 02: estimate and preregister
        out = self.ok("estimate")
        self.assertIn("checklist items: 12", out)
        self.ok("init", "--approved-by", "Sam")
        self.ok("gate", "02")

        # stage 04: discovery output -> ledger -> dispositions -> G1
        self.ok("brief", "discovery", "--slug", "web")
        fx.write_json(os.path.join(run, "discovery", "raw", "web.json"), {
            "angle": "web", "queries": [], "blocked": [], "security_notes": [],
            "candidates": [{"name": "Alpha", "repo": "https://github.com/acme/alpha"},
                           {"name": "Beta", "repo": "https://github.com/acme/beta"},
                           {"name": "Gamma", "repo": "https://gitlab.com/acme/gamma"},
                           {"name": "Delta", "repo": "https://github.com/acme/delta"}],
            "excluded": [{"name": "Epsilon", "url": "https://epsilon.test", "code": "not-a-product",
                          "evidence": "a plugin, not a product"}]})
        self.ok("validate", os.path.join(run, "discovery", "raw", "web.json"))
        self.assertIn("5 rows (5 added", self.ok("ledger", "merge"))
        code, out = sr("ledger", "gate", "--run", run)
        self.assertEqual(code, 1)
        self.assertEqual(out.strip(), "row alpha: missing disposition\nrow beta: missing disposition\n"
                         "row gamma: missing disposition\nrow delta: missing disposition")
        ledger = fx.read_json(os.path.join(run, "ledger.json"))
        for row in ledger["rows"]:
            if row["slug"] in mini.LEVELS:
                row["disposition"] = "rated"
            elif row["slug"] == "delta":
                row.update(disposition="excluded:out-of-category", evidence="a different product category")
        fx.write_json(os.path.join(run, "ledger.json"), ledger)
        self.assertIn("5 ledger rows", self.ok("ledger", "gate"))
        self.ok("gate", "04")

        # stage 05: checklist with a source capability placed exactly once
        fx.write_json(os.path.join(run, "checklist", "sources", "alpha.json"), {"slug": "alpha", "capabilities": [
            {"cap_id": "alpha-001", "text": "a1", "url": "https://alpha.test/docs", "quote": "alpha A1 is supported"},
            {"cap_id": "alpha-002", "text": "slogan", "url": "https://alpha.test/docs", "quote": "alpha A2 is supported"}]})
        self.ok("validate", os.path.join(run, "checklist", "sources", "alpha.json"))
        fx.write_json(os.path.join(run, "checklist", "mapping.json"), {"mappings": [
            {"cap_id": "alpha-001", "item": "A1"}, {"cap_id": "alpha-002", "status": "dropped", "reason": "vendor slogan"}]})
        self.assertIn("checklist ok: 12 items", self.ok("checklist", "check"))
        self.ok("gate", "05")

        # stage 06: licence and maturity
        for slug in mini.LEVELS:
            self.ok("licence", slug)
        tiers = {s: self.ok("maturity", s).splitlines()[0] for s in mini.LEVELS}
        self.assertEqual(tiers, {"alpha": "tier: Established", "beta": "tier: Maintained", "gamma": "tier: Early"})
        self.ok("gate", "06")

        # stages 08 and 09: briefs, validation of every agent file, coverage gates
        for slug in mini.LEVELS:
            for rng in ("A", "B"):
                self.ok("brief", "rate", "--slug", slug, "--range", rng)
                self.ok("brief", "verify", "--slug", slug, "--range", rng)
                self.ok("validate", os.path.join(run, "assess", f"{slug}-{rng}.json"))
                self.ok("validate", os.path.join(run, "verify", f"{slug}-{rng}.json"))
        self.ok("gate", "08")
        self.ok("gate", "09")

        # stage 10 and 11: resolve and the quote re-check
        self.assertIn("resolved 3 products, 36 cells, 0 warnings", self.ok("resolve"))
        self.ok("gate", "10")
        self.assertIn("saved-text: 25", self.ok("quotes", "--offline"))
        self.ok("gate", "11")

        # stages 12 and 13: scores, sensitivity, combinations
        self.ok("compile")
        n = self.numbers()
        expected = {
            "score.alpha.total": 48.6, "score.beta.total": 56.9, "score.gamma.total": 66.7,
            "score.alpha.group.Alpha-group": 86.1, "score.alpha.group.Beta-group": 11.1,
            "score.beta.group.Alpha-group": 16.7, "score.beta.group.Beta-group": 97.2,
            "score.gamma.group.Alpha-group": 66.7, "score.gamma.group.Beta-group": 66.7,
            "diff.gamma.beta": 9.8, "diff.gamma.alpha": 18.1, "diff.beta.alpha": 8.3,
            "weights.must-only.alpha.score": 50.0, "weights.must-only.beta.score": 66.7,
            "weights.must-only.gamma.score": 66.7,
            "weights.uniform.alpha.score": 44.4, "weights.uniform.beta.score": 52.8, "weights.uniform.gamma.score": 66.7,
            "band.alpha": 0.0, "band.beta": 0.0, "band.gamma": 0.0,
            "headline.strict.best_gated.score": 62.5, "headline.lenient.best_gated.score": 91.7,
            "headline.strict.best_gated.marginal.alpha": 62.5, "headline.strict.best_gated.marginal.beta": 13.9,
            "headline.lenient.best_gated.marginal.alpha": 91.7, "headline.lenient.best_gated.marginal.beta": 43.1,
            "headline.strict.best_single_gated.score": 56.9,
            "headline.strict.best_gated.diff_vs_single": 5.6, "headline.lenient.best_gated.diff_vs_single": 34.8,
            "headline.strict.best_all.score": 66.7, "headline.lenient.best_all.score": 91.7}
        self.assertEqual({k: n.get(k) for k in expected}, expected)
        combos = fx.read_json(os.path.join(run, "results", "latest", "combos.json"))
        head = combos["headline"]
        self.assertEqual(head["strict"]["best_all"]["members"], ["gamma"])     # gamma alone beats every strict pair
        self.assertEqual(head["lenient"]["best_gated"]["members"], ["alpha", "beta"])
        self.assertEqual(head["lenient"]["best_gated"]["vs_best_single_gated"]["verdict"], "beats")
        self.assertEqual(head["lenient"]["best_gated"]["primary"], "alpha")    # beta fails A1 so cannot be primary
        self.ok("gate", "13")

        # stage 14: a report whose figures all come from numbers.json
        report = os.path.join(run, "report.md")
        fx.write_text(report, "# Report\n\nGamma 66.7, beta 56.9, alpha 48.6. Alpha with beta: 62.5 strict, 91.7 lenient, "
                              "34.8 ahead of beta alone.\n\n## Limits\nNo rows deferred.\n")
        self.ok("figures-check", report)
        self.ok("stale")
        self.ok("gate", "14")

        # stage 15: everything
        out = self.ok("gate", "all")
        self.assertEqual(sum(1 for line in out.splitlines() if line.endswith(" pass")), 12)
        status = self.ok("status")
        self.assertIn("stage: 15", status)
        self.assertIn("open gates: none", status)

        # a figure that is not in numbers.json, and an input that changed after the compile, both fail
        fx.write_text(report, "Gamma 66.8.\n")
        self.assertEqual(sr("figures-check", report, "--run", run)[0], 1)
        fx.write_json(os.path.join(run, "licence", "alpha.json"), {"class": "Fail"})
        code, out = sr("stale", "--run", run)
        self.assertEqual(code, 1)
        self.assertIn("stale results/latest/scores.json", out)
        code, out = sr("gate", "all", "--run", run)
        self.assertEqual(code, 1)
        self.assertIn("G3 fail: alpha: class Fail", out)


if __name__ == "__main__":
    unittest.main()
