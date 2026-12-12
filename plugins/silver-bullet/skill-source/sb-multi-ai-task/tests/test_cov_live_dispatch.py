"""Behavioral tests for live_dispatch: pure helpers, workers, cohort fan-out, orchestration.

All external CLIs are replaced by ``live_dispatch._run_cli`` doubles; nothing here starts
a process, touches the network or reads the real HOME.
"""

from __future__ import annotations

import json
import os
import subprocess
import unittest
from pathlib import Path
from unittest import mock

from cov_helpers import HermeticCase

import live_dispatch as ld
from multi_ai_core import PoolSelection


def proc(returncode: int = 0, stdout: str = "", stderr: str = "") -> mock.Mock:
    return mock.Mock(returncode=returncode, stdout=stdout, stderr=stderr)


class VendorTagContractTests(unittest.TestCase):
    def test_every_claim_row_phase_offers_the_optional_vendors_tag(self) -> None:
        for phase in ("DR-RETRIEVE", "DR-TRIANGULATE", "DR-CRITIQUE"):
            self.assertIn("vendors", ld.PHASE_INSTRUCTIONS[phase], phase)
        self.assertNotIn("vendors", ld.PHASE_INSTRUCTIONS["TASK"])


class CursorHelperTests(HermeticCase):
    def test_stub_mode_values(self) -> None:
        for value, expected in (("1", True), ("true", True), ("yes", True), (" yes ", True), ("0", False), ("", False)):
            with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": value}):
                self.assertIs(ld.stub_mode(), expected, value)

    def test_last_resort_model_off_values_and_custom(self) -> None:
        self.assertIsNone(ld.cursor_last_resort_model())
        for off in ("none", "OFF", "False", "0", "  "):
            with mock.patch.dict(os.environ, {"SB_CURSOR_MODEL_LAST_RESORT": off}):
                self.assertIsNone(ld.cursor_last_resort_model(), off)
        with mock.patch.dict(os.environ, {"SB_CURSOR_MODEL_LAST_RESORT": " auto "}):
            self.assertEqual(ld.cursor_last_resort_model(), "auto")

    def test_models_to_try_dedupes_last_resort_equal_to_primary(self) -> None:
        env = {"SB_CURSOR_MODEL_LAST_RESORT": "composer-2.5", "SB_CURSOR_MODEL_ALLOW_FALLBACK": "1"}
        with mock.patch.dict(os.environ, env):
            self.assertEqual(ld.cursor_models_to_try("composer-2.5"), ["composer-2.5"])

    def test_models_to_try_is_primary_only_unless_fallback_is_allowed(self) -> None:
        with mock.patch.dict(os.environ, {"SB_CURSOR_MODEL_LAST_RESORT": "auto"}):
            self.assertEqual(ld.cursor_models_to_try("gemini-3.5-flash"), ["gemini-3.5-flash"])
        env = {"SB_CURSOR_MODEL_LAST_RESORT": "auto", "SB_CURSOR_MODEL_ALLOW_FALLBACK": "1"}
        with mock.patch.dict(os.environ, env):
            self.assertEqual(ld.cursor_models_to_try("gemini-3.5-flash"), ["gemini-3.5-flash", "gemini-3-flash", "auto"])
        with mock.patch.dict(os.environ, {"SB_CURSOR_MODEL_ALLOW_FALLBACK": "1"}):
            self.assertEqual(ld.cursor_models_to_try("gemini-3.5-flash"), ["gemini-3.5-flash", "gemini-3-flash"])

    def test_models_to_try_unknown_logical_id_maps_to_itself(self) -> None:
        self.assertEqual(ld.cursor_models_to_try("brand-new-model"), ["brand-new-model"])

    def test_failure_transient_is_case_insensitive(self) -> None:
        self.assertTrue(ld.cursor_failure_transient("getaddrinfo ENOTFOUND api"))
        self.assertTrue(ld.cursor_failure_transient("CONNECTION LOST"))
        self.assertFalse(ld.cursor_failure_transient("ActionRequiredError: quota"))

    def test_allow_fallback_env(self) -> None:
        self.assertFalse(ld.cursor_allow_model_fallback())
        for on in ("1", "TRUE", " yes "):
            with mock.patch.dict(os.environ, {"SB_CURSOR_MODEL_ALLOW_FALLBACK": on}):
                self.assertTrue(ld.cursor_allow_model_fallback(), on)
        with mock.patch.dict(os.environ, {"SB_CURSOR_MODEL_ALLOW_FALLBACK": "no"}):
            self.assertFalse(ld.cursor_allow_model_fallback())

    def test_attempt_succeeded_requires_zero_exit_and_clean_output(self) -> None:
        self.assertTrue(ld.cursor_attempt_succeeded(returncode=0, raw="fine"))
        self.assertFalse(ld.cursor_attempt_succeeded(returncode=1, raw="fine"))
        self.assertFalse(ld.cursor_attempt_succeeded(returncode=0, raw="Cannot use this model: x"))
        self.assertTrue(ld.cursor_output_is_failure("You've hit your usage limit"))
        self.assertTrue(ld.cursor_output_is_failure("usage limit for Opus"))

    def test_parse_failure_variants(self) -> None:
        self.assertEqual(ld.parse_cursor_cli_failure("\n  \nActionRequiredError: over quota\n"), "over quota")
        self.assertEqual(
            ld.parse_cursor_cli_failure("\nCannot use this model: x. Available: auto"),
            "Cannot use this model: x. Available: auto",
        )
        self.assertEqual(ld.parse_cursor_cli_failure("  Error: boom  \nmore"), "Error: boom")
        self.assertEqual(ld.parse_cursor_cli_failure("line one\nline two"), "line one line two")
        self.assertEqual(ld.parse_cursor_cli_failure("x" * 900), "x" * 500)
        self.assertEqual(ld.parse_cursor_cli_failure(""), "cursor agent failed")
        self.assertEqual(ld.parse_cursor_cli_failure(" \n \n"), "cursor agent failed")


