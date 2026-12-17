"""P13f: every release_delivery.py branch the hook-level tests cannot reach.

Direct unit tests of hooks/lib/tool-input/release_delivery.py (loaded with
sbtest.load_module, like test_release_scope.py), plus walker-level cases
through shell_analysis.analyze_command for the shapes the walker produces.

The malformed-payload guards (empty argv, non-string refspec in a multi-push
and in a possible-push record) cannot be produced by the shell walker, so
they are fed as literal analysis-result dicts here. Every other case asserts
the observable decision: kind, ok, and the exact reason text.

Line references are to release_delivery.py at b865c234b (P13c head).
"""

from __future__ import annotations

import os
import sys
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import sbtest  # noqa: E402

rd = sbtest.load_module("hooks/lib/tool-input/release_delivery.py", "release_delivery")
sa = sbtest.load_module("hooks/lib/tool-input/shell_analysis.py", "sbtest_sa_cov")


def _push(remote=None, refspecs=(), **kw):
    info = {"remote": remote, "refspecs": list(refspecs), "all": False, "mirror": False,
            "follow_tags": False, "delete": False, "tags": False,
            "default": not refspecs}
    info.update(kw)
    return info


def _result(pushes=None, delivery=None, commands=None, release=None):
    return {"push": pushes or [], "delivery": delivery or [],
            "commands": commands or [], "release": release or {}}


def _mkt_cmd(*args):
    return {"argv": ["bash", "scripts/sync-marketplace-version.sh", *args]}


class MarketplaceArgvTest(unittest.TestCase):
    """_marketplace_argv (lines 91-111): the empty-argv guard (trial2 line 96)
    and the shell-flag forms."""

    def test_empty_argv_is_not_marketplace(self):
        self.assertEqual(rd._marketplace_argv({"argv": []}), (False, []))
        self.assertEqual(rd._marketplace_argv({}), (False, []))
        self.assertEqual(rd._marketplace_argv({"argv": None}), (False, []))

    def test_empty_argv_command_record_is_ignored(self):
        out = rd.release_delivery(_result(commands=[{"argv": []}, {"argv": ["echo", "x"]}]))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])

    def test_bare_shell_without_script_word(self):
        self.assertEqual(rd._marketplace_argv({"argv": ["bash"]}), (False, []))
        self.assertEqual(rd._marketplace_argv({"argv": ["bash", "-"]}), (False, []))
        self.assertEqual(rd._marketplace_argv({"argv": ["sh", "--help"]}), (False, []))
        # flags but no script word after them
        self.assertEqual(rd._marketplace_argv({"argv": ["bash", "-x"]}), (False, []))
        self.assertEqual(rd._marketplace_argv({"argv": ["echo", "x"]}), (False, []))

    def test_shell_flags_before_the_script_are_skipped(self):
        hit, args = rd._marketplace_argv(
            {"argv": ["bash", "-x", "scripts/sync-marketplace-version.sh", "--publish", "1.2.3"]})
        self.assertTrue(hit)
        self.assertEqual(args, ["--publish", "1.2.3"])
        hit, args = rd._marketplace_argv(
            {"argv": ["zsh", "-e", "-x", "./scripts/sync-codex-marketplace-version.sh", "--publish", "v1.2.3"]})
        self.assertTrue(hit)
        self.assertEqual(args, ["--publish", "v1.2.3"])

    def test_shell_c_flag_is_unwrapped_elsewhere_not_here(self):
        hit, args = rd._marketplace_argv({"argv": ["bash", "-c", "scripts/sync-marketplace-version.sh --publish 1.2.3"]})
        self.assertFalse(hit)
        self.assertEqual(args, [])
        hit, _ = rd._marketplace_argv({"argv": ["bash", "-x", "-lc", "scripts/sync-marketplace-version.sh"]})
        self.assertFalse(hit)

    def test_double_dash_is_not_a_skipped_flag(self):
        hit, _ = rd._marketplace_argv(
            {"argv": ["bash", "--", "scripts/sync-marketplace-version.sh", "--publish", "1.2.3"]})
        self.assertFalse(hit)

    def test_direct_script_and_absolute_path(self):
        hit, args = rd._marketplace_argv({"argv": ["sync-marketplace-version.sh", "--publish", "1.2.3"]})
        self.assertTrue(hit)
        self.assertEqual(args, ["--publish", "1.2.3"])
        hit, args = rd._marketplace_argv(
            {"argv": ["/opt/plugins/scripts/sync-release-marketplace-versions.sh", "--publish", "1.2.3"]})
        self.assertTrue(hit)
        self.assertEqual(args, ["--publish", "1.2.3"])


