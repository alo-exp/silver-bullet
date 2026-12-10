"""Unit tests for scripts/codex-interactive-invoke.py.

The PTY, clock and child-process layers are replaced by a scripted fake so every
branch of main() is exercised deterministically without a real Codex CLI.
"""
from __future__ import annotations

import contextlib
import errno
import io
import os
import runpy
import signal
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from sbtest import REPO_ROOT, load_module

m = load_module("scripts/codex-interactive-invoke.py")

FAKE_FD = 4242
FAKE_PID = 999001
PROMPT_TEXT = b"Please implement the feature described in the brief carefully now"
READY = "OpenAI Codex\ndirectory: /x\n› ".encode()
# Codex CLI 0.173.0 start-up: PTY segments captured from a live run (cursor-positioned, no newlines),
# trimmed to the header, composer and state lines; the paths are shortened.
CODEX_0173_LOADING = (
    "\x1b[?2004h\x1b[>4;0m\x1b[>7u\x1b[?1004h\x1b[1;1H\x1b[J\x1b[?25l"
    "\x1b[2;1H  \x1b[38;5;75;49m>_ \x1b[1m\x1b[39;49mOpenAI Codex\x1b[22m\x1b[2m (v0.173.0)"
    "\x1b[3;1H\x1b[22m     \x1b[2mloading"
    "\x1b[6;1H\x1b[1m›\x1b[22m \x1b[2mAsk Codex to do anything"
    "\x1b[8;1H\x1b[39;49m  \x1b[1m\x1b[38;5;231;49m?\x1b[22m\x1b[38;5;247;49m for shortcuts\x1b[39m\x1b[49m\x1b[0m"
)
CODEX_0173_LOADED = (
    "\x1b[3;6H\x1b[2m/v\x1b[3;9Hr/folders/x/T/fixture\x1b[39m\x1b[49m\x1b[0m"
    "\x1b[6;3H\x1b[?25h\x1b[?2026l\x1b]7501;state=idle:app=codex\x1b\\\x1b[?2026h"
    "\x1b[2;1H  \x1b[38;5;75;49m>_ \x1b[1m\x1b[39;49mOpenAI Codex\x1b[22m\x1b[2m (v0.173.0)"
    "\x1b[3;1H\x1b[22m     \x1b[2m/var/folders/x/T/fixture"
    "\x1b[4;1H  permissions: \x1b[22m\x1b[1m\x1b[38;5;5;49mYOLO mode"
    "\x1b[7;1H\x1b[1m›\x1b[22m \x1b[2mAsk Codex to do anything"
)


class PureHelpersTest(unittest.TestCase):
    def test_env_or_default(self):
        with mock.patch.dict(os.environ, {"X_SET": "v", "X_EMPTY": ""}):
            self.assertEqual(m.env_or_default("X_SET", "d"), "v")
            self.assertEqual(m.env_or_default("X_EMPTY", "d"), "d")
            self.assertEqual(m.env_or_default("X_NOPE_UNSET", "d"), "d")

    def test_strip_ansi(self):
        self.assertEqual(m.strip_ansi("\x1b[31mred\x1b[0m \x1b[?25l\x1bMx"), "red x")

    def test_compact_text(self):
        self.assertEqual(m.compact_text(" A b\n\tC "), "abc")

    def test_apply_terminal_overwrites(self):
        self.assertEqual(m.apply_terminal_overwrites("abc\rxy\nline\bX\n\b\bq"), "xy\nlinX\nq")
        self.assertEqual(m.apply_terminal_overwrites(""), "")
        self.assertEqual(m.apply_terminal_overwrites("a\n"), "a")

    def test_append_terminal_text(self):
        self.assertEqual(m.append_terminal_text("ab", "cd"), "abcd")
        self.assertEqual(m.append_terminal_text("one\ntwo", "\rX"), "one\nX")
        self.assertEqual(m.append_terminal_text("only", "\rX"), "X")
        self.assertEqual(m.append_terminal_text("ab", "\b"), "a")
        self.assertEqual(m.append_terminal_text("ab\n", "\b"), "ab\n")
        self.assertEqual(m.append_terminal_text("", "\b"), "")
        self.assertEqual(m.append_terminal_text("abc", "defg", max_len=4), "defg")

    def test_load_prompt(self):
        with tempfile.NamedTemporaryFile("w", suffix=".txt", encoding="utf-8", delete=False) as f:
            f.write("héllo")
        self.addCleanup(os.unlink, f.name)
        self.assertEqual(m.load_prompt(f.name), "héllo")

    def test_sanitized_child_env(self):
        base = {"A": "1", "TERM": "dumb", "CODEX_THREAD_ID": "t", "CODEX_INTERNAL_ORIGINATOR_OVERRIDE": "o",
                "__CFBundleIdentifier": "b", "XPC_SERVICE_NAME": "x"}
        out = m.sanitized_child_env(base)
        self.assertEqual(out, {"A": "1", "TERM": "xterm-256color"})
        self.assertEqual(base["TERM"], "dumb")  # input not mutated
        self.assertIn("CODEX_THREAD_ID", base)

    def test_native_prompt_ready(self):
        with mock.patch.dict(os.environ, {"SB_AGENT_CODEX_LIGHTWEIGHT": "0"}):
            self.assertTrue(m.native_prompt_ready("Use /skills to list available skills"))
            self.assertFalse(m.native_prompt_ready("nothing"))
            self.assertFalse(m.native_prompt_ready("OpenAI Codex only"))
            self.assertFalse(m.native_prompt_ready("OpenAI Codex\ndirectory: /x"))  # no prompt glyph
            self.assertTrue(m.native_prompt_ready("OpenAI Codex\ndirectory: /x\n›"))
            self.assertTrue(m.native_prompt_ready("OpenAI Codex\nbooting MCP server: x\n❯"))
            self.assertFalse(m.native_prompt_ready("OpenAI Codex\n›"))  # neither directory nor booting
        with mock.patch.dict(os.environ, {"SB_AGENT_CODEX_LIGHTWEIGHT": "1"}):
            self.assertTrue(m.native_prompt_ready("OpenAI Codex directory: /x ❯"))
            self.assertFalse(m.native_prompt_ready("OpenAI Codex directory: /x"))

    def test_native_prompt_ready_codex_0173(self):
        with mock.patch.dict(os.environ, {"SB_AGENT_CODEX_LIGHTWEIGHT": "0"}):
            loading = m.strip_ansi(CODEX_0173_LOADING)
            self.assertFalse(m.native_prompt_ready(loading))  # composer drawn, config still loading
            self.assertTrue(m.native_prompt_ready(loading + m.strip_ansi(CODEX_0173_LOADED)))
            self.assertFalse(m.native_prompt_ready("OpenAI Codex\npermissions: YOLO mode"))  # no composer glyph yet
            # the loading frame's composer does not count once the header arrives after it
            self.assertFalse(m.native_prompt_ready(loading + "  permissions: YOLO mode"))
            busy = loading + m.strip_ansi(CODEX_0173_LOADED) + m.strip_ansi("\x1b]7501;state=busy:app=codex\x1b\\")
            self.assertFalse(m.native_prompt_ready(busy))  # Codex reports it is not idle
            self.assertTrue(m.native_prompt_ready("OpenAI Codex\npermissions: x\n› Ask"))  # no state reported
        with mock.patch.dict(os.environ, {"SB_AGENT_CODEX_LIGHTWEIGHT": "1"}):
            self.assertTrue(m.native_prompt_ready(m.strip_ansi(CODEX_0173_LOADING + CODEX_0173_LOADED)))

    def test_codex_state_reads_the_osc_7501_payload_left_by_strip_ansi(self):
        self.assertIsNone(m.codex_state("no state here"))
        plain = m.strip_ansi("\x1b]7501;state=working:app=codex\x1b\\ x \x1b]7501;state=idle:app=codex\x1b\\")
        self.assertIn("7501;state=idle:app=codex", plain)  # strip_ansi keeps the OSC payload
        self.assertEqual(m.codex_state(plain), "idle")
        self.assertEqual(m.codex_state(plain + " 7501;state=working:app=codex"), "working")

    def test_native_prompt_ready_ignores_a_state_from_before_the_header(self):
        loading = m.strip_ansi(CODEX_0173_LOADING)
        loaded = m.strip_ansi(CODEX_0173_LOADED)
        stale_idle = loading + "7501;state=idle:app=codex " + loaded.replace("7501;state=idle:app=codex", "")
        with mock.patch.dict(os.environ, {"SB_AGENT_CODEX_LIGHTWEIGHT": "0"}):
            self.assertTrue(m.native_prompt_ready(stale_idle))
            self.assertFalse(m.native_prompt_ready(stale_idle + " 7501;state=working:app=codex"))
            self.assertTrue(m.native_prompt_ready(stale_idle + " 7501;state=working:app=codex 7501;state=idle:app=codex"))

    def test_submit_allowed(self):
        f = m.submit_allowed
        self.assertTrue(f(2.0, 1.0, None, False, None, False))
        self.assertFalse(f(1.5, 1.0, None, False, None, False))     # under a second since typing, not visible
        self.assertTrue(f(1.5, 1.0, None, False, "idle", True))     # visible: no need to wait
        self.assertFalse(f(1.5, 1.0, 1.0, False, None, True))       # a dialog was answered under a second ago
        self.assertFalse(f(9.0, 1.0, None, True, None, True))       # hook confirmation pending
        self.assertFalse(f(9.0, 1.0, None, False, "working", True))  # busy
        self.assertTrue(f(11.0, 1.0, None, False, "working", True))  # busy past BUSY_HOLD: Codex queues it
        self.assertFalse(f(9.0, None, None, False, None, False))    # never typed, not visible

    def test_env_int(self):
        with mock.patch.dict(os.environ, {"X_T": "7"}):
            self.assertEqual(m.env_int("X_T", 3), 7)
        err = io.StringIO()
        with mock.patch.dict(os.environ, {"X_T": "1.5"}), contextlib.redirect_stderr(err):
            self.assertEqual(m.env_int("X_T", 3), 3)
        self.assertIn("X_T='1.5' is not an integer; using 3", err.getvalue())

    def test_stream_text_and_screen_summary(self):
        self.assertEqual(m.stream_text("\x1b[1ma\rb\x1b[0m"), "a\nb")
        self.assertEqual(m.screen_summary("a\r\n  b\x1b[2K c", limit=3), "b c")

    def test_activity_fingerprint_ignores_noise(self):
        a = m.activity_fingerprint("\x1b[2mWorking (3s • esc to interrupt)\x1b[0m ⠋ real text 12/40")
        b = m.activity_fingerprint("Working (9s • esc to interrupt) ⠙ real text 33/40")
        self.assertEqual(a, b)
        self.assertIn("realtext", a)
        self.assertNotEqual(a, m.activity_fingerprint("other text"))
        self.assertEqual(len(m.activity_fingerprint("x" * 20000)), 8000)

    def test_stop_hook_predicates(self):
        self.assertTrue(m.stop_hooks_active("runningstophook"))
        self.assertFalse(m.stop_hooks_active("running"))
        self.assertFalse(m.stop_hooks_active("stophook"))
        self.assertTrue(m.stop_hooks_completed("ranstophook"))
        self.assertTrue(m.stop_hooks_completed("workedfor3s"))
        self.assertFalse(m.stop_hooks_completed("ran"))
        self.assertFalse(m.stop_hooks_completed("stophook"))

    def test_completion_prompt_returned(self):
        self.assertTrue(m.completion_prompt_returned("Use /skills to list available skills"))
        self.assertTrue(m.completion_prompt_returned("Ran 1 Stop hook"))
        self.assertTrue(m.completion_prompt_returned("Worked for 3s"))
        self.assertFalse(m.completion_prompt_returned("still going ›"))
        self.assertFalse(m.completion_prompt_returned("Running Stop hook"))  # glyph missing
        self.assertTrue(m.completion_prompt_returned("Running Stop hook ❯"))


