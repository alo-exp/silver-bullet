"""Reading a release-delivery command exactly as its tool reads it (P13).

``release_delivery(result, base_dir, environ)`` inspects the delivery records the
``shell_analysis`` walker produced plus the ``push`` facts and returns::

    {
      "kind": "tag_push" | "release_create" | "marketplace_publish" | "",
      "ok": bool, "reason": str,
      "tag": str, "version": str, "remote": str, "tags": [str],
    }

``kind`` is "" for commands that are not release delivery. ``ok`` is false (and
``reason`` says why) whenever the tag/version cannot be read with certainty:
more than one release-delivery action, a computed tag name, a ``--tags`` /
``--all`` / ``--mirror`` push (many tags), a delete refspec, a marketplace save
without exactly one literal version argument, or an unknown ``--publish``
shape. The deploy tier blocks (``cannot determine release ...``) when ``ok`` is
false, so an unresolvable command is never waved through.

A push with no tag evidence -- a default push with no refspec, a plain branch
push, or a ``git subtree push`` (whose positionals are a remote and a branch;
the subtree split commit lands on that branch ref and never delivers a tag,
even when the branch name looks like a version) -- is not release delivery:
kind "" with ``ok`` true, so the Invariant P classification is unchanged.
Tag evidence is a ``refs/tags/`` destination, ``--tags`` / ``--follow-tags`` /
``--all`` / ``--mirror``, a computed refspec, a delete refspec, a glob, or
several plain names (candidates the caller resolves against the checkout's
tags). ``--follow-tags`` pushes annotated tags that point into the pushed
history, so it can deliver a release tag and must never silently pass: it
blocks as unreadable like ``--tags``. A ``possible`` push record denies only
when it genuinely could deliver a tag -- a computed refspec, a many-tags
flag, a ``refs/tags/`` destination, or no readable push record at all.

Tag-push reading follows git: ``git push <remote> vX.Y.Z`` pushes the tag when
a tag of that name exists (and a branch otherwise -- the caller resolves the
local ref and refuses a name that is both), ``refs/tags/vX.Y.Z`` always names
the tag, ``<src>:refs/tags/vX.Y.Z`` pushes the tag. A refspec whose destination
is a branch is a branch push. The tag name is taken from the command text
(literal words only); anything computed (``$TAG``, ``$(...)``) is possible
release delivery the caller must refuse.

Marketplace publications are the agent-plugins sync scripts with ``--publish``:
``scripts/sync-release-marketplace-versions.sh``, ``sync-marketplace-version.sh``
and ``sync-codex-marketplace-version.sh`` (any directory prefix). Without
``--publish`` the sync only edits local manifests and is not delivery. The
version argument is the single literal positional (``v1.2.3`` or ``1.2.3``).
"""

from __future__ import annotations

import os
import re

MARKETPLACE_SCRIPTS = {
    "sync-release-marketplace-versions.sh",
    "sync-marketplace-version.sh",
    "sync-codex-marketplace-version.sh",
}
VERSION_RE = re.compile(r"^v?\d+\.\d+\.\d+(?:[-+][A-Za-z0-9._-]+)?$")


class Deny(Exception):
    """The release-delivery facts cannot be read; the message is the one-sentence reason."""


def _deny(kind, reason, **extra):
    out = {"kind": kind, "ok": False, "reason": reason, "tag": "", "version": "", "remote": "", "tags": []}
    out.update(extra)
    return out


def _computed(text):
    return "$" in text or "`" in text


def _tag_from_refspec(spec):
    """The tag a push refspec delivers, or "" when it delivers a branch. A plain
    name (no colon) is returned as a candidate: the caller must resolve whether
    it is a tag or a branch in the checkout. A qualified ``refs/heads/``
    destination proves branch delivery."""
    dst = spec.lstrip("+").split(":", 1)[-1] if ":" in spec else spec
    if dst.startswith("refs/tags/"):
        return dst[len("refs/tags/"):]
    if dst.startswith("refs/heads/"):
        return ""
    if ":" in spec:
        return ""
    return dst or ""


def _marketplace_argv(entry):
    """(is_marketplace, argv) for one delivery/command record: the program names a
    sync script (bash/sh <script>, or the script run directly)."""
    argv = entry.get("argv") or []
    if not argv:
        return False, []
    prog = os.path.basename(argv[0])
    args = list(argv[1:])
    if prog in MARKETPLACE_SCRIPTS:
        return True, args
    if prog in ("bash", "sh", "zsh") and args:
        # skip shell flags up to the script word (-lc, -c is unwrapped by the walker)
        i = 0
        while i < len(args) and args[i].startswith("-") and len(args[i]) > 1 and not args[i].startswith("--"):
            letters = args[i][1:]
            i += 1
            if "c" in letters:
                return False, []
        if i < len(args) and os.path.basename(args[i]) in MARKETPLACE_SCRIPTS:
            return True, args[i + 1:]
    return False, []


