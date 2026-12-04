import hashlib
import os
import unittest
import _bootstrap  # noqa: F401
import _fixtures as fx
from sr import config, quotes

PAGE = "We support throttled bulk sending with a sliding window limit for large lists."


def cell(level="native", url="https://x.test/docs", quote="throttled bulk sending", rendered=False):
    return {"level": level, "url": url, "quote": quote, "rendered": rendered}


class WordLimit(unittest.TestCase):
    def test_word_count_splits_on_whitespace(self):
        self.assertEqual(quotes.word_count("one  two\nthree"), 3)
        self.assertEqual(quotes.word_count(""), 0)

    def test_a_quote_of_30_words_is_accepted_and_31_is_rejected(self):
        ok = " ".join(["word"] * 30)
        long = " ".join(["word"] * 31)
        self.assertEqual(quotes.check_text(ok, ok, offline=False), "ok")
        self.assertEqual(quotes.check_text(long, long, offline=False), "quote-too-long")

    def test_the_limit_is_configurable(self):
        self.assertEqual(quotes.check_text("a b c", "a b c", max_words=2, offline=False), "quote-too-long")

    def test_an_empty_quote_is_no_quote(self):
        self.assertEqual(quotes.check_text("", PAGE, offline=True), "no-quote")


class CheckText(unittest.TestCase):
    def test_live_exact_and_loose_matches(self):
        self.assertEqual(quotes.check_text("throttled bulk sending", PAGE, offline=False), "ok")
        self.assertEqual(quotes.check_text("throttledbulksending", PAGE, offline=False), "ok-loose")

    def test_offline_match_on_saved_text_yields_saved_text(self):
        self.assertEqual(quotes.check_text("throttled bulk sending", PAGE, offline=True), "saved-text")
        self.assertEqual(quotes.check_text("throttledbulksending", PAGE, offline=True), "saved-text")

    def test_missing_quote_is_not_found_in_both_modes(self):
        self.assertEqual(quotes.check_text("zebra crossing", PAGE, offline=True), "quote-not-found")
        self.assertEqual(quotes.check_text("zebra crossing", PAGE, offline=False), "quote-not-found")


class Pages(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()

    def test_page_path_uses_the_sha1_of_the_url(self):
        url = "https://x.test/docs"
        want = os.path.join(self.run, "pages", "p", hashlib.sha1(url.encode()).hexdigest() + ".txt")
        self.assertEqual(quotes.page_path(self.run, "p", url), want)

    def test_snapshot_round_trip_keeps_url_time_rendered_flag_and_text(self):
        quotes.write_page(self.run, "p", "https://x.test/docs", PAGE, "2026-12-01T10:00:00Z", rendered=True)
        page = quotes.read_page(self.run, "p", "https://x.test/docs")
        self.assertEqual((page["url"], page["fetched_at"], page["rendered"], page["text"]),
                         ("https://x.test/docs", "2026-12-01T10:00:00Z", True, PAGE))
        with open(quotes.page_path(self.run, "p", "https://x.test/docs"), encoding="utf-8") as f:
            self.assertEqual(f.read().splitlines()[0], "https://x.test/docs")

    def test_missing_snapshot_reads_as_none(self):
        self.assertIsNone(quotes.read_page(self.run, "p", "https://nowhere.test"))


class CheckCell(unittest.TestCase):
    def setUp(self):
        self.run = fx.tmp_run()
        quotes.write_page(self.run, "p", "https://x.test/docs", PAGE, "2026-12-01T10:00:00Z")

    def test_offline_with_saved_page_yields_saved_text(self):
        self.assertEqual(quotes.check_cell(self.run, "p", cell()), "saved-text")

    def test_offline_without_saved_page_is_no_saved_text(self):
        self.assertEqual(quotes.check_cell(self.run, "p", cell(url="https://other.test/")), "no-saved-text")

    def test_offline_quote_absent_from_saved_page(self):
        self.assertEqual(quotes.check_cell(self.run, "p", cell(quote="zebra crossing")), "quote-not-found")

    def test_cell_without_url_or_quote_is_no_quote(self):
        self.assertEqual(quotes.check_cell(self.run, "p", cell(url=None, quote=None)), "no-quote")

    def test_live_check_uses_the_fetcher_saves_a_snapshot_and_reports_ok(self):
        calls = []

        def fetcher(url):
            calls.append(url)
            return "Fresh page: throttled bulk sending is supported.", None
        res = quotes.check_cell(self.run, "p", cell(url="https://live.test/a"), offline=False, fetcher=fetcher)
        self.assertEqual((res, calls), ("ok", ["https://live.test/a"]))
        self.assertIsNotNone(quotes.read_page(self.run, "p", "https://live.test/a"))

    def test_live_fetch_failure(self):
        res = quotes.check_cell(self.run, "p", cell(url="https://dead.test/"), offline=False,
                                fetcher=lambda u: (None, "URLError"))
        self.assertEqual(res, "fetch-failed")


class EffectiveLevel(unittest.TestCase):
    def test_verified_saved_text_and_failed(self):
        self.assertEqual(quotes.effective_level(cell(), "ok"), ("native", "verified"))
        self.assertEqual(quotes.effective_level(cell(), "ok-loose"), ("native", "verified"))
        self.assertEqual(quotes.effective_level(cell(), "saved-text"), ("native", "saved-text"))
        self.assertEqual(quotes.effective_level(cell(), "quote-not-found"), ("unverified", "failed"))
        self.assertEqual(quotes.effective_level(cell(), "quote-too-long"), ("unverified", "failed"))
        self.assertEqual(quotes.effective_level(cell(), "no-saved-text"), ("unverified", "failed"))

    def test_rendered_cell_with_unreachable_page_keeps_saved_text_evidence(self):
        self.assertEqual(quotes.effective_level(cell(rendered=True), "fetch-failed"), ("native", "saved-text"))

    def test_a_too_long_quote_is_rejected_even_on_a_rendered_cell(self):
        self.assertEqual(quotes.effective_level(cell(rendered=True), "quote-too-long"), ("unverified", "failed"))

    def test_non_positive_levels_need_no_quote(self):
        self.assertEqual(quotes.effective_level(cell("none", None, None), "no-quote"), ("none", "none"))


class CheckRun(unittest.TestCase):
    def test_checks_every_positive_cell_and_counts_results(self):
        run = fx.tmp_run()
        quotes.write_page(run, "p", "https://x.test/docs", PAGE, "t")
        cells = {"p": {"A1": cell(), "A2": cell(quote="zebra crossing"), "A3": cell("none", None, None),
                       "A4": cell(url="https://other.test/")}}
        cfg = config.merge({"run": {"mode": "standard"}})
        out = quotes.check_run(run, cells, cfg)
        self.assertEqual(out["results"]["p"], {"A1": "saved-text", "A2": "quote-not-found", "A4": "no-saved-text"})
        self.assertEqual(out["summary"], {"saved-text": 1, "quote-not-found": 1, "no-saved-text": 1})


if __name__ == "__main__":
    unittest.main()
