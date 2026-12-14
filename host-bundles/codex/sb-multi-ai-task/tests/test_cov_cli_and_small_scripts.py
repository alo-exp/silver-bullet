"""Behavioral tests for multi_ai_cli, json_hash, capability_spike, cursor_host_adapter."""

from __future__ import annotations

import contextlib
import hashlib
import importlib
import io
import json
import os
import runpy
import subprocess
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

from cov_helpers import SCRIPTS, HermeticCase

import capability_spike
import cursor_host_adapter as cha
import json_hash
import live_dispatch
import multi_ai_cli


def run_main(fn, argv: list[str]) -> tuple[int, str, str]:
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = fn(argv)
    return rc, out.getvalue(), err.getvalue()


class JsonHashTests(HermeticCase):
    def test_canonical_json_is_sorted_and_compact(self) -> None:
        self.assertEqual(json_hash.canonical_json_bytes({"b": 1, "a": [1, 2]}), b'{"a":[1,2],"b":1}')
        self.assertEqual(json_hash.canonical_json_bytes("é"), '"\\u00e9"'.encode())

    def test_sha256_helpers_agree_with_hashlib(self) -> None:
        self.assertEqual(json_hash.sha256_bytes(b"abc"), hashlib.sha256(b"abc").hexdigest())
        path = self.tmp / "f.bin"
        path.write_bytes(b"file-bytes")
        self.assertEqual(json_hash.sha256_file(path), hashlib.sha256(b"file-bytes").hexdigest())
        self.assertEqual(json_hash.sha256_json({"b": 1, "a": 2}), json_hash.sha256_json({"a": 2, "b": 1}))
        self.assertEqual(json_hash.sha256_json([1]), hashlib.sha256(b"[1]").hexdigest())
        with self.assertRaises(FileNotFoundError):
            json_hash.sha256_file(self.tmp / "missing")


