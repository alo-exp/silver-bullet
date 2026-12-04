import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import config, ledger

CFG = config.merge({"run": {"mode": "standard"}})


class Keys(unittest.TestCase):
    def test_repo_urls_normalise_to_host_owner_repo(self):
        for url in ("https://github.com/Knadh/Listmonk", "http://www.github.com/knadh/listmonk/", "https://github.com/knadh/listmonk.git",
                    "https://github.com/knadh/listmonk/tree/master/docs"):
            self.assertEqual(ledger.canonical_key({"repo": url}), "github.com/knadh/listmonk", url)

    def test_upstream_repo_wins_over_homepage_and_domain_is_the_fallback(self):
        c = {"url": "https://listmonk.app/", "repo": "https://github.com/knadh/listmonk"}
        self.assertEqual(ledger.canonical_key(c), "github.com/knadh/listmonk")
        self.assertEqual(ledger.canonical_key({"url": "https://www.Example.com/pricing?x=1"}), "example.com")

    def test_a_repo_hosting_url_in_url_field_is_treated_as_a_repo(self):
        self.assertEqual(ledger.canonical_key({"url": "https://gitee.com/o/r"}), "gitee.com/o/r")


def write_raw(run, name, payload):
    fx.write_json(os.path.join(run, "discovery", "raw", name), payload)