def _classify_marketplace(entries):
    """The marketplace_publish facts from the command records, or None."""
    found = []
    for entry in entries:
        hit, args = _marketplace_argv(entry)
        if hit:
            found.append(args)
    if not found:
        return None
    if len(found) > 1:
        raise Deny("this command publishes to the marketplace %d times; publish once per command" % len(found))
    args = found[0]
    if "--publish" not in args:
        return None
    rest = [a for a in args if a != "--publish"]
    if args.count("--publish") > 1:
        raise Deny("the marketplace sync is given --publish more than once")
    flags = [a for a in rest if a.startswith("-")]
    positionals = [a for a in rest if not a.startswith("-")]
    if flags:
        raise Deny("the marketplace sync arguments %s cannot be read" % " ".join(flags))
    if len(positionals) != 1:
        raise Deny("the marketplace publish needs exactly one literal version argument")
    version = positionals[0]
    if _computed(version):
        raise Deny("the marketplace version is computed at run time")
    bare = version[1:] if version.startswith("v") else version
    if not VERSION_RE.match(version):
        raise Deny("the marketplace version %r is not a version number the gate can read" % version)
    return {"kind": "marketplace_publish", "ok": True, "reason": "", "tag": "v" + bare,
            "version": bare, "remote": "", "tags": ["v" + bare]}


def _push_tags(info):
    """(proven, candidates) tag names one push entry delivers; None when the
    entry pushes many refs or a computed/glob/delete refspec (the caller raises
    Deny for those). A plain name is a candidate the caller resolves."""
    proven, candidates = [], []
    for spec in info.get("refspecs") or []:
        if not isinstance(spec, str):
            return None
        if spec.startswith(":") or _computed(spec) or "*" in spec:
            return None
        dst = spec.lstrip("+").split(":", 1)[-1] if ":" in spec else spec
        if dst.startswith("refs/tags/"):
            proven.append(dst[len("refs/tags/"):])
        elif ":" not in spec and dst:
            candidates.append(dst)
    return proven, candidates


