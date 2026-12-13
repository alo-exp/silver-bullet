"""Unit tests for scripts/lib/merge-token-compression-config.py (temp HOME / temp repo only)."""
from __future__ import annotations

import contextlib
import io
import json
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from sbtest import REPO_ROOT, load_module

REL = "scripts/lib/merge-token-compression-config.py"
mod = load_module(REL)

MANIFEST = {
    "tools": {
        "context_mode": {"command": "/opt/g/context-mode", "args": ["mcp"], "env": {"CM": "1"}},
        "rtk": {"command": "/opt/g/rtk", "args": []},
        "graphify": {"command": "/opt/g/graphify", "args": ["serve"], "env": {}},
        "agentmemory": {"command": "/opt/g/agentmemory", "args": ["mcp"], "env": {}},
        "leanctx": {"command": "/opt/g/lean-ctx", "args": ["mcp"], "env": {}},
    }
}


class Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name).resolve()
        self.home = self.tmp / "home"
        self.home.mkdir()
        env = {k: v for k, v in os.environ.items() if k not in ("CODEX_HOME", "CONTEXT_MODE_PKG")}
        env["HOME"] = str(self.home)
        patcher = mock.patch.dict(os.environ, env, clear=True)
        patcher.start()
        self.addCleanup(patcher.stop)
        # No real PATH lookups or network-ish commands, ever.
        which = mock.patch.object(mod.shutil, "which", return_value=None)
        which.start()
        self.addCleanup(which.stop)
        npm = mock.patch("subprocess.check_output", side_effect=FileNotFoundError("npm"))
        self.npm = npm.start()
        self.addCleanup(npm.stop)
        ens = mock.patch.object(mod, "ensure_global_instances", return_value=MANIFEST)
        self.ensure = ens.start()
        self.addCleanup(ens.stop)
        dis = mock.patch.object(mod, "disable_claude_native_context_mode", return_value=False)
        self.disable = dis.start()
        self.addCleanup(dis.stop)

    def quiet(self, fn, *a, **kw):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            result = fn(*a, **kw)
        self.out, self.err = out.getvalue(), err.getvalue()
        return result

    def write(self, path, data):
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data if isinstance(data, str) else json.dumps(data))
        return path

    def read_json(self, path):
        return json.loads(Path(path).read_text())

    def make_pkg(self, name="cm-pkg"):
        pkg = self.tmp / name
        (pkg / "configs" / "codex").mkdir(parents=True)
        os.environ["CONTEXT_MODE_PKG"] = str(pkg)
        return pkg


class JsonFilesTest(Base):

    def test_load_json(self):
        self.assertEqual(mod.load_json(self.tmp / "none.json"), {})
        self.assertEqual(mod.load_json(self.tmp / "none.json", {"d": 1}), {"d": 1})
        self.assertEqual(mod.load_json(self.write(self.tmp / "a.json", {"k": 1})), {"k": 1})
        with self.assertRaises(mod.sbc.ConfigError):
            mod.load_json(self.write(self.tmp / "bad.json", "{x"))

    def test_load_json_non_object_raises_value_error(self):
        with self.assertRaisesRegex(ValueError, "expected an object"):
            mod.load_json(self.write(self.tmp / "list.json", "[1]"))

    def test_save_json_and_backup(self):
        deep = self.tmp / "x" / "y" / "z.json"
        self.quiet(mod.save_json, deep, {}, False)
        self.assertTrue(deep.is_file())
        target = self.tmp / "a" / "b.json"
        self.quiet(mod.save_json, target, {"a": 1}, False)
        self.assertEqual(target.read_text(), '{\n  "a": 1\n}\n')
        self.assertFalse(Path(str(target) + ".sb-backup").exists())
        self.quiet(mod.save_json, target, {"a": 2}, False)
        self.assertEqual(self.read_json(Path(str(target) + ".sb-backup")), {"a": 1})
        self.quiet(mod.save_json, target, {"a": 3}, True)
        self.assertEqual(self.out, f"DRY-RUN: would write {target}\n")
        self.assertEqual(self.read_json(target), {"a": 2})


