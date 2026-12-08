import copy
import datetime
import unittest
import _bootstrap  # noqa: F401
from sr import config, maturity

TH = config.defaults()["maturity"]
SNAP = "2026-11-29"


def good(**over):
    f = {"snapshot_date": SNAP, "created_at": "2020-01-01", "rated_version": "v1.2.0",
         "releases": [{"tag": "v1.2.0", "published_at": "2026-10-01", "prerelease": False}],
         "last_commit_at": "2026-11-20",
         "contributors": [{"login": f"c{i}", "commits_12m": 20} for i in range(12)],
         "stars": 1000, "outside_authors_12m": 30, "package_pulls": 0, "named_production_user": False}
    f.update(over)
    return f


def ago(days):
    return (datetime.date(2026, 11, 29) - datetime.timedelta(days=days)).isoformat()


class Months(unittest.TestCase):
    def test_whole_months_with_day_of_month_rule(self):
        self.assertEqual(maturity.months_between("2025-11-29", "2026-11-29"), 12)
        self.assertEqual(maturity.months_between("2025-11-30", "2026-11-29"), 11)
        self.assertEqual(maturity.months_between("2024-11-29", "2026-11-29"), 24)

    def test_month_end_counts_as_a_full_month(self):
        self.assertEqual(maturity.months_between("2024-02-29", "2025-02-28"), 12)
        self.assertEqual(maturity.months_between("2025-08-31", "2025-09-30"), 1)


class AgeBoundaries(unittest.TestCase):
    def test_exactly_12_months_passes_m1_and_one_day_short_fails(self):
        self.assertTrue(maturity.assess(good(created_at="2025-11-29"), TH)["M1"])
        self.assertFalse(maturity.assess(good(created_at="2025-11-30"), TH)["M1"])

    def test_exactly_24_months_is_established_and_one_day_short_is_maintained(self):
        self.assertEqual(maturity.assess(good(created_at="2024-11-29"), TH)["tier"], "Established")
        self.assertEqual(maturity.assess(good(created_at="2024-11-30"), TH)["tier"], "Maintained")


class BusFactor(unittest.TestCase):
    def humans(self, *counts):
        return [{"login": f"h{i}", "commits_12m": n} for i, n in enumerate(counts)]

    def test_three_humans_with_ten_commits_pass_and_nine_commits_do_not_count(self):
        self.assertTrue(maturity.assess(good(contributors=self.humans(10, 10, 10)), TH)["M3"])
        self.assertFalse(maturity.assess(good(contributors=self.humans(10, 10, 9)), TH)["M3"])

    def test_top_contributor_share_of_exactly_80_percent_fails_and_below_passes(self):
        res = maturity.assess(good(contributors=self.humans(80, 10, 10)), TH)  # 80 of 100 commits
        self.assertEqual(res["top_share"], 0.8)
        self.assertFalse(res["M3"])
        res = maturity.assess(good(contributors=self.humans(79, 11, 10)), TH)  # 79 of 100 commits
        self.assertEqual(res["top_share"], 0.79)
        self.assertTrue(res["M3"])

    def test_share_counts_every_human_commit_including_contributors_below_ten(self):
        res = maturity.assess(good(contributors=self.humans(30, 10, 10, 5, 5)), TH)  # 30 of 60
        self.assertEqual(res["top_share"], 0.5)

    def test_bots_are_excluded_from_count_and_share(self):
        crowd = self.humans(10, 10) + [{"login": "ci", "commits_12m": 900, "bot": True}]
        res = maturity.assess(good(contributors=crowd), TH)
        self.assertFalse(res["M3"])  # two humans only
        crowd = self.humans(10, 10, 10) + [{"login": "dependabot[bot]", "commits_12m": 900}]
        res = maturity.assess(good(contributors=crowd), TH)
        self.assertTrue(res["M3"])   # the bot neither counts nor pushes a human over the share limit
        self.assertEqual(round(res["top_share"], 3), 0.333)

    def test_aggregated_facts_are_accepted_when_there_is_no_contributor_list(self):
        f = good()
        del f["contributors"]
        f.update(human_contributors_ge10_commits_12m=5, human_contributors_ge1_commit_12m=12,
                 top_contributor_share_12m=0.3)
        res = maturity.assess(f, TH)
        self.assertTrue(res["M3"])
        self.assertEqual(res["active_contributors"], 12)