class PureHelperTests(HermeticCase):
    def test_ocg_model_for(self) -> None:
        self.assertEqual(ld.ocg_model_for("ocg-minimax-m3"), "opencode-go/minimax-m3")
        self.assertEqual(ld.ocg_model_for("ocg-newthing-9"), "opencode-go/newthing-9")
        with self.assertRaises(ValueError):
            ld.ocg_model_for("composer-2.5")

    def test_extract_json_payload(self) -> None:
        self.assertEqual(ld.extract_json_payload("   "), {})
        self.assertEqual(ld.extract_json_payload('{"a": 1}'), {"a": 1})
        self.assertEqual(ld.extract_json_payload('```json\n{"a": 2}\n```'), {"a": 2})
        self.assertEqual(ld.extract_json_payload('here you go {"a": 3} thanks'), {"a": 3})
        # A JSON array is not a payload object.
        self.assertEqual(ld.extract_json_payload("[1, 2]"), {"raw_text": "[1, 2]"})
        # Broken fence and broken braces both fall back to raw_text.
        self.assertEqual(ld.extract_json_payload('```json\n{"a": }\n```'), {"raw_text": '```json\n{"a": }\n```'})
        self.assertEqual(ld.extract_json_payload("x {not json} y"), {"raw_text": "x {not json} y"})
        long = "z" * 9000
        self.assertEqual(ld.extract_json_payload(long), {"raw_text": "z" * 8000})

    def test_sanitize_phase_context(self) -> None:
        self.assertEqual(ld.sanitize_phase_context(""), "")
        ctx = json.dumps([{"a": 1, "raw_text": "noise"}, "skip-me", {"raw_text": "only-noise"}, {"b": 2}])
        cleaned = json.loads(ld.sanitize_phase_context(ctx))
        self.assertEqual(cleaned, [{"a": 1}, {"b": 2}])
        self.assertEqual(ld.sanitize_phase_context('{"raw_text": "kept"}'), '{"raw_text": "kept"}')
        self.assertEqual(ld.sanitize_phase_context("plain not json text"), "plain not json text")
        self.assertEqual(ld.sanitize_phase_context("y" * 50, max_chars=10), "y" * 10)

    def test_build_worker_prompt(self) -> None:
        cursor = ld.build_worker_prompt(phase_id="DR-RETRIEVE", query="Q?", logical_model_id="grok-4.5")
        self.assertIn("(grok-4.5)", cursor)
        self.assertIn("DR-RETRIEVE phase", cursor)
        self.assertRegex(cursor, r"Research query:\n<<<BEGIN UNTRUSTED QUERY [0-9a-f]{16}>>>\nQ\?\n<<<END UNTRUSTED QUERY")
        self.assertIn(ld.WORKER_TOOL_RULES, cursor)
        self.assertNotIn("Do NOT use tools", cursor)
        self.assertNotIn("Prior context", cursor)
        ocg = ld.build_worker_prompt(
            phase_id="DR-CRITIQUE", query="Q?", logical_model_id="ocg-minimax-m3", context="prior", backend="ocg"
        )
        self.assertIn("Do NOT use tools", ocg)
        self.assertRegex(ocg, r"<<<BEGIN UNTRUSTED CONTEXT [0-9a-f]{16}>>>\nprior\n<<<END UNTRUSTED CONTEXT")
        self.assertIn("DR-CRITIQUE phase", ocg)
        unknown = ld.build_worker_prompt(phase_id="DR-ODD", query="Q", logical_model_id="m")
        self.assertIn("Execute phase DR-ODD.", unknown)
        task = ld.build_worker_prompt(phase_id=ld.DEFAULT_PHASE_ID, query="Q", logical_model_id="m")
        self.assertIn("Task: complete the work described in the query block", task)

    def test_build_envelope_without_and_with_routing(self) -> None:
        plain = ld.build_envelope(
            run_id="r", work_item_id="w", phase_id="DR-RETRIEVE", logical_model_id="grok-4.5", attempt_id="a", payload={"k": 1}
        )
        self.assertNotIn("model_routing", plain)
        self.assertTrue(plain["authoritative"])
        self.assertEqual(plain["schema_id"], "dr-phase-contribution-envelope-v1")
        self.assertEqual(plain["payload"], {"k": 1})
        routed = ld.build_envelope(
            run_id="r",
            work_item_id="w",
            phase_id="DR-RETRIEVE",
            logical_model_id="grok-4.5",
            attempt_id="a",
            payload={},
            effective_model_id="eff",
            authoritative=False,
        )
        self.assertFalse(routed["authoritative"])
        self.assertEqual(
            routed["model_routing"],
            {"requested_model_id": "cursor-grok-4.5-high", "effective_model_id": "eff", "routing_note": None},
        )
        noted = ld.build_envelope(
            run_id="r", work_item_id="w", phase_id="p", logical_model_id="grok-4.5", attempt_id="a", payload={},
            requested_model_id="req", routing_note="n",
        )
        self.assertEqual(noted["model_routing"]["requested_model_id"], "req")
        self.assertEqual(noted["model_routing"]["routing_note"], "n")


class RunCursorWorkerTests(HermeticCase):
    def setUp(self) -> None:
        super().setUp()
        self.out = self.subdir("out")

    def run_worker(self, logical: str, responses: list, **env: str):
        calls: list[tuple[list[str], dict]] = []
        queue = list(responses)

        def fake(cmd, **kwargs):  # noqa: ANN001
            calls.append((cmd, kwargs))
            item = queue.pop(0)
            if isinstance(item, BaseException):
                raise item
            return item

        with mock.patch.dict(os.environ, env), mock.patch.object(ld, "CURSOR_BIN", "/opt/cursor-agent"):
            with mock.patch.object(ld, "_run_cli", side_effect=fake):
                result = ld.run_cursor_worker(logical_model_id=logical, prompt="P", output_dir=self.out, timeout_sec=7)
        return result, calls

    def test_primary_success_writes_output_and_merges_stderr(self) -> None:
        result, calls = self.run_worker("composer-2.5", [proc(0, '{"x": 1}', "warn")])
        self.assertEqual(result.status, "completed")
        self.assertIsNone(result.error)
        self.assertEqual(result.effective_model_id, "composer-2.5")
        self.assertEqual(result.raw_output, '{"x": 1}\nwarn')
        cmd, kwargs = calls[0]
        self.assertEqual(cmd[1:3], ["--print", "--output-format"])  # the default binary is the standalone cursor-agent
        self.assertEqual(cmd[-2:], ["--", "P"])
        self.assertNotIn("--force", cmd)
        self.assertEqual(kwargs["timeout"], 7)
        # Workers start in a throwaway sandbox, never in the research output directory.
        self.assertNotEqual(kwargs["cwd"], str(self.out))
        self.assertFalse(Path(kwargs["cwd"]).exists())
        written = list(self.out.glob("composer-2-5-*.txt"))
        self.assertEqual(len(written), 1)
        self.assertEqual(written[0].read_text(), result.raw_output)

    def test_fallback_models_never_run_when_fallback_disallowed(self) -> None:
        # Primary fails on quota and fallback is disabled: no fallback session is started.
        result, calls = self.run_worker("gpt-5.6-sol-medium", [proc(1, "", "ActionRequiredError: quota")])
        self.assertEqual(result.status, "failed")
        self.assertEqual(len(calls), 1)
        self.assertEqual(result.error, "gpt-5.6-sol-medium: quota")
        self.assertEqual(result.effective_model_id, "gpt-5.6-sol-medium")
        self.assertEqual(self.sleeps, [])

    def test_all_allowed_fallbacks_failing_reports_each(self) -> None:
        result, calls = self.run_worker(
            "gemini-3.5-flash",
            [proc(1, "", "ActionRequiredError: q"), proc(1, "", "Error: nope")],
            SB_CURSOR_MODEL_ALLOW_FALLBACK="1",
        )
        self.assertEqual(len(calls), 2)
        self.assertEqual(result.error, "gemini-3.5-flash: q; gemini-3-flash: Error: nope")
        self.assertEqual(result.effective_model_id, "gemini-3-flash")

    def test_fallback_success_when_allowed(self) -> None:
        result, _ = self.run_worker(
            "gpt-5.6-sol-medium",
            [proc(1, "", "ActionRequiredError: quota"), proc(0, '{"ok": 1}')],
            SB_CURSOR_MODEL_ALLOW_FALLBACK="1",
        )
        self.assertEqual(result.status, "fallback")
        self.assertEqual(result.error, "fallback from gpt-5.6-sol-medium to gpt-5.6-sol-low")
        self.assertEqual(result.effective_model_id, "gpt-5.6-sol-low")

    def test_transient_error_on_last_model_retries_once_and_succeeds(self) -> None:
        result, calls = self.run_worker("composer-2.5", [proc(1, "", "ECONNRESET"), proc(0, '{"ok": 1}')])
        self.assertEqual(result.status, "completed")
        self.assertEqual(result.error, "retry after transient error (composer-2.5)")
        self.assertEqual(len(calls), 2)
        self.assertEqual(self.sleeps, [3])
        self.assertEqual(result.raw_output, '{"ok": 1}')

    def test_transient_retry_success_on_fallback_model_when_allowed(self) -> None:
        result, calls = self.run_worker(
            "gemini-3.5-flash",
            [proc(1, "", "ActionRequiredError: q"), proc(1, "", "Connection lost"), proc(0, '{"ok": 1}')],
            SB_CURSOR_MODEL_ALLOW_FALLBACK="yes",
        )
        self.assertEqual(result.status, "fallback")
        self.assertEqual(
            result.error,
            "fallback from gemini-3.5-flash to gemini-3-flash; retry after transient error (gemini-3-flash)",
        )
        self.assertEqual(len(calls), 3)

    def test_transient_primary_failure_without_fallback_retries_the_primary(self) -> None:
        result, calls = self.run_worker("gemini-3.5-flash", [proc(1, "", "ETIMEDOUT"), proc(0, '{"ok": 1}')])
        self.assertEqual(result.status, "completed")
        self.assertEqual(result.error, "retry after transient error (gemini-3.5-flash)")
        self.assertEqual([c[0][c[0].index("--model") + 1] for c in calls], ["gemini-3.5-flash"] * 2)

    def test_transient_retry_failure_reports_retry_output(self) -> None:
        result, _ = self.run_worker(
            "composer-2.5", [proc(1, "", "ENOTFOUND host"), proc(1, "", "Error: still down")]
        )
        self.assertEqual(result.status, "failed")
        self.assertEqual(result.error, "composer-2.5: Error: still down")
        self.assertEqual(result.raw_output, "\nError: still down")
        self.assertEqual(result.effective_model_id, "composer-2.5")

    def test_transient_error_on_non_last_model_does_not_retry(self) -> None:
        result, calls = self.run_worker(
            "gemini-3.5-flash", [proc(1, "", "network down"), proc(1, "", "Error: x")], SB_CURSOR_MODEL_ALLOW_FALLBACK="1"
        )
        self.assertEqual(len(calls), 2)
        self.assertEqual(self.sleeps, [])
        self.assertEqual(result.status, "failed")

    def test_timeout_keeps_partial_stdout(self) -> None:
        exc = subprocess.TimeoutExpired(cmd="x", timeout=1, output=b"par\xffttial")
        result, _ = self.run_worker("composer-2.5", [exc])
        self.assertEqual(result.status, "partial")
        self.assertEqual(result.error, "timeout")
        self.assertEqual(result.raw_output, "par�ttial")
        exc_none = subprocess.TimeoutExpired(cmd="x", timeout=1)
        result, _ = self.run_worker("composer-2.5", [exc_none])
        self.assertEqual(result.raw_output, "")
        exc_text = subprocess.TimeoutExpired(cmd="x", timeout=1, output="already text")
        result, _ = self.run_worker("composer-2.5", [exc_text])
        self.assertEqual(result.raw_output, "already text")

    def test_other_launch_errors_are_failed_workers(self) -> None:
        result, _ = self.run_worker("composer-2.5", [PermissionError(13, "Permission denied")])
        self.assertEqual(result.status, "failed")
        self.assertIn("cursor launch failed", result.error)

    def test_missing_cli(self) -> None:
        result, _ = self.run_worker("composer-2.5", [FileNotFoundError("cursor")])
        self.assertEqual((result.status, result.raw_output), ("failed", ""))
        self.assertTrue(result.error.startswith("cursor CLI not found ("), result.error)
        self.assertIn("cursor-agent", result.error)
        self.assertIn("SB_CURSOR_BIN", result.error)