def _classify_tag_push(pushes):
    """The tag_push facts from the push records (shell_analysis ``push``), or None.

    One push entry: ``--all``/``--mirror``/``--tags`` (follow_tags) push many refs and
    cannot be read as one tag. A ``refs/tags/`` destination is a proven tag push.
    A plain name is a candidate the caller must resolve (tag or branch); a name that
    resolves to a branch only is not release delivery (None). A subtree push
    delivers a split commit to a branch ref, never a tag, so it carries no tag
    evidence (None) even when its branch name looks like a version."""
    pushes = [info for info in pushes if not info.get("subtree")]
    if not pushes:
        return None
    if len(pushes) > 1:
        # Several pushes in one command: readable only when every push is a
        # proven (refs/tags/) push of the SAME single tag (e.g. a Release
        # creation paired with pushing its own tag); the caller judges that
        # one delivery. Any other tag-ish push (a plain candidate name, a
        # computed refspec, many refs) is more than one delivery. Plain
        # branch chains stay ordinary delivery (None).
        proven_tags = []
        tagish = False
        for info in pushes:
            if info.get("all") or info.get("mirror") or info.get("follow_tags"):
                tagish = True
                continue
            got = _push_tags(info)
            if got is None:
                tagish = True
                continue
            proven, candidates = got
            if candidates:
                tagish = True
            proven_tags.extend(proven)
        if proven_tags and not tagish and len(set(proven_tags)) == 1:
            remote = pushes[0].get("remote") or ""
            tag = proven_tags[0]
            return {"kind": "tag_push", "ok": True, "reason": "", "tag": tag,
                    "version": tag[1:] if tag.startswith("v") else tag,
                    "remote": remote, "tags": [tag], "paired": True,
                    "extra_tags": []}
        if tagish or proven_tags:
            raise Deny("this command pushes %d times; one release delivery per command" % len(pushes))
        return None
    info = pushes[0]
    remote = info.get("remote") or ""
    refspecs = [r for r in (info.get("refspecs") or [])]
    if info.get("all") or info.get("mirror") or info.get("follow_tags"):
        raise Deny("a push of many refs (--all/--mirror/--tags) cannot be read as one tag")
    # Per-refspec Deny texts are preserved by scanning here (the shared helper
    # only reports unreadable as None); keep the loop for the exact reasons.
    proven, candidates = [], []
    for spec in refspecs:
        if not isinstance(spec, str):
            raise Deny("a push refspec is not text and cannot be read")
        if info.get("delete") and ":" not in spec and not spec.startswith(":"):
            # `--delete <name>` deletes the named ref: unreadable as one tag
            # push when the name could be a tag (the caller cannot tell a
            # branch delete from a tag delete here).
            raise Deny("a push that deletes a ref is not a release tag push the gate can read")
        if spec.startswith(":"):
            raise Deny("a push that deletes a ref is not a release tag push the gate can read")
        if _computed(spec):
            raise Deny("the pushed tag name is computed at run time")
        if "*" in spec:
            raise Deny("a glob refspec cannot be read as one tag")
        dst = spec.lstrip("+").split(":", 1)[-1] if ":" in spec else spec
        if dst.startswith("refs/tags/"):
            proven.append(dst[len("refs/tags/"):])
        elif dst.startswith("refs/heads/"):
            pass  # a qualified branch destination proves branch delivery
        elif ":" not in spec and dst:
            candidates.append(dst)
    tags = proven or candidates
    if not tags:
        return None
    if proven:
        # A proven refs/tags/ destination governs: branch refspecs riding in
        # the same push are ordinary, but two proven tags still deny.
        if len(set(proven)) > 1:
            raise Deny("this command pushes more than one tag (%s); push exactly one tag" % ", ".join(sorted(set(proven))))
    elif len(set(candidates)) > 1:
        # Several plain names: at most one can be the tag, and the caller
        # resolves each candidate against the checkout -- a candidate that is
        # a branch only is ordinary branch delivery. Two or more distinct
        # candidates can therefore not be read here (the gate blocks rather
        # than guesses), but a single repeated name reads as one candidate.
        raise Deny("this command pushes more than one tag (%s); push exactly one tag" % ", ".join(sorted(set(candidates))))
    tag = tags[0]
    return {"kind": "tag_push", "ok": bool(proven), "reason": "", "tag": tag,
            "version": tag[1:] if tag.startswith("v") else tag,
            "remote": remote, "tags": [tag], "paired": bool(proven),
            "extra_tags": list(candidates)}


def _release_create_kind(result):
    entries = [d for d in result.get("delivery") or [] if d.get("action") == "release_create"]
    if not entries:
        return None
    if len(entries) > 1:
        raise Deny("cannot determine release commit: this command creates %d releases; create one release per command" % len(entries))
    scope = result.get("release") or {}
    if scope.get("ok") is False:
        raise Deny("cannot determine release commit: %s" % (scope.get("reason") or "the release command could not be read"))
    if entries[0].get("possible"):
        raise Deny("cannot determine release commit: the release creation cannot be read with certainty")
    scope = result.get("release") or {}
    tag = str(scope.get("tag") or "")
    return {"kind": "release_create", "ok": True, "reason": "", "tag": tag,
            "version": tag[1:] if tag.startswith("v") else tag, "remote": "", "tags": [tag] if tag else []}


def _possible_push_unreadable(pushes, possible_entries):
    """True when a ``possible`` push record genuinely could deliver a tag.

    The walker records a possible push for wrapped or probed pushes (``su -c``,
    ``ssh host 'git push'``) whose push record may be absent or may describe a
    plain default push. That alone is no tag evidence: a default push with no
    refspec and no many-tags flag cannot deliver a tag by itself. The record
    is unreadable tag delivery only when a readable push record carries tag
    evidence (a computed refspec, a ``refs/tags/`` destination, or a
    ``--tags``/``--follow-tags``/``--all``/``--mirror`` flag), or when there is
    no readable push record at all for a possible release-delivery entry."""
    readable = [info for info in pushes if not info.get("subtree")]
    for info in readable:
        if info.get("all") or info.get("mirror") or info.get("follow_tags"):
            return True
        for spec in info.get("refspecs") or []:
            if not isinstance(spec, str):
                return True
            if _computed(spec) or "*" in spec or spec.startswith(":"):
                return True
            dst = spec.lstrip("+").split(":", 1)[-1] if ":" in spec else spec
            if dst.startswith("refs/tags/"):
                return True
    if not readable and any(d.get("action") == "release_delivery" for d in possible_entries):
        return True
    return False