class MergeCodexHooksTest(Base):
    FRAG = {"hooks": {"SessionStart": [{"matcher": "", "hooks": [
        {"type": "command", "command": "context-mode hook codex sessionstart"}]}]}}

    def test_create_dedupe_and_dry_run(self):
        target = self.home / ".codex" / "hooks.json"
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, self.FRAG, False), 1)
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, self.FRAG, False), 0)
        self.assertEqual(len(self.read_json(target)["hooks"]["SessionStart"]), 1)
        other = self.home / "other.json"
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, other, self.FRAG, True), 1)
        self.assertFalse(other.exists())

    def test_tolerates_foreign_shapes(self):
        target = self.write(self.home / "hooks.json", {"hooks": {"SessionStart": [
            "junk", {"hooks": ["junk", {"command": "mine"}]}, {"hooks": []}, {}]}})
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, self.FRAG, False), 1)
        groups = self.read_json(target)["hooks"]["SessionStart"]
        self.assertEqual(len(groups), 5)
        self.assertEqual(groups[0], "junk")

    def test_group_without_commands_and_non_command_entries(self):
        frag = {"hooks": {"Stop": [{"hooks": ["junk", {"type": "x"}]}]}}
        target = self.home / "hooks.json"
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, frag, False), 1)
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, frag, False), 0)
        self.assertEqual(len(self.read_json(target)["hooks"]["Stop"]), 1)

    def test_entry_in_other_group_counts_as_present(self):
        target = self.write(self.home / "hooks.json", {"hooks": {"SessionStart": [
            {"hooks": [{"command": "x"}, {"command": "context-mode hook codex sessionstart"}]}]}})
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, self.FRAG, False), 0)


class McpMergeTest(Base):

    def assert_untouched(self, fn, target, *args):
        before = Path(target).read_bytes()
        with self.assertRaisesRegex(ValueError, "must be a JSON"):
            self.quiet(fn, target, *args)
        self.assertEqual(Path(target).read_bytes(), before)
        self.assertFalse(Path(str(target) + ".bak").exists())
        self.assertFalse(Path(target).with_suffix(".bak").exists())

    def test_shared_claude_context_mode(self):
        spec = {"command": "/opt/cm", "args": ["mcp"], "env": {}}
        target = self.home / ".claude.json"
        f = mod.merge_shared_claude_context_mode
        self.assertTrue(self.quiet(f, target, spec, False))
        self.assertEqual(self.read_json(target)["mcpServers"]["context-mode"], spec)
        self.assertFalse(self.quiet(f, target, spec, False))
        # command/args drift repaired, other keys preserved
        self.write(target, {"mcpServers": {"context-mode": {"command": "old", "args": [], "mine": 1}}})
        self.assertTrue(self.quiet(f, target, spec, False))
        cm = self.read_json(target)["mcpServers"]["context-mode"]
        self.assertEqual((cm["command"], cm["args"], cm["mine"]), ("/opt/cm", ["mcp"], 1))
        # legacy alias is promoted then repaired
        self.write(target, {"mcpServers": {"user-context-mode": {"command": "legacy", "args": ["mcp"]}}})
        self.assertTrue(self.quiet(f, target, spec, False))
        servers = self.read_json(target)["mcpServers"]
        self.assertEqual(list(servers), ["context-mode"])
        self.assertEqual(servers["context-mode"]["command"], "/opt/cm")
        # legacy alias dropped when canonical exists and is current
        self.write(target, {"mcpServers": {"context-mode": dict(spec), "user-context-mode": {}}})
        self.assertTrue(self.quiet(f, target, spec, False))
        self.assertNotIn("user-context-mode", self.read_json(target)["mcpServers"])
        # malformed canonical entry replaced
        self.write(target, {"mcpServers": {"context-mode": "bad"}})
        self.assertTrue(self.quiet(f, target, spec, False))
        self.assertEqual(self.read_json(target)["mcpServers"]["context-mode"], spec)
        # dry run leaves the file
        self.write(target, {"mcpServers": {}})
        self.assertTrue(self.quiet(f, target, spec, True))
        self.assertEqual(self.read_json(target), {"mcpServers": {}})

    def test_shared_claude_bad_container(self):
        spec = {"command": "/opt/cm", "args": []}
        for bad in ("x", [{"name": "mine"}]):
            target = self.write(self.home / ".claude.json", {"mcpServers": bad})
            self.assert_untouched(mod.merge_shared_claude_context_mode, target, spec, False)
        for ok in (None, [], {}):
            target = self.write(self.home / ".claude.json", {"mcpServers": ok})
            self.assertTrue(self.quiet(mod.merge_shared_claude_context_mode, target, spec, False))
            self.assertEqual(self.read_json(target)["mcpServers"]["context-mode"], spec)