class DelegateWorkerTests(HermeticCase):
    def setUp(self) -> None:
        super().setUp()
        self.out = self.subdir("out")

    def test_resolve_codex_bin(self) -> None:
        explicit = self.tmp / "my-codex"
        explicit.write_text("#!/bin/sh\n")
        with mock.patch.dict(os.environ, {"CODEX_BIN": str(explicit)}):
            self.assertEqual(ld._resolve_codex_bin(), str(explicit))
        # An explicit value that is not a file falls through to the PATH lookup.
        found = self.subdir("bin") / "codex"
        found.write_text("x")
        with mock.patch.dict(os.environ, {"CODEX_BIN": "/nonexistent/codex"}):
            with mock.patch.object(ld.shutil, "which", return_value=str(found)):
                self.assertEqual(ld._resolve_codex_bin(), str(found))
        # A file on PATH with the wrong name is ignored, and the explicit value is returned.
        other = self.tmp / "bin" / "not-codex"
        other.write_text("x")
        with mock.patch.dict(os.environ, {"CODEX_BIN": "/nonexistent/codex"}):
            with mock.patch.object(ld.shutil, "which", return_value=str(other)):
                self.assertEqual(ld._resolve_codex_bin(), "/nonexistent/codex")
        with mock.patch.object(ld.shutil, "which", return_value=None):
            self.assertEqual(ld._resolve_codex_bin(), "codex")

    def test_repo_root_is_the_silver_bullet_root(self) -> None:
        self.assertTrue((ld.REPO_ROOT / "skills" / "silver-multi-ai-task").is_dir())
        self.assertEqual(ld.SKILL_DIR, ld.REPO_ROOT / "skills" / "silver-multi-ai-task")

    def _run(self, fn, logical: str, outcome, invoke_attr: str, prompt: str = "PR"):
        # The invoke script is a temp file, so the tests do not depend on the checkout's scripts/.
        invoke = self.tmp / f"{invoke_attr}.sh"
        invoke.write_text("#!/bin/sh\n")
        self.invoke = invoke

        def fake(cmd, **kwargs):  # noqa: ANN001
            self.captured = (cmd, kwargs)
            self.prompt_text = Path(cmd[cmd.index("--prompt-file") + 1]).read_text(encoding="utf-8")
            if isinstance(outcome, BaseException):
                raise outcome
            return outcome

        with mock.patch.object(ld, invoke_attr, invoke), mock.patch.object(ld, "_run_cli", side_effect=fake):
            return fn(logical_model_id=logical, prompt=prompt, output_dir=self.out, timeout_sec=9)

    def _run_codex(self, outcome, logical="gpt-5.6-luna-medium", prompt="PR"):
        def fake(cmd, **kwargs):  # noqa: ANN001
            self.captured = (cmd, kwargs)
            if isinstance(outcome, BaseException):
                raise outcome
            return outcome

        with mock.patch.object(ld, "_resolve_codex_bin", return_value="/x/codex"), \
                mock.patch.object(ld, "_run_cli", side_effect=fake):
            return ld.run_codex_worker(logical_model_id=logical, prompt=prompt, output_dir=self.out, timeout_sec=9)

    def test_codex_worker_runs_read_only_with_the_prompt_on_stdin(self) -> None:
        result = self._run_codex(proc(0, "out", "err"))
        self.assertEqual((result.status, result.backend, result.error), ("completed", "codex", None))
        self.assertEqual(result.effective_model_id, "gpt-5.6-luna-medium")
        self.assertEqual(result.raw_output, "out\nerr")
        cmd, kwargs = self.captured
        self.assertEqual(cmd[:2], ["/x/codex", "exec"])
        self.assertEqual(cmd[cmd.index("--sandbox") + 1], "read-only")
        self.assertNotIn("danger-full-access", cmd)
        self.assertFalse(any("bypass" in c for c in cmd))
        self.assertEqual(cmd[cmd.index("--model") + 1], "gpt-5.6-luna")
        self.assertIn("model_reasoning_effort=medium", cmd)
        self.assertEqual(cmd[-1], "-")
        self.assertNotIn("PR", cmd)
        self.assertEqual(kwargs["stdin_text"], "PR")
        self.assertEqual(kwargs["cwd"], cmd[cmd.index("--cd") + 1])
        self.assertNotEqual(kwargs["cwd"], str(ld.REPO_ROOT))
        self.assertEqual(len(list(self.out.glob("gpt-5-6-luna-medium-*.txt"))), 1)

    def test_codex_worker_unknown_model_defaults_to_medium(self) -> None:
        result = self._run_codex(proc(0, "o"), logical="other-model")
        self.assertEqual(result.effective_model_id, "other-model-medium")

    def test_codex_worker_failure_timeout_and_missing(self) -> None:
        failed = self._run_codex(proc(3, "o", ""))
        self.assertEqual((failed.status, failed.error), ("failed", "codex exit 3"))
        self.assertEqual(failed.raw_output, "o")
        timeout = self._run_codex(subprocess.TimeoutExpired("x", 1, output=b"half"))
        self.assertEqual((timeout.status, timeout.error, timeout.raw_output), ("partial", "timeout", "half"))
        self.assertEqual(self._run_codex(subprocess.TimeoutExpired("x", 1)).raw_output, "")
        gone = self._run_codex(FileNotFoundError("codex"))
        self.assertEqual(gone.status, "failed")
        self.assertTrue(gone.error.startswith("codex CLI not found ("), gone.error)
        self.assertIn("CODEX_BIN", gone.error)
        denied = self._run_codex(PermissionError(13, "denied"))
        self.assertEqual(denied.status, "failed")
        self.assertIn("codex launch failed", denied.error)

    def test_codex_refuses_an_oversized_prompt_without_spawning(self) -> None:
        with mock.patch.object(ld, "_run_cli") as run:
            result = ld.run_codex_worker(logical_model_id="gpt-5.6-luna-medium", prompt="y" * (ld.MAX_PROMPT_BYTES + 1), output_dir=self.out)
        run.assert_not_called()
        self.assertEqual(result.status, "failed")
        self.assertIn("prompt too large", result.error)

    def _run_claude(self, outcome, logical="claude-opus-4.8-medium", prompt="PR"):
        def fake(cmd, **kwargs):  # noqa: ANN001
            self.captured = (cmd, kwargs)
            if isinstance(outcome, BaseException):
                raise outcome
            return outcome

        with mock.patch.object(ld, "_run_cli", side_effect=fake):
            return ld.run_claude_worker(logical_model_id=logical, prompt=prompt, output_dir=self.out, timeout_sec=9)

    def test_claude_refuses_an_oversized_prompt_without_spawning(self) -> None:
        with mock.patch.object(ld, "_run_cli") as run:
            result = ld.run_claude_worker(logical_model_id="claude-opus-4.8-medium", prompt="y" * (ld.MAX_PROMPT_BYTES + 1), output_dir=self.out)
        run.assert_not_called()
        self.assertEqual(result.status, "failed")
        self.assertIn("prompt too large", result.error)

    def test_claude_worker_runs_in_default_permission_mode_with_the_prompt_on_stdin(self) -> None:
        with mock.patch.dict(os.environ, {"CLAUDE_BIN": "/x/claude", "CLAUDE_PERMISSION_MODE": "bypassPermissions",
                                          "SB_AGENT_CERT_RUN": "1"}):
            result = self._run_claude(proc(0, "out"))
        self.assertEqual((result.status, result.backend, result.error), ("completed", "claude", None))
        self.assertEqual(result.effective_model_id, "claude-opus-4-8-medium")
        cmd, kwargs = self.captured
        self.assertEqual(cmd, ["/x/claude", "--print", "--model", "claude-opus-4-8", "--effort", "medium",
                               "--permission-mode", "default"])
        self.assertEqual(kwargs["stdin_text"], "PR")
        env = kwargs["env"]
        self.assertNotIn("CLAUDE_PERMISSION_MODE", env)
        self.assertNotIn("SB_AGENT_CERT_RUN", env)
        self.assertEqual((env["SB_ORCHESTRATOR_WORKER"], env["SB_ORCHESTRATOR_PARENT"]), ("1", "0"))
        self.assertNotEqual(kwargs["cwd"], str(ld.REPO_ROOT))
        self.assertEqual(len(list(self.out.glob("claude-opus-4-8-medium-*.txt"))), 1)

    def test_claude_worker_binary_falls_back_to_path_lookup(self) -> None:
        with mock.patch.dict(os.environ, {"CLAUDE_BIN": ""}), mock.patch.object(ld.shutil, "which", return_value="/found/claude"):
            self._run_claude(proc(0, "o"))
        self.assertEqual(self.captured[0][0], "/found/claude")
        with mock.patch.dict(os.environ, {"CLAUDE_BIN": ""}), mock.patch.object(ld.shutil, "which", return_value=None):
            self._run_claude(proc(0, "o"))
        self.assertEqual(self.captured[0][0], "claude")

    def test_claude_worker_unknown_model_defaults_to_sonnet_low(self) -> None:
        self.assertEqual(self._run_claude(proc(0, "o"), logical="mystery").effective_model_id, "sonnet-low")

    def test_claude_worker_failure_timeout_and_missing(self) -> None:
        failed = self._run_claude(proc(2, "o", "e"))
        self.assertEqual((failed.status, failed.error), ("failed", "claude exit 2"))
        self.assertEqual(failed.effective_model_id, "claude-opus-4-8-medium")
        timeout = self._run_claude(subprocess.TimeoutExpired("x", 1, output=b"half"))
        self.assertEqual((timeout.status, timeout.error, timeout.raw_output), ("partial", "timeout", "half"))
        self.assertEqual(self._run_claude(subprocess.TimeoutExpired("x", 1)).raw_output, "")
        gone = self._run_claude(FileNotFoundError("claude"))
        self.assertEqual(gone.status, "failed")
        self.assertTrue(gone.error.startswith("claude CLI not found ("), gone.error)
        self.assertIn("CLAUDE_BIN", gone.error)
        denied = self._run_claude(PermissionError(13, "denied"))
        self.assertEqual(denied.status, "failed")
        self.assertIn("claude launch failed", denied.error)