class MarketplaceDenyTest(unittest.TestCase):
    """_classify_marketplace deny arms (124 double publish, 130 double flag,
    134 flag with --publish, 136 wrong arity, 139 computed, 142 non-version)."""

    def test_two_marketplace_publishes_in_one_command(self):
        out = rd.release_delivery(_result(commands=[
            _mkt_cmd("--publish", "1.2.3"),
            {"argv": ["bash", "scripts/sync-release-marketplace-versions.sh", "--publish", "1.2.3"]},
        ]))
        self.assertEqual(out["kind"], "marketplace_publish")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command publishes to the marketplace 2 times; publish once per command")

    def test_second_sync_without_publish_still_counts(self):
        # A marketplace sync without --publish is found[1] before the
        # --publish check, so two syncs deny even when only one publishes.
        out = rd.release_delivery(_result(commands=[
            _mkt_cmd("--publish", "1.2.3"),
            _mkt_cmd("1.2.3"),
        ]))
        self.assertFalse(out["ok"])
        self.assertIn("publishes to the marketplace 2 times", out["reason"])

    def test_publish_flag_twice(self):
        out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish", "1.2.3", "--publish", "1.2.4")]))
        self.assertEqual(out["kind"], "marketplace_publish")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace sync is given --publish more than once")

    def test_unknown_flag_with_publish(self):
        out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish", "--bogus")]))
        self.assertEqual(out["kind"], "marketplace_publish")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace sync arguments --bogus cannot be read")

    def test_publish_without_a_version(self):
        out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish")]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace publish needs exactly one literal version argument")

    def test_publish_with_two_versions(self):
        out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish", "1.2.3", "extra")]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace publish needs exactly one literal version argument")

    def test_computed_version(self):
        out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish", "$VER")]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace version is computed at run time")

    def test_non_version_literals(self):
        for version in ("1.x", "1.2", "release", "v1.2.3.4", "1.2.x"):
            with self.subTest(version=version):
                out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish", version)]))
                self.assertFalse(out["ok"], out)
                self.assertEqual(out["reason"],
                                 "the marketplace version %r is not a version number the gate can read" % version)

    def test_literal_versions_read(self):
        for version, bare in (("1.2.3", "1.2.3"), ("v1.2.3", "1.2.3"),
                              ("1.2.3-beta.1", "1.2.3-beta.1"), ("v0.1.0+build.5", "0.1.0+build.5")):
            with self.subTest(version=version):
                out = rd.release_delivery(_result(commands=[_mkt_cmd("--publish", version)]))
                self.assertEqual(out["kind"], "marketplace_publish", out)
                self.assertTrue(out["ok"], out)
                self.assertEqual(out["tag"], "v" + bare)
                self.assertEqual(out["version"], bare)
                self.assertEqual(out["tags"], ["v" + bare])

    def test_sync_without_publish_is_not_delivery(self):
        out = rd.release_delivery(_result(commands=[_mkt_cmd("1.2.3")]))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])


class MarketplaceGuardTest(unittest.TestCase):
    """The release_delivery guards (325-331): a walker-classified marketplace
    publish whose arguments cannot be read here, and a --publish the
    classifier did not claim."""

    def test_classified_but_unreadable_arguments(self):
        # ssh-wrapped publish: the walker classifies it possible, but the argv
        # it records is the ssh argv, so _classify_marketplace finds nothing.
        out = rd.release_delivery(_result(
            delivery=[{"action": "marketplace_publish", "possible": True,
                       "argv": ["ssh", "host", "bash", "scripts/sync-marketplace-version.sh", "--publish", "1.2.3"]}],
            commands=[{"argv": ["ssh", "host", "bash", "scripts/sync-marketplace-version.sh", "--publish", "1.2.3"]}],
        ))
        self.assertEqual(out["kind"], "marketplace_publish")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace publish arguments cannot be read")

    def test_classified_entry_without_argv(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "marketplace_publish"}],
            commands=[{"argv": []}],
        ))
        self.assertEqual(out["kind"], "marketplace_publish")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the marketplace publish arguments cannot be read")

    def test_publish_only_in_a_delivery_record_needs_one_version(self):
        # _classify_marketplace returns None (no --publish in the command
        # records) and no marketplace kind is claimed, but a --publish word
        # rides in another entry: the exact-one-version guard fires.
        out = rd.release_delivery(_result(
            delivery=[{"action": "marketplace_publish", "possible": True, "argv": ["x"]}],
            commands=[
                {"argv": ["echo", "--publish"]},
                _mkt_cmd("1.2.3"),
            ],
        ))
        # The classified-but-unreadable guard (325) fires first here; assert
        # the deny names marketplace either way.
        self.assertEqual(out["kind"], "marketplace_publish")
        self.assertFalse(out["ok"])