class FileCopyTest(Base):

    def test_copy_file(self):
        src = self.write(self.tmp / "src.txt", "one")
        dest = self.tmp / "d" / "e" / "f" / "dest.txt"
        self.assertFalse(mod.copy_file(self.tmp / "nope", dest, False))
        self.assertTrue(self.quiet(mod.copy_file, src, dest, True))
        self.assertEqual(self.out, f"DRY-RUN: would copy {src} -> {dest}\n")
        self.assertFalse(dest.exists())
        self.assertTrue(mod.copy_file(src, dest, False))
        self.assertEqual(dest.read_text(), "one")
        src.write_text("two")
        self.assertTrue(mod.copy_file(src, dest, False))
        self.assertEqual((dest.read_text(), Path(str(dest) + ".sb-backup").read_text()), ("two", "one"))

    def test_same_file_is_not_copied(self):
        src = self.write(self.tmp / "src.txt", "one")
        self.assertFalse(mod.copy_file(src, src, False))
        link = self.tmp / "link.txt"
        link.symlink_to(src)
        self.assertFalse(mod.copy_file(src, link, False))
        self.assertFalse(Path(str(link) + ".sb-backup").exists())

    def test_resolve_oserror_falls_through_to_copy(self):
        src = self.write(self.tmp / "src.txt", "one")
        dest = self.tmp / "dest.txt"
        with mock.patch.object(Path, "resolve", side_effect=OSError("loop")):
            self.assertTrue(mod.copy_file(src, dest, False))
        self.assertEqual(dest.read_text(), "one")

    def test_stage_agents_template(self):
        f = mod.stage_agents_template
        src = self.write(self.tmp / "tpl.md", "template")
        dest = self.tmp / "host" / "AGENTS.md"
        self.assertEqual(f(self.tmp / "none.md", dest, False), "missing")
        self.assertEqual(self.quiet(f, src, dest, True), "installed")
        self.assertFalse(dest.exists())
        self.assertEqual(f(src, dest, False), "installed")
        self.assertEqual(dest.read_text(), "template")
        self.assertEqual(f(src, dest, False), "unchanged")
        dest.write_text("my rules")
        self.assertEqual(self.quiet(f, src, dest, False), "staged")
        self.assertEqual(dest.read_text(), "my rules")  # never overwritten
        staged = dest.with_name("AGENTS.md.context-mode-template")
        self.assertEqual(staged.read_text(), "template")
        self.assertIn("NOTICE: kept existing", self.err)
        staged.unlink()
        self.assertEqual(self.quiet(f, src, dest, True), "staged")
        self.assertFalse(staged.exists())
        self.assertIn("DRY-RUN: would stage", self.out)

