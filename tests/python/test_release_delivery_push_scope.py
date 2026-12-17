"""P13d: ordinary pushes yield no release-delivery kind.

A push with no tag evidence (a default push with no refspec, a plain branch
push, ``git subtree push`` whose positionals are a remote and a branch) is not
release delivery: ``release_delivery`` returns kind ``""`` with ``ok`` true so
Invariant P classification is unchanged. Tag evidence that must still block:
a ``refs/tags/`` destination, ``--tags``/``--follow-tags``/``--all``/``--mirror``
(``--follow-tags`` can push annotated release tags, so it never silently
passes), a computed refspec, a delete refspec, a glob, several tags, and a
``possible`` push record that genuinely could deliver a tag (computed or
unreadable). A plain name stays a candidate the deploy tier resolves against
the checkout's tags.
"""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

from tool_input_support import TOOL_INPUT_DIR  # noqa: E402

if str(TOOL_INPUT_DIR) not in sys.path:
    sys.path.insert(0, str(TOOL_INPUT_DIR))
import shell_analysis as sa  # noqa: E402
import release_delivery as rd  # noqa: E402


def _result(pushes=None, delivery=None, commands=None):
    return {"push": pushes or [], "delivery": delivery or [], "commands": commands or [], "release": {}}


def _push(remote=None, refspecs=(), **kw):
    info = {"remote": remote, "refspecs": list(refspecs), "all": False, "mirror": False,
            "follow_tags": False, "delete": False, "tags": False, "default": not refspecs}
    info.update(kw)
    return info


class OrdinaryPushScopeTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.base = str(Path(self._tmp.name).resolve())
        self.addCleanup(self._tmp.cleanup)

    def go(self, cmd):
        return sa.analyze_command(cmd, base_dir=self.base, lookups=False)

    def assert_no_release_kind(self, cmd):
        r = self.go(cmd)
        self.assertEqual(r["release_delivery"]["kind"], "", cmd)
        self.assertTrue(r["release_delivery"]["ok"], cmd)
        self.assertEqual(r["tier"], "intermediate", cmd)

    def assert_tag_deny(self, cmd):
        r = self.go(cmd)
        self.assertEqual(r["release_delivery"]["kind"], "tag_push", cmd)
        self.assertFalse(r["release_delivery"]["ok"], cmd)
        self.assertTrue(r["release_delivery"]["reason"], cmd)

    def test_default_pushes_are_not_release_delivery(self):
        for cmd in ("git push", "git push origin", "bash -c 'git push'",
                    "su -c 'git push' deploy", "sudo git push", "timeout 60 git push"):
            with self.subTest(cmd=cmd):
                self.assert_no_release_kind(cmd)

    def test_branch_pushes_are_not_release_delivery(self):
        # Fully-qualified branch destinations and src:dst branch forms carry
        # no tag evidence. (A single plain name is a candidate -- see
        # test_plain_tag_name_stays_a_candidate -- so it is not listed here.)
        for cmd in ("git push origin HEAD:refs/heads/feature-x",
                    "git push origin HEAD:feature-x", "git push origin refs/heads/feature-x",
                    "git send-pack origin HEAD:refs/heads/main"):
                with self.subTest(cmd=cmd):
                    self.assert_no_release_kind(cmd)

    def test_delete_push_still_blocks(self):
        # A delete refspec or --delete <name> can delete a tag, so it blocks
        # as unreadable release delivery even for a branch-looking name.
        self.assert_tag_deny("git push origin :v1.2.3")
        self.assert_tag_deny("git push --delete origin feature-x")
        self.assert_tag_deny("git push --delete origin v1.2.3")

    def test_subtree_push_is_a_branch_push(self):
        # git subtree push <remote> <branch>: the positionals are a remote and a
        # branch ref (the subtree split commit lands on that branch); it never
        # pushes a tag, even when the branch name looks like a version.
        for cmd in ("git subtree push --prefix=dist origin gh-pages",
                    "git subtree push --prefix=dist origin v1.2.3",
                    "git subtree push --prefix=dist origin refs/heads/gh-pages"):
            with self.subTest(cmd=cmd):
                self.assert_no_release_kind(cmd)

    def test_subtree_push_record_reads_remote_and_branch(self):
        r = self.go("git subtree push --prefix=dist origin gh-pages")
        self.assertEqual(len(r["push"]), 1, r["push"])
        self.assertEqual(r["push"][0]["remote"], "origin", r["push"])
        self.assertEqual(r["push"][0]["refspecs"], ["gh-pages"], r["push"])
        self.assertNotIn("release_delivery", r["actions"] + r["possible_actions"], r["actions"])

    def test_plain_tag_name_stays_a_candidate(self):
        r = self.go("git push origin v1.2.3")
        self.assertEqual(r["release_delivery"]["kind"], "tag_push")
        self.assertEqual(r["release_delivery"]["tag"], "v1.2.3")
        self.assertFalse(r["release_delivery"]["ok"])
        self.assertEqual(r["release_delivery"]["reason"], "")

    def test_tag_evidence_still_blocks(self):
        for cmd in ("git push origin refs/tags/v1.2.3",
                    "git push origin HEAD:refs/tags/v1.2.3",
                    "git push --tags origin", "git push origin --tags",
                    "git push --follow-tags origin", "git push --all origin",
                    "git push --mirror origin",
                    'git push origin "$TAG"', 'git push origin "v$(cat VERSION)"',
                    "git push origin $TAG:$TAG", "git push origin HEAD:$TAG",
                    "git push origin :v1.2.3", "git push origin refs/tags/*",
                    "git push origin v1.2.3 v2.0.0",
                    "git push origin refs/tags/v1.2.3 refs/tags/v2.0.0",
                    "su -c 'git push origin refs/tags/v1.2.3' deploy",
                    "su -c 'git push origin $TAG' deploy"):
            with self.subTest(cmd=cmd):
                r = self.go(cmd)
                self.assertEqual(r["release_delivery"]["kind"], "tag_push", cmd)
                proven = cmd in ("git push origin refs/tags/v1.2.3",
                                 "git push origin HEAD:refs/tags/v1.2.3",
                                 "su -c 'git push origin refs/tags/v1.2.3' deploy")
                self.assertEqual(r["release_delivery"]["ok"], proven, cmd)
                if not proven:
                    self.assertTrue(r["release_delivery"]["reason"], cmd)

    def test_opaque_possible_push_without_tag_evidence(self):
        # A possible push record with no tag evidence (no refspecs, no many-tags
        # flags in any readable push record) is an ordinary push the walker
        # could not attribute; it must not become a tag-push deny.
        delivery = [{"action": "push", "possible": True, "argv": ["su", "-c", "git push", "deploy"]}]
        result = _result(pushes=[_push()], delivery=delivery)
        self.assertEqual(rd.release_delivery(result)["kind"], "")
        self.assertTrue(rd.release_delivery(result)["ok"])

    def test_possible_push_with_computed_refspec_still_denies(self):
        delivery = [{"action": "push", "possible": True, "argv": ["x"]},
                    {"action": "release_delivery", "possible": True, "argv": ["x"]}]
        result = _result(pushes=[_push("origin", ["$TAG"])], delivery=delivery)
        out = rd.release_delivery(result)
        self.assertEqual(out["kind"], "tag_push")
        self.assertFalse(out["ok"])
        self.assertTrue(out["reason"])

    def test_possible_push_without_any_readable_record_still_denies(self):
        # A possible release_delivery record with no readable push record at
        # all genuinely could deliver a tag: it still denies.
        delivery = [{"action": "release_delivery", "possible": True, "argv": ["ssh", "host", "git push"]}]
        out = rd.release_delivery(_result(delivery=delivery))
        self.assertEqual(out["kind"], "tag_push")
        self.assertFalse(out["ok"])

    def test_plain_version_push_beside_release_blocks(self):
        # Direct facts (no walker): a readable Release creation plus an
        # unpaired plain-name push of a version name is a second delivery.
        result = _result(
            pushes=[_push("origin", ["v9.9.9"])],
            delivery=[{"action": "release_create", "argv": ["gh", "release", "create", "v0.1.0"]}],
            commands=[{"argv": ["gh", "release", "create", "v0.1.0", "--notes", "x"]}],
        )
        result["release"] = {"ok": True, "tag": "v0.1.0"}
        out = rd.release_delivery(result)
        self.assertEqual(out["kind"], "release_create")
        self.assertFalse(out["ok"])
        self.assertIn("one release delivery per command", out["reason"])

    def test_plain_branch_push_beside_release_stays_readable(self):
        # Direct facts: a plain branch name (no dot) beside a Release stays
        # readable and is handed to the checkout resolution as an extra.
        result = _result(
            pushes=[_push("origin", ["feature-x"])],
            delivery=[{"action": "release_create", "argv": ["gh", "release", "create", "v0.1.0"]}],
            commands=[{"argv": ["gh", "release", "create", "v0.1.0", "--notes", "x"]}],
        )
        result["release"] = {"ok": True, "tag": "v0.1.0"}
        out = rd.release_delivery(result)
        self.assertEqual(out["kind"], "release_create")
        self.assertTrue(out["ok"])
        self.assertEqual(out.get("extra_tags"), ["feature-x"])

    def test_subtree_push_record_alone_is_branch_only(self):
        # Even read directly (no walker), a subtree-shaped push record whose
        # remote read is the subtree branch ref is branch delivery only.
        result = _result(pushes=[_push(None, [], subtree=True)])
        self.assertEqual(rd.release_delivery(result)["kind"], "")


if __name__ == "__main__":
    unittest.main()