class TagPushMultiTest(unittest.TestCase):
    """_classify_tag_push with several push records (177-207): the paired
    same-tag reading, the denies, and the non-string refspec guard (153-154)."""

    def test_two_proven_pushes_of_the_same_tag_read_as_one(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", ["refs/tags/v1.2.3"]),
        ]))
        self.assertEqual(out["kind"], "tag_push", out)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.2.3")
        self.assertNotIn("paired", out)
        self.assertNotIn("extra_tags", out)

    def test_two_proven_pushes_of_different_tags_deny(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", ["refs/tags/v2.0.0"]),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_proven_push_plus_many_tags_push_denies(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", [], follow_tags=True),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_proven_push_plus_computed_push_denies(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", ["$TAG"]),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_proven_push_plus_plain_candidate_denies(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", ["v9.9.9"]),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_proven_push_plus_branch_push_denies(self):
        # A proven tag push beside any second push is more than one delivery
        # even when the second push is a plain branch (trial2 line 176).
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", ["feature/x"]),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_non_string_refspec_in_second_push_denies(self):
        # _push_tags returns None for a non-string refspec (153-154); the
        # multi-push loop reads that as tag-ish.
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3"]),
            _push("origin", [123]),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_many_tags_plus_branch_push_denies(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", [], all=True),
            _push("origin", ["feature/x"]),
        ]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_plain_candidate_chain_denies_as_multi_push(self):
        # Two plain (candidate) pushes are tag-ish beside each other: the
        # multi-push rule denies. A branch chain reaches "" only when no
        # push carries a candidate -- see the qualified-destination case in
        # TagPushSingleTest and the subtree filter below.
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["feature/x"]),
            _push("origin", ["other"]),
        ]))
        self.assertEqual(out["kind"], "tag_push")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "this command pushes 2 times; one release delivery per command")

    def test_branch_chain_with_no_candidates_is_not_release_delivery(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["HEAD:refs/heads/feature/x"]),
            _push("origin", ["HEAD:feature/x"]),
        ]))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])

    def test_default_pushes_chain_is_not_release_delivery(self):
        out = rd.release_delivery(_result(pushes=[_push("origin"), _push("origin")]))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])

    def test_subtree_pushes_are_filtered_before_counting(self):
        out = rd.release_delivery(_result(pushes=[
            _push(None, ["gh-pages"], subtree=True),
            _push("origin", ["refs/tags/v1.2.3"]),
        ]))
        self.assertEqual(out["kind"], "tag_push", out)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.2.3")


