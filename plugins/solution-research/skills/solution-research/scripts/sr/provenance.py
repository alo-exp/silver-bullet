"""Input hashes for results files, archiving, and the stale/orphan check (G8)."""
import glob
import hashlib
import json
import os

LATEST = os.path.join("results", "latest")
KNOWN = {"cells.json", "warnings.json", "quotes.json", "scores.json", "combos.json", "numbers.json"}
COMPILE_OUTPUTS = ("scores.json", "combos.json", "numbers.json")


def _files(run_dir, patterns):
    out = []
    for p in patterns:
        out.extend(sorted(glob.glob(os.path.join(run_dir, p))))
    return out


def _hash(run_dir, patterns):
    h = hashlib.sha256()
    for path in _files(run_dir, patterns):
        h.update(os.path.relpath(path, run_dir).encode("utf-8") + b"\0")
        with open(path, "rb") as f:
            h.update(f.read() + b"\0")
    return h.hexdigest()


def resolve_inputs(run_dir):
    return _hash(run_dir, ["run-config.json", "checklist.json", "assess/*.json", "verify/*.json", "adjudicate/*.json"])


def cells_sha(run_dir):
    return _hash(run_dir, [os.path.join(LATEST, "cells.json")])


def compile_inputs(run_dir):
    return _hash(run_dir, ["run-config.json", "checklist.json", os.path.join(LATEST, "cells.json"),
                           os.path.join(LATEST, "quotes.json"), "licence/*.json", "maturity/*.json", "addons/*.json",
                           "ledger.json"])


def write_result(run_dir, name, payload, sha):
    path = os.path.join(run_dir, LATEST, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(dict({"inputs_sha256": sha}, **payload), f, indent=1, ensure_ascii=False)
    return path


def read_result(run_dir, name):
    path = os.path.join(run_dir, LATEST, name)
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def archive_compile_outputs(run_dir, stamp):
    """Move earlier scores/combos/numbers to results/archive/<stamp>/; returns the moved names."""
    moved = []
    for name in COMPILE_OUTPUTS:
        src = os.path.join(run_dir, LATEST, name)
        if os.path.exists(src):
            dst_dir = os.path.join(run_dir, "results", "archive", stamp)
            os.makedirs(dst_dir, exist_ok=True)
            os.replace(src, os.path.join(dst_dir, name))
            moved.append(name)
    return moved


def stale(run_dir):
    """G8 errors: results files with an old inputs hash, and files that belong to no current result."""
    errs = []
    expected = {"cells.json": resolve_inputs, "warnings.json": resolve_inputs, "quotes.json": cells_sha,
                "scores.json": compile_inputs, "combos.json": compile_inputs, "numbers.json": compile_inputs}
    latest = os.path.join(run_dir, LATEST)
    if os.path.isdir(latest):
        for name in sorted(os.listdir(latest)):
            rel = os.path.join(LATEST, name)
            if name not in KNOWN:
                errs.append(f"orphan results file {rel}: not part of the current inputs")
                continue
            data = read_result(run_dir, name)
            have = (data or {}).get("inputs_sha256")
            if have is None:
                errs.append(f"stale {rel}: no inputs_sha256")
            elif have != expected[name](run_dir):
                errs.append(f"stale {rel}: inputs changed since it was written")
    results = os.path.join(run_dir, "results")
    if os.path.isdir(results):
        for name in sorted(os.listdir(results)):
            if os.path.isfile(os.path.join(results, name)):
                errs.append(f"orphan results file results/{name}: results belong in results/latest or results/archive")
    return errs