class PackageRootTest(Base):

    def test_env_override(self):
        pkg = self.tmp / "envpkg"
        pkg.mkdir()
        os.environ["CONTEXT_MODE_PKG"] = str(pkg)
        self.assertEqual(mod.context_mode_pkg_root(), pkg)
        self.npm.assert_not_called()

    def test_env_not_a_dir_falls_through(self):
        os.environ["CONTEXT_MODE_PKG"] = str(self.tmp / "missing")
        self.assertIsNone(mod.context_mode_pkg_root())

    def test_cli_on_path_with_package_json(self):
        pkg = self.tmp / "node_modules" / "context-mode"
        pkg.mkdir(parents=True)
        (pkg / "package.json").write_text("{}")
        cli = pkg / "cli.js"
        cli.write_text("")
        mod.shutil.which.return_value = str(cli)
        self.assertEqual(mod.context_mode_pkg_root(), pkg)
        self.npm.assert_not_called()

    def test_cli_without_package_json_falls_to_npm_root(self):
        cli = self.write(self.tmp / "bin" / "context-mode", "")
        mod.shutil.which.return_value = str(cli)
        root = self.tmp / "npm-root"
        (root / "context-mode").mkdir(parents=True)
        self.npm.side_effect = None
        self.npm.return_value = f"{root}\n"
        self.assertEqual(mod.context_mode_pkg_root(), root / "context-mode")
        self.assertEqual(self.npm.call_args.args[0], ["npm", "root", "-g"])

    def test_npm_root_without_package_dir_or_failing(self):
        self.npm.side_effect = None
        self.npm.return_value = f"{self.tmp}\n"
        self.assertIsNone(mod.context_mode_pkg_root())
        self.npm.side_effect = subprocess.CalledProcessError(1, "npm")
        self.assertIsNone(mod.context_mode_pkg_root())
        self.npm.side_effect = FileNotFoundError("npm")
        self.assertIsNone(mod.context_mode_pkg_root())

class CodexTomlTest(Base):

    def test_requires_package_and_snippet(self):
        target = self.home / ".codex" / "config.toml"
        self.assertFalse(mod.merge_codex_config_toml(target, False))
        pkg = self.make_pkg()
        self.assertFalse(mod.merge_codex_config_toml(target, False))  # no snippet file
        self.assertFalse(target.exists())
        self.write(pkg / "configs" / "codex" / "config.toml", "# snippet")
        self.assertTrue(mod.merge_codex_config_toml(target, False))
        self.assertEqual(target.read_text(), (
            '[mcp_servers.context-mode]\ncommand = "/opt/g/context-mode"\nargs = ["mcp"]\n'))
        self.assertFalse(Path(str(target) + ".sb-backup").exists())

    def test_existing_marker_and_append(self):
        pkg = self.make_pkg()
        self.write(pkg / "configs" / "codex" / "config.toml", "# snippet")
        target = self.write(self.home / "config.toml", "[mcp_servers.context-mode]\ncommand='x'\n")
        self.assertFalse(mod.merge_codex_config_toml(target, False))
        target.write_text('model = "x"')
        self.assertTrue(mod.merge_codex_config_toml(target, False))
        text = target.read_text()
        self.assertTrue(text.startswith('model = "x"\n\n[mcp_servers.context-mode]\n'))
        self.assertEqual(Path(str(target) + ".sb-backup").read_text(), 'model = "x"')
        target.write_text("")
        self.assertTrue(mod.merge_codex_config_toml(target, False))
        self.assertTrue(target.read_text().startswith("[mcp_servers.context-mode]"))

    def test_dry_run(self):
        pkg = self.make_pkg()
        self.write(pkg / "configs" / "codex" / "config.toml", "# snippet")
        target = self.home / "config.toml"
        self.assertTrue(self.quiet(mod.merge_codex_config_toml, target, True))
        self.assertIn("DRY-RUN: would append context-mode block", self.out)
        self.assertFalse(target.exists())