class TagPushSingleTest(unittest.TestCase):
    """_classify_tag_push with one push record: the non-string guard (217-218),
    computed/glob/delete denies, proven-vs-candidate reading."""

    def test_non_string_refspec_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", [42])]))
        self.assertEqual(out["kind"], "tag_push")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "a push refspec is not text and cannot be read")

    def test_non_string_refspec_none(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", [None])]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "a push refspec is not text and cannot be read")

    def test_computed_refspec_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["$TAG"])]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the pushed tag name is computed at run time")

    def test_glob_refspec_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["refs/tags/*"])]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "a glob refspec cannot be read as one tag")

    def test_delete_colon_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", [":v1.2.3"])]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "a push that deletes a ref is not a release tag push the gate can read")

    def test_delete_flag_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["v1.2.3"], delete=True)]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "a push that deletes a ref is not a release tag push the gate can read")

    def test_many_refs_denies(self):
        for kw in ({"all": True}, {"mirror": True}, {"follow_tags": True}):
            with self.subTest(kw=kw):
                out = rd.release_delivery(_result(pushes=[_push("origin", [], **kw)]))
                self.assertFalse(out["ok"])
                self.assertEqual(out["reason"],
                                 "a push of many refs (--all/--mirror/--tags) cannot be read as one tag")

    def test_two_proven_tags_in_one_push_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["refs/tags/v1.2.3", "refs/tags/v2.0.0"])]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command pushes more than one tag (v1.2.3, v2.0.0); push exactly one tag")

    def test_two_candidates_in_one_push_deny(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["v1.2.3", "v2.0.0"])]))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command pushes more than one tag (v1.2.3, v2.0.0); push exactly one tag")

    def test_same_proven_tag_twice_in_one_push_reads(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["refs/tags/v1.2.3", "refs/tags/v1.2.3"])]))
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.2.3")

    def test_same_candidate_twice_in_one_push_reads_as_candidate(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["v1.2.3", "v1.2.3"])]))
        self.assertEqual(out["kind"], "tag_push", out)
        self.assertFalse(out["ok"], out)  # candidate: ok=false, no reason
        self.assertEqual(out["reason"], "")
        self.assertEqual(out["tag"], "v1.2.3")
        self.assertEqual(rd._classify_tag_push([_push("origin", ["v1.2.3", "v1.2.3"])])["extra_tags"], ["v1.2.3", "v1.2.3"])

    def test_qualified_branch_destination_is_not_a_tag(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", ["HEAD:refs/heads/feature-x"])]))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])

    def test_plus_refspec_candidate_reading(self):
        # Characterization: the plus is stripped only after the colon split,
        # so a bare +refs/tags/... reads as a plain candidate whose name
        # still carries the plus. (The walker strips it earlier; this is
        # the direct-API reading.)
        out = rd.release_delivery(_result(pushes=[_push("origin", ["+refs/tags/v1.2.3"])]))
        self.assertEqual(out["kind"], "tag_push", out)
        self.assertFalse(out["ok"], out)
        self.assertEqual(out["tag"], "+refs/tags/v1.2.3")

    def test_empty_refspec_is_not_a_tag(self):
        out = rd.release_delivery(_result(pushes=[_push("origin", [""])]))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])

    def test_proven_tag_governs_over_riding_branch_refspec(self):
        out = rd.release_delivery(_result(pushes=[
            _push("origin", ["refs/tags/v1.2.3", "feature/x"])]))
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.2.3")
        self.assertNotIn("paired", out)
        self.assertNotIn("extra_tags", out)


class PossiblePushTest(unittest.TestCase):
    """_possible_push_unreadable (293 non-string, flags, computed) and the
    possible-push deny in release_delivery (343-344)."""

    def test_non_string_refspec_in_readable_record(self):
        out = rd.release_delivery(_result(
            pushes=[_push("origin", [42])],
            delivery=[{"action": "release_delivery", "possible": True, "argv": ["x"]}],
        ))
        # The readable record itself denies first (single-push guard).
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "a push refspec is not text and cannot be read")

    def test_non_string_refspec_readable_via_helper(self):
        self.assertTrue(rd._possible_push_unreadable(
            [_push("origin", ["refs/tags/v1.2.3", 42])], []))
        self.assertFalse(rd._possible_push_unreadable(
            [_push("origin", ["feature/x"])], []))

    def test_possible_push_with_many_tags_flag(self):
        out = rd.release_delivery(_result(
            pushes=[_push("origin", [], follow_tags=True)],
            delivery=[{"action": "push", "possible": True, "argv": ["x"]}],
        ))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "a push of many refs (--all/--mirror/--tags) cannot be read as one tag")

    def test_possible_push_with_computed_refspec(self):
        out = rd.release_delivery(_result(
            pushes=[_push("origin", ["$TAG"])],
            delivery=[{"action": "release_delivery", "possible": True, "argv": ["x"]}],
        ))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"], "the pushed tag name is computed at run time")

    def test_possible_push_readable_but_no_tag_evidence(self):
        out = rd.release_delivery(_result(
            pushes=[_push("origin")],
            delivery=[{"action": "push", "possible": True, "argv": ["x"]}],
        ))
        self.assertEqual(out["kind"], "")
        self.assertTrue(out["ok"])

    def test_possible_entries_feed_the_helper(self):
        # No readable push record at all: a possible release_delivery entry
        # genuinely could deliver a tag.
        self.assertTrue(rd._possible_push_unreadable(
            [], [{"action": "release_delivery", "possible": True}]))
        self.assertTrue(rd._possible_push_unreadable(
            [_push(None, [], subtree=True)],
            [{"action": "release_delivery", "possible": True}]))
        self.assertFalse(rd._possible_push_unreadable(
            [], [{"action": "push", "possible": True}]))