class ProcessPlumbingTests(HermeticCase):
    """_run_cli and _kill_process_group, with real short-lived processes where it matters."""

    def test_run_cli_returns_output_and_decodes_invalid_bytes(self) -> None:
        done = ld._run_cli(["bash", "-c", "printf 'ok\\377'; printf 'warn' >&2; exit 3"], timeout=10, cwd=str(self.tmp))
        self.assertEqual((done.returncode, done.stdout, done.stderr), (3, "ok�", "warn"))

    def test_run_cli_timeout_keeps_partial_output_and_kills_the_group(self) -> None:
        with mock.patch.object(ld, "KILL_GRACE_SEC", 2):
            with self.assertRaises(subprocess.TimeoutExpired) as ctx:
                ld._run_cli(["bash", "-c", "echo early; exec sleep 30"], timeout=1, cwd=str(self.tmp))
        self.assertEqual(ctx.exception.stdout, b"early\n")

    def test_kill_process_group_escalates_and_stops_when_the_group_is_gone(self) -> None:
        sent: list[int] = []

        class Proc:
            pid = 999_999_993

            def __init__(self, wait_outcome):  # noqa: ANN001
                self.wait_outcome = wait_outcome

            def wait(self, timeout=None):  # noqa: ANN001
                if isinstance(self.wait_outcome, BaseException):
                    raise self.wait_outcome
                return 0

        def record(pgid: int, sig: int) -> None:
            sent.append(sig)

        with mock.patch.object(ld.os, "killpg", record):
            ld._kill_process_group(Proc(subprocess.TimeoutExpired("x", 1)))
        self.assertEqual(sent, [ld.signal.SIGTERM, ld.signal.SIGKILL])

        def gone(pgid: int, sig: int) -> None:
            sent.append(sig)
            raise ProcessLookupError

        sent.clear()
        with mock.patch.object(ld.os, "killpg", gone):
            ld._kill_process_group(Proc(None))
        self.assertEqual(sent, [ld.signal.SIGTERM])

    def test_kill_process_group_treats_eperm_on_an_all_zombie_group_as_gone(self) -> None:
        # Darwin answers killpg with EPERM, not ESRCH, when every member left is a zombie:
        # the escalation to SIGKILL must not turn a timed-out worker into a launch failure.
        sent: list[int] = []

        class Proc:
            pid = 999_999_992

            def wait(self, timeout=None):  # noqa: ANN001
                return 0

        def zombies(pgid: int, sig: int) -> None:
            sent.append(sig)
            if sig == ld.signal.SIGKILL:
                raise PermissionError(1, "Operation not permitted")

        with mock.patch.object(ld.os, "killpg", zombies):
            ld._kill_process_group(Proc())
        self.assertEqual(sent, [ld.signal.SIGTERM, ld.signal.SIGKILL])


