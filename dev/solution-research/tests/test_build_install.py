"""build.sh (package and lint) and install.sh (Claude symlink, Codex copy, drift check).

Every test works on a throwaway copy of the candidate folder and a throwaway HOME: the real home directory is never
written. Tests that call build.sh pass --skip-tests, because the build would otherwise run this very suite again.
"""
import hashlib
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
import zipfile
import _bootstrap  # noqa: F401

ROOT = _bootstrap.ROOT
NAME = "solution-research"
EXCLUDED_DIRS = {"__pycache__", "tests"}
EXCLUDED_FILES = {".DS_Store", "DESIGN.md", ".content-sha256"}


def shipped(skill_dir):
    """Sorted relative paths of the shipped files under a skill folder (the rule build.sh documents)."""
    out = []
    for base, dirs, names in os.walk(skill_dir):
        dirs[:] = [d for d in dirs if d not in EXCLUDED_DIRS]
        for n in names:
            if n in EXCLUDED_FILES or n.endswith(".pyc"):
                continue
            out.append(os.path.relpath(os.path.join(base, n), skill_dir))
    return sorted(out)


def content_sha(skill_dir):
    """sha256 over the sorted shipped files: for each, the relative path, NUL, the bytes, NUL."""
    h = hashlib.sha256()
    for rel in shipped(skill_dir):
        h.update(rel.encode("utf-8") + b"\0")
        with open(os.path.join(skill_dir, rel), "rb") as f:
            h.update(f.read())
        h.update(b"\0")
    return h.hexdigest()


class Sandbox(unittest.TestCase):
    """A copy of the candidate (skill folder, build.sh, install.sh) and an empty HOME in a temp dir."""

    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="sr-build-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.cand = os.path.join(self.tmp, "cand")
        self.home = os.path.join(self.tmp, "home")
        os.makedirs(self.home)
        os.makedirs(self.cand)
        shutil.copytree(_bootstrap.SKILL, os.path.join(self.cand, NAME),
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".DS_Store"))
        for script in ("build.sh", "install.sh"):
            src = os.path.join(ROOT, script)
            if os.path.exists(src):
                shutil.copy2(src, self.cand)
        self.skill = os.path.join(self.cand, NAME)
        self.out = os.path.join(self.tmp, "out", "solution-research.skill")
        self.env = dict(os.environ, HOME=self.home, PYTHONDONTWRITEBYTECODE="1")
        self.env.pop("SR_INSTALL_HOME", None)
        # build.sh and install.sh default to ../skills/solution-research; the sandbox keeps the skill next to them
        self.env["SR_SKILL_DIR"] = self.skill

    # helpers
    def sh(self, script, *args, env=None):
        path = os.path.join(self.cand, script)
        self.assertTrue(os.path.exists(path), f"{script} does not exist")
        p = subprocess.run(["bash", path, *args], capture_output=True, text=True, env=env or self.env, cwd=self.cand)
        return p.returncode, p.stdout + p.stderr

    def build(self, *extra):
        return self.sh("build.sh", "--skip-tests", "--out", self.out, *extra)

    def install(self, *args, env=None):
        return self.sh("install.sh", *args, env=env)

    def write(self, rel, text, mode="w"):
        path = os.path.join(self.skill, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, mode) as f:
            f.write(text)
        return path

    def edit(self, rel, fn):
        path = os.path.join(self.skill, rel)
        with open(path, encoding="utf-8") as f:
            text = f.read()
        with open(path, "w", encoding="utf-8") as f:
            f.write(fn(text))

    def names(self):
        with zipfile.ZipFile(self.out) as z:
            return z.namelist()