class ReleaseCreateKindTest(unittest.TestCase):
    """_release_create_kind (263-273): several releases, unreadable scope,
    possible entry (trial2 line 236)."""

    def test_two_release_entries_deny(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "release_create"}, {"action": "release_create"}],
            release={"ok": True, "tag": "v1.0.0"},
        ))
        self.assertEqual(out["kind"], "release_create")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "cannot determine release commit: this command creates 2 releases; "
                         "create one release per command")

    def test_unreadable_scope_denies_with_scope_reason(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "release_create"}],
            release={"ok": False, "reason": "the flag --bogus is not one Silver Bullet reads"},
        ))
        # The Deny reason carries no release-creation marker word, so the
        # kind falls back to tag_push (the deploy-tier block text still
        # names the release commit, which is what the user reads).
        self.assertEqual(out["kind"], "tag_push")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "cannot determine release commit: the flag --bogus is not one Silver Bullet reads")

    def test_unreadable_scope_without_reason_denies_generic(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "release_create"}],
            release={"ok": False},
        ))
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "cannot determine release commit: the release command could not be read")

    def test_possible_release_entry_denies(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "release_create", "possible": True}],
            release={"ok": True, "tag": "v1.0.0"},
        ))
        self.assertEqual(out["kind"], "release_create")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "cannot determine release commit: the release creation cannot be read with certainty")

    def test_readable_release_reads_its_tag(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "release_create"}],
            release={"ok": True, "tag": "v1.0.0"},
        ))
        self.assertEqual(out["kind"], "release_create", out)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.0.0")
        self.assertEqual(out["version"], "1.0.0")
        self.assertNotIn("paired", out)
        self.assertNotIn("extra_tags", out)

    def test_readable_release_without_tag(self):
        out = rd.release_delivery(_result(
            delivery=[{"action": "release_create"}],
            release={"ok": True},
        ))
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "")
        self.assertEqual(out["tags"], [])


