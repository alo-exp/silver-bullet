"""The shipped markdown must describe the real sr.py command line.

Every `sr.py <command> ...` found in the skill's markdown (and in DESIGN.md when it is present) is checked against the
argparse tree: the subcommand exists, each `--flag` exists for it, a positional with fixed choices (ledger, checklist,
brief) names a real choice, and `init` always says who approved. A second group checks that the behaviour the docs
must explain (gate rules, variants, add-on overlays, the entitlement setting) is actually written down.
"""
import os
import re
import unittest
import _bootstrap  # noqa: F401
from sr import cli

SKILL = _bootstrap.SKILL
DESIGN = os.path.join(_bootstrap.ROOT, "DESIGN.md")
GLOBAL_FLAGS = {"--run", "--help", "-h"}

CALL = re.compile(r"(?:^|[\s(`])(?:python3\s+\S*)?sr\.py\s+(?P<cmd>[a-z][a-z-]*)(?P<rest>[^`\n]*)")
FENCE = re.compile(r"^\s*(```|~~~)")
HEADING = re.compile(r"^#{1,6}\s+(?P<title>.*)$")
SPAN = re.compile(r"`([^`\n]+)`")
FLAG = re.compile(r"(?<![\w-])(--[a-z][a-z-]*|-h)(?![\w-])")


def markdown_files():
    found = []
    for base, _dirs, names in os.walk(SKILL):
        found.extend(os.path.join(base, n) for n in names if n.endswith(".md"))
    if os.path.exists(DESIGN):
        found.append(DESIGN)
    return sorted(found)


def _calls(text):
    """sr.py calls inside one piece of code text."""
    return [(m.group("cmd"), m.group("rest")) for m in CALL.finditer(text)]


def invocations(path):
    """[(line number, command, rest, kind)]: kind 'call' is an sr.py call in code, 'table' a command-table row.

    Only code counts: inline `spans`, and fenced lines that start (at column 0) with sr.py or python3 ... sr.py. Prose that
    merely says "sr.py command" is not an invocation. A command table is the table under a heading that names sr.py.
    """
    out, heading, fenced = [], "", False
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    for n, line in enumerate(lines, 1):
        if FENCE.match(line):
            fenced = not fenced
            continue
        if fenced:
            if re.match(r"^(\$ )?(python3\s+\S*)?sr\.py\s", line):
                out.extend((n, c, r, "call") for c, r in _calls(line))
            continue
        m = HEADING.match(line)
        if m:
            heading = m.group("title")
        for span in SPAN.findall(line):
            out.extend((n, c, r, "call") for c, r in _calls(span))
        if "sr.py" in heading and line.startswith("|"):
            cells = line.split("|")
            if len(cells) > 2:
                for span in SPAN.findall(cells[1]):
                    words = span.split()
                    if words and re.fullmatch(r"[a-z][a-z-]*", words[0]):
                        out.append((n, words[0], " " + " ".join(words[1:]), "table"))
    return out


def subcommands():
    parser = cli.build_parser()
    action = next(a for a in parser._actions if a.__class__.__name__ == "_SubParsersAction")
    return action.choices


def positional_choices(sub):
    return [a.choices for a in sub._actions if not a.option_strings and a.choices]


