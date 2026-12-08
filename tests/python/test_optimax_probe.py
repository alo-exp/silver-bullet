"""scripts/lib/optimax_probe.py: Optimax detection and stack-verify parsing, no host CLI involved."""

from __future__ import annotations

import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import sbtest  # noqa: E402

probe = sbtest.load_module("scripts/lib/optimax_probe.py", "sbtest_optimax_probe")

FLOOR = "0.7.5"


def claude_entry(plugin_id="optimax@alo-labs", version="0.7.5", path="/c/optimax/0.7.5", enabled=True):
    return {"id": plugin_id, "version": version, "scope": "user", "enabled": enabled, "installPath": path}


def codex_entry(plugin_id="optimax@alo-labs-codex", version="0.7.5", installed=True, enabled=True, **extra):
    name, _, market = plugin_id.partition("@")
    entry = {"pluginId": plugin_id, "name": name, "marketplaceName": market, "version": version,
             "installed": installed, "enabled": enabled, "source": {"source": "git", "url": "u"}}
    entry.update(extra)
    return entry


class ParseVersionTests(unittest.TestCase):
    def test_numeric_tuple(self):
        # (major, minor, patch, release): release is 1 for a final release, 0 for a pre-release
        self.assertEqual(probe.parse_version("0.7.5"), (0, 7, 5, 1))
        self.assertEqual(probe.parse_version("v1.2"), (1, 2, 0, 1))
        self.assertEqual(probe.parse_version("3"), (3, 0, 0, 1))
        self.assertEqual(probe.parse_version("0.7.10-rc1"), (0, 7, 10, 0))
        self.assertEqual(probe.parse_version("0.7.5+build.7"), (0, 7, 5, 1))

    def test_pre_release_sorts_below_its_release(self):
        self.assertLess(probe.parse_version("0.7.5-rc.1"), probe.parse_version("0.7.5"))
        self.assertGreater(probe.parse_version("0.7.6-rc.1"), probe.parse_version("0.7.5"))

    def test_not_a_real_version(self):
        for text in ("unknown", "", None, 7, "latest", "x.1.2", "0.7.5garbage", "0.7.5.1", "00.07.05", "0.7.5-"):
            with self.subTest(text=text):
                self.assertIsNone(probe.parse_version(text))

    def test_numeric_not_lexical_ordering(self):
        self.assertGreater(probe.parse_version("0.7.10"), probe.parse_version("0.7.5"))


class DetectClaudeTests(unittest.TestCase):
    def detect(self, entries, host="claude", **kw):
        return probe.detect(host, entries, FLOOR, **kw)

    def test_installed_preferred_entry(self):
        out = self.detect([claude_entry()])
        self.assertEqual(out, {"host": "claude", "state": "installed", "version": "0.7.5",
                               "install_path": "/c/optimax/0.7.5", "plugin_id": "optimax@alo-labs"})

    def test_version_compare_is_numeric(self):
        self.assertEqual(self.detect([claude_entry(version="0.7.10")])["state"], "installed")
        self.assertEqual(self.detect([claude_entry(version="0.10.0")])["state"], "installed")

    def test_below_floor(self):
        out = self.detect([claude_entry(version="0.7.4")])
        self.assertEqual((out["state"], out["version"]), ("below_floor", "0.7.4"))

    def test_pre_release_of_the_floor_is_below_it(self):
        self.assertEqual(self.detect([claude_entry(version="0.7.5-rc.1")])["state"], "below_floor")
        self.assertEqual(self.detect([claude_entry(version="0.7.6-rc.1")])["state"], "installed")

    def test_empty_list_is_missing(self):
        self.assertEqual(self.detect([]), {"host": "claude", "state": "missing", "version": "",
                                           "install_path": "", "plugin_id": ""})

    def test_other_plugins_are_not_optimax(self):
        self.assertEqual(self.detect([claude_entry("silver-bullet@alo-labs"), "junk", 3, None])["state"], "missing")

    def test_synced_stub_with_unknown_version_does_not_count(self):
        stub = claude_entry("optimax@synced", version="unknown", path="")
        self.assertEqual(self.detect([stub])["state"], "missing")

    def test_disabled_entry_does_not_count(self):
        self.assertEqual(self.detect([claude_entry(enabled=False)])["state"], "missing")

    def test_foreign_marketplace_needs_real_version_and_install_path(self):
        ok = self.detect([claude_entry("optimax@other", version="0.8.0", path="/o")])
        self.assertEqual((ok["state"], ok["plugin_id"], ok["install_path"]), ("installed", "optimax@other", "/o"))
        self.assertEqual(self.detect([claude_entry("optimax@other", path="")])["state"], "missing")
        self.assertEqual(self.detect([claude_entry("optimax@other", path=None)])["state"], "missing")
        self.assertEqual(self.detect([claude_entry("optimax@other", version="unknown")])["state"], "missing")

    def test_preferred_beats_a_newer_foreign_entry(self):
        out = self.detect([claude_entry("optimax@other", version="0.9.0", path="/o"), claude_entry(version="0.7.4")])
        self.assertEqual((out["plugin_id"], out["state"]), ("optimax@alo-labs", "below_floor"))

    def test_highest_foreign_version_wins_without_a_preferred_entry(self):
        out = self.detect([claude_entry("optimax@a", version="0.7.5", path="/a"),
                           claude_entry("optimax@b", version="0.7.10", path="/b")])
        self.assertEqual((out["plugin_id"], out["version"]), ("optimax@b", "0.7.10"))

    def test_preferred_entry_without_install_path_still_counts(self):
        out = self.detect([claude_entry(path="")])
        self.assertEqual((out["state"], out["install_path"]), ("installed", ""))

    def test_non_list_payload_is_unknown(self):
        for data in ({}, "x", None, 4, {"installed": []}):
            with self.subTest(data=data):
                self.assertEqual(self.detect(data)["state"], "unknown")