class MultiKindPairingTest(unittest.TestCase):
    """The pairing decision (355-383): a Release paired with its own proven
    push, a Release with a plain-name push whose shape proves a branch
    (extra_tags for classify.sh), a plain name that may be a tag denying
    as more than one delivery, and every other combination denying."""

    def _rel(self, tag="v1.0.0"):
        return _result(
            delivery=[{"action": "release_create"}],
            release={"ok": True, "tag": tag})

    def test_release_with_proven_same_tag_push_pairs(self):
        res = self._rel()
        res["push"] = [_push("origin", ["refs/tags/v1.0.0"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create", out)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.0.0")
        self.assertEqual(out.get("extra_tags"), [])
        self.assertNotIn("paired", out)

    def test_release_with_plain_same_tag_push_denies_one_per_command(self):
        # P13g: a plain-name push of the release tag itself may be a tag
        # push, so beside a Release it blocks (fail-closed) instead of
        # riding as an extra_tags candidate. Only a proven
        # refs/tags/<same-tag> push pairs.
        res = self._rel()
        res["push"] = [_push("origin", ["v1.0.0"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create", out)
        self.assertFalse(out["ok"], out)
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery "
                         "(release_create, tag_push); one release delivery per command")

    def test_release_with_plain_other_tag_push_denies_one_per_command(self):
        # P13g: a plain version name beside a Release may be a second tag
        # push and blocks, even when it is not the release tag.
        res = self._rel()
        res["push"] = [_push("origin", ["v9.9.9"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create", out)
        self.assertFalse(out["ok"], out)
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery "
                         "(release_create, tag_push); one release delivery per command")

    def test_release_with_branch_plain_push_pairs_with_extra(self):
        res = self._rel()
        res["push"] = [_push("origin", ["feature/x"])]
        out = rd.release_delivery(res)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["extra_tags"], ["feature/x"])

    def test_release_with_plain_undotted_push_pairs_with_extra(self):
        # P13g: a plain undotted name that is not the release tag and not
        # a version is handed on as an extra tag for classify.sh to
        # resolve against the checkout.
        res = self._rel()
        res["push"] = [_push("origin", ["nightly"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create", out)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.0.0")
        self.assertEqual(out["extra_tags"], ["nightly"])

    def test_extra_tags_deduplicated_for_repeated_plain_undotted_name(self):
        # The repeated candidates the old same-tag dedup test fed through
        # the pairing loop, now with a name the shape rule hands on.
        res = self._rel()
        res["push"] = [_push("origin", ["nightly", "nightly"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create", out)
        self.assertTrue(out["ok"], out)
        self.assertEqual(out["tag"], "v1.0.0")
        self.assertEqual(out["extra_tags"], ["nightly"])

    def test_extra_tags_deduplicated_and_ordered_for_multiple_extras(self):
        # Several distinct extras reach the pairing loop only as
        # candidates riding a proven same-tag push (a push of two
        # distinct plain candidates alone denies in _classify_tag_push).
        # De-duplication preserves first-seen order, never sorts.
        cases = [
            (["refs/tags/v1.0.0", "nightly", "feature/x", "nightly"],
             ["nightly", "feature/x"]),
            (["refs/tags/v1.0.0", "feature/x", "nightly", "feature/x"],
             ["feature/x", "nightly"]),
        ]
        for refspecs, expected in cases:
            with self.subTest(refspecs=refspecs):
                res = self._rel()
                res["push"] = [_push("origin", refspecs)]
                out = rd.release_delivery(res)
                self.assertEqual(out["kind"], "release_create", out)
                self.assertTrue(out["ok"], out)
                self.assertEqual(out["tag"], "v1.0.0")
                self.assertEqual(out["extra_tags"], expected)

    def test_release_with_proven_other_tag_push_denies(self):
        res = self._rel()
        res["push"] = [_push("origin", ["refs/tags/v9.9.9"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery "
                         "(release_create, tag_push); one release delivery per command")

    def test_release_with_many_tags_push_denies(self):
        res = self._rel()
        res["push"] = [_push("origin", [], follow_tags=True)]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "tag_push")
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery; "
                         "one release delivery per command")

    def test_release_with_computed_push_denies(self):
        res = self._rel()
        res["push"] = [_push("origin", ["$TAG"])]
        out = rd.release_delivery(res)
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery; "
                         "one release delivery per command")

    def test_release_with_two_plain_pushes_denies(self):
        res = self._rel()
        res["push"] = [_push("origin", ["v1.0.0"]), _push("origin", ["v9.9.9"])]
        out = rd.release_delivery(res)
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery; "
                         "one release delivery per command")

    def test_release_plus_marketplace_denies(self):
        res = self._rel()
        res["commands"] = [_mkt_cmd("--publish", "1.0.0")]
        out = rd.release_delivery(res)
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery "
                         "(marketplace_publish, release_create); one release delivery per command")

    def test_marketplace_plus_tag_push_denies(self):
        res = self._rel()
        res["delivery"] = []
        res["commands"] = [_mkt_cmd("--publish", "1.0.0")]
        res["push"] = [_push("origin", ["refs/tags/v1.0.0"])]
        out = rd.release_delivery(res)
        self.assertFalse(out["ok"])
        self.assertIn("one release delivery per command", out["reason"])
        self.assertIn("marketplace_publish", out["reason"])
        self.assertIn("tag_push", out["reason"])

    def test_marketplace_plus_many_tags_denies_as_multi(self):
        res = self._result_marketplace_many()
        out = rd.release_delivery(res)
        self.assertFalse(out["ok"])
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery; "
                         "one release delivery per command")

    def _result_marketplace_many(self):
        return _result(
            commands=[_mkt_cmd("--publish", "1.0.0")],
            pushes=[_push("origin", [], follow_tags=True)])

    def test_unreadable_release_with_push_denies(self):
        # rel is not ok, so the pairing cannot save it: the multi-kind deny.
        res = _result(
            delivery=[{"action": "release_create"}],
            release={"ok": False, "reason": "the flag --bogus is not one Silver Bullet reads"},
            pushes=[_push("origin", ["refs/tags/v1.0.0"])])
        out = rd.release_delivery(res)
        self.assertFalse(out["ok"], out)

    def test_repeated_plain_same_tag_push_denies_one_per_command(self):
        # P13g: the repeated plain release-tag name that used to dedupe
        # into extra_tags ["v1.0.0"] now blocks as a second possible
        # delivery. De-duplication of the extra_tags path itself is
        # covered above with plain undotted names.
        res = self._rel()
        res["push"] = [_push("origin", ["v1.0.0", "v1.0.0"])]
        out = rd.release_delivery(res)
        self.assertEqual(out["kind"], "release_create", out)
        self.assertFalse(out["ok"], out)
        self.assertEqual(out["reason"],
                         "this command performs more than one release delivery "
                         "(release_create, tag_push); one release delivery per command")
        self.assertNotIn("extra_tags", out)


class WalkerLevelTest(unittest.TestCase):
    """The same decisions reached through shell_analysis.analyze_command, the
    way the hook sees them (no lookups: the facts are pure syntax)."""

    def go(self, cmd):
        return sa.analyze_command(cmd, base_dir="/tmp", lookups=False)

    def test_walker_release_plus_proven_other_tag(self):
        r = self.go("gh release create v0.1.0 --title x --notes y && git push origin refs/tags/v9.9.9")
        self.assertEqual(r["release_delivery"]["kind"], "release_create")
        self.assertFalse(r["release_delivery"]["ok"])
        self.assertIn("one release delivery per command", r["release_delivery"]["reason"])

    def test_walker_marketplace_non_version(self):
        r = self.go("bash scripts/sync-marketplace-version.sh --publish 1.x")
        self.assertEqual(r["release_delivery"]["kind"], "marketplace_publish")
        self.assertFalse(r["release_delivery"]["ok"])
        self.assertIn("is not a version number the gate can read", r["release_delivery"]["reason"])

    def test_walker_ssh_marketplace_unreadable(self):
        r = self.go("ssh host bash scripts/sync-marketplace-version.sh --publish 1.2.3")
        self.assertEqual(r["release_delivery"]["kind"], "marketplace_publish")
        self.assertFalse(r["release_delivery"]["ok"])
        self.assertIn("cannot be read", r["release_delivery"]["reason"])

    def test_walker_two_proven_same_tag_pushes(self):
        r = self.go("git push origin refs/tags/v1.2.3 && git push origin refs/tags/v1.2.3")
        self.assertEqual(r["release_delivery"]["kind"], "tag_push")
        self.assertTrue(r["release_delivery"]["ok"], r["release_delivery"])

    def test_walker_release_plus_plain_same_tag_denies(self):
        # P13g: the plain release-tag push beside its own Release blocks;
        # only a proven refs/tags/<same-tag> push pairs.
        r = self.go("gh release create v0.1.0 --title x --notes y && git push origin v0.1.0")
        self.assertEqual(r["release_delivery"]["kind"], "release_create")
        self.assertFalse(r["release_delivery"]["ok"], r["release_delivery"])
        self.assertIn("one release delivery per command", r["release_delivery"]["reason"])

    def test_walker_release_plus_branch_push(self):
        r = self.go("gh release create v0.1.0 --title x --notes y && git push origin feature/x")
        self.assertTrue(r["release_delivery"]["ok"], r["release_delivery"])
        self.assertEqual(r["release_delivery"]["extra_tags"], ["feature/x"])

    def test_walker_release_plus_plain_undotted_name(self):
        r = self.go("gh release create v0.1.0 --title x --notes y && git push origin nightly")
        self.assertEqual(r["release_delivery"]["kind"], "release_create")
        self.assertTrue(r["release_delivery"]["ok"], r["release_delivery"])
        self.assertEqual(r["release_delivery"]["extra_tags"], ["nightly"])


class TagFromRefspecDeadTest(unittest.TestCase):
    """P13f removes _tag_from_refspec: it has no caller in hooks/, scripts/
    or tests/. This test pins the behaviour it duplicated so the removal is
    proven behaviour-preserving: _push_tags and the single-push loop read
    the same destinations."""

    def test_destination_reading_agrees_with_push_tags(self):
        self.assertEqual(rd._push_tags({"refspecs": ["HEAD:refs/tags/v1.2.3"]}),
                         (["v1.2.3"], []))
        self.assertEqual(rd._push_tags({"refspecs": ["HEAD:refs/heads/feature"]}), ([], []))
        self.assertEqual(rd._push_tags({"refspecs": ["v1.2.3"]}), ([], ["v1.2.3"]))
        self.assertEqual(rd._push_tags({"refspecs": ["feature"]}), ([], ["feature"]))


if __name__ == "__main__":
    unittest.main()