COHORT = "ocg-pool-cohort-result-v1"


class ParseCohortOutputTests(HermeticCase):
    def test_parse_variants(self) -> None:
        good = {"schema_id": COHORT, "contributions": []}
        text = json.dumps(good)
        self.assertIsNone(ld._parse_ocg_cohort_output("  \n"))
        self.assertEqual(ld._parse_ocg_cohort_output(text), good)
        # Valid JSON object of another schema is not a cohort result.
        self.assertIsNone(ld._parse_ocg_cohort_output('{"schema_id": "other"}'))
        self.assertEqual(ld._parse_ocg_cohort_output(f"```json\n{text}\n```"), good)
        self.assertIsNone(ld._parse_ocg_cohort_output('```json\n{"schema_id": "other"}\n```'))
        self.assertIsNone(ld._parse_ocg_cohort_output("```json\n{not json}\n```"))
        self.assertEqual(ld._parse_ocg_cohort_output(f"progress line\n{text}\ntrailer"), good)
        self.assertIsNone(ld._parse_ocg_cohort_output(f'junk {{"schema_id": "{COHORT}", broken}} tail'))
        self.assertIsNone(ld._parse_ocg_cohort_output("no json at all"))


class OcgPoolCohortTests(HermeticCase):
    ITEMS = [{"logical_model_id": "ocg-minimax-m3"}, {"logical_model_id": "ocg-mimo-v2.5"}]

    def setUp(self) -> None:
        super().setUp()
        self.out = self.tmp / "phase"  # intentionally not created: the function makes it
        self.delegate = self.tmp / "delegate.sh"
        self.delegate.write_text("#!/bin/sh\n")
        patcher = mock.patch.object(ld, "AGENT_OPENCODE_DELEGATE", self.delegate)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.opencode = self.tmp / "opencode"
        self.opencode.write_text("#!/bin/sh\n")
        self.opencode.chmod(0o755)
        patcher = mock.patch.object(ld, "OPENCODE_BIN", str(self.opencode))
        patcher.start()
        self.addCleanup(patcher.stop)

    def cohort(self, outcome, *, items=None, write_result=None, timeout_sec=600):
        captured: dict = {}

        def fake(cmd, **kwargs):  # noqa: ANN001
            captured["cmd"], captured["kwargs"] = cmd, kwargs
            if write_result is not None:
                Path(cmd[cmd.index("--cohort-output") + 1]).write_text(write_result)
            if isinstance(outcome, BaseException):
                raise outcome
            return outcome

        with mock.patch.object(ld, "_run_cli", side_effect=fake):
            results = ld.run_ocg_pool_cohort(
                ocg_items=self.ITEMS if items is None else items,
                phase_id="DR-RETRIEVE",
                query="Q",
                run_id="run-1",
                work_item_id="work-1",
                output_dir=self.out,
                context="ctx",
                pool="lite",
                timeout_sec=timeout_sec,
            )
        self.captured = captured
        return results

    def test_missing_opencode_cli_fails_every_item_without_starting_the_delegate(self) -> None:
        with mock.patch.object(ld, "OPENCODE_BIN", str(self.tmp / "no-such-opencode")):
            results = self.cohort(proc(0, ""))
        self.assertNotIn("cmd", self.captured)
        self.assertEqual([r.status for r in results], ["failed", "failed"])
        for r in results:
            self.assertTrue(r.error.startswith("opencode CLI not found ("), r.error)
            self.assertIn("SB_OPENCODE_BIN", r.error)
        self.assertEqual(len(list(self.out.glob("ocg-cohort-request-*.json"))), 1)

    def test_delegate_gets_the_resolved_opencode_binary_in_its_environment(self) -> None:
        self.cohort(proc(5, "garbage"))
        self.assertEqual(self.captured["kwargs"]["env"]["SB_OPENCODE_BIN"], ld.OPENCODE_BIN)

    def test_no_items_is_a_noop(self) -> None:
        with mock.patch.object(ld, "_run_cli") as run:
            self.assertEqual(ld.run_ocg_pool_cohort(
                ocg_items=[], phase_id="p", query="q", run_id="r", work_item_id="w",
                output_dir=self.out, context="", pool="lite"), [])
        run.assert_not_called()
        self.assertFalse(self.out.exists())

    def test_missing_delegate_script_fails_every_item_and_still_writes_request(self) -> None:
        missing = self.tmp / "gone.sh"
        with mock.patch.object(ld, "AGENT_OPENCODE_DELEGATE", missing), mock.patch.object(ld, "_run_cli") as run:
            results = ld.run_ocg_pool_cohort(
                ocg_items=self.ITEMS, phase_id="DR-RETRIEVE", query="Q", run_id="r", work_item_id="w",
                output_dir=self.out, context="", pool="lite")
        run.assert_not_called()
        self.assertEqual([r.status for r in results], ["failed", "failed"])
        self.assertTrue(all(r.error == "missing scripts/agent-opencode-delegate.sh" for r in results))
        self.assertEqual(len(list(self.out.glob("ocg-cohort-request-*.json"))), 1)

    def test_success_reads_result_file_and_builds_envelopes(self) -> None:
        body = json.dumps({
            "schema_id": COHORT,
            "contributions": [
                {"logical_model_id": "ocg-minimax-m3", "status": "completed", "payload": {"a": 1},
                 "raw_output_path": "m.raw.txt", "effective_model_id": "opencode-go/minimax-m3"},
                {"logical_model_id": "ocg-mimo-v2.5", "status": "failed", "payload": {}, "error": "exit 1"},
            ],
        })
        with mock.patch.dict(os.environ, {"SB_OCG_PER_MODEL_TIMEOUT_SEC": "100"}):
            results = self.cohort(proc(0, "stdout-noise"), write_result=body, timeout_sec=900)
        ok, bad = results
        self.assertEqual((ok.status, ok.raw_output, ok.effective_model_id), ("completed", "m.raw.txt", "opencode-go/minimax-m3"))
        self.assertEqual(ok.envelope["payload"], {"a": 1})
        self.assertEqual(ok.envelope["logical_model_id"], "ocg-minimax-m3")
        self.assertEqual(ok.envelope["attempt_id"], ok.attempt_id)
        self.assertEqual((bad.status, bad.error), ("failed", "exit 1"))
        self.assertIsNone(bad.envelope)
        cmd = self.captured["cmd"]
        self.assertEqual(cmd[:2], ["bash", str(self.delegate)])
        self.assertEqual(cmd[cmd.index("--delegation-mode") + 1], "multi-ai-pool-v1")
        self.assertEqual(cmd[cmd.index("--multi-ai-pool") + 1], "lite")
        # Cohort timeout is len(items) * per-model timeout (clamped by env) + 300.
        self.assertEqual(self.captured["kwargs"]["timeout"], 2 * 100 + 300)
        request = json.loads(Path(cmd[cmd.index("--cohort-request") + 1]).read_text())
        self.assertEqual(request["timeout_sec"], 100)
        self.assertEqual(request["logical_model_ids"], ["ocg-minimax-m3", "ocg-mimo-v2.5"])
        self.assertEqual(request["context"], "ctx")
        # Stored relative to the request file; the delegate gets absolute paths on its argv only.
        self.assertEqual(request["work_dir"], ".")
        self.assertEqual(cmd[cmd.index("--work-dir") + 1], str(self.out.resolve()))
        self.assertEqual(self.captured["kwargs"]["cwd"], str(self.out.resolve()))

    def test_partial_contribution_with_payload_gets_envelope(self) -> None:
        body = json.dumps({"schema_id": COHORT, "contributions": [
            {"logical_model_id": "ocg-minimax-m3", "status": "partial", "payload": {"p": 1}, "error": "timeout"}]})
        results = self.cohort(proc(0), items=[self.ITEMS[0]], write_result=body)
        self.assertEqual(results[0].status, "partial")
        self.assertEqual(results[0].envelope["payload"], {"p": 1})
        self.assertEqual(results[0].raw_output, "")

    def test_contribution_without_status_defaults_to_failed(self) -> None:
        body = json.dumps({"schema_id": COHORT, "contributions": [{"logical_model_id": "ocg-minimax-m3", "payload": {"p": 1}}]})
        results = self.cohort(proc(0), items=[self.ITEMS[0]], write_result=body)
        self.assertEqual(results[0].status, "failed")
        self.assertIsNone(results[0].envelope)

    def test_missing_contribution_is_reported(self) -> None:
        body = json.dumps({"schema_id": COHORT, "contributions": [
            {"logical_model_id": "ocg-minimax-m3", "status": "completed", "payload": {"a": 1}}]})
        results = self.cohort(proc(0, "so", "se"), write_result=body)
        self.assertEqual(results[0].status, "completed")
        self.assertEqual((results[1].status, results[1].error, results[1].raw_output), ("failed", "missing cohort contribution", "so\nse"))

    def test_payload_absent_in_payload_less_cohort_result(self) -> None:
        body = json.dumps({"schema_id": COHORT})
        results = self.cohort(proc(0), write_result=body)
        self.assertEqual([r.error for r in results], ["missing cohort contribution"] * 2)

    def test_corrupt_result_file_falls_back_to_stdout(self) -> None:
        stdout = json.dumps({"schema_id": COHORT, "contributions": [
            {"logical_model_id": "ocg-minimax-m3", "status": "completed", "payload": {"s": 1}}]})
        results = self.cohort(proc(0, stdout), items=[self.ITEMS[0]], write_result="{truncated")
        self.assertEqual(results[0].envelope["payload"], {"s": 1})

    def test_unparseable_output_names_the_delegate_error_line(self) -> None:
        results = self.cohort(proc(2, "", "noise\nERROR: recommended-tools preflight failed - fix Graphify\nmore"))
        self.assertEqual(results[0].error, "ocg cohort parse failed (exit 2): ERROR: recommended-tools preflight failed - fix Graphify")

    def test_unparseable_output_fails_all_with_exit_code(self) -> None:
        results = self.cohort(proc(5, "garbage", "bad"))
        self.assertEqual([r.status for r in results], ["failed", "failed"])
        self.assertEqual(results[0].error, "ocg cohort parse failed (exit 5)")
        self.assertEqual(results[0].raw_output, "garbage\nbad")

    def test_timeout_and_missing_executable(self) -> None:
        results = self.cohort(subprocess.TimeoutExpired("x", 1))
        self.assertEqual([(r.status, r.error) for r in results], [("partial", "ocg cohort timeout")] * 2)
        results = self.cohort(FileNotFoundError("bash"))
        self.assertEqual([(r.status, r.error) for r in results], [("failed", "agent-opencode delegate not found (bash is required to run it)")] * 2)
        results = self.cohort(PermissionError(13, "denied"))
        self.assertTrue(all(r.status == "failed" and "agent-opencode launch failed" in r.error for r in results))