class DetectCodexTests(unittest.TestCase):
    def detect(self, entries, **kw):
        return probe.detect("codex", {"installed": entries}, FLOOR, **kw)

    def test_installed_with_cache_directory_as_install_path(self):
        with tempfile.TemporaryDirectory() as home:
            cache = os.path.join(home, "plugins", "cache", "alo-labs-codex", "optimax", "0.7.5")
            os.makedirs(cache)
            out = self.detect([codex_entry()], codex_home=home)
        self.assertEqual(out, {"host": "codex", "state": "installed", "version": "0.7.5",
                               "install_path": cache, "plugin_id": "optimax@alo-labs-codex"})

    def test_explicit_install_path_field_wins(self):
        out = self.detect([codex_entry(installPath="/explicit")], codex_home="/nope")
        self.assertEqual(out["install_path"], "/explicit")

    def test_cache_directory_absent_leaves_the_path_empty(self):
        with tempfile.TemporaryDirectory() as home:
            out = self.detect([codex_entry()], codex_home=home)
        self.assertEqual((out["state"], out["install_path"]), ("installed", ""))

    def test_no_codex_home_means_no_derived_path(self):
        self.assertEqual(self.detect([codex_entry()])["install_path"], "")

    def test_not_installed_entry_is_skipped(self):
        self.assertEqual(self.detect([codex_entry(installed=False)])["state"], "missing")

    def test_below_floor_and_other_marketplaces(self):
        self.assertEqual(self.detect([codex_entry(version="0.7.4")])["state"], "below_floor")
        local = codex_entry("optimax@optimax-local", version="0.5.0", enabled=False)
        self.assertEqual(self.detect([local])["state"], "missing")

    def test_disabled_preferred_entry_does_not_count(self):
        self.assertEqual(self.detect([codex_entry(enabled=False)])["state"], "missing")
        with tempfile.TemporaryDirectory() as home:
            os.makedirs(os.path.join(home, "plugins", "cache", "alo-labs-codex", "optimax", "0.7.5"))
            self.assertEqual(self.detect([codex_entry(enabled=False)], codex_home=home)["state"], "missing")
        self.assertEqual(self.detect([codex_entry(enabled=None)])["state"], "installed")

    def test_entry_without_plugin_id_falls_back_to_name_and_marketplace(self):
        entry = codex_entry()
        del entry["pluginId"]
        self.assertEqual(self.detect([entry])["plugin_id"], "optimax@alo-labs-codex")

    def test_installed_key_must_be_a_list(self):
        self.assertEqual(probe.detect("codex", {"installed": {}}, FLOOR)["state"], "unknown")
        self.assertEqual(probe.detect("codex", [], FLOOR)["state"], "unknown")


class DetectHostTests(unittest.TestCase):
    def test_other_hosts_are_unsupported(self):
        for host in ("opencode", "pi", "goose", "hermes", "kay", ""):
            with self.subTest(host=host):
                out = probe.detect(host, [], FLOOR)
                self.assertEqual(out["state"], "unsupported")
                self.assertEqual(out["host"], host)