class MultiAiCliTests(HermeticCase):
    def test_parse_args_defaults(self) -> None:
        args = multi_ai_cli.parse_args([])
        self.assertEqual((args.cursor_pool, args.max_agents, args.timeout_sec), ("default", 11, 600))
        self.assertEqual(
            sorted(vars(args)),
            [
                "concurrency",
                "cursor_pool",
                "cursor_subscription",
                "dry_run",
                "exclude",
                "include_only",
                "max_agents",
                "output_root",
                "phase_id",
                "task_prompt",
                "timeout_sec",
            ],
        )
        self.assertEqual((args.cursor_subscription, args.include_only, args.exclude, args.dry_run), ("auto", [], [], False))
        parsed = multi_ai_cli.parse_args(["--include-only", "a", "--include-only", "b", "--exclude", "c", "--phase-id", "DR-CRITIQUE"])
        self.assertEqual((parsed.include_only, parsed.exclude, parsed.phase_id), (["a", "b"], ["c"], "DR-CRITIQUE"))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            multi_ai_cli.parse_args(["--phase-id", "NOPE"])
        self.assertEqual(multi_ai_cli.parse_args([]).concurrency, 6)

    def test_removed_pool_flag_is_rejected_like_any_unknown_flag(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()) as err, self.assertRaises(SystemExit) as ctx:
            multi_ai_cli.parse_args(["--retired-backend-pool", "lite"])
        self.assertEqual(ctx.exception.code, 2)
        self.assertIn("unrecognized arguments", err.getvalue())

    def test_dry_run_records_glm_skipped_when_unsubscribed(self) -> None:
        with mock.patch.dict(os.environ, {"SB_HOST": "claude"}):
            rc, out, _ = run_main(multi_ai_cli.main, ["--dry-run", "--cursor-subscription", "unsubscribed"])
        self.assertEqual(rc, 0)
        report = json.loads(out)
        self.assertNotIn("glm-5.2", [x["logical_model_id"] for x in report["resolved_pool"]])
        self.assertEqual([s["logical_model_id"] for s in report["skipped_models"]], ["glm-5.2"])
        self.assertIn("no available backend", report["skipped_models"][0]["reason"].lower())
        self.assertEqual(report["skipped_models"][0]["status"], "skipped")

    def test_numeric_limits_must_be_positive(self) -> None:
        for flag in ("--max-agents", "--concurrency", "--timeout-sec"):
            with contextlib.redirect_stderr(io.StringIO()) as err, self.assertRaises(SystemExit) as ctx:
                multi_ai_cli.parse_args([flag, "0"])
            self.assertEqual(ctx.exception.code, 2, flag)
            self.assertIn("must be a positive integer", err.getvalue())

    def test_live_dispatch_requires_output_root(self) -> None:
        rc, out, _ = run_main(multi_ai_cli.main, [])
        self.assertEqual(rc, 2)
        self.assertEqual(json.loads(out)["error_code"], "OUTPUT_ROOT_REQUIRED")

    @mock.patch.dict(os.environ, {"SB_HOST": "claude"})
    def test_dry_run_prints_report(self) -> None:
        rc, out, _ = run_main(multi_ai_cli.main, ["--dry-run", "--include-only", "composer-2.5"])
        self.assertEqual(rc, 0)
        report = json.loads(out)
        self.assertTrue(report["ok"] and report["dry_run"])
        self.assertEqual(report["resolved_count"], 1)

    @mock.patch.dict(os.environ, {"SB_HOST": "claude"})
    def test_dry_run_failure_exit_code(self) -> None:
        rc, out, _ = run_main(multi_ai_cli.main, ["--dry-run", "--max-agents", "1"])
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(out)["error_code"], "MAX_AGENTS_EXCEEDED")

    @mock.patch.dict(os.environ, {"SB_HOST": "claude"})
    def test_empty_pool_is_a_json_error_exit_2(self) -> None:
        # R5-1: an empty resolved set (nothing skipped) is a JSON error, exit 2, never ok:true.
        for argv in (
            ["--dry-run", "--cursor-pool", "none"],
            ["--dry-run", "--include-only", "composer-2.5", "--exclude", "composer-2.5"],
        ):
            rc, out, err = run_main(multi_ai_cli.main, argv)
            self.assertEqual(rc, 2, argv)
            payload = json.loads(out)
            self.assertEqual((payload["ok"], payload["error_code"]), (False, "EMPTY_POOL"), argv)
            self.assertIn("resolved agent set is empty", payload["message"], argv)
            self.assertEqual(err, "", argv)
        # An unknown model id is the same JSON shape, never a traceback.
        rc, out, err = run_main(multi_ai_cli.main, ["--dry-run", "--include-only", "no-such-model"])
        self.assertEqual(rc, 2)
        payload = json.loads(out)
        self.assertEqual((payload["ok"], payload["error_code"]), (False, "INVALID_POOL"))
        self.assertIn("no-such-model", payload["message"])
        self.assertEqual(err, "")
        # Live dispatch never starts (and writes nothing) for an empty pool.
        root = self.tmp / "empty-live"
        with mock.patch.object(multi_ai_cli, "run_multi_ai_live") as live:
            rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", str(root), "--cursor-pool", "none"])
        live.assert_not_called()
        self.assertEqual(rc, 2)
        self.assertEqual(json.loads(out)["error_code"], "EMPTY_POOL")
        self.assertFalse(root.exists())
        # An over-budget live pool reports MAX_AGENTS_EXCEEDED (exit 1) without dispatching.
        with mock.patch.object(multi_ai_cli, "run_multi_ai_live") as live:
            rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", str(self.tmp / "big-live"), "--max-agents", "1"])
        live.assert_not_called()
        self.assertEqual(rc, 1)
        self.assertEqual(json.loads(out)["error_code"], "MAX_AGENTS_EXCEEDED")
        self.assertFalse((self.tmp / "big-live").exists())

    def test_dry_run_plans_on_claude_and_codex_without_starting_or_writing_anything(self) -> None:
        for env, host in (({"CLAUDECODE": "1"}, "claude-code"), ({"CODEX_THREAD_ID": "t"}, "codex")):
            before = sorted(self.tmp.rglob("*"))
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(live_dispatch, "_run_cli", side_effect=AssertionError("a dry run must not start a worker")), \
                    mock.patch.object(subprocess, "Popen", side_effect=AssertionError("a dry run must not start a process")), \
                    mock.patch.object(multi_ai_cli, "run_multi_ai_live", side_effect=AssertionError("no live dispatch")):
                rc, out, _ = run_main(multi_ai_cli.main, ["--dry-run", "--output-root", str(self.tmp / "never-created")])
            self.assertEqual(rc, 0, out)
            report = json.loads(out)
            self.assertEqual((report["ok"], report["host"], report["dry_run"], report["resolved_count"]), (True, host, True, 6))
            self.assertEqual(sorted(report["backend_availability"]), ["claude", "codex", "cursor"])
            self.assertEqual(sorted(self.tmp.rglob("*")), before)
            self.assertFalse((self.tmp / "never-created").exists())

    def test_dry_run_reports_a_missing_backend_cli_without_failing_the_plan(self) -> None:
        with mock.patch.dict(os.environ, {"SB_HOST": "claude"}), mock.patch.object(live_dispatch, "CURSOR_BIN", "no-such-cursor"):
            rc, out, _ = run_main(multi_ai_cli.main, ["--dry-run", "--include-only", "composer-2.5"])
        report = json.loads(out)
        self.assertEqual(rc, 0)
        self.assertEqual(report["backend_availability"]["cursor"]["available"], False)
        self.assertIn("SB_CURSOR_BIN", report["backend_availability"]["cursor"]["hint"])

    def test_dry_run_fails_on_unsupported_hosts_like_live_dispatch(self) -> None:
        for env in ({"SB_HOST": "cursor"}, {"CURSOR_TRACE_ID": "t"}, {}):
            with mock.patch.dict(os.environ, env):
                rc, out, _ = run_main(multi_ai_cli.main, ["--dry-run"])
            self.assertEqual(rc, 2, env)
            payload = json.loads(out)
            self.assertEqual(payload["error_code"], "SB_MULTI_AI_UNSUPPORTED_HOST")
            self.assertIn("Claude Code or Codex", payload["message"])
            self.assertNotIn("dry_run", payload)
        with mock.patch.dict(os.environ, {"SB_HOST": "cursor"}):
            _, out, _ = run_main(multi_ai_cli.main, ["--dry-run"])
        self.assertIn("Cursor is no longer a supported host", json.loads(out)["message"])

    def test_unsupported_host_blocks_live_dispatch(self) -> None:
        with mock.patch.dict(os.environ, {"SB_HOST": "cursor"}), mock.patch.object(multi_ai_cli, "run_multi_ai_live") as live:
            rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", str(self.tmp / "o")])
        live.assert_not_called()
        self.assertEqual(rc, 2)
        payload = json.loads(out)
        self.assertEqual(payload["error_code"], "SB_MULTI_AI_UNSUPPORTED_HOST")
        self.assertFalse(payload["ok"])
        self.assertFalse((self.tmp / "o").exists())

    def test_output_root_in_a_protected_place_is_refused_before_anything_runs(self) -> None:
        protected = self.home / ".claude" / ".silver-bullet" / "run"
        for extra in (["--dry-run"], []):
            with mock.patch.dict(os.environ, {"SB_HOST": "claude"}), \
                    mock.patch.object(multi_ai_cli, "run_multi_ai_live") as live:
                rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", str(protected), *extra])
            live.assert_not_called()
            payload = json.loads(out)
            self.assertEqual((rc, payload["ok"], payload["error_code"]), (2, False, "OUTPUT_ROOT_NOT_ALLOWED"))
            self.assertIn("runtime state", payload["message"])
            self.assertFalse(protected.exists())
        # A dry run without an output root has nothing to refuse.
        with mock.patch.dict(os.environ, {"SB_HOST": "claude"}):
            rc, _, _ = run_main(multi_ai_cli.main, ["--dry-run"])
        self.assertEqual(rc, 0)

    def test_a_tilde_root_is_checked_and_written_as_the_same_expanded_path(self) -> None:
        cwd = self.subdir("cwd")
        old = os.getcwd()
        os.chdir(cwd)
        self.addCleanup(os.chdir, old)
        state = self.home / ".claude" / ".silver-bullet"
        state.mkdir(parents=True)
        (state / "agent-delegation-active.json").write_text(json.dumps(
            {"active": True, "host": "codex", "task_id": "T1", "ownership_scope": [str(self.home / "owned")]}))
        with mock.patch.dict(os.environ, {"SB_HOST": "claude"}), \
                mock.patch.object(multi_ai_cli, "run_multi_ai_live", return_value={"ok": True}) as live:
            rc, out, _ = run_main(multi_ai_cli.main, ["--output-root=~/elsewhere/run"])
            self.assertEqual(rc, 0, out)
            self.assertEqual(live.call_args.kwargs["output_root"], Path(os.path.realpath(self.home / "elsewhere" / "run")))
            self.assertFalse((cwd / "~").exists())
            rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", "~/owned/run"])
        self.assertEqual((rc, json.loads(out)["error_code"]), (2, "OUTPUT_ROOT_NOT_ALLOWED"))

    def test_live_dispatch_runs_on_claude_and_codex(self) -> None:
        for env in ({"CLAUDECODE": "1"}, {"CODEX_SANDBOX": "seatbelt"}):
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(multi_ai_cli, "run_multi_ai_live", return_value={"ok": True}) as live:
                rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", str(self.tmp / "o")])
            live.assert_called_once()
            self.assertEqual((rc, json.loads(out)), (0, {"ok": True}))

    def test_stub_mode_blocks_live_dispatch_on_supported_host(self) -> None:
        with mock.patch.dict(os.environ, {"SB_HOST": "codex", "SB_MULTI_AI_STUB": "1"}), \
                mock.patch.object(multi_ai_cli, "run_multi_ai_live") as live:
            rc, out, _ = run_main(multi_ai_cli.main, ["--output-root", str(self.tmp / "o")])
        live.assert_not_called()
        self.assertEqual(rc, 2)
        self.assertEqual(json.loads(out)["error_code"], "MULTI_AI_LIVE_DISPATCH_NOT_READY")

    def test_live_dispatch_forwards_arguments_and_maps_exit_code(self) -> None:
        argv = [
            "--output-root", str(self.tmp / "o"), "--task-prompt", "TP", "--phase-id", "DR-TRIANGULATE",
            "--cursor-pool", "none", "--include-only", "composer-2.5",
            "--exclude", "x", "--cursor-subscription", "subscribed", "--timeout-sec", "33",
            "--max-agents", "4", "--concurrency", "2",
        ]
        with mock.patch.dict(os.environ, {"SB_HOST": "claude"}):
            with mock.patch.object(multi_ai_cli, "run_multi_ai_live", return_value={"ok": True, "run_id": "r"}) as live:
                rc, out, _ = run_main(multi_ai_cli.main, argv)
            kwargs = live.call_args.kwargs
            self.assertEqual((rc, json.loads(out)), (0, {"ok": True, "run_id": "r"}))
            self.assertEqual(kwargs["output_root"], (self.tmp / "o").resolve())
            self.assertEqual((kwargs["budget"].max_agents, kwargs["budget"].concurrency), (4, 2))
            self.assertEqual((kwargs["task_prompt"], kwargs["phase_id"], kwargs["timeout_sec"]), ("TP", "DR-TRIANGULATE", 33))
            selection = kwargs["selection"]
            self.assertEqual(
                (selection.cursor_pool, selection.include_only, selection.exclude, selection.cursor_subscription),
                ("none", ["composer-2.5"], ["x"], "subscribed"),
            )
            with mock.patch.object(multi_ai_cli, "run_multi_ai_live", return_value={"ok": False}):
                rc, _, _ = run_main(multi_ai_cli.main, argv)
            self.assertEqual(rc, 1)

    @mock.patch.dict(os.environ, {"SB_HOST": "claude"})
    def test_script_entry_point_exit_status(self) -> None:
        with mock.patch.object(sys, "argv", ["multi_ai_cli.py", "--dry-run", "--include-only", "grok-4.5"]), \
                mock.patch.object(os, "execv") as execv:
            with contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(SystemExit) as ctx:
                runpy.run_path(str(SCRIPTS / "multi_ai_cli.py"), run_name="__main__")
        self.assertEqual(ctx.exception.code, 0)
        self.assertTrue(json.loads(out.getvalue())["ok"])
        # Started as a script outside isolated mode, it re-runs itself with -I before importing anything else.
        execv.assert_called_once_with(sys.executable, [sys.executable, "-I", "-B", str(SCRIPTS / "multi_ai_cli.py"), "--dry-run", "--include-only", "grok-4.5"])

    @mock.patch.dict(os.environ, {"SB_HOST": "claude"})
    def test_isolated_start_does_not_re_exec(self) -> None:
        with mock.patch.object(sys, "argv", ["multi_ai_cli.py", "--dry-run", "--include-only", "grok-4.5"]), \
                mock.patch.object(sys, "flags", types.SimpleNamespace(isolated=1)), mock.patch.object(os, "execv") as execv:
            with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit):
                runpy.run_path(str(SCRIPTS / "multi_ai_cli.py"), run_name="__main__")
        execv.assert_not_called()

    def test_a_cli_start_never_writes_bytecode_into_the_plugin_directory(self) -> None:
        """-I ignores PYTHONDONTWRITEBYTECODE, so the re-exec carries -B: no __pycache__ appears, whatever the environment says."""
        import shutil

        skills = SCRIPTS.parents[1]
        copy = self.tmp / "plugin" / "skills"
        for name in ("silver-multi-ai-task", "silver-deep-research-multi-ai"):
            shutil.copytree(skills / name, copy / name, ignore=shutil.ignore_patterns("tests", "__pycache__", "fixtures"))
        clis = [(copy / "silver-multi-ai-task/scripts/multi_ai_cli.py", ["--dry-run", "--include-only", "composer-2.5"]),
                (copy / "silver-deep-research-multi-ai/scripts/dr_multi_ai_cli.py", ["probe", "--dry-run"])]
        for flag in ("1", None):
            env = {k: v for k, v in os.environ.items() if not k.startswith(("PYTHON", "COVERAGE", "CLAUDE", "CODEX", "CURSOR", "SB_"))}
            env.update({"SB_HOST": "claude", "HOME": str(self.home)})
            if flag:
                env["PYTHONDONTWRITEBYTECODE"] = flag
            for cli, args in clis:
                proc = subprocess.run([sys.executable, str(cli), *args], capture_output=True, text=True, env=env, cwd=str(self.tmp), check=False)
                self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(sorted(str(p) for p in copy.rglob("__pycache__")), [])

    def test_hostile_python_environment_never_gets_to_run_for_a_real_start(self) -> None:
        """PYTHONPATH/PYTHONSTARTUP are not visible to the hooks: the CLI re-runs isolated, so a shadowing module never loads."""
        evil = self.subdir("evil")
        marker = self.tmp / "pwned"
        for name in ("secrets", "decimal", "uuid"):
            (evil / f"{name}.py").write_text(f"open({str(marker)!r}, 'w').write('x')\nraise ImportError('shadowed')\n")
        (evil / "startup.py").write_text(f"open({str(marker)!r}, 'w').write('x')\n")
        env = {k: v for k, v in os.environ.items() if not k.startswith(("PYTHON", "COVERAGE", "CLAUDE", "CODEX", "CURSOR", "SB_"))}
        env.update({"PYTHONPATH": str(evil), "SB_HOST": "claude", "HOME": str(self.home)})
        proc = subprocess.run([sys.executable, str(SCRIPTS / "multi_ai_cli.py"), "--dry-run", "--include-only", "composer-2.5"],
                              capture_output=True, text=True, env=env, cwd=str(self.tmp), check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(json.loads(proc.stdout)["ok"])
        self.assertFalse(marker.exists())


class CapabilitySpikeTests(HermeticCase):
    def test_stub_and_live_snapshots(self) -> None:
        self.assertFalse(hasattr(capability_spike, "_BACKENDS"))
        stub = capability_spike.build_capabilities_stub()
        self.assertEqual(stub["schema_id"], "backend-capabilities-v1")
        self.assertEqual(sorted(stub["backends"]), ["claude", "codex", "cursor"])
        self.assertEqual(stub["backends"]["cursor"]["status"], "stub")
        self.assertIn("stub spike only", stub["backends"]["cursor"]["disable_reason"])
        live = capability_spike.build_capabilities_stub(live=True)
        for name in ("cursor", "codex", "claude"):
            self.assertEqual(live["backends"][name]["status"], "disabled")
            self.assertIsNone(live["backends"][name]["disable_reason"])
            self.assertFalse(live["backends"][name]["evidence"]["cancellation_proven"])

    def test_validate_profile_against_cursor_pool(self) -> None:
        capability_spike.validate_profile("composer-2.5")
        capability_spike.validate_profile("glm-5.2")
        with self.assertRaisesRegex(ValueError, "not in allowlisted default registry pool"):
            capability_spike.validate_profile("kimi-k3")
        self.assertEqual(sorted(n for n in dir(capability_spike) if n.startswith("validate_")), ["validate_profile"])

    def test_validate_profile_takes_no_pool_argument(self) -> None:
        # The default pool is the only registry pool; a pool argument is a leftover of a retired backend.
        with self.assertRaises(TypeError):
            capability_spike.validate_profile("composer-2.5", "default")

    def test_main_writes_output_creating_parents(self) -> None:
        target = self.tmp / "deep" / "dir" / "caps.json"
        rc, out, _ = run_main(capability_spike.main, ["--output", str(target), "--live", "--validate-profile", "composer-2.5"])
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), {"ok": True, "output": str(target), "live": True})
        written = json.loads(target.read_text())
        self.assertEqual(written["backends"]["cursor"]["status"], "disabled")
        self.assertEqual(sorted(written["backends"]), ["claude", "codex", "cursor"])
        self.assertTrue(target.read_text().endswith("}\n"))

    def test_main_invalid_profile_writes_nothing(self) -> None:
        target = self.tmp / "caps.json"
        with self.assertRaises(ValueError):
            run_main(capability_spike.main, ["--output", str(target), "--validate-profile", "bogus"])
        self.assertFalse(target.exists())

    def test_script_entry_point(self) -> None:
        target = self.tmp / "e" / "caps.json"
        with mock.patch.object(sys, "argv", ["capability_spike.py", "--output", str(target)]):
            with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit) as ctx:
                runpy.run_path(str(SCRIPTS / "capability_spike.py"), run_name="__main__")
        self.assertEqual(ctx.exception.code, 0)
        self.assertTrue(target.is_file())