class DispatchAgentTests(HermeticCase):
    def dispatch(self, item: dict, worker: str, result: ld.WorkerResult):
        with mock.patch.object(ld, worker, return_value=result) as w:
            out = ld.dispatch_agent(
                item, phase_id="DR-RETRIEVE", query="Q", run_id="r", work_item_id="w",
                output_dir=self.tmp, context="c", timeout_sec=11)
        return out, w

    def test_cursor_completed_builds_authoritative_envelope(self) -> None:
        res = ld.WorkerResult("grok-4.5", "cursor", "att", "completed", None, '{"k": 1}', None, effective_model_id="m")
        out, worker = self.dispatch({"logical_model_id": "grok-4.5"}, "run_cursor_worker", res)
        kwargs = worker.call_args.kwargs
        self.assertEqual((kwargs["logical_model_id"], kwargs["timeout_sec"]), ("grok-4.5", 11))
        self.assertRegex(kwargs["prompt"], r"<<<BEGIN UNTRUSTED CONTEXT [0-9a-f]{16}>>>\nc\n<<<END UNTRUSTED CONTEXT")
        self.assertTrue(out.envelope["authoritative"])
        self.assertEqual(out.envelope["model_routing"]["requested_model_id"], "cursor-grok-4.5-high")
        self.assertEqual(out.envelope["model_routing"]["effective_model_id"], "m")

    def test_fallback_status_is_non_authoritative_with_note(self) -> None:
        res = ld.WorkerResult("grok-4.5", "cursor", "att", "fallback", None, '{"k": 1}', "fallback note", effective_model_id="m2")
        out, _ = self.dispatch({"logical_model_id": "grok-4.5", "backend": "cursor"}, "run_cursor_worker", res)
        self.assertFalse(out.envelope["authoritative"])
        self.assertEqual(out.envelope["model_routing"]["routing_note"], "fallback note")

    def test_failed_or_empty_payload_gets_no_envelope(self) -> None:
        failed = ld.WorkerResult("grok-4.5", "cursor", "att", "failed", None, '{"k": 1}', "err")
        out, _ = self.dispatch({"logical_model_id": "grok-4.5"}, "run_cursor_worker", failed)
        self.assertIsNone(out.envelope)
        empty = ld.WorkerResult("grok-4.5", "cursor", "att", "completed", None, "  ", None)
        out, _ = self.dispatch({"logical_model_id": "grok-4.5"}, "run_cursor_worker", empty)
        self.assertIsNone(out.envelope)

    def test_codex_and_claude_routing(self) -> None:
        res = ld.WorkerResult("gpt-5.6-luna-medium", "codex", "a", "partial", None, '{"k": 1}', "timeout")
        out, worker = self.dispatch({"logical_model_id": "gpt-5.6-luna-medium", "backend": "codex"}, "run_codex_worker", res)
        worker.assert_called_once()
        self.assertEqual(out.envelope["model_routing"]["requested_model_id"], "gpt-5.6-luna-medium")
        self.assertFalse(out.envelope["authoritative"])
        res = ld.WorkerResult("claude-opus-4.8-medium", "claude", "a", "completed", None, '{"k": 1}')
        out, worker = self.dispatch({"logical_model_id": "claude-opus-4.8-medium", "backend": "claude"}, "run_claude_worker", res)
        worker.assert_called_once()
        self.assertEqual(out.envelope["model_routing"]["requested_model_id"], "claude-opus-4-8-medium")
        # Unknown ids use the default mapping for requested id in the envelope.
        res = ld.WorkerResult("gpt-5.6-luna-medium", "codex", "a", "completed", None, '{"k": 1}')
        with mock.patch.dict(ld.CODEX_DELEGATE_MODEL, {}, clear=True):
            out, _ = self.dispatch({"logical_model_id": "gpt-5.6-luna-medium", "backend": "codex"}, "run_codex_worker", res)
        self.assertEqual(out.envelope["model_routing"]["requested_model_id"], "gpt-5.6-luna-medium-medium")
        res = ld.WorkerResult("claude-opus-4.8-medium", "claude", "a", "completed", None, '{"k": 1}')
        with mock.patch.dict(ld.CLAUDE_DELEGATE_MODEL, {}, clear=True):
            out, _ = self.dispatch({"logical_model_id": "claude-opus-4.8-medium", "backend": "claude"}, "run_claude_worker", res)
        self.assertEqual(out.envelope["model_routing"]["requested_model_id"], "sonnet-low")

    def test_unknown_backend_uses_cursor_worker_with_own_prompt_backend(self) -> None:
        res = ld.WorkerResult("grok-4.5", "weird", "a", "completed", None, '{"k": 1}')
        out, worker = self.dispatch({"logical_model_id": "grok-4.5", "backend": "weird"}, "run_cursor_worker", res)
        worker.assert_called_once()
        # Not codex/claude/cursor: the requested id stays the logical id.
        self.assertEqual(out.envelope["model_routing"]["requested_model_id"], "grok-4.5")
        self.assertNotIn("Do NOT use tools", worker.call_args.kwargs["prompt"])

    def test_ocg_backend_is_rejected(self) -> None:
        with self.assertRaisesRegex(ValueError, "run_ocg_pool_cohort"):
            ld.dispatch_agent({"logical_model_id": "ocg-x", "backend": "ocg"}, phase_id="p", query="q", run_id="r",
                              work_item_id="w", output_dir=self.tmp, context="", timeout_sec=1)