class BuildPackage(Sandbox):
    def test_builds_a_zip_with_one_top_level_folder(self):
        code, out = self.build()
        self.assertEqual(0, code, out)
        names = self.names()
        self.assertTrue(names)
        self.assertEqual({NAME}, {n.split("/")[0] for n in names})
        for must in ("SKILL.md", "scripts/sr.py", "scripts/sr/cli.py", "references/stages/15-final-gate.md",
                     "assets/run-config.template.json", "assets/briefs/rate.md"):
            self.assertIn(f"{NAME}/{must}", names)

    def test_the_zip_holds_exactly_the_shipped_files(self):
        self.write("scripts/sr/__pycache__/x.cpython-39.pyc", "junk")
        self.write(".DS_Store", "junk")
        self.write("tests/test_inside.py", "x = 1\n")
        self.write("DESIGN.md", "# design\n")
        self.write("references/DESIGN.md", "# design\n")
        code, out = self.build()
        self.assertEqual(0, code, out)
        expected = sorted(f"{NAME}/{r}" for r in shipped(self.skill))
        self.assertEqual(expected, sorted(self.names()))
        joined = "\n".join(self.names())
        for bad in ("__pycache__", ".DS_Store", "DESIGN.md", f"{NAME}/tests/", ".pyc"):
            self.assertNotIn(bad, joined)

    def test_the_script_keeps_its_executable_bit(self):
        self.build()
        with zipfile.ZipFile(self.out) as z:
            mode = z.getinfo(f"{NAME}/scripts/sr.py").external_attr >> 16
        self.assertTrue(mode & stat.S_IXUSR)

    def test_two_builds_are_byte_identical(self):
        self.build()
        with open(self.out, "rb") as f:
            first = f.read()
        os.remove(self.out)
        self.build()
        with open(self.out, "rb") as f:
            self.assertEqual(first, f.read())

    def test_default_output_is_dist_inside_the_candidate(self):
        code, out = self.sh("build.sh", "--skip-tests")
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.exists(os.path.join(self.cand, "dist", "solution-research.skill")))

    def test_reports_each_lint_check(self):
        code, out = self.build()
        self.assertEqual(0, code, out)
        for word in ("frontmatter", "description", "lines", "references", "forbidden", "unittest"):
            self.assertIn(word, out.lower())

    def test_list_and_sha_helpers_agree_with_the_rule(self):
        code, out = self.sh("build.sh", "--list")
        self.assertEqual(0, code, out)
        self.assertEqual(shipped(self.skill), out.split("\n")[:-1])
        code, out = self.sh("build.sh", "--sha256")
        self.assertEqual(0, code, out)
        self.assertEqual(content_sha(self.skill), out.strip())


class BuildLint(Sandbox):
    def fails(self, needle):
        code, out = self.build()
        self.assertNotEqual(0, code, out)
        self.assertIn(needle, out.lower())
        self.assertFalse(os.path.exists(self.out), "a package that fails lint must not be left behind")

    def test_name_must_equal_the_folder(self):
        self.edit("SKILL.md", lambda t: t.replace("name: solution-research", "name: other-name", 1))
        self.fails("name")

    def test_missing_frontmatter(self):
        self.edit("SKILL.md", lambda t: t.split("---", 2)[2])
        self.fails("frontmatter")

    def test_description_over_1024_characters(self):
        def widen(t):
            head, rest = t.split('description: "', 1)
            return head + 'description: "' + "x" * 1100 + rest
        self.edit("SKILL.md", widen)
        self.fails("1024")

    def test_description_with_angle_brackets(self):
        self.edit("SKILL.md", lambda t: t.replace('description: "Researches', 'description: "<b>Researches', 1))
        self.fails("angle")

    def test_skill_md_must_stay_under_500_lines(self):
        self.edit("SKILL.md", lambda t: t + "filler\n" * 400)
        self.fails("500")

    def test_a_broken_relative_reference(self):
        self.edit("SKILL.md", lambda t: t + "\nSee `references/missing-file.md`.\n")
        self.fails("references/missing-file.md")

    def test_a_broken_reference_inside_references(self):
        self.write("references/extra.md", "Read `assets/briefs/nope.md` and [x](stages/none.md).\n")
        self.fails("nope.md")

    def test_references_with_placeholders_are_not_checked(self):
        self.write("references/extra.md", "Render `assets/briefs/<name>.md` into `discovery/raw/<slug>.json`.\n")
        code, out = self.build()
        self.assertEqual(0, code, out)

    def test_no_machine_paths(self):
        for text, needle in (("/Users/someone/file", "/users/"), ("/private/tmp/x", "/private/tmp"),
                             ("claude-501", "claude-501")):
            with self.subTest(text=text):
                self.write("references/leak.md", f"path {text}\n")
                self.fails(needle)
                os.remove(os.path.join(self.skill, "references", "leak.md"))

    def test_no_model_family_names(self):
        for text, needle in (("Opus", "opus"), ("sonnet", "sonnet"), ("HAIKU", "haiku"), ("gpt-4", "gpt-")):
            with self.subTest(text=text):
                self.write("references/leak.md", f"use {text} here\n")
                self.fails(needle)
                os.remove(os.path.join(self.skill, "references", "leak.md"))

    def test_chatgpt_as_a_host_name_is_allowed(self):
        self.write("references/host.md", "Lane D is ChatGPT with a SKILL.md upload.\n")
        code, out = self.build()
        self.assertEqual(0, code, out)

    def test_the_forbidden_scan_covers_scripts(self):
        self.write("scripts/sr/leak.py", "# written on /Users/someone/x\n")
        self.fails("/users/")


