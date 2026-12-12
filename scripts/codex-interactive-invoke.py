#!/usr/bin/env python3
import codecs
import os
import errno
import fcntl
import pty
import re
import select
import signal
import struct
import sys
import termios
import time
from pathlib import Path
from typing import Optional, Tuple


STATE_MARKER = "7501;state="
STATE_RE = re.compile(r"7501;state=([A-Za-z_-]*)")
# Codex's answer to a leading token it does not know, e.g. "Unrecognized command '/sb'" (anchored so that
# model output merely mentioning the words does not match).
REJECTED_RE = re.compile(r"Unrecognized command '[/$]")
# Codex redraws its screen with cursor moves and \r and few \n, so a \r-erasing buffer loses earlier frames
# depending on how the output happens to be split into reads. Decisions read the raw stream instead.
STREAM_MAX = 65536
REJECTION_WINDOW = 15.0
# Codex queues input typed while it is busy (r4: the Enter landed while MCP servers were still starting and
# the prompt ran once they were up), so a busy state holds Enter only this long after typing.
BUSY_HOLD = 10.0
ANSI_RE = re.compile(r"\x1b(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])")
SPINNER_CHARS_RE = re.compile(r"[\u2800-\u28FF⌛⏳…]+")
ACTIVITY_NOISE_RE = re.compile(
    r"(\d+/\d+|\d+m\d+s|\d+(\.\d+)?s\b|\d+(\.\d+)?%|\d+(\.\d+)?ktokens|\d+tokens"
    r"|openaicodex|enterprise-grade-test-app"
    r"|esc(?:ape)?tointerrupt|thinking|working|spinner|loading)"
)


def env_or_default(name: str, default: str) -> str:
    value = os.environ.get(name)
    return value if value else default


def env_int(name: str, default: int) -> int:
    """An integer setting; a value that is not an integer is reported and the default is used."""
    value = env_or_default(name, str(default))
    try:
        return int(value)
    except ValueError:
        print(f"WARNING: {name}={value!r} is not an integer; using {default}", file=sys.stderr)
        return default


def stream_text(raw: str) -> str:
    """Plain text of the raw (undecoded-escape) stream: escapes stripped as a whole, \r kept as a break."""
    return strip_ansi(raw).replace("\r", "\n")


def screen_summary(raw: str, limit: int = 300) -> str:
    return " ".join(stream_text(raw).split())[-limit:]


def strip_ansi(text: str) -> str:
    return ANSI_RE.sub("", text)


def compact_text(text: str) -> str:
    return re.sub(r"\s+", "", text).lower()


def apply_terminal_overwrites(text: str) -> str:
    """Collapse \\r/\\b spinner lines so PTY noise does not shift fingerprints."""
    out: list[str] = []
    line: list[str] = []
    for ch in text:
        if ch == "\r":
            line = []
        elif ch == "\b":
            if line:
                line.pop()
        elif ch == "\n":
            out.append("".join(line))
            line = []
        else:
            line.append(ch)
    if line:
        out.append("".join(line))
    return "\n".join(out)


def append_terminal_text(existing: str, chunk: str, max_len: int = 40000) -> str:
    for ch in chunk:
        if ch == "\r":
            last_nl = existing.rfind("\n")
            existing = existing[: last_nl + 1] if last_nl >= 0 else ""
        elif ch == "\b":
            if existing and existing[-1] != "\n":
                existing = existing[:-1]
        else:
            existing += ch
    return existing[-max_len:]


def load_prompt(prompt_path: str) -> str:
    return Path(prompt_path).read_text(encoding="utf-8")


def sanitized_child_env(base_env: dict[str, str]) -> dict[str, str]:
    child_env = base_env.copy()
    child_env["TERM"] = "xterm-256color"

    # The desktop app exports thread-affinity metadata into this shell.
    # Live SB tests need a fresh standalone CLI session, not a resume of the
    # current desktop thread or originator context.
    for key in (
        "CODEX_THREAD_ID",
        "CODEX_INTERNAL_ORIGINATOR_OVERRIDE",
        "__CFBundleIdentifier",
        "XPC_SERVICE_NAME",
    ):
        child_env.pop(key, None)

    return child_env