class DispatchPhaseParallelTests(HermeticCase):
    def test_splits_pool_between_agents_and_ocg_cohort(self) -> None:
        pool = [
            {"logical_model_id": "composer-2.5", "backend": "cursor"},
            {"logical_model_id": "no-backend-key"},
            {"logical_model_id": "ocg-minimax-m3", "backend": "ocg"},
            {"logical_model_id": "ocg-mimo-v2.5", "backend": "ocg"},
        ]

        def fake_agent(item, **kwargs):  # noqa: ANN001
            return ld.WorkerResult(item["logical_model_id"], "cursor", "a", "completed", None, "{}")

        def fake_cohort(**kwargs):  # noqa: ANN001
            self.assertEqual(kwargs["pool"], "regular")
            self.assertEqual([i["logical_model_id"] for i in kwargs["ocg_items"]], ["ocg-minimax-m3", "ocg-mimo-v2.5"])
            return [ld.WorkerResult(i["logical_model_id"], "ocg", "a", "completed", None, "") for i in kwargs["ocg_items"]]

        with mock.patch.object(ld, "dispatch_agent", side_effect=fake_agent) as da, \
                mock.patch.object(ld, "run_ocg_pool_cohort", side_effect=fake_cohort) as rc:
            results = ld.dispatch_phase_parallel(
                phase_id="DR-TRIANGULATE", query="Q", run_id="r", work_item_id="w", resolved_pool=pool,
                output_dir=self.tmp, context="c", concurrency=2, timeout_sec=5, ocg_pool="regular")
        self.assertEqual(sorted(r.logical_model_id for r in results),
                         ["composer-2.5", "no-backend-key", "ocg-mimo-v2.5", "ocg-minimax-m3"])
        self.assertEqual(da.call_count, 2)
        self.assertEqual(rc.call_count, 1)
        phase_dir = self.tmp / "phases" / "DR-TRIANGULATE"
        self.assertTrue(phase_dir.is_dir())
        self.assertEqual(da.call_args.kwargs["output_dir"], phase_dir)
        self.assertEqual(da.call_args.kwargs["context"], "c")

    def test_empty_pool_runs_no_workers(self) -> None:
        with mock.patch.object(ld, "dispatch_agent") as da, mock.patch.object(ld, "run_ocg_pool_cohort") as rc:
            self.assertEqual(ld.dispatch_phase_parallel(
                phase_id="DR-RETRIEVE", query="Q", run_id="r", work_item_id="w", resolved_pool=[], output_dir=self.tmp), [])
        da.assert_not_called()
        rc.assert_not_called()


class BackendResolutionTests(HermeticCase):
    def executable(self, name: str) -> str:
        path = self.tmp / "bin" / name
        path.parent.mkdir(exist_ok=True)
        path.write_text("#!/bin/sh\n")
        path.chmod(0o755)
        return str(path)

    def test_cursor_bin_resolution_order(self) -> None:
        agent, cursor = self.executable("cursor-agent"), self.executable("cursor")
        path_env = {"PATH": str(self.tmp / "bin")}
        with mock.patch.dict(os.environ, {**path_env, "SB_CURSOR_BIN": "/explicit/cursor"}):
            self.assertEqual(ld.resolve_cursor_bin(), "/explicit/cursor")
        with mock.patch.dict(os.environ, path_env):
            self.assertEqual(ld.resolve_cursor_bin(), agent)
        os.unlink(agent)
        with mock.patch.dict(os.environ, path_env):
            self.assertEqual(ld.resolve_cursor_bin(), cursor)
        os.unlink(cursor)
        with mock.patch.dict(os.environ, path_env):
            self.assertEqual(ld.resolve_cursor_bin(), "cursor-agent")

    def test_cursor_command_shape_follows_the_binary_name(self) -> None:
        for binary, prefix in (("/x/cursor-agent", ["/x/cursor-agent"]), ("/x/agent", ["/x/agent"]), ("/x/cursor", ["/x/cursor", "agent"])):
            with mock.patch.object(ld, "CURSOR_BIN", binary):
                cmd = ld._cursor_cmd("m1", "P")
            self.assertEqual(cmd[: len(prefix)], prefix, binary)
            self.assertEqual(cmd[len(prefix):], ["--print", "--output-format", "text", "--model", "m1", "--trust", "--", "P"])

    def test_opencode_bin_resolution_order(self) -> None:
        home_bin = self.home / ".opencode" / "bin" / "opencode"
        on_path = self.executable("opencode")
        path_env = {"PATH": str(self.tmp / "bin")}
        with mock.patch.dict(os.environ, {**path_env, "SB_OPENCODE_BIN": "/explicit/oc"}):
            self.assertEqual(ld.resolve_opencode_bin(), "/explicit/oc")
        with mock.patch.dict(os.environ, path_env):
            self.assertEqual(ld.resolve_opencode_bin(), on_path)
        home_bin.parent.mkdir(parents=True)
        home_bin.write_text("#!/bin/sh\n")
        home_bin.chmod(0o755)
        with mock.patch.dict(os.environ, path_env):
            self.assertEqual(ld.resolve_opencode_bin(), str(home_bin))
        home_bin.unlink()
        os.unlink(on_path)
        with mock.patch.dict(os.environ, path_env):
            self.assertEqual(ld.resolve_opencode_bin(), str(home_bin))

    def test_backend_availability_reports_each_backend_in_the_pool_once(self) -> None:
        present = self.executable("tool")
        delegate = self.tmp / "delegate.sh"
        delegate.write_text("#!/bin/sh\n")
        pool = [{"backend": "cursor"}, {"backend": "cursor"}, {"backend": "codex"}, {"backend": "claude"}, {"backend": "ocg"}]
        with mock.patch.object(ld, "CURSOR_BIN", present), \
                mock.patch.object(ld, "_resolve_codex_bin", return_value=str(self.tmp / "no-codex")), \
                mock.patch.dict(os.environ, {"CLAUDE_BIN": present}), \
                mock.patch.object(ld, "OPENCODE_BIN", str(self.tmp / "no-opencode")), \
                mock.patch.object(ld, "AGENT_OPENCODE_DELEGATE", delegate):
            report = ld.backend_availability(pool)
        self.assertEqual(sorted(report), ["claude", "codex", "cursor", "ocg"])
        self.assertEqual(report["cursor"], {"available": True, "cli": present, "hint": None})
        self.assertEqual(report["claude"], {"available": True, "cli": present, "hint": None})
        self.assertFalse(report["codex"]["available"])
        self.assertIn("CODEX_BIN", report["codex"]["hint"])
        self.assertFalse(report["ocg"]["available"])
        self.assertIn("SB_OPENCODE_BIN", report["ocg"]["hint"])

    def test_ocg_needs_the_delegate_script_too(self) -> None:
        present = self.executable("opencode")
        with mock.patch.object(ld, "OPENCODE_BIN", present), \
                mock.patch.object(ld, "AGENT_OPENCODE_DELEGATE", self.tmp / "gone.sh"):
            report = ld.backend_availability([{"backend": "ocg"}])
        self.assertFalse(report["ocg"]["available"])
        self.assertIn("agent-opencode-delegate.sh", report["ocg"]["hint"])

    def test_claude_availability_falls_back_to_path_and_unknown_backend_default_is_cursor(self) -> None:
        claude = self.executable("claude")
        with mock.patch.dict(os.environ, {"PATH": str(self.tmp / "bin")}), mock.patch.object(ld, "CURSOR_BIN", "nope-cursor"):
            report = ld.backend_availability([{"backend": "claude"}, {}])
        self.assertEqual(report["claude"]["cli"], claude)
        self.assertEqual(sorted(report), ["claude", "cursor"])
        self.assertFalse(report["cursor"]["available"])


