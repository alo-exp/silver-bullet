"""Gates G0 to G11 on a complete mini run, and one failing variation per gate."""
import os
import shutil
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
import _minirun as mini
from sr import compiler, config, gate, manifest, quotes, resolve


def pipeline(run, cfg):
    resolve.run(run, cfg)
    quotes.run(run, cfg, offline=True)
    compiler.compile_run(run, cfg)


class GateCase(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        self.addCleanup(shutil.rmtree, self.run, True)
        self.cfg = mini.build(self.run)
        pipeline(self.run, self.cfg)

    def errors(self, stage, g=None):
        res = gate.run(self.run, config.load(self.run), stage)
        if g:
            return res["gates"][g]["errors"]
        return [f"{k}: {e}" for k, v in res["gates"].items() for e in v["errors"]]

    def edit(self, rel, fn):
        path = os.path.join(self.run, rel)
        data = fx.read_json(path)
        fn(data)                       # mutate in place; the return value is ignored
        fx.write_json(path, data)


class StageMap(unittest.TestCase):
    def test_stage_numbers_are_two_digit_and_all(self):
        self.assertEqual([gate.normalise_stage(s) for s in ("08", "8", "10", "13", "14", "all")],
                         ["08", "08", "10", "13", "14", "all"])
        with self.assertRaises(ValueError):
            gate.normalise_stage("99")
        with self.assertRaises(ValueError):
            gate.normalise_stage("later")

    def test_each_stage_runs_its_gates(self):
        self.assertEqual({k: gate.STAGE_GATES[k] for k in ("02", "04", "05", "06", "08", "09", "10", "11", "12", "13", "14")},
                         {"02": ["G0"], "04": ["G1"], "05": ["G2"], "06": ["G3"], "08": ["G4", "G5"], "09": ["G5"],
                          "10": ["G6"], "11": ["G7"], "12": ["G8"], "13": ["G9", "G10", "G11"], "14": ["G8"]})

    def test_mode_gates_decide_what_applies(self):
        quick = config.merge({"run": {"mode": "quick"}})
        self.assertEqual([g for g in gate.ORDER if gate.applicable(quick, g)], ["G0", "G1", "G5", "G7", "G8"])
        std = config.merge({"run": {"mode": "standard"}, "combination": {"enabled": True}})
        self.assertEqual([g for g in gate.ORDER if gate.applicable(std, g)],
                         ["G0", "G1", "G2", "G3", "G5", "G6", "G7", "G8", "G9", "G10", "G11"])
        std_off = config.merge({"run": {"mode": "standard"}, "combination": {"enabled": False}})
        self.assertNotIn("G9", [g for g in gate.ORDER if gate.applicable(std_off, g)])
        rig_off = config.merge({"run": {"mode": "rigorous"}, "combination": {"enabled": False}})
        self.assertEqual([g for g in gate.ORDER if gate.applicable(rig_off, g)],
                         ["G0", "G1", "G2", "G3", "G4", "G5", "G6", "G7", "G8"])


class WholeRun(GateCase):
    def test_a_good_run_passes_every_gate(self):
        res = gate.run(self.run, self.cfg, "all")
        self.assertEqual({k: v["status"] for k, v in res["gates"].items()}, {g: "pass" for g in gate.ORDER})
        self.assertTrue(res["ok"])

    def test_gates_not_in_the_mode_are_not_applicable_and_do_not_fail(self):
        self.edit("run-config.json", lambda d: d["run"].update(mode="quick"))
        manifest.amend(self.run, "mode", "tester")
        pipeline(self.run, config.load(self.run))          # results follow the amended config
        res = gate.run(self.run, config.load(self.run), "all")
        self.assertEqual({k: v["status"] for k, v in res["gates"].items()},
                         {g: ("pass" if g in ("G0", "G1", "G5", "G7", "G8") else "n/a") for g in gate.ORDER})
        self.assertTrue(res["ok"])

    def test_a_single_stage_runs_only_its_gates(self):
        res = gate.run(self.run, self.cfg, "08")
        self.assertEqual(sorted(res["gates"]), ["G4", "G5"])
        self.assertEqual(gate.run(self.run, self.cfg, "03")["gates"], {})

    def test_results_are_recorded_in_the_manifest(self):
        gate.run(self.run, self.cfg, "08")
        m = manifest.read(self.run)
        self.assertEqual(m["gates"]["G5"]["status"], "pass")
        self.assertEqual(m["stage"], "08")
        self.edit("assess/alpha-A.json", lambda d: d["items"].pop())
        gate.run(self.run, self.cfg, "08")
        m = manifest.read(self.run)
        self.assertEqual(m["gates"]["G5"]["status"], "fail")
        self.assertEqual(m["stage"], "08", "a failed stage does not move the stage back or forward")


class G0G1G2G3(GateCase):
    def test_g0_catches_a_changed_preregistration(self):
        fx.write_text(os.path.join(self.run, "preregistration.md"), "changed")
        self.assertEqual(self.errors("02"), ["G0: preregistration.md changed since init: record it with amend"])

    def test_g1_lists_rows_without_a_disposition(self):
        self.edit("ledger.json", lambda d: d["rows"][0].pop("disposition"))
        self.assertEqual(self.errors("04"), ["G1: row alpha: missing disposition"])

    def test_g2_catches_duplicate_ids(self):
        self.edit("checklist.json", lambda d: d.append(dict(d[0])))
        self.assertEqual(self.errors("05"), ["G2: A1: duplicate id"])

    def test_g3_checks_every_rated_product(self):
        self.edit("licence/alpha.json", lambda d: d.update({"class": "Fail"}))
        os.remove(os.path.join(self.run, "licence", "beta.json"))
        self.assertEqual(self.errors("06"), [
            "G3: alpha: class Fail: never rated (record excluded:licence-not-admitted)",
            "G3: beta: licence/beta.json not found"])

    def test_g3_skips_products_that_are_not_rated(self):
        self.edit("ledger.json", lambda d: d["rows"][0].update(disposition="screened"))
        os.remove(os.path.join(self.run, "licence", "alpha.json"))
        self.assertEqual(self.errors("06"), [])


class G4(GateCase):
    def disagree(self, *files):
        for f in files:
            self.edit(f"assess/{f}.json", lambda d: d["calibration"][0].update(level="native"))

    def test_a_small_disagreement_needs_no_ruling(self):
        self.disagree("alpha-A")                       # 1 of 6 calibration cells = 16.7%, limit 30%
        self.assertEqual(self.errors("08", "G4"), [])

    def test_a_large_disagreement_needs_a_consistency_ruling(self):
        self.disagree("alpha-A", "beta-A")             # 2 of 6 = 33.3%
        self.assertEqual(self.errors("08", "G4"), [
            "calibration disagreement 33.3% exceeds 30.0% (2 of 6 cells); A1 has no consistency ruling queued or done"])
        fx.write_json(os.path.join(self.run, "adjudicate", "consistency.in.json"),
                      {"items": [{"slug": "gamma", "id": "A1"}]})
        self.assertEqual(self.errors("08", "G4"), [])

    def test_a_range_without_calibration_fails(self):
        self.edit("assess/beta-B.json", lambda d: d.pop("calibration"))
        self.assertEqual(self.errors("08", "G4"), ["assess/beta-B.json: calibration rated none of B1"])

    def test_g4_is_not_applicable_without_calibration_items(self):
        self.edit("run-config.json", lambda d: d.pop("calibration"))
        manifest.amend(self.run, "no calibration", "tester")
        res = gate.run(self.run, config.load(self.run), "08")
        self.assertEqual(res["gates"]["G4"]["status"], "n/a")
        self.assertIn("no calibration items", res["gates"]["G4"]["notes"][0])


class G5(GateCase):
    def test_missing_and_duplicate_ids_are_listed(self):
        self.edit("assess/alpha-A.json", lambda d: d["items"].pop())
        self.edit("assess/alpha-B.json", lambda d: d["items"].append(dict(d["items"][0])))
        self.assertEqual(self.errors("08", "G5"), [
            "assess/alpha-A.json: A6: missing from range A", "assess/alpha-B.json: B1: appears 2 times"])

    def test_a_product_with_no_assessment_fails(self):
        for f in ("A", "B"):
            os.remove(os.path.join(self.run, "assess", f"gamma-{f}.json"))
        self.assertIn("gamma: no assess files", self.errors("08", "G5"))

    def test_a_positive_cell_needs_evidence_and_a_none_needs_a_note(self):
        def fn(d):
            d["items"][0]["quote"] = None
            d["items"][5]["note"] = ""
        self.edit("assess/alpha-A.json", fn)
        self.assertEqual(self.errors("08", "G5"), [
            "assess/alpha-A.json: A1: positive level needs url and quote",
            "assess/alpha-A.json: A6: none needs a note of what was searched"])

    def test_two_files_covering_one_id_are_a_conflict(self):
        fx.write_json(os.path.join(self.run, "assess", "alpha-AB.json"), {
            "slug": "alpha", "range": "AB", "items": mini.assess_items("alpha", mini.LEVELS["alpha"])})
        errs = self.errors("08", "G5")
        self.assertEqual(errs[0], "alpha A1: rated in 2 files (assess/alpha-A.json, assess/alpha-AB.json)")

    def test_screened_products_need_evidence_but_not_full_coverage(self):
        self.edit("ledger.json", lambda d: d["rows"][2].update(disposition="screened"))
        os.remove(os.path.join(self.run, "assess", "gamma-B.json"))
        os.remove(os.path.join(self.run, "verify", "gamma-B.json"))
        self.assertEqual(self.errors("08", "G5"), [])

    def test_verification_must_cover_every_assessed_id(self):
        self.edit("verify/alpha-A.json", lambda d: d["items"].pop())
        self.assertEqual(self.errors("09", "G5"), ["verify/alpha-A.json: A6: missing from range A"])

    def test_rigorous_needs_every_rated_product_verified_but_standard_does_not(self):
        for f in ("A", "B"):
            os.remove(os.path.join(self.run, "verify", f"gamma-{f}.json"))
        self.assertEqual(self.errors("09", "G5"), ["gamma: not verified (rigorous mode verifies every rated product)"])
        self.edit("run-config.json", lambda d: d["run"].update(mode="standard"))
        manifest.amend(self.run, "mode", "tester")
        self.assertEqual(self.errors("09", "G5"), [])


class G6G7(GateCase):
    def test_g6_reports_resolve_errors(self):
        fx.write_json(os.path.join(self.run, "adjudicate", "x.out.json"),
                      {"items": [{"slug": "nobody", "id": "A1", "final_level": "none"}]})
        errs = self.errors("10", "G6")
        self.assertTrue(errs[0].startswith("ruling for unknown product nobody (A1)"), errs)

    def test_g6_needs_fresh_resolved_cells(self):
        os.remove(os.path.join(self.run, "results", "latest", "cells.json"))
        self.assertEqual(self.errors("10", "G6"), ["results/latest/cells.json not found: run resolve"])
        resolve.run(self.run, self.cfg)
        self.edit("assess/alpha-A.json", lambda d: d["items"][5].update(level="partial", url="u", quote="q"))
        self.assertEqual(self.errors("10", "G6"), ["results/latest/cells.json is stale: inputs changed, run resolve"])

    def test_g6_warnings_are_notes_not_failures(self):
        fx.write_json(os.path.join(self.run, "adjudicate", "x.out.json"), {"items": [
            {"slug": "alpha", "id": "A1", "final_level": "partial", "url": "u", "quote": "q"}]})
        resolve.run(self.run, self.cfg)
        res = gate.run(self.run, self.cfg, "10")["gates"]["G6"]
        self.assertEqual((res["status"], res["errors"]), ("pass", []))
        self.assertIn("1 warning", res["notes"][0])

    def test_g7_needs_a_fresh_quote_check(self):
        os.remove(os.path.join(self.run, "results", "latest", "quotes.json"))
        self.assertEqual(self.errors("11", "G7"), ["results/latest/quotes.json not found: run quotes"])

    def test_g7_fails_on_a_quote_that_is_not_on_the_page(self):
        quotes.write_page(self.run, "alpha", mini.url("alpha"), "different text", "2026-11-29T00:00:00Z")
        quotes.run(self.run, self.cfg, offline=True)
        errs = self.errors("11", "G7")
        self.assertEqual(errs[0], "alpha A1: quote-not-found")
        self.assertEqual(len(errs), 6)                 # alpha's positive cells: A1 to A5 and B3


class G8(GateCase):
    def test_g8_fails_on_stale_results(self):
        fx.write_json(os.path.join(self.run, "licence", "alpha.json"), {"class": "P"})
        self.assertIn("stale results/latest/scores.json: inputs changed since it was written", self.errors("14", "G8"))

    def test_g8_checks_every_figure_of_the_report(self):
        fx.write_text(os.path.join(self.run, "report.md"), "Gamma scores 66.7 and delta 12.3.\n")
        self.assertEqual(self.errors("14", "G8"), ["report.md: line 1: figure 12.3 is not in numbers.json"])
        fx.write_text(os.path.join(self.run, "report.md"), "Gamma scores 66.7.\n")
        self.assertEqual(self.errors("14", "G8"), [])

    def test_g8_needs_numbers_for_a_report(self):
        os.remove(os.path.join(self.run, "results", "latest", "numbers.json"))
        fx.write_text(os.path.join(self.run, "report.md"), "Gamma scores 66.7.\n")
        errs = self.errors("14", "G8")
        self.assertIn("results/latest/numbers.json not found: run compile", errs)

    def test_deferred_rows_must_be_named_in_the_limits_section(self):
        self.edit("ledger.json", lambda d: d["rows"].append({"slug": "zeta", "name": "Zeta", "key": "z", "disposition": "deferred:no time"}))
        fx.write_text(os.path.join(self.run, "report.md"), "# Report\n\n## Limits\nNothing deferred is named.\n")
        self.assertEqual(self.errors("04", "G1"), ["row zeta: deferred but not named in report Limits"])


class G9G10G11(GateCase):
    def combos(self, fn):
        path = os.path.join(self.run, "results", "latest", "combos.json")
        data = fx.read_json(path)
        fn(data)
        fx.write_json(path, data)

    def test_g9_to_g11_pass_on_compiled_output(self):
        self.assertEqual(self.errors("13"), [])

    def test_g9_catches_a_marginal_inside_the_tie_tolerance(self):
        self.combos(lambda d: d["headline"]["lenient"]["best_gated"]["marginal"].update(beta=0.3))
        self.assertEqual(self.errors("13", "G9"), [
            "headline lenient best_gated: marginal of beta is 0.3, inside the tie tolerance 0.5: report 0.0 and flag the tie"])

    def test_g9_catches_an_unflagged_tie(self):
        def fn(d):
            h = d["headline"]["lenient"]["best_gated"]
            h["marginal"]["beta"] = 0.0
        self.combos(fn)
        self.assertEqual(self.errors("13", "G9"), [
            "headline lenient best_gated: beta has marginal 0.0 but the combination is not flagged as a tie"])

    def test_g10_catches_an_ungated_member_in_the_headline(self):
        self.combos(lambda d: d["headline"]["strict"]["best_gated"].update(members=["alpha", "gamma"]))
        self.assertEqual(self.errors("13", "G10"), [
            "headline strict best_gated: gamma is below the gate tier Maintained (tier Early)"])

    def test_g10_rejects_a_raw_headline(self):
        self.combos(lambda d: d["headline"].update(raw={"best_gated": d["headline"]["lenient"]["best_gated"]}))
        self.assertEqual(self.errors("13", "G10"), ["headline raw: only strict and lenient may carry a headline"])

    def test_g11_catches_a_beats_verdict_inside_the_threshold(self):
        self.combos(lambda d: d["headline"]["strict"]["best_gated"]["vs_best_single_gated"].update(threshold=6.0))
        self.assertEqual(self.errors("13", "G11"), [
            "headline strict best_gated: verdict 'beats' with diff 5.6 does not exceed threshold 6.0"])

    def test_g11_catches_a_diff_that_does_not_match_the_scores(self):
        self.combos(lambda d: d["headline"]["strict"]["best_gated"]["vs_best_single_gated"].update(diff=7.0))
        self.assertEqual(self.errors("13", "G11"), [
            "headline strict best_gated: diff 7.0 does not match the scores 62.5 and 56.9"])

    def test_g11_catches_a_tie_verdict_beyond_the_threshold(self):
        self.combos(lambda d: d["headline"]["strict"]["best_gated"]["vs_best_single_gated"].update(verdict="tie"))
        self.assertEqual(self.errors("13", "G11"), [
            "headline strict best_gated: verdict 'tie' with diff 5.6 should be 'beats' at threshold 3.0"])

    def test_g11_catches_a_threshold_below_the_margin(self):
        self.combos(lambda d: d["headline"]["strict"]["best_gated"]["vs_best_single_gated"].update(threshold=1.0))
        self.assertEqual(self.errors("13", "G11"), [
            "headline strict best_gated: threshold 1.0 is below beat_margin 3.0"])

    def test_combos_json_must_exist_and_be_fresh(self):
        os.remove(os.path.join(self.run, "results", "latest", "combos.json"))
        self.assertEqual(self.errors("13", "G9"), ["results/latest/combos.json not found: run compile"])


class Status(GateCase):
    def test_status_shows_stage_mode_and_open_gates(self):
        st = gate.status(self.run, self.cfg)
        self.assertEqual((st["stage"], st["mode"]), ("02", "rigorous"))
        self.assertEqual(st["gates"]["G0"], "open")
        gate.run(self.run, self.cfg, "02")
        gate.run(self.run, self.cfg, "08")
        st = gate.status(self.run, self.cfg)
        self.assertEqual((st["stage"], st["gates"]["G0"], st["gates"]["G5"]), ("08", "pass", "pass"))
        self.assertEqual(st["open"], ["G1", "G2", "G3", "G6", "G7", "G8", "G9", "G10", "G11"])

    def test_status_without_a_manifest(self):
        os.remove(os.path.join(self.run, "manifest.json"))
        st = gate.status(self.run, self.cfg)
        self.assertEqual((st["stage"], st["open"][0]), (None, "G0"))


if __name__ == "__main__":
    unittest.main()