class BuildRunsTheTests(Sandbox):
    def make_tests(self, body):
        tests = os.path.join(self.cand, "tests")
        os.makedirs(tests)
        with open(os.path.join(tests, "test_one.py"), "w") as f:
            f.write("import unittest\n\nclass T(unittest.TestCase):\n    def test_x(self):\n        " + body + "\n")

    def test_a_failing_test_fails_the_build(self):
        self.make_tests("self.assertTrue(False)")
        code, out = self.sh("build.sh", "--out", self.out)
        self.assertNotEqual(0, code, out)
        self.assertIn("unittest", out.lower())
        self.assertFalse(os.path.exists(self.out))

    def test_a_passing_suite_lets_the_build_finish(self):
        self.make_tests("self.assertTrue(True)")
        code, out = self.sh("build.sh", "--out", self.out)
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.exists(self.out))

    def test_skip_tests_says_so(self):
        code, out = self.build()
        self.assertIn("skipped", out.lower())


class InstallClaude(Sandbox):
    def link(self):
        return os.path.join(self.home, ".claude", "skills", NAME)

    def test_creates_a_symlink_to_the_skill_folder(self):
        code, out = self.install("--claude")
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.islink(self.link()))
        self.assertEqual(os.path.realpath(self.skill), os.path.realpath(self.link()))

    def test_is_idempotent(self):
        self.install("--claude")
        code, out = self.install("--claude")
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.islink(self.link()))

    def test_repoints_a_symlink_that_points_elsewhere(self):
        os.makedirs(os.path.dirname(self.link()))
        os.symlink(self.tmp, self.link())
        code, out = self.install("--claude")
        self.assertEqual(0, code, out)
        self.assertEqual(os.path.realpath(self.skill), os.path.realpath(self.link()))

    def test_refuses_a_real_directory(self):
        os.makedirs(self.link())
        marker = os.path.join(self.link(), "keep.txt")
        with open(marker, "w") as f:
            f.write("mine")
        code, out = self.install("--claude")
        self.assertNotEqual(0, code, out)
        self.assertFalse(os.path.islink(self.link()))
        self.assertTrue(os.path.exists(marker))

    def test_refuses_a_regular_file(self):
        os.makedirs(os.path.dirname(self.link()))
        with open(self.link(), "w") as f:
            f.write("x")
        code, _ = self.install("--claude")
        self.assertNotEqual(0, code)
        self.assertFalse(os.path.islink(self.link()))


class InstallCodex(Sandbox):
    def dest(self):
        return os.path.join(self.home, ".codex", "skills", NAME)

    def test_copies_the_shipped_files_and_stamps_the_hash(self):
        code, out = self.install("--codex")
        self.assertEqual(0, code, out)
        self.assertFalse(os.path.islink(self.dest()))
        self.assertEqual(shipped(self.skill), [r for r in shipped(self.dest())])
        with open(os.path.join(self.dest(), ".content-sha256"), encoding="utf-8") as f:
            self.assertEqual(content_sha(self.skill), f.read().strip())
        self.assertTrue(os.stat(os.path.join(self.dest(), "scripts", "sr.py")).st_mode & stat.S_IXUSR)

    def test_leaves_out_tests_design_and_caches(self):
        self.write("scripts/sr/__pycache__/x.pyc", "junk")
        self.write(".DS_Store", "junk")
        self.write("DESIGN.md", "# d\n")
        self.install("--codex")
        for bad in ("__pycache__", ".DS_Store", "DESIGN.md", "tests"):
            self.assertFalse(os.path.exists(os.path.join(self.dest(), bad)) or
                             os.path.exists(os.path.join(self.dest(), "scripts", "sr", bad)), bad)

    def test_a_second_install_replaces_the_copy(self):
        self.install("--codex")
        self.write("references/new-note.md", "new\n")
        os.remove(os.path.join(self.skill, "references", "rubric.md"))
        code, out = self.install("--codex")
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.exists(os.path.join(self.dest(), "references", "new-note.md")))
        self.assertFalse(os.path.exists(os.path.join(self.dest(), "references", "rubric.md")))
        with open(os.path.join(self.dest(), ".content-sha256"), encoding="utf-8") as f:
            self.assertEqual(content_sha(self.skill), f.read().strip())

    def test_refuses_when_it_also_exists_in_agents_skills(self):
        dup = os.path.join(self.home, ".agents", "skills", NAME)
        os.makedirs(dup)
        code, out = self.install("--codex")
        self.assertNotEqual(0, code, out)
        self.assertIn(".agents", out)
        self.assertFalse(os.path.exists(self.dest()))

    def test_refuses_a_foreign_directory_without_a_stamp(self):
        os.makedirs(self.dest())
        marker = os.path.join(self.dest(), "mine.txt")
        with open(marker, "w") as f:
            f.write("x")
        code, out = self.install("--codex")
        self.assertNotEqual(0, code, out)
        self.assertTrue(os.path.exists(marker))
        code, out = self.install("--codex", "--force")
        self.assertEqual(0, code, out)
        self.assertFalse(os.path.exists(marker))