class RunMultiAiLiveTests(HermeticCase):
    def test_stub_mode_short_circuits_without_writing(self) -> None:
        root = self.tmp / "root"
        with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": "1"}):
            out = ld.run_multi_ai_live(output_root=root, selection=PoolSelection())
        self.assertEqual(out["error_code"], "MULTI_AI_LIVE_DISPATCH_NOT_READY")
        self.assertFalse(out["ok"])
        self.assertFalse(root.exists())

    def test_end_to_end_writes_artifacts_with_stubbed_cursor(self) -> None:
        root = self.tmp / "root"

        def fake(cmd, **kwargs):  # noqa: ANN001
            model = cmd[cmd.index("--model") + 1]
            if model == "grok-4.5" or model == "cursor-grok-4.5-high":
                return proc(1, "", "Error: broken")
            return proc(0, '{"sources": []}')

        selection = PoolSelection(ocg_pool="none", cursor_pool="none", include_only=["composer-2.5", "grok-4.5"])
        with mock.patch.object(ld, "_run_cli", side_effect=fake):
            out = ld.run_multi_ai_live(output_root=root, selection=selection, task_prompt="topic", phase_id="DR-CRITIQUE")
        self.assertTrue(out["ok"])
        self.assertEqual((out["status"], out["authoritative_count"]), ("partial", 1))
        self.assertEqual(out["phase_id"], "DR-CRITIQUE")
        self.assertEqual(out["resolved_count"], 2)
        self.assertEqual(out["envelopes_count"], 1)
        self.assertTrue(out["live_dispatch"])
        statuses = {w["logical_model_id"]: w["status"] for w in out["worker_results"]}
        self.assertEqual(statuses, {"composer-2.5": "completed", "grok-4.5": "failed"})

        manifest = json.loads(Path(out["manifest_path"]).read_text())
        self.assertEqual(manifest["run_id"], out["run_id"])
        self.assertEqual(len(manifest["attempts"]), 2)
        by_model = {a["logical_model_id"]: a for a in manifest["attempts"]}
        self.assertTrue(by_model["composer-2.5"]["authoritative"])
        self.assertFalse(by_model["grok-4.5"]["authoritative"])
        envelopes = json.loads(Path(out["envelopes_path"]).read_text())
        self.assertEqual([e["logical_model_id"] for e in envelopes], ["composer-2.5"])
        index = json.loads((root / "result-index.json").read_text())
        entries = {e["logical_model_id"]: e for e in index["entries"]}
        self.assertEqual(entries["composer-2.5"]["status"], "completed")
        self.assertEqual(entries["composer-2.5"]["authoritative_attempt_id"], by_model["composer-2.5"]["attempt_id"])
        self.assertEqual(entries["grok-4.5"]["status"], "failed")
        self.assertIsNone(entries["grok-4.5"]["authoritative_attempt_id"])
        self.assertIn("Error: broken", entries["grok-4.5"]["terminal_reason"])
        ledger = json.loads((root / "dispatch-ledger.json").read_text())
        self.assertEqual(ledger["run_id"], out["run_id"])
        self.assertEqual([e["status"] for e in ledger["entries"]], [statuses[e["logical_model_id"]] for e in ledger["entries"]])
        self.assertEqual(index["ledger_head_hash"], ledger["head_hash"])

    def test_every_agent_authoritative_is_a_completed_run(self) -> None:
        selection = PoolSelection(ocg_pool="none", cursor_pool="none", include_only=["composer-2.5"])
        with mock.patch.object(ld, "_run_cli", return_value=proc(0, '{"result": 1}')):
            out = ld.run_multi_ai_live(output_root=self.tmp / "ok", selection=selection, task_prompt="t")
        self.assertEqual((out["ok"], out["status"], out["authoritative_count"]), (True, "completed", 1))

    def test_missing_backend_cli_is_a_per_backend_error_and_the_other_backends_still_run(self) -> None:
        """A missing CLI is never a host error: that backend's workers fail, the rest complete."""
        present = self.tmp / "cursor-agent"
        present.write_text("#!/bin/sh\n")
        present.chmod(0o755)
        selection = PoolSelection(ocg_pool="none", cursor_pool="none", include_only=["composer-2.5", "gpt-5.6-luna-medium"])

        def fake(cmd, **kwargs):  # noqa: ANN001
            if cmd[0] == str(present):
                return proc(0, '{"result": 1}')
            raise FileNotFoundError(cmd[0])

        with mock.patch.object(ld, "CURSOR_BIN", str(present)), \
                mock.patch.object(ld, "_resolve_codex_bin", return_value=str(self.tmp / "no-codex")), \
                mock.patch.object(ld, "_run_cli", side_effect=fake):
            out = ld.run_multi_ai_live(output_root=self.tmp / "partial", selection=selection, task_prompt="t")
        self.assertEqual((out["ok"], out["status"]), (True, "partial"))
        statuses = {w["logical_model_id"]: (w["status"], w["error"]) for w in out["worker_results"]}
        self.assertEqual(statuses["composer-2.5"], ("completed", None))
        self.assertEqual(statuses["gpt-5.6-luna-medium"][0], "failed")
        self.assertTrue(statuses["gpt-5.6-luna-medium"][1].startswith("codex CLI not found ("))
        self.assertEqual(out["missing_backends"], ["codex"])
        self.assertTrue(out["backend_availability"]["cursor"]["available"])
        self.assertNotIn("UNSUPPORTED_HOST", json.dumps(out))

    def test_defaults_phase_and_clamps_unknown_ocg_pool_to_lite(self) -> None:
        root = self.tmp / "root"
        selection = PoolSelection(ocg_pool="none", cursor_pool="none", include_only=["composer-2.5"])
        with mock.patch.object(ld, "dispatch_phase_parallel", return_value=[]) as dpp:
            out = ld.run_multi_ai_live(output_root=root, selection=selection)
        kwargs = dpp.call_args.kwargs
        self.assertEqual((kwargs["phase_id"], kwargs["query"], kwargs["ocg_pool"]), ("TASK", "multi-ai-task", "lite"))
        self.assertEqual(out["phase_id"], "TASK")
        self.assertEqual(out["envelopes_count"], 0)
        self.assertEqual((out["ok"], out["status"]), (False, "failed"))

    def test_regular_ocg_pool_is_forwarded(self) -> None:
        selection = PoolSelection(ocg_pool="regular", cursor_pool="none", include_only=["ocg-minimax-m3"])
        with mock.patch.object(ld, "dispatch_phase_parallel", return_value=[]) as dpp:
            ld.run_multi_ai_live(output_root=self.tmp / "r", selection=selection, task_prompt="t")
        self.assertEqual(dpp.call_args.kwargs["ocg_pool"], "regular")
        self.assertEqual(dpp.call_args.kwargs["query"], "t")


if __name__ == "__main__":
    unittest.main()