class TranscriptAndStdoutTest(unittest.TestCase):
    def test_append_transcript(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "t.bin")
            m.append_transcript("", b"ignored")
            self.assertFalse(os.path.exists(p))
            m.append_transcript(p, b"ab")
            m.append_transcript(p, b"cd")
            self.assertEqual(Path(p).read_bytes(), b"abcd")

    def test_redirect_stdout_to_devnull(self):
        with tempfile.TemporaryFile() as sink:
            fake = mock.Mock()
            fake.fileno.return_value = sink.fileno()
            saved = os.dup(sink.fileno())
            try:
                with mock.patch.object(sys, "stdout", fake):
                    m.redirect_stdout_to_devnull()
                    os.write(sink.fileno(), b"gone")
            finally:
                os.dup2(saved, sink.fileno())
                os.close(saved)
            sink.seek(0)
            self.assertEqual(sink.read(), b"")

    def test_redirect_stdout_swallows_oserror(self):
        with mock.patch.object(m.os, "open", side_effect=OSError("no")):
            self.assertIsNone(m.redirect_stdout_to_devnull())

    def test_redirect_stdout_closes_fd_even_if_dup2_fails(self):
        closed = []
        with mock.patch.object(m.os, "open", return_value=77), \
                mock.patch.object(m.os, "dup2", side_effect=OSError("bad")), \
                mock.patch.object(m.os, "close", side_effect=closed.append), \
                mock.patch.object(sys, "stdout", mock.Mock(fileno=lambda: 1)):
            m.redirect_stdout_to_devnull()
        self.assertEqual(closed, [77])

    def _stdout(self, write_exc=None):
        buf = io.BytesIO()
        out = mock.Mock()
        out.buffer = mock.Mock()
        if write_exc:
            out.buffer.write.side_effect = write_exc
        else:
            out.buffer.write.side_effect = buf.write
        return out, buf

    def test_forward_stdout_disabled(self):
        out, buf = self._stdout()
        with mock.patch.object(sys, "stdout", out):
            self.assertFalse(m.forward_stdout(b"x", False))
        self.assertEqual(buf.getvalue(), b"")

    def test_forward_stdout_writes_and_flushes(self):
        out, buf = self._stdout()
        with mock.patch.object(sys, "stdout", out):
            self.assertTrue(m.forward_stdout(b"hello", True))
        self.assertEqual(buf.getvalue(), b"hello")
        out.buffer.flush.assert_called_once()

    def test_forward_stdout_broken_pipe_disables(self):
        out, _ = self._stdout(BrokenPipeError())
        with mock.patch.object(sys, "stdout", out), \
                mock.patch.object(m, "redirect_stdout_to_devnull") as red:
            self.assertFalse(m.forward_stdout(b"x", True))
        red.assert_called_once()

    def test_forward_stdout_epipe_oserror_disables(self):
        exc = OSError("pipe")  # plain OSError (not the BrokenPipeError subclass) carrying EPIPE
        exc.errno = errno.EPIPE
        out, _ = self._stdout(exc)
        with mock.patch.object(sys, "stdout", out), \
                mock.patch.object(m, "redirect_stdout_to_devnull") as red:
            self.assertFalse(m.forward_stdout(b"x", True))
        red.assert_called_once()

    def test_forward_stdout_other_oserror_propagates(self):
        out, _ = self._stdout(OSError(errno.ENOSPC, "full"))
        with mock.patch.object(sys, "stdout", out), \
                mock.patch.object(m, "redirect_stdout_to_devnull") as red:
            with self.assertRaises(OSError):
                m.forward_stdout(b"x", True)
        red.assert_not_called()


