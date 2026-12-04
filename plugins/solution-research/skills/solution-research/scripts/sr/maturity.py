"""Maturity tiers (M1-M5) from repository facts and the thresholds in run-config.json.

Facts (all dates ISO, the snapshot date is the reference):
  snapshot_date, created_at, rated_version (label), rated_version_prerelease (optional bool),
  releases [{tag, published_at, prerelease}], last_commit_at,
  contributors [{login, commits_12m, bot?}] or the aggregates human_contributors_ge1_commit_12m,
  human_contributors_ge10_commits_12m and top_contributor_share_12m,
  stars, outside_authors_12m, package_pulls, named_production_user.
"""
import calendar
import datetime
import re

_PRERELEASE = re.compile(r"(^|[^a-z])(alpha|beta|rc\d*|pre-?release)([^a-z]|$)", re.I)


def _date(s):
    return datetime.date.fromisoformat(str(s)[:10])


def _add_months(d, n):
    y, m = divmod(d.year * 12 + d.month - 1 + n, 12)
    return datetime.date(y, m + 1, min(d.day, calendar.monthrange(y, m + 1)[1]))


def months_between(start, end):
    """Whole calendar months from ISO date start to ISO date end (a month-end counts as a full month)."""
    a, b = _date(start), _date(end)
    n = (b.year - a.year) * 12 + b.month - a.month
    if b.day < a.day and b.day != calendar.monthrange(b.year, b.month)[1]:
        n -= 1
    return n


def _is_bot(c):
    login = str(c.get("login", "")).lower()
    return bool(c.get("bot")) or login.endswith("[bot]") or login.endswith("-bot")


def _contributors(facts, th):
    """(count with enough commits, active humans, top share) with bots excluded."""
    if "contributors" in facts:
        humans = [c for c in facts["contributors"] if not _is_bot(c)]
        counts = [int(c.get("commits_12m", 0)) for c in humans]
        total = sum(counts)
        enough = sum(1 for n in counts if n >= th["contributor_min_commits"])
        return enough, sum(1 for n in counts if n >= 1), (max(counts) / total if total else 1.0)
    return (facts.get("human_contributors_ge10_commits_12m", 0), facts.get("human_contributors_ge1_commit_12m", 0),
            facts.get("top_contributor_share_12m", 1.0))


def assess(facts, thresholds):
    """{"tier", "M1".."M5", "reasons", "active_contributors", "top_share"} from facts and config maturity thresholds."""
    th, snap = thresholds, _date(facts["snapshot_date"])
    age = months_between(facts["created_at"], facts["snapshot_date"])
    m1 = age >= th["min_age_months"]
    old_enough = age >= th["established_age_months"]
    releases = facts.get("releases", [])
    window = _add_months(snap, -th["release_window_months"])
    stable_recent = any(not r.get("prerelease") and _date(r["published_at"]) >= window for r in releases)
    label = str(facts.get("rated_version", ""))
    labelled_pre = bool(facts.get("rated_version_prerelease")) or bool(_PRERELEASE.search(label))
    m2 = stable_recent and not labelled_pre
    enough, active, share = _contributors(facts, th)
    m3 = enough >= th["min_contributors_with_commits"] and share < th["top_contributor_max_share"]
    commit_ok = (snap - _date(facts["last_commit_at"])).days <= th["commit_window_days"] if facts.get("last_commit_at") else False
    release_ok = any((snap - _date(r["published_at"])).days <= th["release_window_days"] for r in releases)
    m4 = commit_ok and release_ok
    signals = [facts.get("stars", 0) >= th["adoption_stars"],
               facts.get("outside_authors_12m", 0) >= th["adoption_outside_authors"],
               facts.get("package_pulls", 0) >= th["adoption_package_pulls"],
               bool(facts.get("named_production_user"))]
    m5 = sum(signals) >= th["adoption_min_signals"]

    reasons = [f"M1 age {age} months (min {th['min_age_months']}, established {th['established_age_months']}): {m1}",
               f"M2 stable release in window and rated version not prerelease: {m2}",
               f"M3 {enough} humans with >= {th['contributor_min_commits']} commits, top share {share:.3f}: {m3}",
               f"M4 commit within {th['commit_window_days']} days and release within {th['release_window_days']} days: {m4}",
               f"M5 {sum(signals)} of 4 adoption signals (need {th['adoption_min_signals']}): {m5}"]
    if not m4:
        tier = "Dormant"
    elif old_enough and m2 and m3 and m5 and active >= th["established_min_active_contributors"]:
        tier = "Established"
    elif m1 and m2 and (m3 or m5):
        tier = "Maintained"
    else:
        tier = "Early"
        if m1 and m2:
            reasons.append("M1, M2 and M4 pass but neither M3 nor M5: assigned Early, flag in the report")
    return {"tier": tier, "M1": m1, "M2": m2, "M3": m3, "M4": m4, "M5": m5, "reasons": reasons,
            "active_contributors": active, "top_share": round(share, 4)}