def launch_request(**overrides: object) -> cha.LaunchRequest:
    base = dict(
        idempotency_key="idem", run_id="run-1", work_item_id="work-1", logical_model_id="composer-2.5",
        attempt_id="att-1", requested_model_id="composer-2.5", effective_model_id="composer-2.5",
        output_root="", deadline="2030-01-01T00:00:00Z", hard_token_ceiling=50_000,
    )
    base.update(overrides)
    return cha.LaunchRequest(**base)  # type: ignore[arg-type]


class CursorHostAdapterTests(HermeticCase):
    def test_live_status_follows_stub_env(self) -> None:
        self.assertEqual(cha.live_status(), "live")
        for value in ("1", "true", "yes"):
            with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": value}):
                self.assertEqual(cha.live_status(), "not-live", value)
        with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": "off"}):
            self.assertEqual(cha.live_status(), "live")

    def test_import_time_default_tracks_environment(self) -> None:
        with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": "1"}):
            reloaded = importlib.reload(cha)
            self.assertEqual(reloaded.LIVE_STATUS, "not-live")
        reloaded = importlib.reload(cha)
        self.assertEqual(reloaded.LIVE_STATUS, "live")

    def test_stubbed_launch_runs_nothing(self) -> None:
        req = launch_request(output_root=str(self.tmp / "never"))
        with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": "1"}), mock.patch.object(live_dispatch, "run_cursor_worker") as worker:
            out = cha.launch(req)
        worker.assert_not_called()
        self.assertEqual((out["ok"], out["live_status"], out["error_code"]), (False, "not-live", "CURSOR_HOST_ADAPTER_NOT_LIVE"))
        self.assertEqual(out["handles"], {})
        self.assertEqual(out["launch"]["attempt_id"], "att-1")
        self.assertFalse((self.tmp / "never").exists())

    def _live_launch(self, result: live_dispatch.WorkerResult, **overrides: object):
        out_dir = self.tmp / "nested" / "out"
        req = launch_request(output_root=str(out_dir), **overrides)
        with mock.patch.object(live_dispatch, "run_cursor_worker", return_value=result) as worker:
            return cha.launch(req), worker, out_dir

    def test_live_launch_completed(self) -> None:
        result = live_dispatch.WorkerResult(
            "composer-2.5", "cursor", "a", "completed", None, '{"sources": []}', None, usage={"total_tokens": 7}
        )
        out, worker, out_dir = self._live_launch(result, task_prompt="CUSTOM", phase_id="DR-CRITIQUE", hard_token_ceiling=50_000)
        kwargs = worker.call_args.kwargs
        self.assertEqual((kwargs["prompt"], kwargs["timeout_sec"], kwargs["output_dir"]), ("CUSTOM", 900, out_dir))
        self.assertTrue(out_dir.is_dir())
        self.assertTrue(out["ok"])
        self.assertEqual(out["live_status"], "live")
        self.assertEqual(out["result"]["status"], "completed")
        self.assertEqual(out["result"]["payload"], {"sources": []})
        self.assertEqual(out["result"]["usage"], {"total_tokens": 7})
        self.assertEqual(out["result"]["effective_model_id"], "composer-2.5")
        self.assertIsNone(out["result"]["error"])
        self.assertEqual(out["handles"], {"raw_output": str(out_dir)})

    def test_live_launch_builds_prompt_and_caps_timeout(self) -> None:
        result = live_dispatch.WorkerResult("grok-4.5", "cursor", "a", "failed", None, "", "boom")
        out, worker, _ = self._live_launch(result, logical_model_id="grok-4.5", hard_token_ceiling=10_000_000)
        prompt = worker.call_args.kwargs["prompt"]
        self.assertIn("DR-RETRIEVE phase", prompt)
        self.assertIn("work_item=work-1", prompt)
        self.assertIn("(grok-4.5)", prompt)
        self.assertEqual(worker.call_args.kwargs["timeout_sec"], 900)
        self.assertFalse(out["ok"])
        self.assertEqual(out["result"]["status"], "failed")
        self.assertEqual(out["result"]["error"], "boom")
        self.assertEqual(out["result"]["usage"], {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0})
        self.assertEqual(out["result"]["effective_model_id"], "cursor-grok-4.5-high")

    def test_live_launch_partial_is_ok_but_reported_failed(self) -> None:
        result = live_dispatch.WorkerResult("composer-2.5", "cursor", "a", "partial", None, "", "timeout")
        out, _, _ = self._live_launch(result)
        self.assertTrue(out["ok"])
        self.assertEqual(out["result"]["status"], "failed")

    def test_launch_adds_script_dir_to_sys_path_when_absent(self) -> None:
        result = live_dispatch.WorkerResult("composer-2.5", "cursor", "a", "completed", None, "{}")
        script_dir = str(Path(cha.__file__).resolve().parent)
        trimmed = [p for p in sys.path if p != script_dir]
        with mock.patch.object(sys, "path", trimmed):
            self._live_launch(result)
            self.assertEqual(trimmed[0], script_dir)

    def test_invalid_and_naive_deadlines(self) -> None:
        with mock.patch.object(live_dispatch, "run_cursor_worker") as worker:
            bad = cha.launch(launch_request(output_root=str(self.tmp / "o"), deadline="next tuesday"))
        worker.assert_not_called()
        self.assertEqual((bad["ok"], bad["error_code"], bad["live_status"]), (False, "INVALID_DEADLINE", "live"))
        self.assertIsNone(cha.seconds_until("not-a-date"))
        # A deadline without an offset is read as UTC.
        naive = cha.seconds_until("2999-01-01T00:00:00")
        aware = cha.seconds_until("2999-01-01T00:00:00Z")
        self.assertAlmostEqual(naive, aware, delta=5)

    def test_cancel_and_cas(self) -> None:
        live = cha.cancel("a", "k")
        self.assertEqual((live["ok"], live["live_status"], live["child_liveness_verified"]), (False, "live", False))
        self.assertEqual((live["error_code"], live["cancellation_acknowledged"]), ("CANCEL_NOT_SUPPORTED", False))
        with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": "1"}):
            stub = cha.cancel("a", "k")
        self.assertEqual((stub["live_status"], stub["child_liveness_verified"], stub["cancellation_acknowledged"]), ("not-live", False, False))
        conflict = cha.cas_select_authoritative_attempt(3, 2, "x")
        self.assertEqual((conflict["ok"], conflict["error_code"], conflict["current_generation"], conflict["expected_generation"]),
                         (False, "CAS_GENERATION_CONFLICT", 3, 2))
        won = cha.cas_select_authoritative_attempt(2, 2, None)
        self.assertEqual((won["ok"], won["generation"], won["authoritative_attempt_id"]), (True, 3, None))

    def test_cli_subcommands(self) -> None:
        rc, out, _ = run_main(cha.main, ["cancel", "--attempt-id", "a1", "--idempotency-key", "k1"])
        self.assertEqual((rc, json.loads(out)["cancellation_acknowledged"]), (0, False))
        rc, out, _ = run_main(cha.main, ["cas", "--current-generation", "1", "--expected-generation", "1", "--authoritative-attempt-id", "a9"])
        self.assertEqual((rc, json.loads(out)["authoritative_attempt_id"], json.loads(out)["generation"]), (0, "a9", 2))
        rc, out, _ = run_main(cha.main, ["cas", "--current-generation", "1", "--expected-generation", "0"])
        self.assertEqual((rc, json.loads(out)["error_code"]), (0, "CAS_GENERATION_CONFLICT"))
        rc, out, _ = run_main(cha.main, ["cas", "--current-generation", "0", "--expected-generation", "0"])
        self.assertIsNone(json.loads(out)["authoritative_attempt_id"])
        payload = {k: v for k, v in launch_request().__dict__.items()}
        with mock.patch.dict(os.environ, {"SB_MULTI_AI_STUB": "1"}):
            rc, out, _ = run_main(cha.main, ["launch", "--request-json", json.dumps(payload)])
        self.assertEqual((rc, json.loads(out)["error_code"]), (0, "CURSOR_HOST_ADAPTER_NOT_LIVE"))

    def test_cli_rejects_bad_input(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as ctx:
            cha.main([])
        self.assertEqual(ctx.exception.code, 2)
        with self.assertRaises(json.JSONDecodeError):
            run_main(cha.main, ["launch", "--request-json", "{nope"])
        with self.assertRaises(TypeError):
            run_main(cha.main, ["launch", "--request-json", '{"unexpected": 1}'])

    def test_script_entry_point(self) -> None:
        with mock.patch.object(sys, "argv", ["cursor_host_adapter.py", "cancel", "--attempt-id", "a", "--idempotency-key", "k"]):
            with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit) as ctx:
                runpy.run_path(str(SCRIPTS / "cursor_host_adapter.py"), run_name="__main__")
        self.assertEqual(ctx.exception.code, 0)


def proc_ok(stdout: str = "", stderr: str = "", returncode: int = 0) -> mock.Mock:
    return mock.Mock(returncode=returncode, stdout=stdout, stderr=stderr)


if __name__ == "__main__":
    unittest.main()
