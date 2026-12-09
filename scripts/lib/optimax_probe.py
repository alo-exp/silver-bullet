#!/usr/bin/env python3
"""Optimax detection and stack-verify parsing for Silver Bullet (read-only, standard library only).

scripts/lib/optimax.sh runs the host CLI and pipes its output here; nothing in this file starts
a process or writes a file.

    optimax_probe.py detect --host claude|codex --floor X.Y.Z [--codex-home DIR]   < plugin list --json
    optimax_probe.py verify --host claude|codex --exit-code N                      < stack.py verify --json

Both print one JSON object and exit 0 (a usage error exits 2). Unknown fields in the host and
stack documents are ignored.
"""

import argparse
import json
import os
import re
import sys

DEFAULT_FLOOR = "0.7.5"
PREFERRED_IDS = {"claude": "optimax@alo-labs", "codex": "optimax@alo-labs-codex"}
STACK_COMMANDS = {"claude": "/optimax:context-stack", "codex": "$context-stack"}
_NUM = r"(0|[1-9]\d*)"
_VERSION = re.compile(r"^v?%s(?:\.%s)?(?:\.%s)?(-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$" % (_NUM, _NUM, _NUM))
# A document nested deeper than the JSON parser allows is unreadable, not a crash.
_UNREADABLE = (ValueError, RecursionError)


def parse_version(text):
    """(major, minor, patch, release) of a version string, or None when it is not a real version.

    release is 1 for a final release and 0 for a pre-release (a "-..." suffix), so 0.7.5-rc.1
    sorts below 0.7.5 and above 0.7.4. A "+build" suffix is ignored.
    """
    match = _VERSION.match(text) if isinstance(text, str) else None
    if match is None:
        return None
    major, minor, patch, pre = match.groups()
    return (int(major), int(minor or 0), int(patch or 0), 0 if pre else 1)


def _result(host, state, entry=None):
    entry = entry or {}
    return {"host": host, "state": state, "version": entry.get("version", ""),
            "install_path": entry.get("install_path", ""), "plugin_id": entry.get("plugin_id", "")}


def _claude_entries(data):
    if not isinstance(data, list):
        return None
    return [{"plugin_id": e.get("id"), "version": e.get("version"), "install_path": e.get("installPath") or "",
             "enabled": e.get("enabled") is not False} for e in data if isinstance(e, dict)]


def _codex_install_path(entry, plugin_id, codex_home):
    explicit = entry.get("installPath")
    if explicit:
        return explicit
    name, _, market = plugin_id.partition("@")
    if not codex_home:
        return ""
    cache = os.path.join(codex_home, "plugins", "cache", market, name, str(entry.get("version")))
    return cache if os.path.isdir(cache) else ""


def _codex_entries(data, codex_home):
    installed = data.get("installed") if isinstance(data, dict) else None
    if not isinstance(installed, list):
        return None
    entries = []
    for entry in installed:
        if not isinstance(entry, dict) or entry.get("installed") is False:
            continue
        plugin_id = entry.get("pluginId") or "%s@%s" % (entry.get("name"), entry.get("marketplaceName"))
        entries.append({"plugin_id": plugin_id, "version": entry.get("version"),
                        "install_path": _codex_install_path(entry, plugin_id, codex_home),
                        "enabled": entry.get("enabled") is not False})
    return entries


def _usable(entry, preferred):
    """An enabled Optimax entry with a real version; a foreign marketplace entry also needs an install path."""
    plugin_id = entry["plugin_id"]
    if not isinstance(plugin_id, str) or not plugin_id.startswith("optimax@") or not entry["enabled"]:
        return False
    if parse_version(entry["version"]) is None:
        return False
    return plugin_id == preferred or bool(entry["install_path"])


def detect(host, data, floor, codex_home=""):
    """Classify Optimax on a host from its `plugin list --json` document."""
    if host not in PREFERRED_IDS:
        return _result(host, "unsupported")
    entries = _claude_entries(data) if host == "claude" else _codex_entries(data, codex_home)
    if entries is None:
        return _result(host, "unknown")
    preferred = PREFERRED_IDS[host]
    usable = [e for e in entries if _usable(e, preferred)]
    if not usable:
        return _result(host, "missing")
    best = max(usable, key=lambda e: (e["plugin_id"] == preferred, parse_version(e["version"])))
    state = "installed" if parse_version(best["version"]) >= parse_version(floor) else "below_floor"
    return _result(host, state, best)


def _failing_checks(stdout):
    try:
        checks = json.loads(stdout).get("checks")
    except _UNREADABLE + (AttributeError,):
        return []
    if not isinstance(checks, list):
        return []
    return [str(c.get("name") or c.get("id") or "check") for c in checks
            if isinstance(c, dict) and c.get("status") == "fail"]


def _report(stdout):
    """The verify report as a JSON object, or None when it cannot be read as one."""
    try:
        report = json.loads(stdout)
    except _UNREADABLE:
        return None
    return report if isinstance(report, dict) else None


def verify(host, exit_code, stdout):
    """Classify a `stack.py verify --json` run by its exit code (0 ok, 1 failed, anything else unverified)."""
    command = STACK_COMMANDS.get(host, STACK_COMMANDS["claude"])
    if exit_code == 0:
        report = _report(stdout)
        if report is None:
            # a clean exit proves nothing when the report cannot be read: never a false PASS
            return {"host": host, "status": "unverified", "failing": [],
                    "hint": "Optimax stack verify output could not be read; run %s to check the stack." % command}
        if report.get("ok") is not False:
            return {"host": host, "status": "ok", "hint": "", "failing": []}
    if exit_code in (0, 1):
        failing = _failing_checks(stdout)
        detail = ": " + ", ".join(failing) if failing else ""
        return {"host": host, "status": "failed", "failing": failing,
                "hint": "Optimax stack verify reported failures%s. Run %s to review and repair." % (detail, command)}
    if exit_code == 2:
        reason = "refused or could not run (usage error)"
    elif exit_code == 124:
        reason = "timed out"
    else:
        reason = "ended with exit %d" % exit_code
    return {"host": host, "status": "unverified", "failing": [],
            "hint": "Optimax stack verify %s; run %s to check the stack." % (reason, command)}


def _detect_command(args):
    try:
        data = json.loads(sys.stdin.read())
    except _UNREADABLE:
        data = None
    floor = args.floor if parse_version(args.floor) else DEFAULT_FLOOR
    print(json.dumps(detect(args.host, data, floor, args.codex_home)))
    return 0


def _verify_command(args):
    try:
        code = int(args.exit_code)
    except ValueError:
        code = 2
    print(json.dumps(verify(args.host, code, sys.stdin.read())))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog="optimax_probe.py", description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    detect_parser = commands.add_parser("detect")
    detect_parser.add_argument("--host", required=True)
    detect_parser.add_argument("--floor", required=True)
    detect_parser.add_argument("--codex-home", default="")
    detect_parser.set_defaults(run=_detect_command)
    verify_parser = commands.add_parser("verify")
    verify_parser.add_argument("--host", required=True)
    verify_parser.add_argument("--exit-code", required=True)
    verify_parser.set_defaults(run=_verify_command)
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return int(exc.code or 0)
    return args.run(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