class StableRelease(unittest.TestCase):
    def test_prerelease_label_on_the_rated_version_fails_m2(self):
        for label in ("v7.0.0-beta.3", "2.0.0-alpha", "1.0.0-rc1", "3.0.0-prerelease"):
            res = maturity.assess(good(rated_version=label), TH)
            self.assertFalse(res["M2"], label)
            self.assertEqual(res["tier"], "Early", label)
        self.assertTrue(maturity.assess(good(rated_version="v1.2.0"), TH)["M2"])

    def test_explicit_prerelease_flag_and_prerelease_only_releases_fail_m2(self):
        self.assertFalse(maturity.assess(good(rated_version_prerelease=True), TH)["M2"])
        rels = [{"tag": "v2-rc1", "published_at": "2026-11-01", "prerelease": True}]
        self.assertFalse(maturity.assess(good(releases=rels), TH)["M2"])

    def test_stable_release_window_is_six_months_inclusive(self):
        edge = [{"tag": "t", "published_at": "2026-05-29", "prerelease": False}]
        late = [{"tag": "t", "published_at": "2026-05-28", "prerelease": False}]
        self.assertTrue(maturity.assess(good(releases=edge), TH)["M2"])
        self.assertFalse(maturity.assess(good(releases=late), TH)["M2"])


class Activity(unittest.TestCase):
    def test_commit_within_90_days_and_release_within_180_days_inclusive(self):
        rel = lambda d: [{"tag": "t", "published_at": ago(d), "prerelease": False}]
        self.assertTrue(maturity.assess(good(last_commit_at=ago(90), releases=rel(150)), TH)["M4"])
        self.assertFalse(maturity.assess(good(last_commit_at=ago(91), releases=rel(150)), TH)["M4"])
        self.assertTrue(maturity.assess(good(last_commit_at=ago(10), releases=rel(180)), TH)["M4"])
        self.assertFalse(maturity.assess(good(last_commit_at=ago(10), releases=rel(181)), TH)["M4"])

    def test_a_prerelease_counts_as_a_release_for_m4(self):
        rel = [{"tag": "t", "published_at": ago(30), "prerelease": True}]
        self.assertTrue(maturity.assess(good(releases=rel), TH)["M4"])

    def test_dormant_when_m4_fails_whatever_else_passes(self):
        self.assertEqual(maturity.assess(good(last_commit_at=ago(120)), TH)["tier"], "Dormant")


class Adoption(unittest.TestCase):
    def test_two_of_four_signals_needed(self):
        base = dict(stars=0, outside_authors_12m=0, package_pulls=0, named_production_user=False)
        one = maturity.assess(good(**dict(base, stars=500)), TH)
        self.assertFalse(one["M5"])
        two = maturity.assess(good(**dict(base, stars=500, package_pulls=10000)), TH)
        self.assertTrue(two["M5"])
        self.assertFalse(maturity.assess(good(**dict(base, stars=499, package_pulls=9999)), TH)["M5"])
        three = maturity.assess(good(**dict(base, outside_authors_12m=20, named_production_user=True)), TH)
        self.assertTrue(three["M5"])


class Tiers(unittest.TestCase):
    def test_established_needs_ten_active_contributors(self):
        few = [{"login": f"c{i}", "commits_12m": 20} for i in range(9)]
        self.assertEqual(maturity.assess(good(contributors=few), TH)["tier"], "Maintained")
        self.assertEqual(maturity.assess(good(), TH)["tier"], "Established")

    def test_maintained_needs_m3_or_m5(self):
        solo = [{"login": "a", "commits_12m": 50}]
        res = maturity.assess(good(contributors=solo, stars=10, outside_authors_12m=0), TH)
        self.assertEqual(res["tier"], "Early")
        self.assertTrue(any("neither M3 nor M5" in x for x in res["reasons"]), res["reasons"])
        res = maturity.assess(good(contributors=solo), TH)  # M5 passes via stars and outside authors
        self.assertEqual(res["tier"], "Maintained")

    def test_early_when_young(self):
        res = maturity.assess(good(created_at="2026-06-01"), TH)
        self.assertEqual(res["tier"], "Early")

    def test_thresholds_come_from_config(self):
        th = copy.deepcopy(TH)
        th["min_age_months"] = 6
        self.assertTrue(maturity.assess(good(created_at="2026-05-29"), th)["M1"])
        self.assertFalse(maturity.assess(good(created_at="2026-05-29"), TH)["M1"])
        crowd = [{"login": f"h{i}", "commits_12m": n} for i, n in enumerate((50, 45, 45))]  # top share 50/140 = 0.357
        self.assertTrue(maturity.assess(good(contributors=crowd), TH)["M3"])
        th["top_contributor_max_share"] = 0.3
        self.assertFalse(maturity.assess(good(contributors=crowd), th)["M3"])


if __name__ == "__main__":
    unittest.main()