class TerminalQueryTest(unittest.TestCase):
    def _answers(self, chunk):
        written = []
        with mock.patch.object(m.os, "write", lambda fd, data: written.append((fd, data))):
            m.answer_terminal_queries(9, chunk)
        return written

    def test_each_query(self):
        self.assertEqual(self._answers(b"\x1b[6n"), [(9, b"\x1b[1;1R")])
        self.assertEqual(self._answers(b"\x1b]10;?\x1b\\"), [(9, b"\x1b]10;rgb:ffff/ffff/ffff\x1b\\")])
        self.assertEqual(self._answers(b"\x1b]11;?\x1b\\"), [(9, b"\x1b]11;rgb:0000/0000/0000\x1b\\")])
        self.assertEqual(self._answers(b"\x1b[c"), [(9, b"\x1b[?1;2c")])
        self.assertEqual(self._answers(b"\x1b[?u"), [(9, b"\x1b[?0u")])

    def test_no_query_no_write_and_multiple_in_order(self):
        self.assertEqual(self._answers(b"plain"), [])
        out = self._answers(b"\x1b[?u\x1b[6n")
        self.assertEqual([d for _, d in out], [b"\x1b[1;1R", b"\x1b[?0u"])


class ChildReturncodeTest(unittest.TestCase):
    def _rc(self, result=None, exc=None):
        with mock.patch.object(m.os, "waitpid", side_effect=exc, return_value=result):
            return m.child_returncode(1)

    def test_variants(self):
        self.assertEqual(self._rc(exc=ChildProcessError()), (True, 0))
        self.assertEqual(self._rc((0, 0)), (False, None))
        self.assertEqual(self._rc((1, 3 << 8)), (True, 3))
        self.assertEqual(self._rc((1, signal.SIGKILL)), (True, 128 + signal.SIGKILL))
        self.assertEqual(self._rc((1, 0x137F)), (True, 1))  # stopped, neither exited nor signaled

    def test_real_child(self):
        pid = os.fork()
        if pid == 0:
            os._exit(7)
        for _ in range(200):
            exited, rc = m.child_returncode(pid)
            if exited:
                break
            import time
            time.sleep(0.01)
        self.assertEqual((exited, rc), (True, 7))


class TerminateChildTest(unittest.TestCase):
    def _run(self, returncodes, kill_exc=None, killpg_exc=None, waitpid_exc=None):
        sigs = []
        clock = {"t": 0.0}

        def kill(pid, sig):
            sigs.append(("kill", sig))
            if kill_exc:
                raise kill_exc

        def killpg(pid, sig):
            sigs.append(("killpg", sig))
            if killpg_exc:
                raise killpg_exc

        def sleep(s):
            clock["t"] += 1.0

        rcs = iter(returncodes)
        with mock.patch.object(m.os, "kill", kill), mock.patch.object(m.os, "killpg", killpg), \
                mock.patch.object(m.time, "monotonic", lambda: clock["t"]), \
                mock.patch.object(m.time, "sleep", sleep), \
                mock.patch.object(m, "child_returncode", lambda pid: next(rcs, (False, None))), \
                mock.patch.object(m.os, "waitpid", side_effect=waitpid_exc, return_value=(0, 0)) as wp:
            m.terminate_child(5, grace=3.0)
        return sigs, wp

    def test_exits_after_sigterm(self):
        sigs, wp = self._run([(False, None), (True, 0)])
        self.assertEqual(sigs, [("kill", signal.SIGTERM), ("killpg", signal.SIGTERM)])
        wp.assert_not_called()

    def test_escalates_to_sigkill(self):
        sigs, wp = self._run([(False, None)] * 3 + [(True, 0)])
        self.assertIn(("kill", signal.SIGKILL), sigs)
        self.assertEqual(sigs[0], ("kill", signal.SIGTERM))
        wp.assert_not_called()

    def test_gives_up_after_sigkill_with_final_waitpid(self):
        sigs, wp = self._run([(False, None)] * 50)
        self.assertEqual([s for s in sigs if s[1] == signal.SIGKILL],
                         [("kill", signal.SIGKILL), ("killpg", signal.SIGKILL)])
        wp.assert_called_once_with(5, os.WNOHANG)

    def test_final_waitpid_childprocesserror_is_swallowed(self):
        self._run([(False, None)] * 50, waitpid_exc=ChildProcessError())

    def test_signal_errors_are_swallowed(self):
        sigs, _ = self._run([(True, 0)], kill_exc=ProcessLookupError(), killpg_exc=PermissionError())
        self.assertEqual(sigs, [("kill", signal.SIGTERM), ("killpg", signal.SIGTERM)])


# --------------------------------------------------------------------------- main()


class Script:
    """Scripted terminal: one step per main-loop iteration."""

    def __init__(self, steps, start=0.0):
        self.steps = steps
        self.start = start
        self.calls = 0
        self.cur = {}
        self.writes = []
        self.write_steps = []  # index of the step each write happened in
        self.terminated = []
        self.closed = []
        self.sleeps = []

    def monotonic(self):
        n = self.calls
        self.calls += 1
        if n == 0:
            return self.start
        if n > len(self.steps):
            raise RuntimeError("script exhausted: main loop did not terminate")
        self.cur = self.steps[n - 1]
        return self.cur["now"]

    def select(self, rl, wl, xl, timeout=None):
        return ([FAKE_FD], [], []) if self.cur.get("read") is not None else ([], [], [])

    def read(self, fd, n):
        value = self.cur["read"]
        if isinstance(value, BaseException):
            raise value
        return value

    def write(self, fd, data):
        self.writes.append(data)
        self.write_steps.append(self.calls - 1)
        return len(data)

    def rc(self, pid):
        return self.cur.get("rc", (False, None))


def step(now, read=None, rc=None):
    d = {"now": now}
    if read is not None:
        d["read"] = read
    if rc is not None:
        d["rc"] = rc
    return d


class MainBase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.prompt = self.tmp / "prompt.txt"
        self.prompt.write_text(PROMPT_TEXT.decode(), encoding="utf-8")
        self.transcript = self.tmp / "transcript.bin"
        self.base_env = {
            "CODEX_BIN": "/fake/codex",
            "CODEX_WORK_DIR": str(self.tmp),
            "CODEX_PROMPT_FILE": str(self.prompt),
            "CODEX_TRANSCRIPT_FILE": str(self.transcript),
        }

    def env(self, **extra):
        keys = [k for k in os.environ if k.startswith(("CODEX_", "SB_E2E", "SB_AGENT_CODEX"))]
        env = {k: v for k, v in os.environ.items() if k not in keys}
        env.update(self.base_env)
        env.update(extra)
        return env

    def run_main(self, steps, start=0.0, ioctl_exc=None, fcntl_exc=None, close_exc=None, **env_extra):
        s = Script(steps, start)
        stderr = io.StringIO()
        forwarded = []

        def close(fd):
            s.closed.append(fd)
            if close_exc:
                raise close_exc

        def forward(chunk, enabled):
            forwarded.append(chunk)
            return enabled

        with mock.patch.dict(os.environ, self.env(**env_extra), clear=True), \
                mock.patch.object(m.pty, "fork", return_value=(FAKE_PID, FAKE_FD)), \
                mock.patch.object(m.fcntl, "ioctl", side_effect=ioctl_exc), \
                mock.patch.object(m.fcntl, "fcntl", side_effect=fcntl_exc, return_value=0), \
                mock.patch.object(m.time, "monotonic", s.monotonic), \
                mock.patch.object(m.time, "sleep", s.sleeps.append), \
                mock.patch.object(m.select, "select", s.select), \
                mock.patch.object(m.os, "read", s.read), \
                mock.patch.object(m.os, "write", s.write), \
                mock.patch.object(m.os, "close", close), \
                mock.patch.object(m, "child_returncode", s.rc), \
                mock.patch.object(m, "terminate_child", lambda pid, **k: s.terminated.append(pid)), \
                mock.patch.object(m, "forward_stdout", forward), \
                contextlib.redirect_stderr(stderr):
            try:
                rc = m.main()
            except BaseException as exc:  # noqa: BLE001 - returned for assertion
                rc = exc
        s.stderr = stderr.getvalue()
        s.forwarded = forwarded
        return rc, s


