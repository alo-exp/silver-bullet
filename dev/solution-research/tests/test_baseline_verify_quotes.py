"""Characterisation tests for verify_quotes.py, moved unchanged from the 2026-11-29 run tools.

The 2026-11-29 tools folder had no tests for this module, so these pin its current behaviour before it is reused.
"""
import gzip
import unittest
import _bootstrap  # noqa: F401  (puts scripts/ on sys.path)
from sr import verify_quotes as vq


class Normalise(unittest.TestCase):
    def test_smart_quotes_dashes_markdown_and_case(self):
        self.assertEqual(vq.normalise("It’s **Bold** — “quoted”"), "it's bold \"quoted\"")  # the dash collapses into the space run

    def test_html_entities_and_zero_width_chars(self):
        self.assertEqual(vq.normalise("a&amp;b​ c"), "a&b c")

    def test_space_before_punctuation_removed(self):
        self.assertEqual(vq.normalise("Hello , world ."), "hello, world.")

    def test_none_is_empty(self):
        self.assertEqual(vq.normalise(None), "")


class QuoteMatch(unittest.TestCase):
    def test_exact_after_normalisation(self):
        self.assertEqual(vq.quote_match("Send  emails", "We Send emails in bulk"), "exact")

    def test_loose_ignores_tag_boundary_spacing(self):
        self.assertEqual(vq.quote_match("bulk send", "bulksend"), "loose")

    def test_absent_is_none_and_empty_quote_is_none(self):
        self.assertIsNone(vq.quote_match("zebra", "we send emails"))
        self.assertIsNone(vq.quote_match("", "anything"))

    def test_quote_in_text_is_boolean(self):
        self.assertTrue(vq.quote_in_text("send emails", "We send emails"))
        self.assertFalse(vq.quote_in_text("zebra", "We send emails"))


class HtmlToText(unittest.TestCase):
    def test_script_and_style_dropped_blocks_separated(self):
        h = "<p>one</p><script>var x=1;</script><style>p{}</style><p>two</p>"
        t = vq.html_to_text(h)
        self.assertNotIn("var x", t)
        self.assertNotIn("p{}", t)
        self.assertEqual(vq.normalise(t), "one two")


class Transport(unittest.TestCase):
    def test_gzip_body_is_decompressed_other_encodings_untouched(self):
        raw = gzip.compress(b"hello")
        self.assertEqual(vq.decode_body(raw, "gzip"), b"hello")
        self.assertEqual(vq.decode_body(b"hello", ""), b"hello")
        self.assertEqual(vq.decode_body(b"hello", "identity"), b"hello")

    def test_github_blob_urls_are_fetched_raw(self):
        self.assertEqual(vq.fetch_url("https://github.com/o/r/blob/abc/docs/a.md"),
                         "https://raw.githubusercontent.com/o/r/abc/docs/a.md")
        self.assertEqual(vq.fetch_url("https://example.com/x"), "https://example.com/x")


if __name__ == "__main__":
    unittest.main()
