"""Contract tests for multi-ai-task-v2 primitive."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path


SKILL_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = SKILL_ROOT / "scripts"
REGISTRY = SKILL_ROOT / "reference" / "model-family-registry-v1.json"
sys.path.insert(0, str(SCRIPTS))


def host_env(host: str = "claude", **extra: str) -> dict[str, str]:
    """Process environment for a run on ``host`` (claude or codex are supported; cursor is not a host)."""
    import os

    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "CODEX", "CURSOR", "SB_HOST", "SB_AGENT_CODEX"))}
    env["SB_HOST"] = host
    env.update(extra)
    return env


class MultiAiContractTests(unittest.TestCase):
    def test_registry_has_six_slot_mappings(self) -> None:
        data = json.loads(REGISTRY.read_text(encoding="utf-8"))
        cursor = data["cursor_default_pool"]
        self.assertEqual(len(cursor), 6)
        self.assertEqual(
            sorted(data.keys()),
            ["$schema", "aliases", "cursor_default_pool", "logical_to_family", "schema_id", "version"],
        )
        env = host_env()
        dry = subprocess.run(
            [
                sys.executable,
                str(SCRIPTS / "multi_ai_cli.py"),
                "--output-root",
                "/tmp/sb-multi-ai-dry-run-test",
                "--dry-run",
            ],
            capture_output=True,
            text=True,
            check=False,
            env=env,
        )
        self.assertEqual(dry.returncode, 0, dry.stderr)
        report = json.loads(dry.stdout)
        self.assertTrue(report["ok"])
        self.assertEqual(report["spine"], "multi-ai-task-v2")
        self.assertEqual(report["resolved_count"], 6)

    def test_spine_constant_in_manifest_schema(self) -> None:
        schema = json.loads((SKILL_ROOT / "schemas" / "multi-ai-work-item-manifest-v1.schema.json").read_text())
        self.assertEqual(schema["properties"]["spine"]["const"], "multi-ai-task-v2")

    def test_empty_pool_selection_is_rejected(self) -> None:
        from multi_ai_core import PoolSelection, resolve_pool

        with self.assertRaises(ValueError):
            resolve_pool(PoolSelection(cursor_pool="none"))

    def test_dry_run_and_live_run_agree_on_every_host(self) -> None:
        """A dry run is a plan for a run: supported hosts plan (Claude Code, Codex), Cursor and unknown hosts fail like a live run."""
        for host in ("claude", "codex"):
            proc = subprocess.run(
                [sys.executable, str(SCRIPTS / "multi_ai_cli.py"), "--output-root", "/tmp/sb-multi-ai-host-probe", "--dry-run"],
                capture_output=True, text=True, check=False, env=host_env(host),
            )
            self.assertEqual(proc.returncode, 0, (host, proc.stdout, proc.stderr))
            self.assertTrue(json.loads(proc.stdout)["ok"], host)
        for host in ("cursor", "nowhere"):
            results = {}
            for label, extra in (("dry", ["--dry-run"]), ("live", [])):
                proc = subprocess.run(
                    [sys.executable, str(SCRIPTS / "multi_ai_cli.py"), "--output-root", "/tmp/sb-multi-ai-unsupported", *extra],
                    capture_output=True, text=True, check=False, env=host_env(host),
                )
                results[label] = (proc.returncode, json.loads(proc.stdout))
            self.assertEqual(results["dry"], results["live"], host)
            self.assertEqual(results["dry"][0], 2)
            self.assertEqual(results["dry"][1]["error_code"], "SB_MULTI_AI_UNSUPPORTED_HOST")

    def test_skill_md_cli_block_runs_as_documented(self) -> None:
        """R11-15: the documented command must work exactly as written (with placeholders filled)."""
        import os
        import re
        import shlex
        import tempfile

        text = (SKILL_ROOT / "SKILL.md").read_text(encoding="utf-8")
        section = text.split("## CLI contract", 1)[1]
        block = re.search(r"```bash\n(.*?)```", section, re.DOTALL).group(1)
        with tempfile.TemporaryDirectory() as tmp:
            command = block.replace("\\\n", " ").replace("<run-id>", "probe").replace("<task brief>", "probe task")
            argv = shlex.split(command)
            # The documented command reaches the script through the plugin root, never the project cwd (R10-02).
            self.assertEqual(argv[:2], ["python3", "${PLUGIN_ROOT}/skills/silver-multi-ai-task/scripts/multi_ai_cli.py"])
            repo = SKILL_ROOT.parents[1]
            proc = subprocess.run(
                [sys.executable, argv[1].replace("${PLUGIN_ROOT}", str(repo)), *argv[2:]],
                capture_output=True, text=True, check=False, cwd=tmp,
                env=host_env(),
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertTrue(json.loads(proc.stdout)["ok"])
            self.assertEqual(os.listdir(tmp), [], "a dry run must not write anything")
        # Every flag in the documented flag table is accepted by the CLI.
        documented = set(re.findall(r"^\| `(--[a-z-]+)", section, re.MULTILINE))
        help_text = subprocess.run(
            [sys.executable, str(SCRIPTS / "multi_ai_cli.py"), "--help"], capture_output=True, text=True, check=True
        ).stdout
        self.assertGreaterEqual(len(documented), 9)
        for flag in documented:
            self.assertIn(flag, help_text)
        # Referenced schema files exist.
        for ref in re.findall(r"`(multi-ai-[a-z-]+-v1)`", text):
            self.assertTrue((SKILL_ROOT / "schemas" / f"{ref}.schema.json").is_file(), ref)

    def test_glm_alias_normalization(self) -> None:
        from multi_ai_core import normalize_logical_id

        self.assertEqual(normalize_logical_id("sb-dr-glm-5.2"), "glm-5.2")

    def test_host_gate_rejects_cursor_even_next_to_claude_markers(self) -> None:
        import os
        from unittest import mock

        from multi_ai_core import host_gate

        with mock.patch.dict(os.environ, {"SB_HOST": "cursor", "CLAUDECODE": "1"}, clear=False):
            gate = host_gate()
        self.assertFalse(gate["ok"])
        self.assertEqual(gate["host"], "cursor")
        self.assertIn("no longer a supported host", gate["message"])

    def test_dry_run_report_itself_does_not_enforce_the_host_gate(self) -> None:
        """The CLIs gate before planning; the planner only resolves the pool and says so."""
        import os
        from unittest import mock

        from multi_ai_core import PoolSelection, dry_run_report

        with mock.patch.dict(os.environ, {"SB_HOST": "cursor"}, clear=False):
            report = dry_run_report(PoolSelection())
        self.assertTrue(report["ok"])
        self.assertFalse(report["host_gate_enforced"])
        self.assertNotIn("host_gate", report)

    def test_default_pool_has_no_glm_duplicate(self) -> None:
        from multi_ai_core import PoolSelection, resolve_pool

        resolved = resolve_pool(PoolSelection(cursor_pool="default"), subscription="auto")
        glm_ids = [x["logical_model_id"] for x in resolved if x["logical_model_id"] == "glm-5.2"]
        self.assertEqual(len(glm_ids), 1)

    def test_result_index_with_skipped_model_matches_schema(self) -> None:
        """A skipped model is written as a ``skipped`` entry; the schema must accept it."""
        from multi_ai_core import build_result_index

        index = build_result_index(
            "run-" + "a" * 32,
            {"generation": 1},
            [],
            "work-1",
            skipped_models=[{"logical_model_id": "glm-5.2", "status": "skipped", "reason": "no available backend"}],
        )
        schema = json.loads((SKILL_ROOT / "schemas" / "multi-ai-result-index-v1.schema.json").read_text(encoding="utf-8"))
        status_enum = schema["properties"]["entries"]["items"]["properties"]["status"]["enum"]
        self.assertEqual([e["status"] for e in index["entries"]], ["skipped"])
        for entry in index["entries"]:
            self.assertIn(entry["status"], status_enum)
        required = schema["properties"]["entries"]["items"]["required"]
        for entry in index["entries"]:
            self.assertTrue(set(required) <= set(entry), entry)

    def test_removed_pool_flag_is_rejected(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(SCRIPTS / "multi_ai_cli.py"), "--dry-run", "--retired-backend-pool", "lite"],
            capture_output=True, text=True, check=False, env=host_env(),
        )
        self.assertEqual(proc.returncode, 2)
        self.assertIn("unrecognized arguments", proc.stderr)


if __name__ == "__main__":
    unittest.main()