class InstallAllAndCheck(Sandbox):
    def dest(self):
        return os.path.join(self.home, ".codex", "skills", NAME)

    def link(self):
        return os.path.join(self.home, ".claude", "skills", NAME)

    def test_all_installs_both(self):
        code, out = self.install("--all")
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.islink(self.link()))
        self.assertTrue(os.path.isfile(os.path.join(self.dest(), ".content-sha256")))

    def test_check_passes_when_nothing_drifted(self):
        self.install("--all")
        code, out = self.install("--check")
        self.assertEqual(0, code, out)

    def test_check_flags_a_missing_install(self):
        code, out = self.install("--check")
        self.assertEqual(1, code, out)
        self.assertIn("not installed", out.lower())

    def test_check_can_look_at_one_target(self):
        self.install("--claude")
        self.assertEqual(0, self.install("--check", "--claude")[0])
        self.assertEqual(1, self.install("--check", "--codex")[0])

    def test_check_flags_a_repo_change_the_codex_copy_lacks(self):
        self.install("--all")
        self.edit("references/rubric.md", lambda t: t + "\nA new rule.\n")
        code, out = self.install("--check")
        self.assertEqual(1, code, out)
        self.assertIn("codex", out.lower())
        self.assertIn("stale", out.lower())
        self.assertEqual(0, self.install("--check", "--claude")[0], "a symlink follows the repo, so it cannot drift")

    def test_check_flags_an_edit_made_inside_the_codex_copy(self):
        self.install("--all")
        with open(os.path.join(self.dest(), "SKILL.md"), "a") as f:
            f.write("local edit\n")
        code, out = self.install("--check")
        self.assertEqual(1, code, out)
        self.assertIn("modified", out.lower())

    def test_check_flags_a_missing_file_in_the_codex_copy(self):
        self.install("--codex")
        os.remove(os.path.join(self.dest(), "references", "modes.md"))
        code, out = self.install("--check", "--codex")
        self.assertEqual(1, code, out)
        self.assertIn("modes.md", out)

    def test_check_flags_a_symlink_to_another_place(self):
        os.makedirs(os.path.dirname(self.link()))
        os.symlink(self.tmp, self.link())
        code, out = self.install("--check", "--claude")
        self.assertEqual(1, code, out)

    def test_check_flags_a_real_directory_where_the_symlink_belongs(self):
        os.makedirs(self.link())
        code, out = self.install("--check", "--claude")
        self.assertEqual(1, code, out)
        self.assertIn("not a symlink", out.lower())

    def test_check_flags_a_duplicate_in_agents_skills(self):
        self.install("--codex")
        os.makedirs(os.path.join(self.home, ".agents", "skills", NAME))
        code, out = self.install("--check", "--codex")
        self.assertEqual(1, code, out)
        self.assertIn(".agents", out)

    def test_check_writes_nothing(self):
        self.install("--codex")
        before = sorted(os.walk(self.home))
        self.install("--check")
        self.assertEqual(before, sorted(os.walk(self.home)))


class InstallHomeAndUsage(Sandbox):
    def test_sr_install_home_beats_home(self):
        elsewhere = os.path.join(self.tmp, "elsewhere")
        os.makedirs(elsewhere)
        env = dict(self.env, SR_INSTALL_HOME=elsewhere)
        code, out = self.install("--claude", env=env)
        self.assertEqual(0, code, out)
        self.assertTrue(os.path.islink(os.path.join(elsewhere, ".claude", "skills", NAME)))
        self.assertFalse(os.path.exists(os.path.join(self.home, ".claude")))

    def test_the_real_home_is_not_touched(self):
        real = os.path.expanduser("~")
        watched = [os.path.join(real, ".claude", "skills", NAME), os.path.join(real, ".codex", "skills", NAME)]
        before = [(os.path.lexists(p), os.path.realpath(p) if os.path.lexists(p) else None) for p in watched]
        self.install("--all")
        self.install("--check")
        after = [(os.path.lexists(p), os.path.realpath(p) if os.path.lexists(p) else None) for p in watched]
        self.assertEqual(before, after)

    def test_no_arguments_prints_usage(self):
        code, out = self.install()
        self.assertEqual(2, code, out)
        self.assertIn("usage", out.lower())

    def test_unknown_option_is_a_usage_error(self):
        code, out = self.install("--bogus")
        self.assertEqual(2, code, out)

    def test_check_alone_with_no_install_still_runs(self):
        code, out = self.install("--check")
        self.assertEqual(1, code, out)


if __name__ == "__main__":
    unittest.main()