def native_prompt_ready(text: str) -> bool:
    compact = compact_text(text)
    lightweight = os.environ.get("SB_AGENT_CODEX_LIGHTWEIGHT", "0") == "1"
    if "use/skillstolistavailableskills" in compact:
        return True
    if "openaicodex" not in compact:
        return False
    if lightweight and "directory:" in compact and ("›" in text or "❯" in text):
        return True
    if "directory:" in compact or "bootingmcpserver:" in compact:
        return "›" in text or "❯" in text
    # Codex CLI 0.173+ has neither line: its header shows the path and then "permissions:" once the config
    # has loaded (the first frame shows "loading" and already draws the composer, so it is not ready yet).
    # Ready needs the composer redrawn after that header and, when Codex reports its state (OSC 7501) after
    # the header, that state to be idle; a state from before the header is stale.
    header = text.rfind("permissions:")
    if header < 0 or max(text.rfind("›"), text.rfind("❯")) < header:
        return False
    state = text.rfind(STATE_MARKER)
    return state < header or codex_state(text) == "idle"


def codex_state(text: str) -> Optional[str]:
    """The last state Codex reported (OSC 7501 "state=<name>"), or None if it reported none.

    strip_ansi() removes only the ESC ] introducer and the ST terminator of the OSC, so its payload
    "7501;state=idle:app=codex" stays in the plain text; the tests pin that."""
    found = STATE_RE.findall(text)
    return found[-1] if found else None


def submit_allowed(
    now: float,
    prompt_typed_at: Optional[float],
    last_dialog_at: Optional[float],
    hook_confirmation_pending: bool,
    state: Optional[str],
    prompt_visible: bool,
) -> bool:
    """Whether Enter may be sent for the typed prompt; one rule for the in-read and the timed submit.

    Never while a hook-trust confirmation may still be on screen, never within a second of an answered
    dialog (the next screen may still be drawing), not while Codex reports it is busy (for up to BUSY_HOLD
    seconds after typing; Codex queues the prompt after that); otherwise once the prompt shows in the
    composer, or a second after it was typed (Codex may draw it and go quiet)."""
    if hook_confirmation_pending:
        return False
    if last_dialog_at is not None and now - last_dialog_at < 1.0:
        return False
    if state == "working" and (prompt_typed_at is None or now - prompt_typed_at < BUSY_HOLD):
        return False
    if prompt_visible:
        return True
    return prompt_typed_at is not None and now - prompt_typed_at >= 1.0


def activity_fingerprint(text: str) -> str:
    normalized = apply_terminal_overwrites(strip_ansi(text))
    compact = compact_text(normalized)
    compact = SPINNER_CHARS_RE.sub("", compact)
    compact = ACTIVITY_NOISE_RE.sub("", compact)
    return compact[-8000:]


def stop_hooks_active(compact: str) -> bool:
    return "running" in compact and "stophook" in compact


def stop_hooks_completed(compact: str) -> bool:
    if "ran" in compact and "stophook" in compact:
        return True
    if "workedfor" in compact:
        return True
    return False


def completion_prompt_returned(text: str) -> bool:
    compact = compact_text(text)
    if "use/skillstolistavailableskills" in compact:
        return True
    if stop_hooks_completed(compact):
        return True
    if "workedfor" not in compact and not stop_hooks_active(compact):
        return False
    return "›" in text or "❯" in text


def append_transcript(path: str, data: bytes) -> None:
    if not path:
        return
    with open(path, "ab") as handle:
        handle.write(data)


def redirect_stdout_to_devnull() -> None:
    try:
        devnull_fd = os.open(os.devnull, os.O_WRONLY)
        try:
            os.dup2(devnull_fd, sys.stdout.fileno())
        finally:
            os.close(devnull_fd)
    except OSError:
        pass


def forward_stdout(chunk: bytes, enabled: bool) -> bool:
    if not enabled:
        return False
    try:
        sys.stdout.buffer.write(chunk)
        sys.stdout.buffer.flush()
        return True
    except BrokenPipeError:
        redirect_stdout_to_devnull()
        return False
    except OSError as exc:
        if getattr(exc, "errno", None) == errno.EPIPE:
            redirect_stdout_to_devnull()
            return False
        raise