class HermesTest(Base):

    def test_create_append_and_skip(self):
        cfg = self.home / ".hermes" / "config.yaml"
        self.assertTrue(mod.merge_hermes_context_mode_mcp(cfg, False))
        text = cfg.read_text()
        self.assertTrue(text.startswith("plugins:\n  enabled: []\n\n# === rtk-cm context-mode MCP block ===\n"))
        self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))
        cfg.write_text("model: x\n")
        self.assertTrue(mod.merge_hermes_context_mode_mcp(cfg, False))
        self.assertTrue(cfg.read_text().startswith("model: x\n\n# === rtk-cm"))
        self.assertEqual(Path(str(cfg) + ".sb-backup").read_text(), "model: x\n")

    def test_skip_when_marker_or_server_present(self):
        cfg = self.home / "c.yaml"
        cfg.write_text("mcp_servers:\n  context-mode:\n    command: x\n")
        self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))
        cfg.write_text("# === rtk-cm context-mode MCP block ===\n")
        self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))

    def test_inserts_under_existing_mcp_servers_without_duplicating_key(self):
        cfg = self.home / "c.yaml"
        cfg.write_text("model: x\nmcp_servers:  # servers\n  github:\n    command: gh\nother: 1\n")
        self.assertTrue(mod.merge_hermes_context_mode_mcp(cfg, False))
        lines = cfg.read_text().splitlines()
        self.assertEqual([l for l in lines if l.startswith("mcp_servers:")], ["mcp_servers:  # servers"])
        self.assertIn("  github:", lines)
        self.assertIn("    command: gh", lines)
        self.assertIn("  context-mode:", lines)
        self.assertIn("    command: context-mode", lines)
        self.assertLess(lines.index("mcp_servers:  # servers"), lines.index("  context-mode:"))
        self.assertLess(lines.index("  context-mode:"), lines.index("  github:"))
        self.assertIn("other: 1", lines)
        self.assertEqual(Path(str(cfg) + ".sb-backup").read_text().count("mcp_servers"), 1)
        first = cfg.read_bytes()
        self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))
        self.assertEqual(cfg.read_bytes(), first)

    def test_mcp_servers_header_at_eof_without_newline(self):
        cfg = self.home / "c.yaml"
        cfg.write_text("mcp_servers:")
        self.assertTrue(mod.merge_hermes_context_mode_mcp(cfg, False))
        text = cfg.read_text()
        self.assertTrue(text.startswith("mcp_servers:\n  # === rtk-cm"))
        self.assertTrue(text.endswith("# === end rtk-cm context-mode MCP block ===\n"))

    def test_inline_mcp_servers_value_is_refused(self):
        cfg = self.home / "c.yaml"
        for text in ("mcp_servers: {}\n", "mcp_servers: {github: {command: gh}}\n"):
            cfg.write_text(text)
            self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))
            self.assertEqual(cfg.read_text(), text)
            self.assertFalse(Path(str(cfg) + ".sb-backup").exists())

    def test_comment_mentioning_context_mode_does_not_block(self):
        cfg = self.home / "c.yaml"
        cfg.write_text("# context-mode: later\nmodel: x\n")
        self.assertTrue(mod.merge_hermes_context_mode_mcp(cfg, False))
        self.assertEqual(cfg.read_text().count("\nmcp_servers:\n"), 1)

    def test_dry_run_with_existing_mcp_servers_writes_nothing(self):
        cfg = self.home / "c.yaml"
        cfg.write_text("mcp_servers:\n  github: {}\n")
        self.assertTrue(self.quiet(mod.merge_hermes_context_mode_mcp, cfg, True))
        self.assertEqual(cfg.read_text(), "mcp_servers:\n  github: {}\n")

    def test_dry_run(self):
        cfg = self.home / "c.yaml"
        self.assertTrue(self.quiet(mod.merge_hermes_context_mode_mcp, cfg, True))
        self.assertIn("DRY-RUN: would append context-mode MCP", self.out)
        self.assertFalse(cfg.exists())