class Merge(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()

    def rows(self):
        return fx.read_json(os.path.join(self.run, "ledger.json"))["rows"]

    def test_dedupes_by_repo_and_by_domain_and_keeps_every_discovered_via(self):
        write_raw(self.run, "web.json", {"source": "web-search", "candidates": [
            {"name": "Listmonk", "repo": "https://github.com/knadh/listmonk"},
            {"name": "Acme Mail", "url": "https://acme.test/"}]})
        write_raw(self.run, "awesome.json", [
            {"name": "listmonk (newsletter)", "url": "https://github.com/knadh/listmonk/"},
            {"name": "Acme", "url": "https://www.acme.test/about"}])
        res = ledger.merge(self.run)
        rows = self.rows()
        self.assertEqual(res, {"added": 2, "merged": 2, "rows": 2})
        by_key = {r["key"]: r for r in rows}
        self.assertEqual(sorted(by_key), ["acme.test", "github.com/knadh/listmonk"])
        self.assertEqual(by_key["github.com/knadh/listmonk"]["discovered_via"], ["awesome", "web-search"])
        self.assertEqual(by_key["acme.test"]["discovered_via"], ["awesome", "web-search"])
        self.assertEqual(by_key["github.com/knadh/listmonk"]["slug"], "listmonk")

    def test_merge_is_idempotent_and_never_overwrites_a_disposition(self):
        write_raw(self.run, "web.json", [{"name": "Listmonk", "repo": "https://github.com/knadh/listmonk"}])
        ledger.merge(self.run)
        data = fx.read_json(os.path.join(self.run, "ledger.json"))
        data["rows"][0]["disposition"] = "rated"
        fx.write_json(os.path.join(self.run, "ledger.json"), data)
        write_raw(self.run, "more.json", [{"name": "Listmonk again", "repo": "https://github.com/knadh/listmonk"},
                                           {"name": "New One", "url": "https://new.test"}])
        ledger.merge(self.run)
        again = ledger.merge(self.run)
        self.assertEqual(again["added"], 0)
        rows = {r["key"]: r for r in self.rows()}
        self.assertEqual(rows["github.com/knadh/listmonk"]["disposition"], "rated")
        self.assertEqual(rows["github.com/knadh/listmonk"]["name"], "Listmonk")
        self.assertEqual(rows["github.com/knadh/listmonk"]["discovered_via"], ["more", "web"])
        self.assertEqual(len(rows), 2)

    def test_slugs_stay_unique(self):
        write_raw(self.run, "a.json", [{"name": "Mail", "url": "https://mail.one"}, {"name": "Mail", "url": "https://mail.two"}])
        ledger.merge(self.run)
        self.assertEqual(sorted(r["slug"] for r in self.rows()), ["mail", "mail-2"])


class RawShape(unittest.TestCase):
    """The shape the discovery brief asks agents to write."""

    def test_candidates_excluded_and_leads_from_a_brief_shaped_file(self):
        run = fx.tmp_run()
        write_raw(run, "code-host.json", {
            "angle": "code-host", "queries": [{"q": "newsletter", "host": "github.com", "rows_seen": 10}],
            "candidates": [{"name": "Listmonk", "slug": "listmonk", "url": "https://listmonk.app",
                            "repo": "https://github.com/knadh/listmonk", "homepage": "https://listmonk.app",
                            "licence_hint": "AGPL-3.0", "category_fit": "high", "why": "newsletter manager",
                            "discovered_via": ["https://awesome.test/list"], "relation": "product"},
                           {"name": "Listmonk Docker", "slug": "listmonk-docker", "url": "https://github.com/x/lm-docker",
                            "relation": "fork-of:listmonk"}],
            "excluded": [{"name": "Old Mail", "url": "https://github.com/o/oldmail", "code": "abandoned",
                          "evidence": "last commit 2019"}],
            "blocked": [], "saturation": "last 20 queries added nothing", "security_notes": []})
        res = ledger.merge(run)
        rows = {r["slug"]: r for r in fx.read_json(os.path.join(run, "ledger.json"))["rows"]}
        self.assertEqual(res["rows"], 3)
        self.assertEqual(rows["listmonk"]["discovered_via"], ["code-host", "https://awesome.test/list"])
        self.assertEqual(rows["listmonk"]["relation"], "product")
        self.assertEqual(rows["listmonk"]["licence_hint"], "AGPL-3.0")
        self.assertEqual(rows["listmonk-docker"]["relation"], "fork-of:listmonk")
        self.assertNotIn("disposition", rows["listmonk"])
        old = [r for r in rows.values() if r["name"] == "Old Mail"][0]
        self.assertEqual(old["disposition"], "excluded:abandoned")
        self.assertIn("last commit 2019", str(old["evidence"]))

    def test_unknown_exclusion_code_fails_the_gate(self):
        run = fx.tmp_run()
        fx.write_json(os.path.join(run, "ledger.json"), {"rows": [
            {"slug": "a", "name": "A", "key": "a.test", "disposition": "excluded:whim", "evidence": "x"}]})
        self.assertEqual(ledger.gate(run, CFG), ["row a: unknown exclusion code 'whim'"])


REPORT = """# Report

## Findings
text

## Limits
- Acme Mail was deferred: needs a paid trial.

## Appendix
other
"""


class Gate(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()

    def put(self, rows):
        fx.write_json(os.path.join(self.run, "ledger.json"), {"rows": rows})

    def row(self, slug, disposition=None, **extra):
        r = {"slug": slug, "name": slug.title(), "key": f"{slug}.test", "discovered_via": ["x"]}
        if disposition:
            r["disposition"] = disposition
        r.update(extra)
        return r

    def test_every_valid_disposition_form_passes(self):
        self.put([self.row("a", "rated"), self.row("b", "screened"),
                  self.row("c", "excluded:licence-not-admitted", evidence="LICENSE read at v1.0"),
                  self.row("d", "deferred:needs paid trial"), self.row("e", "merged-into:a")])
        self.assertEqual(ledger.gate(self.run, CFG), [])

    def test_missing_disposition_fails_naming_the_row(self):
        self.put([self.row("a", "rated"), self.row("b")])
        self.assertEqual(ledger.gate(self.run, CFG), ["row b: missing disposition"])

    def test_invalid_disposition_fails(self):
        self.put([self.row("a", "maybe")])
        self.assertEqual(ledger.gate(self.run, CFG), ["row a: invalid disposition 'maybe'"])

    def test_excluded_row_needs_evidence(self):
        self.put([self.row("a", "excluded:abandoned")])
        self.assertEqual(ledger.gate(self.run, CFG), ["row a: excluded without evidence"])

    def test_merged_into_must_name_another_ledger_row(self):
        self.put([self.row("a", "merged-into:a"), self.row("b", "merged-into:ghost")])
        errs = ledger.gate(self.run, CFG)
        self.assertEqual(errs, ["row a: merged-into itself", "row b: merged-into unknown row 'ghost'"])

    def test_deferred_row_not_named_in_report_limits_fails(self):
        self.put([self.row("acme", "deferred:paid trial"), self.row("other", "deferred:no access")])
        fx.write_text(os.path.join(self.run, "report.md"), REPORT)
        self.assertEqual(ledger.gate(self.run, CFG), ["row other: deferred but not named in report Limits"])

    def test_a_name_or_slug_in_the_limits_section_satisfies_the_gate(self):
        self.put([self.row("acme", "deferred:paid trial", name="Acme Mail")])
        fx.write_text(os.path.join(self.run, "report.md"), REPORT)
        self.assertEqual(ledger.gate(self.run, CFG), [])

    def test_mention_outside_the_limits_section_does_not_count(self):
        self.put([self.row("acme", "deferred:paid trial", name="Acme Mail")])
        fx.write_text(os.path.join(self.run, "report.md"), REPORT.replace("Acme Mail", "someone").replace(
            "other", "Acme Mail is mentioned here only"))
        self.assertEqual(ledger.gate(self.run, CFG), ["row acme: deferred but not named in report Limits"])

    def test_no_report_yet_skips_the_limits_check(self):
        self.put([self.row("acme", "deferred:paid trial")])
        self.assertEqual(ledger.gate(self.run, CFG), [])

    def test_missing_ledger_is_a_failure(self):
        self.assertEqual(ledger.gate(self.run, CFG), ["ledger.json not found"])

    def test_limits_section_extraction(self):
        self.assertIn("Acme Mail", ledger.limits_section(REPORT))
        self.assertNotIn("other", ledger.limits_section(REPORT))
        self.assertEqual(ledger.limits_section("# R\n\ntext"), "")


if __name__ == "__main__":
    unittest.main()