class MainArgumentsTest(MainBase):
    def child_args(self, **env_extra):
        calls = []
        with mock.patch.dict(os.environ, self.env(**env_extra), clear=True), \
                mock.patch.object(m.pty, "fork", return_value=(0, FAKE_FD)), \
                mock.patch.object(m.os, "chdir", side_effect=lambda p: calls.append(("chdir", p))), \
                mock.patch.object(m.os, "execvpe", side_effect=lambda *a: calls.append(("exec", a))):
            with self.assertRaises(SystemExit) as cm:
                m.main()
        self.assertEqual(cm.exception.code, 127)
        self.assertEqual(calls[0], ("chdir", str(self.tmp)))
        _, (cli, args, env) = calls[1]
        return cli, args, env

    def test_missing_required_env_returns_2(self):
        for missing in ("CODEX_BIN", "CODEX_WORK_DIR", "CODEX_PROMPT_FILE"):
            env = self.env()
            env[missing] = ""
            err = io.StringIO()
            with mock.patch.dict(os.environ, env, clear=True), contextlib.redirect_stderr(err):
                self.assertEqual(m.main(), 2)
            self.assertIn("CODEX_BIN, CODEX_WORK_DIR, and CODEX_PROMPT_FILE must be set", err.getvalue())

    def test_cli_falls_back_to_codex_cli_variable(self):
        env = self.env(CODEX_CLI="/alt/codex")
        del env["CODEX_BIN"]
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(m.pty, "fork", return_value=(0, FAKE_FD)), \
                mock.patch.object(m.os, "chdir"), \
                mock.patch.object(m.os, "execvpe") as ex:
            with self.assertRaises(SystemExit):
                m.main()
        self.assertEqual(ex.call_args[0][0], "/alt/codex")

    def test_default_arguments_include_prompt_last(self):
        cli, args, env = self.child_args()
        self.assertEqual(cli, "/fake/codex")
        self.assertEqual(args[:6], ["/fake/codex", "--cd", str(self.tmp), "--no-alt-screen",
                                    "--sandbox", "danger-full-access"])
        self.assertEqual(args[-1], self.prompt.read_text())
        self.assertEqual(len(args), 7)
        self.assertEqual(env["TERM"], "xterm-256color")

    def test_all_options(self):
        _, args, _ = self.child_args(
            CODEX_SANDBOX_MODE="read-only", CODEX_BYPASS="1", CODEX_BYPASS_HOOK_TRUST="1",
            CODEX_MODEL="gpt-x", CODEX_MODEL_PROVIDER="prov", CODEX_REASONING_EFFORT="high",
            CODEX_EXPERIMENTAL_USE_EXEC_COMMAND_TOOL="true")
        self.assertEqual(args[4:6], ["--sandbox", "read-only"])
        self.assertIn("--dangerously-bypass-approvals-and-sandbox", args)
        self.assertIn("--dangerously-bypass-hook-trust", args)
        self.assertEqual(args[args.index("--model") + 1], "gpt-x")
        configs = [args[i + 1] for i, a in enumerate(args) if a == "--config"]
        self.assertEqual(configs, ["model_provider=prov", "model_reasoning_effort=high",
                                   "experimental_use_exec_command_tool=true"])
        self.assertEqual(args[-1], self.prompt.read_text())

    def test_interactive_prompt_input_omits_prompt_argument(self):
        _, args, _ = self.child_args(CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertNotIn(self.prompt.read_text(), args)

    def test_enterprise_matrix_forces_hook_trust_flags(self):
        _, args, _ = self.child_args(SB_E2E_ENTERPRISE_MATRIX="1")
        self.assertIn("--dangerously-bypass-hook-trust", args)
        _, args, _ = self.child_args(SB_E2E_ENTERPRISE_MATRIX="1", CODEX_BYPASS_HOOK_TRUST="1",
                                     CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual(args.count("--dangerously-bypass-hook-trust"), 1)

    def test_child_environment_is_sanitized(self):
        with mock.patch.dict(os.environ, {"CODEX_THREAD_ID": "abc"}):
            _, _, env = self.child_args()
        self.assertNotIn("CODEX_THREAD_ID", env)


class MainLoopTest(MainBase):
    def test_hard_timeout(self):
        rc, s = self.run_main([step(10)], CODEX_INTERACTIVE_TIMEOUT="10")
        self.assertEqual(rc, 1)
        self.assertIn("hard timeout (10s) exceeded", s.stderr)
        self.assertEqual(s.terminated, [FAKE_PID])
        self.assertEqual(s.closed, [FAKE_FD])

    def test_pty_setup_failures_are_tolerated(self):
        rc, s = self.run_main([step(10)], ioctl_exc=OSError("ioctl"), fcntl_exc=OSError("fcntl"),
                              CODEX_INTERACTIVE_TIMEOUT="10")
        self.assertEqual(rc, 1)

    def test_eagain_continues_then_idle_watchdog(self):
        again = OSError(errno.EAGAIN, "again")
        rc, s = self.run_main([step(1, again), step(6, again)], CODEX_INTERACTIVE_IDLE_TIMEOUT="5")
        self.assertEqual(rc, 1)
        self.assertIn("no substantive Codex PTY output for 5s (idle watchdog)", s.stderr)
        self.assertEqual(s.terminated, [FAKE_PID])

    def test_other_read_error_propagates_and_closes_fd(self):
        rc, s = self.run_main([step(1, OSError(errno.EBADF, "bad"))], close_exc=OSError("closed"))
        self.assertIsInstance(rc, OSError)
        self.assertEqual(rc.errno, errno.EBADF)
        self.assertEqual(s.closed, [FAKE_FD])

    def test_eof_returns_child_status(self):
        rc, s = self.run_main([step(1, b""), ], )
        self.assertEqual(rc, 0)  # child never reapable within the grace period -> 0
        self.assertEqual(len(s.sleeps), 40)
        self.assertEqual(s.closed, [FAKE_FD])  # closed once, before the reap wait
        rc, s = self.run_main([step(1, b"", rc=(True, 6))], close_exc=OSError("closed"))
        self.assertEqual(rc, 6)  # a failing close is ignored and not retried
        self.assertEqual(s.closed, [FAKE_FD])
        rc, s = self.run_main([step(1, b"", rc=(True, 5))])
        self.assertEqual(rc, 5)
        rc, s = self.run_main([step(1, b"", rc=(True, None))])
        self.assertEqual(rc, 0)

    def test_eof_waits_for_child_to_become_reapable(self):
        # macOS reports EOF (not EIO) and the child may be reapable only after the master closes.
        outcomes = iter([(False, None), (False, None), (True, 3)])
        with mock.patch.object(Script, "rc", lambda self, pid: next(outcomes)):
            rc, s2 = self.run_main([step(1, b"")])
        self.assertEqual(rc, 3)
        self.assertEqual(s2.sleeps, [0.05, 0.05])
        self.assertEqual(s2.closed, [FAKE_FD])

    def test_pty_eio_when_child_exits_is_treated_as_eof(self):
        # Linux reports EIO (not EOF) on the master once the child side is closed.
        eio = OSError(errno.EIO, "Input/output error")
        rc, s = self.run_main([step(1, eio, rc=(True, 3))])
        self.assertEqual(rc, 3)
        self.assertEqual(s.closed, [FAKE_FD])
        rc, s = self.run_main([step(1, eio, rc=(True, None))])
        self.assertEqual(rc, 0)

    def test_pty_eio_waits_for_child_to_become_reapable(self):
        eio = OSError(errno.EIO, "Input/output error")
        outcomes = iter([(False, None), (False, None), (True, 9)])
        sleeps = []
        steps = [step(1, eio)]
        s = Script(steps)
        with mock.patch.dict(os.environ, self.env(), clear=True), \
                mock.patch.object(m.pty, "fork", return_value=(FAKE_PID, FAKE_FD)), \
                mock.patch.object(m.fcntl, "ioctl"), mock.patch.object(m.fcntl, "fcntl", return_value=0), \
                mock.patch.object(m.time, "monotonic", s.monotonic), \
                mock.patch.object(m.time, "sleep", sleeps.append), \
                mock.patch.object(m.select, "select", s.select), mock.patch.object(m.os, "read", s.read), \
                mock.patch.object(m.os, "write", s.write), mock.patch.object(m.os, "close", lambda fd: None), \
                mock.patch.object(m, "child_returncode", lambda pid: next(outcomes)), \
                mock.patch.object(m, "forward_stdout", lambda c, e: e):
            self.assertEqual(m.main(), 9)
        self.assertEqual(sleeps, [0.05, 0.05])

    def test_pty_eio_with_unreapable_child_terminates_it_and_fails(self):
        eio = OSError(errno.EIO, "Input/output error")
        sleeps = []
        terminated = []
        s = Script([step(1, eio)])
        with mock.patch.dict(os.environ, self.env(), clear=True), \
                mock.patch.object(m.pty, "fork", return_value=(FAKE_PID, FAKE_FD)), \
                mock.patch.object(m.fcntl, "ioctl"), mock.patch.object(m.fcntl, "fcntl", return_value=0), \
                mock.patch.object(m.time, "monotonic", s.monotonic), \
                mock.patch.object(m.time, "sleep", sleeps.append), \
                mock.patch.object(m.select, "select", s.select), mock.patch.object(m.os, "read", s.read), \
                mock.patch.object(m.os, "write", s.write), mock.patch.object(m.os, "close", lambda fd: None), \
                mock.patch.object(m, "child_returncode", lambda pid: (False, None)), \
                mock.patch.object(m, "terminate_child", lambda pid, **k: terminated.append(pid)), \
                mock.patch.object(m, "forward_stdout", lambda c, e: e), \
                contextlib.redirect_stderr(io.StringIO()) as err:
            rc = m.main()
        self.assertEqual(rc, 1)
        self.assertEqual(terminated, [FAKE_PID])
        self.assertEqual(len(sleeps), 40)
        self.assertIn("did not exit", err.getvalue())

    def test_child_exit_between_reads(self):
        rc, s = self.run_main([step(1, rc=(True, 4))])
        self.assertEqual(rc, 4)
        rc, s = self.run_main([step(1, rc=(True, 0))])
        self.assertEqual(rc, 0)

    def test_idle_watchdog_without_reads(self):
        rc, s = self.run_main([step(1), step(6)], CODEX_INTERACTIVE_IDLE_TIMEOUT="5")
        self.assertEqual(rc, 1)
        self.assertIn("idle watchdog", s.stderr)

    def test_chunk_is_answered_logged_and_forwarded(self):
        chunk = b"\x1b[6nhello"
        rc, s = self.run_main([step(1, chunk), step(2, b""), ])
        self.assertEqual(s.writes[0], b"\x1b[1;1R")
        self.assertEqual(self.transcript.read_bytes(), chunk)
        self.assertEqual(s.forwarded, [chunk])

    def test_noise_only_output_does_not_count_as_activity(self):
        rc, s = self.run_main([step(3, b"1/2"), step(6, b"\n")], CODEX_INTERACTIVE_IDLE_TIMEOUT="5")
        self.assertEqual(rc, 1)
        self.assertIn("idle watchdog", s.stderr)

    def test_real_output_resets_idle_clock(self):
        rc, s = self.run_main([step(3, b"real text"), step(6, b"more text"), step(7, b"")],
                              CODEX_INTERACTIVE_IDLE_TIMEOUT="5")
        self.assertEqual(rc, 0)

    def test_continue_anyway_prompt_is_confirmed(self):
        rc, s = self.run_main([step(1, b"Continue anyway? [y/N]: "), step(2, b"")])
        self.assertIn(b"y\r", s.writes)

    def test_model_selection_prompt_picks_existing_model(self):
        for text in (b"Choose how you'd like to proceed\nUse existing model", b"Try new model\nUse existing model"):
            rc, s = self.run_main([step(1, text), step(2, b"")])
            self.assertIn(b"\x1b[B\r", s.writes)
        rc, s = self.run_main([step(1, b"Choose how you would like\nUse existing model"), step(2, b"")])
        self.assertIn(b"\x1b[B\r", s.writes)
        rc, s = self.run_main([step(1, b"Try new model only"), step(2, b"")])
        self.assertNotIn(b"\x1b[B\r", s.writes)

    RATE_LIMIT_POPUP = (
        b"Approaching rate limits\r\nSwitch to gpt-6-luna for lower credit usage?\r\n"
        b"> 1. Switch to gpt-6-luna                   Fast and affordable model for easier\r\n"
        b"  2. Keep current model\r\n"
        b"  3. Keep current model (never show again)  Hide future rate limit reminders\r\n"
        b"enter select \xc2\xb7 esc back"
    )

    def test_rate_limit_popup_keeps_the_current_model(self):
        steps = [step(1, READY + PROMPT_TEXT), step(2, b"working on it"), step(3, self.RATE_LIMIT_POPUP), step(3.1, b"")]
        rc, s = self.run_main(steps)
        self.assertEqual(s.writes, [b"\r", b"\x1b[B\r"])  # submit, then option 2: keep current model

    def test_rate_limit_text_without_the_menu_is_left_alone(self):
        rc, s = self.run_main([step(1, READY + PROMPT_TEXT), step(2, b"Approaching rate limits"), step(2.1, b"")])
        self.assertEqual(s.writes, [b"\r"])
        # prose naming both phrases (this repository's CHANGELOG does) is not the menu
        prose = b"answered: Approaching rate limits - switch model? popup gets Keep current model"
        rc, s = self.run_main([step(1, READY + PROMPT_TEXT), step(2, prose), step(2.1, b"")])
        self.assertEqual(s.writes, [b"\r"])

    def test_workspace_trust_prompt(self):
        text = b"Do you trust the contents of this directory?"
        rc, s = self.run_main([step(1, text)])
        self.assertEqual(rc, 1)
        self.assertIn("interactive workspace trust prompt surfaced", s.stderr)
        rc, s = self.run_main([step(1, text), step(2, b"")], CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual(s.writes, [b"\r"])

    def test_hook_trust_review_without_auto_trust_fails(self):
        rc, s = self.run_main([step(1, b"Hooks need review")])
        self.assertEqual(rc, 1)
        self.assertIn("interactive hook trust review surfaced", s.stderr)
        rc, s = self.run_main([step(1, b"Trust all and continue")])
        self.assertEqual(rc, 1)

    def test_hook_trust_review_auto_then_confirm(self):
        rc, s = self.run_main(
            [step(1, b"Hooks need review"), step(2, b"Press enter to confirm or esc to go back"), step(3, b"")],
            CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual(s.writes, [b"2\r", b"\x1b[B\r", b"\r"])

    def test_hook_confirm_text_ignored_unless_pending(self):
        rc, s = self.run_main([step(1, b"Press enter to confirm or esc to go back"), step(2, b"")])
        self.assertEqual(s.writes, [])

    def test_prompt_submission_and_completion(self):
        prompt_prefix = PROMPT_TEXT
        rc, s = self.run_main([
            step(1, READY + prompt_prefix),
            step(2, b"doing things"),
            step(3, b"Worked for 3s \xe2\x80\xba"),
        ])
        self.assertEqual(rc, 0)
        self.assertEqual(s.writes, [b"\r"])
        self.assertEqual(s.terminated, [FAKE_PID])

    def test_default_flow_waits_while_prompt_not_visible(self):
        rc, s = self.run_main([step(1, READY), step(2, b"")])
        self.assertEqual(s.writes, [])

    def test_interactive_input_types_prompt_then_submits_after_delay(self):
        rc, s = self.run_main([
            step(1, READY),
            step(1.5, b"x"),     # typed 0.5s ago, prompt not echoed yet: keep waiting
            step(2.5, b"y"),     # >= 1s since typing: submit
            step(3, b""),
        ], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])

    def test_interactive_input_submits_when_prompt_is_echoed(self):
        rc, s = self.run_main([
            step(1, READY),
            step(1.1, PROMPT_TEXT),
            step(2, b""),
        ], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])

    def test_empty_prompt_never_counts_as_visible(self):
        self.prompt.write_text("", encoding="utf-8")
        rc, s = self.run_main([step(1, READY), step(2, b"")])
        self.assertEqual(s.writes, [])

    def test_completion_requires_output_after_submit(self):
        # Prompt submitted; the completion marker alone (no post-submit output) is not trusted.
        rc, s = self.run_main([
            step(1, READY + PROMPT_TEXT),
            step(2, b"   \n"),                       # whitespace only: not substantive output
            step(3, b"Worked for 1s \xe2\x80\xba"),  # now substantive and complete
        ])
        self.assertEqual(rc, 0)

    def test_quiet_timeout_after_output(self):
        submit = READY + PROMPT_TEXT
        rc, s = self.run_main([step(1, submit), step(2, b"partial output"), step(3), step(8)],
                              CODEX_INTERACTIVE_QUIET_TIMEOUT="5")
        self.assertEqual(rc, 0)
        self.assertEqual(s.terminated, [FAKE_PID])

    def test_not_quiet_yet_keeps_waiting(self):
        submit = READY + PROMPT_TEXT
        rc, s = self.run_main([step(1, submit), step(2, b"partial output"), step(3), step(10)],
                              CODEX_INTERACTIVE_QUIET_TIMEOUT="5", CODEX_INTERACTIVE_TIMEOUT="10")
        self.assertEqual(rc, 1)  # ended by hard timeout, not by the quiet shortcut

    def test_ready_timeout_when_prompt_not_accepted(self):
        submit = READY + PROMPT_TEXT
        rc, s = self.run_main([step(1, submit), step(2), step(30)], CODEX_INTERACTIVE_READY_TIMEOUT="20")
        self.assertEqual(rc, 1)
        self.assertIn("timed out waiting for Codex to accept the submitted prompt", s.stderr)

    def test_waiting_for_cli_to_become_ready_loops(self):
        rc, s = self.run_main([step(5), step(25), step(26, b""), ], CODEX_INTERACTIVE_READY_TIMEOUT="20")
        self.assertEqual(rc, 0)
        self.assertEqual(s.terminated, [])

    def test_codex_0173_startup_gets_the_prompt_typed_and_submitted(self):
        rc, s = self.run_main([
            step(1, CODEX_0173_LOADING.encode()),
            step(2, CODEX_0173_LOADED.encode()),
            step(3.5, b"x"),
            step(4, b""),
        ], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])

    def test_codex_0173_split_frames_type_only_after_the_composer(self):
        half = CODEX_0173_LOADED.index("\x1b[7;1H")
        rc, s = self.run_main([
            step(1, CODEX_0173_LOADING.encode()),
            step(2, CODEX_0173_LOADED[:half].encode()),   # header without the redrawn composer: not ready
            step(3, CODEX_0173_LOADED[half:].encode()),   # composer redrawn: type
            step(3.5, b""),
        ], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes()])

    def test_prompt_is_submitted_when_codex_goes_quiet_after_the_paste(self):
        rc, s = self.run_main([
            step(1, (CODEX_0173_LOADING + CODEX_0173_LOADED).encode()),
            step(1.5),            # nothing new on screen
            step(2.1),            # >= 1s since typing: submit without waiting for output
            step(2.2, b""),
        ], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])

    def test_pasted_content_placeholder_counts_as_the_prompt_being_visible(self):
        rc, s = self.run_main([
            step(1, (CODEX_0173_LOADING + CODEX_0173_LOADED).encode()),
            step(1.2, "\x1b[7;1H› [Pasted Content 1015 chars]".encode()),
            step(1.3, b""),
        ], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])

    def test_pasted_content_before_typing_is_not_the_prompt(self):
        rc, s = self.run_main([step(1, READY + b" [Pasted Content 9 chars]"), step(1.1, b"")])
        self.assertEqual(s.writes, [])  # prompt-argument flow: nothing typed, so a paste marker proves nothing

    def test_startup_timeout_zero_disables_the_fail_fast(self):
        rc, s = self.run_main([step(5, b"banner"), step(500), step(501, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="0")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_startup_timeout_never_fires_before_the_ready_timeout(self):
        rc, s = self.run_main([step(5, b"banner"), step(50), step(51, b"")], CODEX_INTERACTIVE_PROMPT_INPUT="1",
                              CODEX_INTERACTIVE_STARTUP_TIMEOUT="10", CODEX_INTERACTIVE_READY_TIMEOUT="100")
        self.assertEqual((rc, s.terminated), (0, []))
        rc, s = self.run_main([step(5, b"banner"), step(101)], CODEX_INTERACTIVE_PROMPT_INPUT="1",
                              CODEX_INTERACTIVE_STARTUP_TIMEOUT="10", CODEX_INTERACTIVE_READY_TIMEOUT="100")
        self.assertIn("within 100s", s.stderr)

    def test_an_answered_startup_prompt_restarts_the_startup_clock(self):
        rc, s = self.run_main([step(170, b"Continue anyway? [y/n]: "), step(300), step(301, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="180")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_startup_failure_shows_screen_text_cleared_by_a_prompt_handler(self):
        rc, s = self.run_main([step(5, b"Some banner "), step(6, b"Continue anyway? [y/n]: "), step(200)],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="180")
        self.assertEqual(rc, 1)
        self.assertIn("Some banner", s.stderr)

    TYPED = (CODEX_0173_LOADING + CODEX_0173_LOADED).encode()
    WORKING = b"\x1b]7501;state=working:app=codex\x1b\\"
    IDLE = b"\x1b]7501;state=idle:app=codex\x1b\\"

    def test_timed_submit_waits_while_codex_reports_busy(self):
        rc, s = self.run_main([step(1, self.TYPED), step(1.5, self.WORKING), step(5), step(5.1, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes()])  # typed, never submitted while busy

    def test_a_busy_state_holds_enter_only_for_the_busy_hold(self):
        rc, s = self.run_main([step(1, self.TYPED), step(1.5, self.WORKING), step(10.9), step(11.0), step(11.1, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])
        self.assertEqual(s.write_steps[1], 4)  # at 11.0 = typed (1.0) + BUSY_HOLD, not at 10.9

    def test_prompt_is_submitted_once_codex_is_idle_again(self):
        rc, s = self.run_main([step(1, self.TYPED), step(1.5, self.WORKING), step(5), step(6, self.IDLE), step(6.1, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"\r"])

    def test_timed_submit_waits_a_second_after_an_answered_dialog(self):
        steps = [step(1, self.TYPED), step(1.5, b"Continue anyway? [y/n]: "), step(2.2), step(2.3, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"y\r"])  # no stray Enter into the next screen
        steps = [step(1, self.TYPED), step(1.5, b"Continue anyway? [y/n]: "), step(2.6), step(2.7, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"y\r", b"\r"])

    def test_timed_submit_never_fires_into_a_pending_hook_confirmation(self):
        rc, s = self.run_main([step(1, self.TYPED), step(1.2, b"Hooks need review"), step(3), step(3.1, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"2\r", b"\x1b[B\r"])

    def test_typed_prompt_that_never_gets_submitted_fails_fast(self):
        # a hook-trust confirmation that never resolves keeps Enter back
        rc, s = self.run_main([step(1, self.TYPED), step(1.5, b"Hooks need review"), step(182)],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="180",
                              CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual((rc, s.terminated), (1, [FAKE_PID]))
        self.assertIn("never became idle to submit it within 180s", s.stderr)

    def test_a_prompt_rejected_as_a_command_fails_fast(self):
        rc, s = self.run_main([step(1, self.TYPED), step(2.1), step(2.5, b"Unrecognized command '/sb'. Type \"/\" for a list")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual((rc, s.terminated), (1, [FAKE_PID]))
        self.assertIn("Codex rejected the prompt as a command", s.stderr)
        self.assertIn("Unrecognized command", s.stderr)

    # Codex redraws with cursor moves and a bare \r; a later \r in the same read must not hide what came before.
    CR_NOISE = b"\r\x1b[2K\x1b[9;1H  Update available! 0.173.0 -> 0.174.0"

    def test_readiness_survives_a_carriage_return_in_the_same_read(self):
        rc, s = self.run_main([step(1, self.TYPED + self.CR_NOISE), step(1.1, b"")], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes()])

    def test_busy_state_survives_a_carriage_return_in_the_same_read(self):
        rc, s = self.run_main([step(1, self.TYPED), step(1.5, self.WORKING + self.CR_NOISE), step(5), step(5.1, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes()])  # still busy: never submitted

    def test_a_composer_character_split_across_reads_is_decoded(self):
        data = self.TYPED
        cut = data.rindex("›".encode()) + 1  # inside the 3-byte character
        rc, s = self.run_main([step(1, data[:cut]), step(1.1, data[cut:]), step(1.2, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes()])

    def test_a_rejection_followed_by_a_carriage_return_in_the_same_read_fails_fast(self):
        rejected = b"\x1b[9;1H\xe2\x96\xa0 Unrecognized command '/sb'. Type \"/\" for a list" + b" " * 280 + self.CR_NOISE
        rc, s = self.run_main([step(1, self.TYPED), step(2.1), step(2.5, rejected)], CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual((rc, s.terminated), (1, [FAKE_PID]))
        self.assertIn("Unrecognized command '/sb'", s.stderr)

    def test_a_dollar_skill_rejection_fails_fast(self):
        rc, s = self.run_main([step(1, self.TYPED), step(2.1), step(2.5, b"Unrecognized command '$sb'")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(rc, 1)

    def test_model_output_mentioning_the_words_is_not_a_rejection(self):
        steps = [step(1, self.TYPED), step(2.1), step(2.5, b"the docs say Unrecognized command is shown"), step(2.6, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_a_rejection_line_after_the_model_started_is_not_a_rejection(self):
        steps = [step(1, self.TYPED), step(2.1), step(2.5, self.WORKING), step(3, b"Unrecognized command '/x'"), step(3.1, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_a_rejection_line_long_after_the_submit_is_not_a_rejection(self):
        steps = [step(1, self.TYPED), step(2.1), step(2.5, b"output"), step(30, b"Unrecognized command '/x'"), step(30.1, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_QUIET_TIMEOUT="100")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_a_prompt_that_contains_the_phrase_is_never_judged_rejected(self):
        self.prompt.write_text("Explain Unrecognized command '/sb' errors", encoding="utf-8")
        steps = [step(1, self.TYPED), step(2.1), step(2.5, b"Unrecognized command '/sb' errors"), step(2.6, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_in_read_submit_waits_a_second_after_an_answered_dialog(self):
        redraw = CODEX_0173_LOADED.encode() + b" " + PROMPT_TEXT
        steps = [step(1, self.TYPED), step(1.2, b"Continue anyway? [y/n]: "), step(1.4, redraw), step(1.5, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"y\r"])
        steps = [step(1, self.TYPED), step(1.2, b"Continue anyway? [y/n]: "), step(2.3, redraw), step(2.4, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"y\r", b"\r"])

    def test_in_read_submit_never_fires_into_a_pending_hook_confirmation(self):
        steps = [step(1, self.TYPED), step(1.2, b"Hooks need review"), step(2.5, b"Press enter to confirm or esc to go back "),
                 step(2.6, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"2\r", b"\x1b[B\r", b"\r"])  # the confirm only

    def test_a_ready_composer_clears_a_hook_confirmation_that_never_came(self):
        steps = [step(1, self.TYPED), step(1.2, b"Hooks need review"), step(2.5, CODEX_0173_LOADED.encode()),
                 step(2.6), step(2.7, b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_AUTO_TRUST_HOOKS="1")
        self.assertEqual(s.writes, [self.prompt.read_bytes(), b"2\r", b"\x1b[B\r", b"\r"])

    def test_a_timeout_that_is_not_an_integer_uses_the_default(self):
        rc, s = self.run_main([step(5, b"banner"), step(179), step(180, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="abc")
        self.assertEqual((rc, s.terminated), (0, []))
        self.assertIn("CODEX_INTERACTIVE_STARTUP_TIMEOUT='abc' is not an integer; using 180", s.stderr)

    def test_unrecognised_startup_screen_fails_fast_in_interactive_mode(self):
        rc, s = self.run_main([step(5, b"Some new Codex banner\n"), step(181)],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="180")
        self.assertEqual(rc, 1)
        self.assertEqual((s.writes, s.terminated), ([], [FAKE_PID]))
        self.assertIn("never looked ready to take the prompt within 180s", s.stderr)
        self.assertIn("Some new Codex banner", s.stderr)

    def test_startup_wait_continues_until_the_startup_timeout(self):
        rc, s = self.run_main([step(5, b"booting"), step(179), step(180, b"")],
                              CODEX_INTERACTIVE_PROMPT_INPUT="1", CODEX_INTERACTIVE_STARTUP_TIMEOUT="180")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_prompt_argument_flow_never_fails_fast(self):
        rc, s = self.run_main([step(5, b"working"), step(500), step(501, b"")],
                              CODEX_INTERACTIVE_STARTUP_TIMEOUT="180")
        self.assertEqual((rc, s.terminated), (0, []))

    def test_ready_but_unsubmitted_then_eof(self):
        rc, s = self.run_main([step(25, READY), step(26, b"")], CODEX_INTERACTIVE_READY_TIMEOUT="20")
        self.assertEqual(rc, 0)


FIXTURES = Path(__file__).resolve().parent / "fixtures" / "codex-0173"
READ_SIZES = (16, 64, 256, 500, 700, 1000, 2000, 5000, 65536)
STATE_BYTES_RE = __import__("re").compile(rb"7501;state=([a-z]+)")


class RealStreamReplayTest(MainBase):
    """Replay real Codex 0.173 PTY streams (tests/python/fixtures/codex-0173) split into reads of many sizes.

    A read every 0.05 s; the stream's own bytes arrive whatever the harness writes (they were recorded), so
    these check what the harness decides from the screen, at every way the output can be split."""

    def chunks(self, data, size, first):
        out, pos = [], 0
        if first:
            out.append(data[:first]); pos = first
        while pos < len(data):
            out.append(data[pos:pos + size]); pos += size
        return out

    def replay(self, data, size, first=0, tail_steps=60, **env):
        parts = self.chunks(data, size, first)
        steps = [step(1 + 0.05 * i, c) for i, c in enumerate(parts)]
        t = steps[-1]["now"]
        steps += [step(t + 0.05 * (i + 1)) for i in range(tail_steps)] + [step(t + 0.05 * (tail_steps + 1), b"")]
        rc, s = self.run_main(steps, CODEX_INTERACTIVE_PROMPT_INPUT="1", **env)
        fed = []  # bytes fed before each step index
        total = 0
        for c in parts:
            fed.append(total); total += len(c)
        return rc, s, parts, fed

    QUERY_ANSWERS = {b"\x1b[1;1R", b"\x1b]10;rgb:ffff/ffff/ffff\x1b\\", b"\x1b]11;rgb:0000/0000/0000\x1b\\",
                     b"\x1b[?1;2c", b"\x1b[?0u"}

    def keys(self, s):
        """What the harness typed, without its answers to the terminal's capability queries."""
        return [(w, at) for w, at in zip(s.writes, s.write_steps) if w not in self.QUERY_ANSWERS]

    def state_before(self, data, offset):
        found = [mm.group(1) for mm in STATE_BYTES_RE.finditer(data[:offset])]
        return found[-1].decode() if found else None

    def fed_through(self, parts, step_index):
        return sum(len(c) for c in parts[:step_index])

    def sizes(self):
        for size in READ_SIZES:
            for first in (0, 7, size // 3):
                yield size, first

    def test_r2_prompt_is_typed_and_submitted_at_every_read_size(self):
        data = (FIXTURES / "r2-typed-never-submitted.bin").read_bytes()
        for size, first in self.sizes():
            with self.subTest(size=size, first=first):
                rc, s, parts, _ = self.replay(data, size, first)
                keys = self.keys(s)
                self.assertEqual([w for w, _ in keys], [self.prompt.read_bytes(), b"\r"])
                enter_at = self.fed_through(parts, keys[1][1])
                self.assertNotEqual(self.state_before(data, enter_at), "working", f"Enter while busy at byte {enter_at}")

    def test_r4_prompt_is_typed_once_and_never_submitted_while_busy(self):
        data = (FIXTURES / "r4-submitted-during-mcp-start.bin").read_bytes()
        for size, first in self.sizes():
            with self.subTest(size=size, first=first):
                rc, s, parts, _ = self.replay(data, size, first)
                keys = self.keys(s)
                self.assertLessEqual([w for w, _ in keys].count(self.prompt.read_bytes()), 1)
                for w, at in keys:
                    if w == b"\r":
                        self.assertNotEqual(self.state_before(data, self.fed_through(parts, at)), "working")
                if size <= 5000:  # the first idle composer arrives within the first reads
                    self.assertEqual(keys[0][0], self.prompt.read_bytes())

    def test_r3_slash_route_rejection_fails_fast_at_every_read_size(self):
        data = (FIXTURES / "r3-slash-route-rejected.bin").read_bytes()
        before, after = data[:4476], data[4476:]  # 4476: the first output after the Enter in the live run
        for size, first in self.sizes():
            with self.subTest(size=size, first=first):
                pre = [step(1, before)] + [step(1 + 0.1 * i) for i in range(1, 25)]  # typed at 1, submitted at >= 2
                t = pre[-1]["now"]
                post = [step(t + 0.05 * (i + 1), c) for i, c in enumerate(self.chunks(after, size, first))]
                rc, s = self.run_main(pre + post + [step(t + 50, b"")], CODEX_INTERACTIVE_PROMPT_INPUT="1")
                self.assertEqual([w for w, _ in self.keys(s)], [self.prompt.read_bytes(), b"\r"])
                self.assertEqual((rc, s.terminated), (1, [FAKE_PID]))
                self.assertIn("Unrecognized command '/", s.stderr)  # a small read may end mid-word

    def test_r3_rejection_counts_when_a_read_also_carries_the_later_busy_state(self):
        data = (FIXTURES / "r3-slash-route-rejected.bin").read_bytes()
        before, after = data[:4476], data[4476:6200]  # 6200: past the "working" at 6074, before the idle
        for size in (300, 1000, 2000, 65536):
            with self.subTest(size=size):
                pre = [step(1, before)] + [step(1 + 0.1 * i) for i in range(1, 25)]
                t = pre[-1]["now"]
                post = [step(t + 0.05 * (i + 1), c) for i, c in enumerate(self.chunks(after, size, 0))]
                rc, s = self.run_main(pre + post + [step(t + 50, b"")], CODEX_INTERACTIVE_PROMPT_INPUT="1")
                self.assertEqual((rc, s.terminated), (1, [FAKE_PID]))


class RealPtyStubCliTest(unittest.TestCase):
    """Drive the real script against a stub CLI over a real PTY (no Codex involved)."""

    def _run(self, body):
        import subprocess
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            cli = d / "fake-codex"
            cli.write_text("#!/usr/bin/env bash\n" + body + "\n")
            cli.chmod(0o755)
            prompt = d / "prompt.txt"
            prompt.write_text("do it")
            env = {k: v for k, v in os.environ.items() if not k.startswith("CODEX_")}
            env.update(CODEX_BIN=str(cli), CODEX_WORK_DIR=str(d), CODEX_PROMPT_FILE=str(prompt),
                       CODEX_INTERACTIVE_TIMEOUT="30", CODEX_INTERACTIVE_READY_TIMEOUT="5")
            return subprocess.run([sys.executable, str(REPO_ROOT / "scripts" / "codex-interactive-invoke.py")],
                                  env=env, capture_output=True, text=True, timeout=60)

    def test_child_exit_status_is_propagated_without_traceback(self):
        proc = self._run("echo hello-from-stub\nexit 3")
        self.assertEqual(proc.returncode, 3, proc.stderr)
        self.assertNotIn("Traceback", proc.stderr)
        self.assertIn("hello-from-stub", proc.stdout)

    def test_clean_child_exit_returns_zero(self):
        proc = self._run("echo done\nexit 0")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("Traceback", proc.stderr)


class EntrypointTest(unittest.TestCase):
    def test_script_exits_with_main_status(self):
        with mock.patch.dict(os.environ, {"CODEX_BIN": "", "CODEX_CLI": "", "CODEX_WORK_DIR": "",
                                          "CODEX_PROMPT_FILE": ""}), \
                contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as cm:
                runpy.run_path(str(REPO_ROOT / "scripts" / "codex-interactive-invoke.py"), run_name="__main__")
        self.assertEqual(cm.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