def answer_terminal_queries(master_fd: int, chunk: bytes) -> None:
    responses = []
    if b"\x1b[6n" in chunk:
        responses.append(b"\x1b[1;1R")
    if b"\x1b]10;?\x1b\\" in chunk:
        responses.append(b"\x1b]10;rgb:ffff/ffff/ffff\x1b\\")
    if b"\x1b]11;?\x1b\\" in chunk:
        responses.append(b"\x1b]11;rgb:0000/0000/0000\x1b\\")
    if b"\x1b[c" in chunk:
        responses.append(b"\x1b[?1;2c")
    if b"\x1b[?u" in chunk:
        responses.append(b"\x1b[?0u")

    for response in responses:
        os.write(master_fd, response)


def child_returncode(pid: int) -> Tuple[bool, Optional[int]]:
    try:
        waited_pid, status = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        return True, 0
    if waited_pid == 0:
        return False, None
    if os.WIFEXITED(status):
        return True, os.WEXITSTATUS(status)
    if os.WIFSIGNALED(status):
        return True, 128 + os.WTERMSIG(status)
    return True, 1


def terminate_child(child_pid: int, *, grace: float = 3.0) -> None:
    """SIGTERM then SIGKILL; never block indefinitely in waitpid."""

    def _signal(sig: int) -> None:
        try:
            os.kill(child_pid, sig)
        except OSError:
            pass
        try:
            os.killpg(child_pid, sig)
        except OSError:
            pass

    _signal(signal.SIGTERM)
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline:
        exited, _ = child_returncode(child_pid)
        if exited:
            return
        time.sleep(0.05)

    _signal(signal.SIGKILL)
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        exited, _ = child_returncode(child_pid)
        if exited:
            return
        time.sleep(0.05)

    try:
        os.waitpid(child_pid, os.WNOHANG)
    except ChildProcessError:
        pass


