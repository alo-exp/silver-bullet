import hashlib
import json
import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import manifest


def sha(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


class Base(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        self.cfg = os.path.join(self.run, "run-config.json")
        self.pre = os.path.join(self.run, "preregistration.md")
        fx.write_json(self.cfg, {"run": {"mode": "standard"}})
        fx.write_text(self.pre, "# Preregistration\nrules\n")

    def manifest(self):
        return fx.read_json(os.path.join(self.run, "manifest.json"))


class Init(Base):
    def test_writes_sha256_of_config_and_preregistration(self):
        m = manifest.init(self.run, approved_by="user")
        self.assertEqual(m["config_sha256"], sha(self.cfg))
        self.assertEqual(m["preregistration_sha256"], sha(self.pre))
        self.assertEqual(self.manifest()["approved_by"], "user")
        self.assertEqual(self.manifest()["mode"], "standard")

    def test_invalid_config_is_refused_and_no_manifest_written(self):
        fx.write_json(self.cfg, {"run": {"mode": "warp"}})
        with self.assertRaises(manifest.ManifestError) as cm:
            manifest.init(self.run)
        self.assertIn("run.mode", str(cm.exception))
        self.assertFalse(os.path.exists(os.path.join(self.run, "manifest.json")))

    def test_missing_preregistration_is_refused(self):
        os.remove(self.pre)
        with self.assertRaises(manifest.ManifestError):
            manifest.init(self.run)

    def test_an_approved_manifest_is_not_overwritten(self):
        manifest.init(self.run, approved_by="user")
        with self.assertRaises(manifest.ManifestError) as cm:
            manifest.init(self.run, approved_by="someone else")
        self.assertIn("already approved by user: use amend", str(cm.exception))
        self.assertEqual(self.manifest()["approved_by"], "user")

    def test_an_unapproved_manifest_can_be_initialised_again(self):
        manifest.init(self.run)
        m = manifest.init(self.run, approved_by="user")
        self.assertEqual(m["approved_by"], "user")


class G0(Base):
    def test_passes_after_init_with_an_approver(self):
        manifest.init(self.run, approved_by="user")
        self.assertEqual(manifest.check_g0(self.run), [])

    def test_fails_without_manifest(self):
        self.assertEqual(manifest.check_g0(self.run), ["manifest.json not found: run init"])

    def test_fails_when_nobody_approved(self):
        manifest.init(self.run)
        self.assertEqual(manifest.check_g0(self.run), ["preregistration not approved (init --approved-by <name>)"])

    def test_fails_when_a_hashed_file_changed_without_an_amendment(self):
        manifest.init(self.run, approved_by="user")
        fx.write_json(self.cfg, {"run": {"mode": "quick"}})
        fx.write_text(self.pre, "changed\n")
        self.assertEqual(manifest.check_g0(self.run), [
            "run-config.json changed since init: record it with amend",
            "preregistration.md changed since init: record it with amend"])


class Amend(Base):
    def test_appends_a_line_rehashes_and_g0_passes_again(self):
        manifest.init(self.run, approved_by="user")
        fx.write_json(self.cfg, {"run": {"mode": "quick"}})
        entry = manifest.amend(self.run, "switch mode", "user")
        with open(os.path.join(self.run, "amendments.jsonl")) as f:
            lines = [json.loads(x) for x in f if x.strip()]
        self.assertEqual(len(lines), 1)
        self.assertEqual((lines[0]["reason"], lines[0]["approved_by"]), ("switch mode", "user"))
        self.assertNotEqual(entry["config_sha256_before"], entry["config_sha256_after"])
        self.assertEqual(self.manifest()["config_sha256"], sha(self.cfg))
        self.assertEqual(manifest.check_g0(self.run), [])
        manifest.amend(self.run, "again", "user")
        with open(os.path.join(self.run, "amendments.jsonl")) as f:
            self.assertEqual(len([x for x in f if x.strip()]), 2)

    def test_lists_licence_excluded_rows_for_retriage(self):
        manifest.init(self.run, approved_by="user")
        fx.write_json(os.path.join(self.run, "ledger.json"), {"rows": [
            {"slug": "a", "disposition": "rated"},
            {"slug": "b", "disposition": "excluded:licence-not-admitted", "evidence": "x"},
            {"slug": "c", "disposition": "excluded:abandoned", "evidence": "y"},
            {"slug": "d", "disposition": "excluded:licence-not-admitted", "evidence": "z"}]})
        entry = manifest.amend(self.run, "admit class I", "user")
        self.assertEqual(entry["retriage"], ["b", "d"])
        with open(os.path.join(self.run, "amendments.jsonl")) as f:
            self.assertEqual(json.loads(f.readline())["retriage"], ["b", "d"])

    def test_requires_an_initialised_run_a_reason_and_an_approver(self):
        with self.assertRaises(manifest.ManifestError):
            manifest.amend(self.run, "r", "u")
        manifest.init(self.run, approved_by="user")
        with self.assertRaises(manifest.ManifestError):
            manifest.amend(self.run, "", "u")
        with self.assertRaises(manifest.ManifestError):
            manifest.amend(self.run, "r", "")


if __name__ == "__main__":
    unittest.main()