class VerifyTests(unittest.TestCase):
    def test_exit_zero_is_ok_and_tolerates_unknown_fields(self):
        out = probe.verify("claude", 0, json.dumps({"ok": True, "future_field": {"a": 1}, "checks": []}))
        self.assertEqual((out["status"], out["failing"]), ("ok", []))

    def test_exit_zero_with_unreadable_output_is_unverified(self):
        # a clean exit proves nothing when the report cannot be read: never a false PASS
        for stdout in ("not json", "", "[]", "3", "[" * 2000, "{\"a\":" * 100000):
            with self.subTest(stdout=stdout[:12]):
                out = probe.verify("codex", 0, stdout)
                self.assertEqual((out["status"], out["failing"]), ("unverified", []))
                self.assertIn("could not be read", out["hint"])
                self.assertIn("$context-stack", out["hint"])

    def test_exit_zero_but_ok_false_is_failed(self):
        self.assertEqual(probe.verify("claude", 0, json.dumps({"ok": False}))["status"], "failed")

    def test_exit_one_lists_the_failing_checks_and_names_the_claude_command(self):
        payload = {"ok": False, "checks": [{"name": "manifest", "status": "pass"},
                                           {"id": "mcp-leanctx", "status": "fail", "message": "m"},
                                           {"name": "hooks", "status": "fail"}, "junk",
                                           {"status": "fail"}]}
        out = probe.verify("claude", 1, json.dumps(payload))
        self.assertEqual(out["status"], "failed")
        self.assertEqual(out["failing"], ["mcp-leanctx", "hooks", "check"])
        self.assertIn("mcp-leanctx, hooks, check", out["hint"])
        self.assertIn("/optimax:context-stack", out["hint"])

    def test_codex_hint_uses_the_codex_command(self):
        out = probe.verify("codex", 1, json.dumps({"ok": False, "checks": []}))
        self.assertIn("$context-stack", out["hint"])
        self.assertNotIn("/optimax:context-stack", out["hint"])

    def test_exit_one_with_unreadable_output_still_fails(self):
        for stdout in ("", "{", "[]", json.dumps({"checks": "x"})):
            with self.subTest(stdout=stdout):
                out = probe.verify("claude", 1, stdout)
                self.assertEqual((out["status"], out["failing"]), ("failed", []))

    def test_refused_timed_out_or_crashed_is_unverified(self):
        for code, word in ((2, "refused"), (124, "timed out"), (127, "exit 127"), (-9, "exit -9")):
            with self.subTest(code=code):
                out = probe.verify("claude", code, "")
                self.assertEqual(out["status"], "unverified")
                self.assertIn(word, out["hint"])


class MainTests(unittest.TestCase):
    def run_main(self, argv, stdin_text):
        out = io.StringIO()
        with mock.patch("sys.stdin", io.StringIO(stdin_text)), redirect_stdout(out):
            rc = probe.main(argv)
        return rc, out.getvalue()

    def test_detect_command_prints_json(self):
        rc, out = self.run_main(["detect", "--host", "claude", "--floor", FLOOR], json.dumps([claude_entry()]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out)["state"], "installed")

    def test_detect_with_codex_home(self):
        with tempfile.TemporaryDirectory() as home:
            os.makedirs(os.path.join(home, "plugins/cache/alo-labs-codex/optimax/0.7.5"))
            rc, out = self.run_main(["detect", "--host", "codex", "--floor", FLOOR, "--codex-home", home],
                                    json.dumps({"installed": [codex_entry()]}))
        self.assertEqual(rc, 0)
        self.assertTrue(json.loads(out)["install_path"].endswith("optimax/0.7.5"))

    def test_detect_unparseable_input_is_unknown(self):
        for text in ("", "not json", "   "):
            with self.subTest(text=text):
                rc, out = self.run_main(["detect", "--host", "claude", "--floor", FLOOR], text)
                self.assertEqual((rc, json.loads(out)["state"]), (0, "unknown"))

    def test_detect_deeply_nested_input_is_unknown(self):
        rc, out = self.run_main(["detect", "--host", "claude", "--floor", FLOOR], "[" * 100000)
        self.assertEqual((rc, json.loads(out)["state"]), (0, "unknown"))

    def test_verify_deeply_nested_output_is_classified(self):
        for code, status in ((0, "unverified"), (1, "failed")):
            with self.subTest(code=code):
                rc, out = self.run_main(["verify", "--host", "claude", "--exit-code", str(code)], "{\"a\":" * 100000)
                self.assertEqual((rc, json.loads(out)["status"]), (0, status))

    def test_detect_bad_floor_falls_back_to_the_default(self):
        rc, out = self.run_main(["detect", "--host", "claude", "--floor", "junk"],
                                json.dumps([claude_entry(version="0.7.4")]))
        self.assertEqual((rc, json.loads(out)["state"]), (0, "below_floor"))

    def test_verify_command(self):
        rc, out = self.run_main(["verify", "--host", "codex", "--exit-code", "1"], json.dumps({"ok": False}))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out)["status"], "failed")

    def test_verify_exit_code_must_be_an_integer(self):
        rc, out = self.run_main(["verify", "--host", "codex", "--exit-code", "x"], "")
        self.assertEqual(json.loads(out)["status"], "unverified")

    def test_usage_errors(self):
        for argv in ([], ["bogus"], ["detect"], ["verify", "--host", "claude"]):
            with self.subTest(argv=argv):
                with mock.patch("sys.stderr", io.StringIO()):
                    rc, _ = self.run_main(argv, "")
                self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