def main() -> int:
    timeout = env_int("CODEX_INTERACTIVE_TIMEOUT", 900)
    ready_timeout = env_int("CODEX_INTERACTIVE_READY_TIMEOUT", 20)
    # 0 disables the start-up fail-fast; it never fires before the ready timeout (raised for slow MCP boots).
    startup_timeout = env_int("CODEX_INTERACTIVE_STARTUP_TIMEOUT", 180)
    if startup_timeout > 0:
        startup_timeout = max(startup_timeout, ready_timeout)
    quiet_timeout = env_int("CODEX_INTERACTIVE_QUIET_TIMEOUT", 5)
    cli = env_or_default("CODEX_BIN", env_or_default("CODEX_CLI", ""))
    work_dir = env_or_default("CODEX_WORK_DIR", "")
    prompt_file = env_or_default("CODEX_PROMPT_FILE", "")
    sandbox_mode = env_or_default("CODEX_SANDBOX_MODE", "danger-full-access")
    bypass = env_or_default("CODEX_BYPASS", "0")
    hook_trust_bypass = env_or_default("CODEX_BYPASS_HOOK_TRUST", "0")
    auto_trust_hooks = env_or_default("CODEX_AUTO_TRUST_HOOKS", "0")
    if env_or_default("SB_E2E_ENTERPRISE_MATRIX", "0") == "1":
        if auto_trust_hooks != "1":
            auto_trust_hooks = "1"
        if hook_trust_bypass != "1":
            hook_trust_bypass = "1"
    color = env_or_default("CODEX_COLOR", "never")
    transcript_file = env_or_default("CODEX_TRANSCRIPT_FILE", "")
    model = env_or_default("CODEX_MODEL", "")
    model_provider = env_or_default("CODEX_MODEL_PROVIDER", "")
    reasoning_effort = env_or_default("CODEX_REASONING_EFFORT", "")
    experimental_use_exec_command_tool = env_or_default("CODEX_EXPERIMENTAL_USE_EXEC_COMMAND_TOOL", "")
    interactive_prompt_input = env_or_default("CODEX_INTERACTIVE_PROMPT_INPUT", "0")

    if not cli or not work_dir or not prompt_file:
        print("ERROR: CODEX_BIN, CODEX_WORK_DIR, and CODEX_PROMPT_FILE must be set", file=sys.stderr)
        return 2

    prompt = load_prompt(prompt_file)
    compact_prompt = compact_text(prompt)
    compact_prompt_prefix = compact_prompt[:120]
    args = [cli, "--cd", work_dir, "--no-alt-screen"]
    args.extend(["--sandbox", sandbox_mode])
    if bypass == "1":
        args.append("--dangerously-bypass-approvals-and-sandbox")
    if hook_trust_bypass == "1":
        args.append("--dangerously-bypass-hook-trust")
    if model:
        args.extend(["--model", model])
    if model_provider:
        args.extend(["--config", f"model_provider={model_provider}"])
    if reasoning_effort:
        args.extend(["--config", f"model_reasoning_effort={reasoning_effort}"])
    if experimental_use_exec_command_tool:
        args.extend(["--config", f"experimental_use_exec_command_tool={experimental_use_exec_command_tool}"])
    if interactive_prompt_input != "1":
        args.append(prompt)

    child_env = sanitized_child_env(os.environ)

    child_pid, master_fd = pty.fork()
    if child_pid == 0:
        os.chdir(work_dir)
        os.execvpe(cli, args, child_env)
        raise SystemExit(127)

    try:
        fcntl.ioctl(master_fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
    except OSError:
        pass
    try:
        fd_flags = fcntl.fcntl(master_fd, fcntl.F_GETFL)
        fcntl.fcntl(master_fd, fcntl.F_SETFL, fd_flags | os.O_NONBLOCK)
    except OSError:
        pass

    start = time.monotonic()
    startup_clock = start  # restarted whenever an auto-answered start-up prompt (trust, model, hooks) appears
    hard_deadline = start + timeout
    last_activity = start
    idle_timeout = env_int("CODEX_INTERACTIVE_IDLE_TIMEOUT", 1800)
    prompt_submitted = False
    prompt_typed = interactive_prompt_input != "1"
    hook_trust_confirmation_pending = False
    saw_post_submit_output = False
    prompt_submitted_at = None
    prompt_typed_at = None
    text_buffer = ""  # \r-erasing view, for the completion check and the activity fingerprint
    screen = ""  # raw decoded stream since the last answered dialog / submit: readiness, state, dialogs
    screen_tail = ""  # raw decoded stream, never cleared: what the screen last showed, for diagnostics
    since_submit = ""  # raw decoded stream since the submit: rejection check
    decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")  # a character split across reads stays whole
    last_dialog_at: Optional[float] = None
    rejection_possible = "unrecognizedcommand" not in compact_prompt
    activity_fp = ""
    stdout_forwarding_enabled = True

    try:
        while True:
            now = time.monotonic()
            if now >= hard_deadline:
                print(
                    f"ERROR: hard timeout ({timeout}s) exceeded waiting for Codex prompt to complete",
                    file=sys.stderr,
                )
                terminate_child(child_pid)
                return 1

            read_ready, _, _ = select.select([master_fd], [], [], 1.0)
            if read_ready:
                try:
                    chunk = os.read(master_fd, 65536)
                except OSError as exc:
                    if getattr(exc, "errno", None) in (errno.EAGAIN, errno.EWOULDBLOCK):
                        if now - last_activity >= idle_timeout:
                            print(
                                f"ERROR: no substantive Codex PTY output for {idle_timeout}s (idle watchdog)",
                                file=sys.stderr,
                            )
                            terminate_child(child_pid)
                            return 1
                        continue
                    if getattr(exc, "errno", None) == errno.EIO:
                        # Linux reports EIO (not EOF) on the PTY master once the
                        # child has closed its side: end of output. Give the child a
                        # moment to become reapable so its exit status is reported.
                        for _ in range(40):
                            exited, returncode = child_returncode(child_pid)
                            if exited:
                                return returncode or 0
                            time.sleep(0.05)
                        print("ERROR: Codex PTY closed but the child did not exit", file=sys.stderr)
                        terminate_child(child_pid)
                        return 1
                    raise
                if not chunk:
                    break
                answer_terminal_queries(master_fd, chunk)
                append_transcript(transcript_file, chunk)
                stdout_forwarding_enabled = forward_stdout(chunk, stdout_forwarding_enabled)
                decoded = decoder.decode(chunk)
                plain = strip_ansi(decoded)
                text_buffer = append_terminal_text(text_buffer, plain)
                screen = (screen + decoded)[-STREAM_MAX:]
                screen_tail = (screen_tail + decoded)[-8000:]
                screen_plain = stream_text(screen)
                compact_buffer = compact_text(screen_plain)
                if prompt_submitted:
                    since_submit = (since_submit + decoded)[-STREAM_MAX:]
                    if plain.strip():
                        saw_post_submit_output = True
                    since_submit_plain = stream_text(since_submit)
                    if (
                        rejection_possible
                        and prompt_submitted_at is not None
                        and now - prompt_submitted_at <= REJECTION_WINDOW
                    ):
                        rejected = REJECTED_RE.search(since_submit_plain)
                        # The state at the rejection, not the latest one: a read may also carry later output.
                        if rejected and codex_state(since_submit_plain[: rejected.start()]) != "working":
                            # e.g. a leading /word Codex does not know: the prompt never reached the model.
                            line = since_submit_plain[rejected.start():].split("\n", 1)[0].strip()[:300]
                            print(f"ERROR: Codex rejected the prompt as a command: {line}", file=sys.stderr)
                            terminate_child(child_pid)
                            return 1
                new_activity_fp = activity_fingerprint(text_buffer)
                if new_activity_fp != activity_fp:
                    activity_fp = new_activity_fp
                    last_activity = now

                if "continueanyway?[y/n]:" in compact_buffer:
                    os.write(master_fd, b"y\r")
                    text_buffer, screen, startup_clock, last_dialog_at = "", "", now, now
                    continue

                if (
                    "choosehowyou'dlike" in compact_buffer
                    or "choosehowyouwouldlike" in compact_buffer
                    or "trynewmodel" in compact_buffer
                ) and "useexistingmodel" in compact_buffer:
                    os.write(master_fd, b"\x1b[B\r")
                    text_buffer, screen, startup_clock, last_dialog_at = "", "", now, now
                    continue

                if (
                    "approachingratelimits" in compact_buffer
                    and "2.keepcurrentmodel" in compact_buffer
                    and "enterselect" in compact_buffer
                ):
                    # "Switch to <cheaper model>?" — option 1 would change the model mid-run; keep it (option 2).
                    os.write(master_fd, b"\x1b[B\r")
                    text_buffer, screen, startup_clock, last_dialog_at = "", "", now, now
                    continue

                if "doyoutrustthecontentsofthisdirectory?" in compact_buffer:
                    if auto_trust_hooks == "1":
                        os.write(master_fd, b"\r")
                        text_buffer, screen, startup_clock, last_dialog_at = "", "", now, now
                        continue
                    print("ERROR: interactive workspace trust prompt surfaced; isolated runtime was not pre-trusted", file=sys.stderr)
                    return 1

                if "hooksneedreview" in compact_buffer or "trustallandcontinue" in compact_buffer:
                    if auto_trust_hooks == "1":
                        hook_trust_confirmation_pending = True
                        # Option 2 = Trust all; fall back to arrow+enter for older menus.
                        os.write(master_fd, b"2\r")
                        os.write(master_fd, b"\x1b[B\r")
                        text_buffer, screen, startup_clock, last_dialog_at = "", "", now, now
                        last_activity = now
                        continue
                    print("ERROR: interactive hook trust review surfaced; trusted hook state is out of sync", file=sys.stderr)
                    return 1

                if hook_trust_confirmation_pending and "pressentertoconfirmoresctogoback" in compact_buffer:
                    hook_trust_confirmation_pending = False
                    os.write(master_fd, b"\r")
                    text_buffer, screen, startup_clock, last_dialog_at = "", "", now, now
                    continue

                if not prompt_submitted and native_prompt_ready(screen_plain):
                    # The screen was reset when the hook-trust dialog was answered, so a ready composer now
                    # means that dialog is gone, whether or not Codex showed a confirmation screen.
                    hook_trust_confirmation_pending = False
                    if interactive_prompt_input == "1" and not prompt_typed:
                        os.write(master_fd, prompt.encode("utf-8"))
                        prompt_typed = True
                        prompt_typed_at = now
                        continue
                    # Codex 0.173+ shows a long typed prompt only as "[Pasted Content N chars]".
                    prompt_visible = bool(compact_prompt_prefix) and (
                        compact_prompt_prefix in compact_buffer or (prompt_typed_at is not None and "[pastedcontent" in compact_buffer)
                    )
                    if prompt_typed and submit_allowed(
                        now, prompt_typed_at, last_dialog_at, hook_trust_confirmation_pending,
                        codex_state(screen_plain), prompt_visible,
                    ):
                        os.write(master_fd, b"\r")
                        prompt_submitted = True
                        prompt_submitted_at = now
                        since_submit = ""
                        text_buffer, screen = "", ""
                        continue

                if prompt_submitted and saw_post_submit_output and completion_prompt_returned(text_buffer):
                    terminate_child(child_pid)
                    return 0

            if (
                not prompt_submitted
                and prompt_typed_at is not None
                and submit_allowed(
                    now, prompt_typed_at, last_dialog_at, hook_trust_confirmation_pending,
                    codex_state(stream_text(screen)), False,
                )
            ):
                # Codex may draw the typed prompt and then go quiet: submit on time, not only on new output.
                os.write(master_fd, b"\r")
                prompt_submitted = True
                prompt_submitted_at = now
                since_submit = ""
                text_buffer, screen = "", ""

            exited, returncode = child_returncode(child_pid)
            if exited:
                return returncode or 0

            if now - last_activity >= idle_timeout:
                print(
                    f"ERROR: no substantive Codex PTY output for {idle_timeout}s (idle watchdog)",
                    file=sys.stderr,
                )
                terminate_child(child_pid)
                return 1

            if prompt_submitted and saw_post_submit_output and now - last_activity >= quiet_timeout:
                terminate_child(child_pid)
                return 0

            if prompt_submitted and not saw_post_submit_output and prompt_submitted_at is not None and now - prompt_submitted_at >= ready_timeout:
                print("ERROR: timed out waiting for Codex to accept the submitted prompt", file=sys.stderr)
                terminate_child(child_pid)
                return 1

            if (
                prompt_typed_at is not None
                and not prompt_submitted
                and startup_timeout > 0
                and now - max(prompt_typed_at, startup_clock) > startup_timeout
            ):
                tail = screen_summary(screen_tail)
                print(
                    f"ERROR: the prompt was typed but Codex never became idle to submit it within {startup_timeout}s; "
                    f"last screen text: {tail!r}",
                    file=sys.stderr,
                )
                terminate_child(child_pid)
                return 1

            if not prompt_typed and startup_timeout > 0 and now - startup_clock > startup_timeout:
                # The prompt is typed only once the TUI looks ready; if it never does, the start-up screen
                # changed. Fail now with what the screen showed instead of waiting out the hard timeout.
                tail = screen_summary(screen_tail)
                print(
                    f"ERROR: Codex TUI never looked ready to take the prompt within {startup_timeout}s "
                    f"(unrecognised start-up screen?); last screen text: {tail!r}",
                    file=sys.stderr,
                )
                terminate_child(child_pid)
                return 1

        # EOF on the master: the child closed its side but may not be reapable yet (macOS
        # reports EOF, not EIO, and can defer the exit until the master is closed).
        try:
            os.close(master_fd)
        except OSError:
            pass
        master_fd = -1
        for _ in range(40):
            exited, returncode = child_returncode(child_pid)
            if exited:
                return returncode or 0
            time.sleep(0.05)
        return 0
    finally:
        if master_fd >= 0:
            try:
                os.close(master_fd)
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