class OptimizeCodexClaudeTest(Base):

    def test_codex_without_package(self):
        res = self.quiet(mod.optimize_codex, False)
        self.assertEqual(res, {"host": "codex", "status": "supported", "hooks_added": 0,
                               "config_merged": False, "agents_copied": False,
                               "agents_template": "missing"})

    def test_codex_with_package(self):
        pkg = self.make_pkg()
        self.write(pkg / "configs" / "codex" / "hooks.json", TestCodexFrag.FRAG)
        self.write(pkg / "configs" / "codex" / "AGENTS.md", "agents")
        self.write(pkg / "configs" / "codex" / "config.toml", "# s")
        custom = self.tmp / "codex-home"
        os.environ["CODEX_HOME"] = str(custom)
        res = self.quiet(mod.optimize_codex, False)
        self.assertEqual((res["hooks_added"], res["config_merged"], res["agents_copied"],
                          res["agents_template"]), (1, True, True, "installed"))
        self.assertEqual((custom / "AGENTS.md").read_text(), "agents")
        self.assertIn("mcp_servers.context-mode", (custom / "config.toml").read_text())
        (custom / "AGENTS.md").write_text("mine")
        res = self.quiet(mod.optimize_codex, False)
        self.assertEqual((res["agents_copied"], res["agents_template"], res["hooks_added"],
                          res["config_merged"]), (False, "staged", 0, False))

    def test_codex_package_without_hooks_file(self):
        self.make_pkg()
        res = self.quiet(mod.optimize_codex, True)
        self.assertEqual((res["hooks_added"], res["agents_template"]), (0, "missing"))

    def test_claude(self):
        res = self.quiet(mod.optimize_claude, False)
        self.assertEqual(res, {"host": "claude", "status": "supported", "adapter": "manifest_mcp",
                               "mcp_added": True, "native_plugin_disabled": False})
        self.disable.assert_called_once_with(dry_run=False)
        cm = self.read_json(self.home / ".claude.json")["mcpServers"]["context-mode"]
        self.assertEqual(cm["command"], "/opt/g/context-mode")
        self.disable.return_value = True
        res = self.quiet(mod.optimize_claude, True)
        self.assertEqual((res["mcp_added"], res["native_plugin_disabled"]), (False, True))


class TestCodexFrag:
    FRAG = {"hooks": {"SessionStart": [{"matcher": "", "hooks": [
        {"type": "command", "command": "context-mode hook codex sessionstart"}]}]}}


