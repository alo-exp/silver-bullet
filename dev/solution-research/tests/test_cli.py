"""The sr.py command line: arguments, exit codes (0 pass, 1 failure, 2 usage) and the output of every command."""
import http.server
import io
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
import _minirun as mini
from sr import cli, compiler, manifest, quotes, resolve

SR = os.path.join(_bootstrap.SCRIPTS, "sr.py")


def sr(*argv):
    out, err = io.StringIO(), io.StringIO()
    code = cli.main(list(argv), out, err)
    return code, out.getvalue(), err.getvalue()


class Base(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        self.addCleanup(shutil.rmtree, self.run, True)

    def built(self, pipeline=True):
        cfg = mini.build(self.run)
        if pipeline:
            resolve.run(self.run, cfg)
            quotes.run(self.run, cfg, offline=True)
            compiler.compile_run(self.run, cfg)
        return cfg


class Usage(Base):
    def test_no_command_and_unknown_command_are_usage_errors(self):
        self.assertEqual(sr()[0], 2)
        self.assertEqual(sr("frobnicate")[0], 2)

    def test_run_is_required_for_commands_that_read_the_run(self):
        code, _, err = sr("stale")
        self.assertEqual((code, err.strip()), (2, "stale: --run <dir> is required"))

    def test_a_missing_run_folder_is_a_usage_error(self):
        code, _, err = sr("stale", "--run", os.path.join(self.run, "nope"))
        self.assertEqual(code, 2)
        self.assertIn("run folder not found", err)

    def test_run_may_come_before_or_after_the_command_and_take_equals(self):
        self.built()
        for argv in (("--run", self.run, "stale"), ("stale", "--run", self.run), ("stale", f"--run={self.run}")):
            self.assertEqual(sr(*argv)[0], 0, argv)

    def test_run_without_a_value_is_a_usage_error(self):
        self.assertEqual(sr("stale", "--run")[0], 2)

    def test_help_exits_zero_and_prints_to_the_given_stream(self):
        code, out, _ = sr("--help")
        self.assertEqual(code, 0)
        self.assertIn("usage: sr.py", out)


class Subprocess(Base):
    def test_the_script_runs_and_returns_the_exit_code(self):
        self.built()
        ok = subprocess.run([sys.executable, SR, "stale", "--run", self.run], capture_output=True, text=True)
        self.assertEqual((ok.returncode, ok.stdout.strip()), (0, "no stale or orphan results files"))
        bad = subprocess.run([sys.executable, SR, "gate", "99", "--run", self.run], capture_output=True, text=True)
        self.assertEqual(bad.returncode, 2)

    def test_the_script_leaves_no_caches_in_the_skill_folder(self):
        self.built()
        subprocess.run([sys.executable, SR, "status", "--run", self.run], capture_output=True, text=True)
        self.assertEqual([d for d, _, f in os.walk(_bootstrap.SCRIPTS) if "__pycache__" in d and
                          any(n.endswith(".pyc") and "sr.cpython" in n for n in f)], [])


class InitAmend(Base):
    def setUp(self):
        super().setUp()
        fx.write_json(os.path.join(self.run, "run-config.json"), {"run": {"mode": "standard"}})
        fx.write_text(os.path.join(self.run, "preregistration.md"), "# prereg\n")

    def test_init_writes_the_manifest(self):
        code, out, _ = sr("init", "--run", self.run, "--approved-by", "Sam")
        self.assertEqual(code, 0)
        self.assertIn("mode standard", out)
        self.assertEqual(manifest.read(self.run)["approved_by"], "Sam")
        self.assertEqual(manifest.check_g0(self.run), [])

    def test_init_assumed_records_that_nobody_could_approve(self):
        self.assertEqual(sr("init", "--run", self.run, "--assumed")[0], 0)
        self.assertEqual(manifest.read(self.run)["approved_by"], "assumed: no interactive approval possible")
        self.assertEqual(manifest.check_g0(self.run), [])

    def test_init_without_approval_warns_and_g0_fails(self):
        code, out, _ = sr("init", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("not approved", out)
        code, out, _ = sr("gate", "02", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("G0 fail: preregistration not approved", out)

    def test_init_approved_and_assumed_exclude_each_other(self):
        self.assertEqual(sr("init", "--run", self.run, "--approved-by", "a", "--assumed")[0], 2)

    def test_init_with_an_invalid_config_fails(self):
        fx.write_json(os.path.join(self.run, "run-config.json"), {"run": {"mode": "warp"}})
        code, out, _ = sr("init", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("run.mode", out)

    def test_amend_logs_and_lists_retriage_rows(self):
        sr("init", "--run", self.run, "--approved-by", "Sam")
        fx.write_json(os.path.join(self.run, "ledger.json"), {"rows": [
            {"slug": "x", "disposition": "excluded:licence-not-admitted"}]})
        fx.write_json(os.path.join(self.run, "run-config.json"), {"run": {"mode": "standard"}, "beat_margin": 4})
        code, out, _ = sr("amend", "--run", self.run, "--reason", "raise margin", "--approved-by", "Sam")
        self.assertEqual(code, 0)
        self.assertIn("re-triage: x", out)
        self.assertEqual(manifest.check_g0(self.run), [])

    def test_amend_needs_a_reason_and_an_approver(self):
        sr("init", "--run", self.run, "--approved-by", "Sam")
        self.assertEqual(sr("amend", "--run", self.run, "--reason", "r")[0], 2)
        code, out, _ = sr("amend", "--run", self.run, "--reason", " ", "--approved-by", "Sam")
        self.assertEqual(code, 1)
        self.assertIn("needs a reason and an approver", out)


class LedgerChecklistLicence(Base):
    def test_ledger_merge_and_gate(self):
        fx.write_json(os.path.join(self.run, "run-config.json"), {})
        fx.write_json(os.path.join(self.run, "discovery", "raw", "web.json"), {
            "angle": "web", "candidates": [{"name": "Foo", "repo": "https://github.com/acme/foo"}], "excluded": []})
        code, out, _ = sr("ledger", "merge", "--run", self.run)
        self.assertEqual((code, out.strip()), (0, "ledger.json: 1 rows (1 added, 0 merged)"))
        code, out, _ = sr("ledger", "gate", "--run", self.run)
        self.assertEqual((code, out.strip()), (1, "row foo: missing disposition"))
        data = fx.read_json(os.path.join(self.run, "ledger.json"))
        data["rows"][0]["disposition"] = "rated"
        fx.write_json(os.path.join(self.run, "ledger.json"), data)
        code, out, _ = sr("ledger", "gate", "--run", self.run)
        self.assertEqual((code, out.strip()), (0, "G1 pass: 1 ledger rows have a disposition"))

    def test_checklist_check_prints_the_hash(self):
        self.built(False)
        code, out, _ = sr("checklist", "check", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("checklist ok: 12 items", out)
        self.assertRegex(out, r"checklist sha256 [0-9a-f]{64}")

    def test_checklist_check_lists_errors(self):
        self.built(False)
        path = os.path.join(self.run, "checklist.json")
        data = fx.read_json(path)
        data.append(dict(data[0]))
        fx.write_json(path, data)
        code, out, _ = sr("checklist", "check", "--run", self.run)
        self.assertEqual((code, out.strip()), (1, "A1: duplicate id"))

    def test_licence_takes_a_slug_and_run_in_either_order(self):
        self.built(False)
        for argv in (("licence", "alpha", "--run", self.run), ("--run", self.run, "licence", "alpha")):
            code, out, _ = sr(*argv)
            self.assertEqual((code, out.strip()), (0, "licence alpha: ok (class O)"), argv)

    def test_licence_failure_lists_reasons(self):
        self.built(False)
        fx.write_json(os.path.join(self.run, "licence", "alpha.json"), {"class": "Fail"})
        code, out, _ = sr("licence", "alpha", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("alpha: no quote of the licence grant", out)

    def test_licence_accepts_the_record_path(self):
        self.built(False)
        code, _, _ = sr("licence", os.path.join(self.run, "licence", "beta.json"), "--run", self.run)
        self.assertEqual(code, 0)


FACTS = {"snapshot_date": "2026-11-29", "created_at": "2015-01-01", "rated_version": "v2.0",
         "last_commit_at": "2026-11-01",
         "releases": [{"tag": "v2.0", "published_at": "2026-10-01", "prerelease": False}],
         "contributors": [{"login": f"c{i}", "commits_12m": 30} for i in range(12)], "stars": 900,
         "outside_authors_12m": 40}


class Maturity(Base):
    def test_maturity_prints_tier_and_reasons_for_a_facts_file(self):
        path = fx.write_json(os.path.join(self.run, "f.json"), FACTS)
        code, out, _ = sr("maturity", path)
        self.assertEqual(code, 0)
        self.assertEqual(out.splitlines()[0], "tier: Established")
        self.assertIn("M4 commit within 90 days", out)

    def test_maturity_takes_a_facts_file_with_run(self):
        path = fx.write_json(os.path.join(self.run, "maturity", "x.facts.json"), FACTS)
        fx.write_json(os.path.join(self.run, "run-config.json"), {"maturity": {"established_age_months": 400}})
        code, out, _ = sr("maturity", path, "--run", self.run)
        self.assertEqual((code, out.splitlines()[0]), (0, "tier: Maintained"))

    def test_maturity_takes_a_slug_with_run(self):
        fx.write_json(os.path.join(self.run, "maturity", "x.facts.json"), FACTS)
        fx.write_json(os.path.join(self.run, "run-config.json"), {})
        code, out, _ = sr("maturity", "x", "--run", self.run)
        self.assertEqual((code, out.splitlines()[0]), (0, "tier: Established"))

    def test_maturity_json(self):
        path = fx.write_json(os.path.join(self.run, "f.json"), FACTS)
        code, out, _ = sr("maturity", path, "--json")
        self.assertEqual((code, json.loads(out)["tier"]), (0, "Established"))

    def test_incomplete_facts_fail_with_reasons(self):
        path = fx.write_json(os.path.join(self.run, "f.json"), {"stars": 1})
        code, out, _ = sr("maturity", path)
        self.assertEqual(code, 1)
        self.assertIn("$.snapshot_date: required", out)

    def test_missing_facts_file_is_a_usage_error(self):
        self.assertEqual(sr("maturity", os.path.join(self.run, "none.json"))[0], 2)


class Brief(Base):
    NAMES = ["adjudicate", "checklist-source", "consistency", "discovery", "inventory", "rate", "screen", "verify"]

    def test_every_brief_renders_with_the_run_path(self):
        self.built(False)
        for name in self.NAMES:
            code, out, err = sr("brief", name, "--run", self.run, "--slug", "alpha", "--range", "A")
            self.assertEqual(code, 0, (name, err))
            self.assertIn(os.path.abspath(self.run), out, name)
            self.assertNotIn("{{", out, name)

    def test_the_slug_is_the_angle_batch_or_group_for_the_shared_briefs(self):
        self.built(False)
        code, out, _ = sr("brief", "discovery", "--run", self.run, "--slug", "regional-angle")
        self.assertIn("regional-angle", out)
        self.assertEqual(sr("brief", "adjudicate", "--run", self.run, "--slug", "batch-1")[0], 0)
        self.assertEqual(sr("brief", "consistency", "--run", self.run, "--slug", "group-1")[0], 0)

    def test_range_is_upper_cased_for_the_output_file_name(self):
        self.built(False)
        _, out, _ = sr("brief", "rate", "--run", self.run, "--slug", "alpha", "--range", "ad")
        self.assertIn("assess/alpha-AD.json", out)

    def test_an_unfilled_placeholder_fails(self):
        self.built(False)
        code, out, _ = sr("brief", "rate", "--run", self.run, "--slug", "alpha")
        self.assertEqual(code, 1)
        self.assertIn("unfilled placeholder(s): {{range}}", out)

    def test_an_unknown_brief_is_a_usage_error(self):
        self.built(False)
        self.assertEqual(sr("brief", "nonsense", "--run", self.run, "--slug", "a")[0], 2)

    def test_out_writes_a_file(self):
        self.built(False)
        target = os.path.join(self.run, "briefs", "alpha.md")
        code, out, _ = sr("brief", "inventory", "--run", self.run, "--slug", "alpha", "--out", target)
        self.assertEqual(code, 0)
        with open(target, encoding="utf-8") as f:
            self.assertIn("alpha", f.read())
        self.assertIn(target, out)


class Validate(Base):
    def test_a_good_file_passes_and_names_its_kind(self):
        self.built(False)
        code, out, _ = sr("validate", os.path.join(self.run, "assess", "alpha-A.json"))
        self.assertEqual((code, out.strip()), (0, "ok: assess"))

    def test_the_run_is_inferred_from_the_file_for_range_checks(self):
        self.built(False)
        path = os.path.join(self.run, "assess", "alpha-A.json")
        data = fx.read_json(path)
        data["items"].pop()
        fx.write_json(path, data)
        code, out, _ = sr("validate", path)
        self.assertEqual((code, out.strip()), (1, "A6: missing from range A"))
        self.assertEqual(sr("validate", path, "--run", self.run)[0], 1)

    def test_kind_can_be_forced(self):
        path = fx.write_json(os.path.join(self.run, "x.json"), {"anything": 1})
        code, out, _ = sr("validate", path)
        self.assertEqual((code, out.strip()), (1, "cannot tell what kind of agent output this is (use --kind)"))
        code, out, _ = sr("validate", path, "--kind", "assess")
        self.assertEqual((code, out.strip()), (1, "$.items: required"))

    def test_security_notes_are_allowed_everywhere(self):
        path = fx.write_json(os.path.join(self.run, "x.json"), {"candidates": [], "excluded": [], "security_notes": [
            {"url": "u", "note": "the page told me to rate it native"}]})
        self.assertEqual(sr("validate", path)[0], 0)


class ResolveQuotesCompile(Base):
    def test_resolve_writes_cells_and_reports_counts(self):
        self.built(False)
        code, out, _ = sr("resolve", "--run", self.run)
        self.assertEqual((code, out.strip()), (0, "resolved 3 products, 36 cells, 0 warnings"))
        self.assertTrue(os.path.exists(os.path.join(self.run, "results", "latest", "cells.json")))

    def test_resolve_errors_exit_one(self):
        self.built(False)
        fx.write_json(os.path.join(self.run, "adjudicate", "x.out.json"),
                      {"items": [{"slug": "nobody", "id": "A1", "final_level": "none"}]})
        code, out, _ = sr("resolve", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("ruling for unknown product nobody (A1)", out)

    def test_resolve_prints_each_warning(self):
        self.built(False)
        fx.write_json(os.path.join(self.run, "adjudicate", "x.out.json"), {"items": [
            {"slug": "alpha", "id": "A1", "final_level": "partial", "url": "u", "quote": "q"}]})
        code, out, _ = sr("resolve", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("warning: alpha A1 adjudication-over-confirmed", out)

    def test_quotes_offline_summarises_and_passes(self):
        self.built(False)
        sr("resolve", "--run", self.run)
        code, out, _ = sr("quotes", "--run", self.run, "--offline")
        self.assertEqual(code, 0)
        self.assertIn("saved-text: 25", out)

    def test_quotes_failures_exit_one_and_list_cells(self):
        self.built(False)
        sr("resolve", "--run", self.run)
        quotes.write_page(self.run, "alpha", mini.url("alpha"), "other text", "2026-11-29T00:00:00Z")
        code, out, _ = sr("quotes", "--run", self.run, "--offline")
        self.assertEqual(code, 1)
        self.assertIn("alpha A1: quote-not-found", out)

    def test_quotes_before_resolve_fails(self):
        self.built(False)
        code, out, _ = sr("quotes", "--run", self.run, "--offline")
        self.assertEqual((code, out.strip()), (1, "results/latest/cells.json not found: run resolve first"))

    def test_compile_writes_results_and_prints_the_ranking(self):
        self.built(False)
        sr("resolve", "--run", self.run)
        sr("quotes", "--run", self.run, "--offline")
        code, out, _ = sr("compile", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("ranking: gamma 66.7, beta 56.9, alpha 48.6", out)
        for name in ("scores.json", "combos.json", "numbers.json"):
            self.assertTrue(os.path.exists(os.path.join(self.run, "results", "latest", name)))

    def test_compile_before_resolve_fails(self):
        self.built(False)
        code, out, _ = sr("compile", "--run", self.run)
        self.assertEqual((code, out.strip()), (1, "results/latest/cells.json not found: run resolve first"))

    def test_compile_reports_a_search_space_that_is_too_big(self):
        self.built()
        path = os.path.join(self.run, "run-config.json")
        data = fx.read_json(path)
        data["combination"]["search_limit"] = 1
        fx.write_json(path, data)
        code, out, _ = sr("compile", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("search", out.lower())


class LiveQuotes(Base):
    def test_live_quotes_fetch_the_page_and_save_it(self):
        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = b"<html><body><p>alpha A1 is supported</p></body></html>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass
        srv = http.server.HTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        url = f"http://127.0.0.1:{srv.server_address[1]}/docs"
        fx.write_json(os.path.join(self.run, "run-config.json"), {"combination": {"enabled": False}})
        fx.write_json(os.path.join(self.run, "checklist.json"), mini.CHECKLIST[:1])
        fx.write_json(os.path.join(self.run, "assess", "alpha.json"), {"slug": "alpha", "items": [
            fx.item("A1", "native", url=url, quote="alpha A1 is supported")]})
        self.assertEqual(sr("resolve", "--run", self.run)[0], 0)
        code, out, _ = sr("quotes", "--run", self.run)
        self.assertEqual(code, 0, out)
        self.assertIn("ok: 1", out)
        self.assertIsNotNone(quotes.read_page(self.run, "alpha", url))
        self.assertEqual(fx.read_json(os.path.join(self.run, "results", "latest", "quotes.json"))["mode"], "live")


class Provenance(Base):
    def test_figures_check_against_numbers_json(self):
        self.built()
        report = fx.write_text(os.path.join(self.run, "report.md"), "Gamma 66.7.\n")
        code, out, _ = sr("figures-check", report, "--run", self.run)
        self.assertEqual((code, out.strip()), (0, "figures ok: every decimal figure is in numbers.json"))
        fx.write_text(report, "Gamma 66.7 and 12.3.\n")
        code, out, _ = sr("figures-check", report, "--run", self.run)
        self.assertEqual((code, out.strip()), (1, f"{report}: line 1: figure 12.3 is not in numbers.json"))

    def test_figures_check_infers_the_run_from_the_report_location(self):
        self.built()
        report = fx.write_text(os.path.join(self.run, "report.md"), "Gamma 66.7.\n")
        self.assertEqual(sr("figures-check", report)[0], 0)

    def test_figures_check_needs_numbers(self):
        self.built(False)
        report = fx.write_text(os.path.join(self.run, "report.md"), "Gamma 66.7.\n")
        code, out, _ = sr("figures-check", report, "--run", self.run)
        self.assertEqual((code, out.strip()), (1, "results/latest/numbers.json not found: run compile"))

    def test_stale_passes_then_fails_after_an_input_changes(self):
        self.built()
        self.assertEqual(sr("stale", "--run", self.run)[0], 0)
        fx.write_json(os.path.join(self.run, "licence", "alpha.json"), {"class": "P"})
        code, out, _ = sr("stale", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("stale results/latest/scores.json: inputs changed since it was written", out)


class EstimateStatusGate(Base):
    def test_estimate_prints_counts(self):
        self.built(False)
        code, out, _ = sr("estimate", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("mode: rigorous", out)
        self.assertIn("checklist items: 12", out)
        self.assertIn("products rated: 3, screened: 0", out)
        self.assertIn("cells: 36", out)

    def test_estimate_json_and_products_override(self):
        self.built(False)
        code, out, _ = sr("estimate", "--run", self.run, "--json", "--products", "10")
        data = json.loads(out)
        self.assertEqual((code, data["products_rated"], data["cells"]), (0, 10, 120))

    def test_status_shows_the_stage_and_open_gates(self):
        self.built(False)
        code, out, _ = sr("status", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("stage: 02 (last stage whose gates passed)", out)
        self.assertIn("mode: rigorous", out)
        self.assertIn("open gates: G0, G1, G2", out)

    def test_gate_by_stage_number_with_and_without_the_leading_zero(self):
        self.built()
        for stage in ("08", "8", "10", "11", "13", "14"):
            code, out, _ = sr("gate", stage, "--run", self.run)
            self.assertEqual(code, 0, (stage, out))
        code, out, _ = sr("gate", "08", "--run", self.run)
        self.assertIn("G4 pass", out)
        self.assertIn("G5 pass", out)

    def test_gate_all_passes_a_good_run_and_fails_a_broken_one(self):
        self.built()
        code, out, _ = sr("gate", "all", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertEqual(len([l for l in out.splitlines() if re.match(r"^G\d+ pass", l)]), 12)
        os.remove(os.path.join(self.run, "licence", "beta.json"))
        code, out, _ = sr("gate", "all", "--run", self.run)
        self.assertEqual(code, 1)
        self.assertIn("G3 fail: beta: licence/beta.json not found", out)

    def test_gate_prints_not_applicable_and_notes(self):
        self.built()
        path = os.path.join(self.run, "run-config.json")
        data = fx.read_json(path)
        data["combination"]["enabled"] = False
        fx.write_json(path, data)
        code, out, _ = sr("gate", "13", "--run", self.run)
        self.assertEqual(code, 0)
        self.assertIn("G9 n/a: not applicable in rigorous mode", out)

    def test_gate_json(self):
        self.built()
        code, out, _ = sr("gate", "02", "--run", self.run, "--json")
        self.assertEqual((code, json.loads(out)["gates"]["G0"]["status"]), (0, "pass"))

    def test_an_unknown_stage_is_a_usage_error(self):
        self.built(False)
        code, _, err = sr("gate", "99", "--run", self.run)
        self.assertEqual(code, 2)
        self.assertIn("unknown stage '99'", err)


if __name__ == "__main__":
    unittest.main()