class DocsMatchCli(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.subs = subcommands()
        cls.found = {p: invocations(p) for p in markdown_files()}

    def rel(self, path):
        return os.path.relpath(path, _bootstrap.ROOT)

    def test_finds_a_real_number_of_invocations(self):
        total = sum(len(v) for v in self.found.values())
        self.assertGreater(total, 50, "the extractor found too few sr.py invocations: it is probably broken")
        self.assertGreater(len(self.found), 10)

    def test_every_subcommand_exists(self):
        bad = [f"{self.rel(p)}:{n}: sr.py {cmd}" for p, hits in self.found.items() for n, cmd, _r, _k in hits
               if cmd not in self.subs]
        self.assertEqual([], bad, "unknown sr.py subcommands in the docs")

    def test_every_flag_exists(self):
        bad = []
        for p, hits in self.found.items():
            for n, cmd, rest, _k in hits:
                if cmd not in self.subs:
                    continue
                allowed = set(self.subs[cmd]._option_string_actions) | GLOBAL_FLAGS
                bad.extend(f"{self.rel(p)}:{n}: sr.py {cmd} has no {flag}" for flag in FLAG.findall(rest)
                           if flag not in allowed)
        self.assertEqual([], bad, "flags the CLI does not have")

    def test_choice_positionals_name_a_real_choice(self):
        bad = []
        for p, hits in self.found.items():
            for n, cmd, rest, _k in hits:
                if cmd not in self.subs:
                    continue
                words = rest.split()
                first = words[0].strip(",.;:)") if words else ""
                if not first or first.startswith(("-", "<", "[")):
                    continue                      # a flag first, or a placeholder such as <name>
                for choices in positional_choices(self.subs[cmd]):
                    if first not in choices:
                        bad.append(f"{self.rel(p)}:{n}: sr.py {cmd} {first}: not one of {sorted(choices)}")
        self.assertEqual([], bad)

    def test_init_always_says_who_approved(self):
        bad = []
        for p, hits in self.found.items():
            for n, cmd, rest, kind in hits:
                if cmd == "init" and kind == "call" and "--approved-by" not in rest and "--assumed" not in rest:
                    bad.append(f"{self.rel(p)}:{n}: sr.py init{rest.rstrip()} needs --approved-by NAME or --assumed")
        self.assertEqual([], bad, "init without approval leaves G0 failing; re-running it after approval is refused")

    def test_every_subcommand_is_documented_somewhere(self):
        mentioned = {cmd for hits in self.found.values() for _n, cmd, _r, _k in hits}
        self.assertEqual([], sorted(set(self.subs) - mentioned))

    def test_the_skill_table_lists_every_subcommand(self):
        path = os.path.join(SKILL, "SKILL.md")
        table = {cmd for n, cmd, _r, kind in self.found[path] if kind == "table"}
        self.assertEqual([], sorted(set(self.subs) - table))


class ExtractorSelfCheck(unittest.TestCase):
    """The extractor itself: it must see real calls and ignore prose, or the checks above prove nothing."""

    def setUp(self):
        import tempfile
        fd, self.path = tempfile.mkstemp(suffix=".md")
        os.close(fd)
        self.addCleanup(os.remove, self.path)

    def extract(self, text):
        with open(self.path, "w", encoding="utf-8") as f:
            f.write(text)
        return [(c, r.strip(), k) for _n, c, r, k in invocations(self.path)]

    def test_inline_and_fenced_calls_are_found(self):
        got = self.extract("Run `python3 <skill-dir>/scripts/sr.py gate 13 --run <dir>` now.\n"
                           "```\npython3 scripts/sr.py init --assumed\n    sr.py   single CLI entry\n```\n")
        self.assertEqual([("gate", "13 --run <dir>", "call"), ("init", "--assumed", "call")], got)

    def test_prose_is_not_a_call(self):
        self.assertEqual([], self.extract("The sr.py command table and `sr.py` alone.\n### The sr.py commands\n"))

    def test_table_rows_under_an_sr_heading(self):
        got = self.extract("### The sr.py commands\n| Command | Does |\n|---|---|\n"
                           "| `ledger merge`, `ledger gate` | x |\n| `init` | y |\n")
        self.assertEqual([("ledger", "merge", "table"), ("ledger", "gate", "table"), ("init", "", "table")], got)

    def test_a_bogus_flag_would_be_caught(self):
        got = self.extract("`sr.py compile --bogus --run X`\n")
        self.assertEqual([("compile", "--bogus --run X", "call")], got)
        allowed = set(subcommands()["compile"]._option_string_actions) | GLOBAL_FLAGS
        self.assertEqual(["--bogus"], [f for f in FLAG.findall(got[0][1]) if f not in allowed])


def read(*parts):
    with open(os.path.join(SKILL, *parts), encoding="utf-8") as f:
        return f.read()


class DocsExplainBehaviour(unittest.TestCase):
    """Behaviour of the code that a reader cannot guess: each phrase below must appear in the named file."""

    EXPECT = {
        ("references", "stages", "02-preregistration.md"): [
            "--approved-by", "--assumed", "refused", "amend", "entitlement_gated", "code path"],
        ("references", "stages", "15-final-gate.md"): [
            "manifest.json", "mode_gates", "combination.enabled", "max_disagreement_share", "ok-loose", "saved-text",
            "warnings", "combos.json", "beats"],
        ("references", "modes.md"): ["mode_gates", "combination.enabled", "not quick"],
        ("references", "rubric.md"): ["set_level", "variant.<name>.<slug>.total", ".delta", "entitlement_gated",
                                      '"keep"'],
        ("references", "combinations.md"): ["addons/<name>.json", "raise"],
        ("references", "stages", "13-combinations.md"): ["addons/<name>.json", "combos.json"],
        ("SKILL.md",): ["--approved-by", "--assumed", "amend"],
    }

    def test_phrases_present(self):
        missing = []
        for parts, phrases in self.EXPECT.items():
            text = read(*parts)
            missing.extend(f"{'/'.join(parts)}: {p!r}" for p in phrases if p not in text)
        self.assertEqual([], missing)

    def test_design_md_agrees_on_init(self):
        if not os.path.exists(DESIGN):
            self.skipTest("DESIGN.md is not shipped")
        with open(DESIGN, encoding="utf-8") as f:
            text = f.read()
        self.assertIn("--approved-by", text)
        self.assertIn("--assumed", text)


if __name__ == "__main__":
    unittest.main()