class OtherHostsAndMainTest(Base):

    def test_hermes_and_goose(self):
        res = self.quiet(mod.optimize_hermes, False)
        self.assertEqual((res["host"], res["status"], res["mcp_merged"]), ("hermes", "partial", True))
        self.assertEqual(mod.optimize_goose(), {
            "host": "goose", "status": "unsupported", "skipped": True,
            "reason": "Neither RTK nor Context Mode ship Goose integrations upstream"})

    def run_main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "argv", ["merge-token-compression-config.py", *argv]), \
             contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = mod.main()
            except SystemExit as exc:
                code = exc.code
        return code, out.getvalue(), err.getvalue()

    def test_main_default_is_claude(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        code, out, _ = self.run_main("--repo-root", str(repo), "--dry-run")
        self.assertEqual(code, 0)
        data = json.loads(out[out.index('{\n  "status"'):])
        self.assertEqual(data["status"], "ok")
        self.assertEqual([r["host"] for r in data["results"]], ["claude"])

    def test_main_each_host_and_all(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        for host in ("codex", "claude", "hermes", "goose"):
            code, out, _ = self.run_main("--host", host, "--repo-root", str(repo), "--dry-run")
            self.assertEqual(code, 0, host)
            self.assertEqual(json.loads(out[out.index('{\n  "status"'):])["results"][0]["host"], host)
        code, out, _ = self.run_main("--host", "all", "--repo-root", str(repo), "--dry-run")
        self.assertEqual([r["host"] for r in json.loads(out[out.index('{\n  "status"'):])["results"]],
                         ["codex", "claude", "hermes", "goose"])

    def test_main_per_tool_only_flags_are_gone(self):
        # R6-2: the retired per-tool flags are rejected like any unknown flag.
        for flag in ("--rtk-only", "--context-mode-only"):
            code, _, err = self.run_main(flag)
            self.assertEqual(code, 2, flag)
            self.assertIn("unrecognized arguments", err, flag)
        self.assertFalse(hasattr(mod, "LEANCTX_ENV_BASE"))
        self.assertFalse(hasattr(mod, "LEANCTX_ENV_CM_ACTIVE"))

    def test_dunder_main(self):
        repo = self.tmp / "repo"
        repo.mkdir()
        out = io.StringIO()
        with mock.patch.object(sys, "argv", ["x", "--host", "goose"]), \
             contextlib.redirect_stdout(out):
            with self.assertRaises(SystemExit) as cm:
                runpy.run_path(str(REPO_ROOT / REL), run_name="__main__")
        self.assertEqual(cm.exception.code, 0)
        self.assertIn('"unsupported"', out.getvalue())

class Refusal(Base):
    def refuse(self, fn, target, *args, match="must be a JSON"):
        before = Path(target).read_bytes()
        with self.assertRaisesRegex(ValueError, match):
            self.quiet(fn, target, *args)
        self.assertEqual(Path(target).read_bytes(), before)
        self.assertEqual(list(Path(target).parent.glob("*.bak")), [])


class HooksFileRefusalTest(Refusal):
    CODEX = {"hooks": {"Stop": [{"hooks": [{"command": "c"}]}]}}

    def test_codex_hooks_wrong_types_refused(self):
        for data in ({"hooks": {"Stop": "str"}}, {"hooks": {"Stop": {"a": 1}}},
                     {"hooks": "x"}, {"hooks": [1]}):
            target = self.write(self.home / "hooks.json", data)
            self.refuse(mod.merge_codex_hooks_file, target, self.CODEX, False)
        for data in ({"hooks": None}, {"hooks": {"Stop": None}}, {"hooks": {"Stop": []}}):
            target = self.write(self.home / "hooks2.json", data)
            self.assertEqual(self.quiet(mod.merge_codex_hooks_file, target, self.CODEX, False), 1)


class HermesIndentTest(Base):
    def yaml(self):
        try:
            import yaml
        except ImportError:
            self.skipTest("SKIP: PyYAML not importable")
        return yaml

    def check_siblings(self, text, servers=("github",)):
        data = self.yaml().safe_load(text)
        got = data["mcp_servers"]
        self.assertIn("context-mode", got)
        self.assertEqual(got["context-mode"]["command"], "context-mode")
        for name in servers:
            self.assertIn(name, got)
            self.assertEqual(got[name]["command"], "gh")
        return data

    def merge(self, text, name="c.yaml"):
        cfg = self.home / name
        cfg.write_bytes(text.encode()) if isinstance(text, str) else cfg.write_bytes(text)
        return cfg, mod.merge_hermes_context_mode_mcp(cfg, False)

    def test_four_and_three_space_indents_keep_servers_as_siblings(self):
        for pad in ("    ", "   ", "  ", " "):
            cfg, ok = self.merge(f"mcp_servers:\n{pad}github:\n{pad}{pad}command: gh\nother: 1\n")
            self.assertTrue(ok, repr(pad))
            text = cfg.read_text()
            self.assertIn(f"\n{pad}context-mode:\n", text)
            data = self.check_siblings(text)
            self.assertEqual(data["other"], 1)
            first = cfg.read_bytes()
            self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))
            self.assertEqual(cfg.read_bytes(), first)

    def test_indent_comes_from_first_real_child_not_comments_or_blank_lines(self):
        cfg, ok = self.merge("mcp_servers:\n\n# note\n    # indented note\n    github:\n        command: gh\n")
        self.assertTrue(ok)
        self.check_siblings(cfg.read_text())
        self.assertIn("\n    context-mode:\n", cfg.read_text())

    def test_no_children_defaults_to_two_spaces(self):
        for text in ("mcp_servers:\nother: 1\n", "mcp_servers:\n", "mcp_servers:\n# only a comment\n"):
            cfg, ok = self.merge(text)
            self.assertTrue(ok, text)
            self.assertIn("\n  context-mode:\n    command: context-mode\n", cfg.read_text())
            self.yaml().safe_load(cfg.read_text())

    def test_sequences_and_tabs_are_refused(self):
        for text in ("mcp_servers:\n  - name: gh\n", "mcp_servers:\n- name: gh\n",
                     "mcp_servers:\n\tgithub: {}\n", "mcp_servers:\n  \tgithub: {}\n"):
            cfg, ok = self.merge(text)
            self.assertFalse(ok, repr(text))
            self.assertEqual(cfg.read_text(), text)
            self.assertFalse(Path(str(cfg) + ".sb-backup").exists())

    def test_quoted_key_is_refused(self):
        for text in ('"mcp_servers":\n  github: {}\n', "'mcp_servers' :\n  github: {}\n"):
            cfg, ok = self.merge(text)
            self.assertFalse(ok, text)
            self.assertEqual(cfg.read_text(), text)

    def test_crlf_line_endings_are_preserved(self):
        text = "model: x\r\nmcp_servers:\r\n    github:\r\n        command: gh\r\n"
        cfg, ok = self.merge(text)
        self.assertTrue(ok)
        raw = cfg.read_bytes()
        self.assertNotIn(b"\n", raw.replace(b"\r\n", b""))
        self.assertIn(b"\r\n    context-mode:\r\n", raw)
        self.check_siblings(raw.decode())
        self.assertFalse(mod.merge_hermes_context_mode_mcp(cfg, False))
        self.assertEqual(cfg.read_bytes(), raw)
        cfg2, ok = self.merge("model: x\r\n", "d.yaml")
        self.assertTrue(ok)
        self.assertNotIn(b"\n", cfg2.read_bytes().replace(b"\r\n", b""))
        self.assertEqual(Path(str(cfg2) + ".sb-backup").read_bytes(), b"model: x\r\n")

    def test_nested_missing_parent_directories_are_created(self):
        cfg = self.home / "a" / "b" / "c" / "config.yaml"
        self.assertTrue(mod.merge_hermes_context_mode_mcp(cfg, False))
        self.assertTrue(cfg.is_file())

    def test_codex_config_nested_missing_parent(self):
        pkg = self.make_pkg()
        self.write(pkg / "configs" / "codex" / "config.toml", "# s")
        target = self.home / "x" / "y" / "z" / "config.toml"
        self.assertTrue(mod.merge_codex_config_toml(target, False))
        self.assertTrue(target.is_file())


