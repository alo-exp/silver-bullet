"""Unit tests for scripts/enterprise-e2e/lib/currency_scan.py (row 3 product-work check)."""

import os
import subprocess
import tempfile
import unittest

from sbtest import load_module

scan = load_module("scripts/enterprise-e2e/lib/currency_scan.py")


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, text=True).stdout.strip()


class Repo:
    def __init__(self, path):
        self.path = path
        git(path, "init", "-q", "-b", "main")
        for key, value in (("user.email", "t@example.com"), ("user.name", "t"), ("commit.gpgsign", "false")):
            git(path, "config", key, value)

    def write(self, rel, text):
        full = os.path.join(self.path, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as fh:
            fh.write(text)

    def commit(self, message="work"):
        git(self.path, "add", "-A")
        git(self.path, "commit", "-q", "--allow-empty", "-m", message)
        return git(self.path, "rev-parse", "HEAD")


class LanguageTests(unittest.TestCase):
    def test_code_files_under_api_only(self):
        self.assertEqual(scan.language("api/src/a.ts"), "c")
        self.assertEqual(scan.language("api/a.py"), "py")
        self.assertIsNone(scan.language("web/a.js"))
        self.assertIsNone(scan.language("api/README.md"))
        self.assertIsNone(scan.language("api/src/Makefile"))
        self.assertIsNone(scan.language("api/v1.2/Makefile"))


class WordTests(unittest.TestCase):
    def test_whole_token_only(self):
        for text in ("currency", "Currency", "CURRENCY_CODE", "toCurrency", "currencyCode", "currencies",
                     "rates.Currencies", "++currencyCount"):
            self.assertIsNotNone(scan.WORD.search(text), text)
        for text in ("concurrency", "maxConcurrency", "CONCURRENCY", "currenc", "currencRate", "Currenc"):
            self.assertIsNone(scan.WORD.search(text), text)


class CodeLinesTests(unittest.TestCase):
    def test_c_family(self):
        text = 'a // c1\n/* b1\nb2 */ x\ny = "//not" + \'/*not\' + `t1\nt2 // kept`\nz = "esc \\" // still string"\n'
        self.assertEqual(scan.code_lines(text, "c"), [
            "a ", "", " x", 'y = "//not" + \'/*not\' + `t1', "t2 // kept`", 'z = "esc \\" // still string"', ""])

    def test_single_line_string_ends_at_its_line(self):
        self.assertEqual(scan.code_lines("fn f<'a>(x) // c\nlet c = 1;", "c"), ["fn f<'a>(x) ", "let c = 1;"])

    def test_backslash_before_a_line_break_in_a_string(self):
        self.assertEqual(scan.code_lines('s = "a\\\nb" // c', "c"), ['s = "a\\', 'b" '])

    def test_backslash_at_the_end_of_the_text(self):
        self.assertEqual(scan.code_lines('s = "a\\', "c"), ['s = "a\\'])

    def test_python(self):
        text = 'x = 1  # c\n"""doc\ncurrency"""\ny = """s""" + \'#\'\n    \'\'\'d\'\'\'\n'
        self.assertEqual(scan.code_lines(text, "py"), ["x = 1  ", "", "", 'y = """s""" + \'#\'', "    ", ""])

    def test_ruby(self):
        text = "a = 1 # c\n=begin\ncurrency\n=end trailing\nb = 2\nc = 3 =begin\n"
        self.assertEqual(scan.code_lines(text, "rb"), ["a = 1 ", "", "", "", "b = 2", "c = 3 =begin", ""])

    def test_ruby_block_open_at_end_of_file(self):
        self.assertEqual(scan.code_lines("=begin\ncurrency\n=end", "rb"), ["", "", ""])

    def test_php_and_sql(self):
        self.assertEqual(scan.code_lines("$a = 1; # c\n$b = '#x'; // d\n", "php"), ["$a = 1; ", "$b = '#x'; ", ""])
        self.assertEqual(scan.code_lines("select 'it''s' -- c\n/* x */ y\n", "sql"), ["select 'it''s' ", " y", ""])
        self.assertEqual(scan.code_lines("select 'a\\' -- c", "sql"), ["select 'a\\' "])


class CommitTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Repo(self.tmp.name)
        self.repo.write("api/src/old.js", "const a = 1;\n")
        self.repo.write("api/src/keep.js", "const k = 1;\n")
        self.base = self.repo.commit("baseline")

    def tearDown(self):
        self.tmp.cleanup()

    def adds(self, sha):
        return scan.commit_adds_currency(self.repo.path, sha)

    def test_root_commit_and_plain_code(self):
        self.assertFalse(self.adds(self.base))
        self.repo.write("api/src/rate.js", "const currencyRate = 1;\n")
        self.assertTrue(self.adds(self.repo.commit()))

    def test_comment_only_and_non_code(self):
        self.repo.write("api/src/rate.js", "// currency\n")
        self.repo.write("api/README.md", "currency\n")
        self.repo.write("web/currency.js", "const currencyRate = 1;\n")
        self.assertFalse(self.adds(self.repo.commit()))

    def test_currency_named_path_needs_code(self):
        self.repo.write("api/src/currency/empty.js", "")
        self.assertFalse(self.adds(self.repo.commit()))
        self.repo.write("api/src/currency/notes.js", "// only a note\n")
        self.assertFalse(self.adds(self.repo.commit()))
        self.repo.write("api/src/currency/convert.js", "module.exports = {};\n")
        self.assertTrue(self.adds(self.repo.commit()))

    def test_rename_delete_and_copy(self):
        git(self.repo.path, "mv", "api/src/old.js", "api/src/currency-old.js")
        self.assertFalse(self.adds(self.repo.commit("pure rename")))
        git(self.repo.path, "rm", "-q", "api/src/currency-old.js")
        self.assertFalse(self.adds(self.repo.commit("delete")))
        git(self.repo.path, "mv", "api/src/keep.js", "api/src/currency keep.js")
        self.repo.write("api/src/currency keep.js", "const k = 1;\nconst more = 2;\n")
        self.assertTrue(self.adds(self.repo.commit("rename with an edit")))

    def test_copy_entries_are_read(self):
        original = scan._git

        class Proc:
            returncode = 0
            stdout = b":100644 100644 a b C100\0api/a.js\0api/currency b.js\0:100644 000000 a b D\0api/gone.js\0"

        try:
            scan._git = lambda *a: Proc()
            self.assertEqual(scan.changed_files("/x", "s"), [("api/a.js", "api/currency b.js")])
        finally:
            scan._git = original

    def test_whitespace_only_edit(self):
        self.repo.write("api/src/fmt.js", "const toCurrency = 1;\n")
        self.repo.commit()
        self.repo.write("api/src/fmt.js", "const  toCurrency = 1;\n")
        self.assertFalse(self.adds(self.repo.commit()))

    def test_hunk_without_a_count_and_line_past_the_end(self):
        original = scan.added_line_numbers
        try:
            self.repo.write("api/src/x.js", "const currencyRate = 1;\n")
            sha = self.repo.commit()
            self.assertEqual(original(self.repo.path, sha, None, "api/src/x.js"), [1])
            scan.added_line_numbers = lambda *a: [99]
            self.assertFalse(self.adds(sha))
        finally:
            scan.added_line_numbers = original

    def test_unknown_commit(self):
        self.assertEqual(scan.changed_files(self.repo.path, "0" * 40), [])
        self.assertFalse(self.adds("0" * 40))


class MainTests(unittest.TestCase):
    def test_usage(self):
        self.assertEqual(scan.main(["x"]), 2)
        self.assertEqual(scan.main(["x", "", "sha"]), 2)
        self.assertEqual(scan.main(["x", "/repo", ""]), 2)

    def test_script_entry_point(self):
        proc = subprocess.run(["python3", scan.__file__], capture_output=True, text=True, check=False)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("usage", proc.stderr)

    def test_verdict(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Repo(tmp)
            repo.write("api/a.py", "rate = currencies[0]\n")
            sha = repo.commit()
            self.assertEqual(scan.main(["x", tmp, sha]), 0)
            repo.write("api/b.py", "x = 1\n")
            self.assertEqual(scan.main(["x", tmp, repo.commit()]), 1)


if __name__ == "__main__":
    unittest.main()
