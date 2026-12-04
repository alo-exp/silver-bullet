import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import brief, config, estimate, figures


class Figures(unittest.TestCase):
    NUMBERS = [59.0, 66.7, 3.0, 12.5]

    def test_flatten_collects_numeric_leaves_only(self):
        obj = {"a": 1.5, "b": {"c": 2, "d": "text", "e": [3.25, True]}, "f": None}
        self.assertEqual(sorted(figures.flatten_numbers(obj)), [1.5, 2, 3.25])

    def test_a_figure_absent_from_numbers_fails_with_its_line(self):
        errs = figures.check("Score is 59.0.\nHeadline reaches 71.3 overall.\n", self.NUMBERS)
        self.assertEqual(errs, ["line 2: figure 71.3 is not in numbers.json"])

    def test_figures_in_numbers_pass_including_percent_and_rounding_to_the_written_precision(self):
        self.assertEqual(figures.check("Mautic scores 59.0% and 66.7, a 12.5 point gap, 12.50 exactly.", self.NUMBERS), [])
        self.assertEqual(figures.check("about 66.7 here", [66.66]), [])
        self.assertEqual(figures.check("sign is ignored: -3.0", self.NUMBERS), [])

    def test_a_figure_inside_a_nocheck_span_passes(self):
        text = ("Intro.\n\n<!-- nocheck: vendor list prices, not results -->\nPlan A costs 9.99 and plan B 19.99.\n"
                "<!-- /nocheck -->\nBut 7.77 is checked.\n")
        self.assertEqual(figures.check(text, self.NUMBERS), ["line 6: figure 7.77 is not in numbers.json"])

    def test_an_unclosed_nocheck_span_runs_to_the_end_of_the_paragraph(self):
        text = "<!-- nocheck: quoted vendor figures -->\nA 9.99 and B 8.88.\n\nNext paragraph 7.77.\n"
        self.assertEqual(figures.check(text, self.NUMBERS), ["line 4: figure 7.77 is not in numbers.json"])

    def test_a_nocheck_without_a_reason_is_an_error(self):
        errs = figures.check("<!-- nocheck: -->\nx 9.99\n", self.NUMBERS)
        self.assertEqual(errs[0], "line 1: nocheck without a reason")

    def test_versions_urls_and_integers_are_not_figures(self):
        text = ("Python 3.9.6 and v7.0.3, see https://docs.x.test/en/7.2/page, [link](https://x.test/1.5/a) "
                "and 2026-12-02 and 40 items.")
        self.assertEqual(figures.check(text, []), [])

    def test_thousand_separators_are_normalised(self):
        self.assertEqual(figures.check("pulls: 1,234.5", [1234.5]), [])


class Brief(unittest.TestCase):
    VALUES = {"run": "/runs/r1", "slug": "listmonk", "range": "AD"}

    def test_fills_every_placeholder(self):
        out = brief.render_text("Run `{{run}}` product {{slug}} range {{range}}. Again {{slug}}.", self.VALUES)
        self.assertEqual(out, "Run `/runs/r1` product listmonk range AD. Again listmonk.")

    def test_an_unfilled_placeholder_fails_and_is_named(self):
        with self.assertRaises(brief.BriefError) as cm:
            brief.render_text("Run {{run}} range {{range}} extra {{colour}}", {"run": "/r", "range": None})
        self.assertIn("{{range}}", str(cm.exception))
        self.assertIn("{{colour}}", str(cm.exception))

    def test_an_absolute_home_path_in_the_template_fails(self):
        for bad in ("/Users/alice/work/x", "/home/bob/x", "C:\\Users\\carol\\x"):
            with self.assertRaises(brief.BriefError) as cm:
                brief.render_text("see %s for {{run}}" % bad, self.VALUES)
            self.assertIn("absolute home path", str(cm.exception))

    def test_render_reads_the_named_brief_file(self):
        d = fx.tmp_run()
        fx.write_text(os.path.join(d, "rate.md"), "Product {{slug}} in {{run}}")
        self.assertEqual(brief.render(d, "rate", self.VALUES), "Product listmonk in /runs/r1")
        with self.assertRaises(brief.BriefError) as cm:
            brief.render(d, "nope", self.VALUES)
        self.assertIn("brief 'nope' not found", str(cm.exception))


class Estimate(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        fx.write_json(os.path.join(self.run, "checklist.json"),
                      [{"id": f"A{i}", "group": "A", "weight": "must", "item": "x"} for i in range(60)])
        fx.write_json(os.path.join(self.run, "ledger.json"), {"rows": (
            [{"slug": f"r{i}", "disposition": "rated"} for i in range(4)]
            + [{"slug": f"s{i}", "disposition": "screened"} for i in range(2)]
            + [{"slug": "x", "disposition": "excluded:duplicate"}])})

    def cfg(self, mode):
        return config.merge({"run": {"mode": mode}})

    def test_standard_mode_counts_cells_passes_and_subagent_runs(self):
        e = estimate.estimate(self.run, self.cfg("standard"))
        self.assertEqual((e["items"], e["products_rated"], e["products_screened"]), (60, 4, 2))
        self.assertEqual(e["cells"], 240)
        self.assertEqual(e["cell_passes"], {"rate": 240, "screen": 120, "verify": 240, "adjudicate": 36})
        self.assertEqual(e["subagent_runs"], {"discovery": 4, "checklist-source": 3, "inventory": 4, "rate": 8,
                                              "screen": 4, "verify": 8, "adjudicate": 2, "consistency": 0,
                                              "calibration": 0})
        self.assertEqual(e["subagent_runs_total"], 33)
        self.assertEqual(e["total_cell_passes"], 240 + 120 + 240 + 36)

    def test_quick_mode_rates_once_with_no_verification(self):
        e = estimate.estimate(self.run, self.cfg("quick"))
        self.assertEqual(e["cell_passes"], {"rate": 240, "screen": 120, "verify": 0, "adjudicate": 0})
        self.assertEqual(e["subagent_runs"]["verify"], 0)
        self.assertEqual(e["subagent_runs"]["inventory"], 0)
        self.assertEqual(e["subagent_runs"]["checklist-source"], 2)

    def test_rigorous_adds_calibration_and_consistency_runs(self):
        e = estimate.estimate(self.run, self.cfg("rigorous"))
        self.assertEqual(e["subagent_runs"]["calibration"], 1)
        self.assertEqual(e["subagent_runs"]["consistency"], 1)
        self.assertEqual(e["subagent_runs_total"], 35)

    def test_products_override_when_there_is_no_ledger_yet(self):
        os.remove(os.path.join(self.run, "ledger.json"))
        e = estimate.estimate(self.run, self.cfg("standard"), products=5)
        self.assertEqual((e["products_rated"], e["cells"]), (5, 300))


if __name__ == "__main__":
    unittest.main()