class SafeWritesTest(Base):
    """R6-26: unchanged files are not rewritten; symlinks, modes and backups are kept; bad input is refused."""

    def test_unchanged_codex_hooks_are_not_rewritten(self):
        codex = self.home / "codex-hooks.json"
        frag = {"hooks": {"SessionStart": [{"hooks": [{"command": "c"}]}]}}
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, codex, frag, False), 1)
        before = codex.stat().st_mtime_ns
        self.assertEqual(self.quiet(mod.merge_codex_hooks_file, codex, frag, False), 0)
        self.assertEqual(codex.stat().st_mtime_ns, before)

    def test_codex_config_toml_is_edited_structurally(self):
        pkg = self.make_pkg()
        self.write(pkg / "configs" / "codex" / "config.toml", "# s")
        target = self.write(self.home / "config.toml", 'notes = """\n[mcp_servers.context-mode]\n"""\n[mcp_servers.other]\ncommand = "o"\n')
        self.assertTrue(self.quiet(mod.merge_codex_config_toml, target, False))
        import tomllib

        servers = tomllib.loads(target.read_text())["mcp_servers"]
        self.assertEqual(sorted(servers), ["context-mode", "other"])  # the header inside a string did not count
        self.assertFalse(self.quiet(mod.merge_codex_config_toml, target, False))
        self.assertTrue(self.quiet(mod.merge_codex_config_toml, self.home / "dry.toml", True))
        self.assertIn("DRY-RUN: would append context-mode block", self.out)
        self.assertFalse((self.home / "dry.toml").exists())
        bad = self.write(self.home / "bad.toml", "= nope\n")
        with self.assertRaises(mod.sbc.ConfigError):
            self.quiet(mod.merge_codex_config_toml, bad, False)
        self.assertEqual(bad.read_text(), "= nope\n")

    def test_copy_file_reports_whether_it_changed_anything(self):
        src = self.write(self.tmp / "src.txt", "one")
        dest = self.home / "d" / "dest.txt"
        self.assertTrue(self.quiet(mod.copy_file, src, dest, False))
        self.assertFalse(self.quiet(mod.copy_file, src, dest, False))
        self.assertEqual(dest.read_text(), "one")


if __name__ == "__main__":
    unittest.main()