def release_delivery(result, base_dir=None, environ=None):
    """The release-delivery facts of an analysis result (see module docstring)."""
    push_entries = [d for d in result.get("delivery") or [] if d.get("action") == "release_delivery"]
    push_entries += [d for d in result.get("delivery") or [] if d.get("action") == "push"
                     and d.get("possible")]
    possible_push_unreadable = _possible_push_unreadable(result.get("push") or [], push_entries)
    marketplace_entries = [d for d in result.get("delivery") or [] if d.get("action") == "marketplace_publish"]
    marketplace_entries += [d for d in result.get("delivery") or [] if d.get("action") == "marketplace_publish"
                              and d.get("possible")]
    # the command records (every executed argv) are the evidence; delivery records
    # restate a subset of them, so read commands only (no double counting)
    all_entries = list(result.get("commands") or [])
    kinds = []
    try:
        rel = _release_create_kind(result)
        if rel is not None:
            kinds.append(rel)
        mkt = _classify_marketplace(all_entries)
        if mkt is not None:
            kinds.append(mkt)
        elif marketplace_entries:
            # classified by the walker but the arguments could not be read here
            kinds.append(_deny("marketplace_publish",
                                 "the marketplace publish arguments cannot be read"))
        mkt_entries = [e for e in all_entries if _marketplace_argv(e)[0] and "--publish" in (_marketplace_argv(e)[1] or [])]
        if mkt_entries and all(k["kind"] != "marketplace_publish" for k in kinds):
            kinds.append(_deny("marketplace_publish",
                                 "the marketplace publish needs exactly one literal version argument"))
        try:
            tag = _classify_tag_push(result.get("push") or [])
        except Deny as exc:
            # A Release creation (or marketplace publish) in the same command
            # makes this more than one delivery: name the rule instead of the
            # push-local reason. A solo push keeps its exact Deny.
            if kinds:
                raise Deny("this command performs more than one release delivery; one release delivery per command") from exc
            raise
        if tag is not None:
            kinds.append(tag)
        elif possible_push_unreadable and push_entries and not kinds:
            kinds.append(_deny("tag_push", "the pushed tag cannot be read with certainty"))
    except Deny as exc:
        reason = str(exc)
        kind = "marketplace_publish" if "marketplace" in reason else "tag_push"
        if "creates" in reason or "release creation" in reason:
            kind = "release_create"
        return _deny(kind, reason)
    if not kinds:
        return {"kind": "", "ok": True, "reason": "", "tag": "", "version": "", "remote": "", "tags": []}
    # "paired" stays on during the pairing decision below and is stripped
    # from whatever is returned. (The Deny path uses _deny, never "paired".)
    if len(kinds) > 1:
        # More than one delivery kind. Readable only as a Release paired with
        # its own proven (refs/tags/) push of the same tag. An unpaired
        # plain-name push beside a Release is another possible release
        # delivery and blocks: this module holds no checkout facts, so a
        # name is proven a branch only by its shape -- a ``/`` (feature/x)
        # never looks like a version tag, while the release tag itself, a
        # version name, or any dotted name may be a tag and must block
        # (fail-closed, mirroring classify.sh's extra_tags fallback, which
        # blocks a dot-containing name that is not a known branch). A plain
        # name with neither shape stays readable here and is handed to
        # classify.sh as an extra tag for checkout resolution. Every other
        # combination blocks as more than one delivery.
        rel = next((k for k in kinds if k["kind"] == "release_create"), None)
        others = [k for k in kinds if k["kind"] != "release_create"]
        if rel is not None and rel.get("ok"):
            def _ok_pair(k):
                return bool(k.get("paired") and k.get("tag") == rel.get("tag"))
            def _ok_extra(k):
                if k["kind"] != "tag_push" or k.get("paired"):
                    return False
                name = k.get("tag") or ""
                if "/" in name:
                    return True
                if name == rel.get("tag") or VERSION_RE.match(name) or "." in name:
                    return False
                return True
            if all(_ok_pair(k) or _ok_extra(k) for k in others):
                extra = []
                for k in others:
                    extra.extend(k.get("extra_tags") or [])
                    if not k.get("paired") and k.get("tag"):
                        extra.append(k["tag"])
                rel["extra_tags"] = list(dict.fromkeys(extra))
                rel.pop("paired", None)
                return rel
        return _deny(kinds[0]["kind"],
                     "this command performs more than one release delivery (%s); one release delivery per command"
                     % ", ".join(sorted({k["kind"] for k in kinds})))
    for k in kinds:
        k.pop("paired", None)
        k.pop("extra_tags", None)
    return kinds[0]
