"""Hard gates G0 to G11, the stage map and the status view used by `sr.py gate` and `sr.py status`."""
import glob
import json
import os

from sr import checklist as checklist_mod
from sr import figures, ledger, licence, manifest, provenance, quotes, resolve, rubric, validate
from sr.compiler import ALLOWED_FOR_HEADLINE

ORDER = [f"G{n}" for n in range(12)]
STAGE_GATES = {"01": [], "02": ["G0"], "03": [], "04": ["G1"], "05": ["G2"], "06": ["G3"], "07": [],
               "08": ["G4", "G5"], "09": ["G5"], "10": ["G6"], "11": ["G7"], "12": ["G8"],
               "13": ["G9", "G10", "G11"], "14": ["G8"], "15": list(ORDER)}
_COMBINATION_GATES = ("G9", "G10", "G11")


class NotApplicable(Exception):
    """Raised by a gate whose subject is absent from the run (for example no calibration items)."""


def normalise_stage(value):
    """'8' and '08' give '08'; 'all' stays; anything else raises ValueError."""
    text = str(value).strip().lower()
    if text == "all":
        return "all"
    if text.isdigit():
        key = f"{int(text):02d}"
        if key in STAGE_GATES:
            return key
    raise ValueError(f"unknown stage {value!r}: use 01 to 15 or all")


def applicable(cfg, gate):
    mode = cfg["run"]["mode"]
    if gate in _COMBINATION_GATES:
        return bool(cfg["combination"]["enabled"]) and mode != "quick"
    return gate in cfg["mode_gates"].get(mode, [])


def _read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _rel(run_dir, path):
    return os.path.relpath(path, run_dir)


def _slug_of(path, data):
    return data.get("slug") or resolve._FILE.match(os.path.basename(path)[:-5]).group("slug")


def _assess_files(run_dir):
    return sorted(glob.glob(os.path.join(run_dir, "assess", "*.json")))


def _products(run_dir):
    """(rated, screened) slug lists: from ledger dispositions, plus assessed slugs the ledger does not list."""
    rated, screened, listed = [], [], set()
    lpath = os.path.join(run_dir, "ledger.json")
    if os.path.exists(lpath):
        for r in _read(lpath)["rows"]:
            listed.add(r["slug"])
            if r.get("disposition") == "rated":
                rated.append(r["slug"])
            elif r.get("disposition") == "screened":
                screened.append(r["slug"])
    for path in _assess_files(run_dir):
        data = _read(path)
        slug = _slug_of(path, data)
        if slug not in listed:
            listed.add(slug)
            (screened if data.get("grade") == "screening" else rated).append(slug)
    return sorted(rated), sorted(screened)


def _fresh(run_dir, name, expected, hint):
    """(data, error) for a results file that must exist and carry the current input hash."""
    rel = os.path.join(provenance.LATEST, name)
    data = provenance.read_result(run_dir, name)
    if data is None:
        return None, f"{rel} not found: run {hint}"
    if data.get("inputs_sha256") != expected:
        return None, f"{rel} is stale: inputs changed, run {hint}"
    return data, None


def g0(run_dir, cfg):
    return manifest.check_g0(run_dir), []


def g1(run_dir, cfg):
    return ledger.gate(run_dir, cfg), []


def g2(run_dir, cfg):
    return checklist_mod.check(run_dir, cfg)[0], []


def g3(run_dir, cfg):
    if not cfg["licence"]["enabled"]:
        raise NotApplicable("licence checks are switched off in run-config.json")
    errs = []
    for slug in _products(run_dir)[0]:
        errs.extend(f"{slug}: {e}" for e in licence.check(run_dir, slug, cfg))
    return errs, []


def _rulings_present(run_dir, slug):
    """Ids with a consistency ruling queued or done for the slug (consistency*.in.json and *.out.json)."""
    ids = set()
    for path in glob.glob(os.path.join(run_dir, "adjudicate", "consistency*.json")):
        for it in _read(path).get("items", []):
            if isinstance(it, dict) and it.get("id") and it.get("slug") in (None, slug):
                ids.add(it["id"])
    return ids


def g4(run_dir, cfg):
    cal = cfg["calibration"]
    if not cal["items"]:
        raise NotApplicable("no calibration items in run-config.json")
    if not cal["reference_slug"]:
        raise NotApplicable("no calibration reference_slug in run-config.json")
    ref = cal["reference_slug"]
    cl = _read(os.path.join(run_dir, "checklist.json"))
    reference = {it["id"]: it["level"] for it in resolve._parts(run_dir, "assess").get(ref, [])}
    errs, total, disagree = [], 0, []
    for path in _assess_files(run_dir):
        data = _read(path)
        expected = validate._expected(data.get("range") or resolve._FILE.match(
            os.path.basename(path)[:-5]).group("part"), cl)
        wanted = [i for i in cal["items"] if expected is None or i in expected]
        if not wanted:
            continue
        got = {e["id"]: e for e in data.get("calibration") or [] if isinstance(e, dict) and "id" in e}
        missing = [i for i in wanted if i not in got]
        rel = _rel(run_dir, path)
        if missing == wanted:
            errs.append(f"{rel}: calibration rated none of {', '.join(wanted)}")
        elif missing:
            errs.append(f"{rel}: calibration is missing {', '.join(missing)}")
        for i in wanted:
            if i not in got:
                continue
            if i not in reference:
                errs.append(f"{rel}: reference product {ref} has no rating for {i}")
                continue
            total += 1
            if got[i].get("level") != reference[i]:
                disagree.append(i)
    if total and len(disagree) / total > cal["max_disagreement_share"]:
        unresolved = sorted(set(disagree) - _rulings_present(run_dir, ref))
        if unresolved:
            verb = "has" if len(unresolved) == 1 else "have"
            errs.append(f"calibration disagreement {100 * len(disagree) / total:.1f}% exceeds "
                        f"{100 * cal['max_disagreement_share']:.1f}% ({len(disagree)} of {total} cells); "
                        f"{', '.join(unresolved)} {verb} no consistency ruling queued or done")
    return errs, []


def _needs_note(level):
    return level in ("none", "unverified")


def g5(run_dir, cfg):
    cl = _read(os.path.join(run_dir, "checklist.json"))
    rated, screened = _products(run_dir)
    errs, files, owners = [], {}, {}
    for path in _assess_files(run_dir):
        data = _read(path)
        slug = _slug_of(path, data)
        files.setdefault(slug, []).append(path)
        grade = "screened" if slug in screened or data.get("grade") == "screening" else "rated"
        rel = _rel(run_dir, path)
        _, found = validate.validate_data(data, cfg, "assess", cl if grade == "rated" else None)
        errs.extend(f"{rel}: {e}" for e in found)
        for it in data.get("items", []):
            if isinstance(it, dict) and "id" in it:
                owners.setdefault((slug, it["id"]), set()).add(rel)
                if it.get("level") == "none" and not (it.get("note") or "").strip():
                    errs.append(f"{rel}: {it['id']}: none needs a note of what was searched")
    for slug in rated:
        if slug not in files:
            errs.append(f"{slug}: no assess files")
    for (slug, i), where in sorted(owners.items()):
        if len(where) > 1:
            errs.append(f"{slug} {i}: rated in {len(where)} files ({', '.join(sorted(where))})")
    verified = set()
    for path in sorted(glob.glob(os.path.join(run_dir, "verify", "*.json"))):
        data = _read(path)
        slug = _slug_of(path, data)
        verified.add(slug)
        _, found = validate.validate_data(data, cfg, "verify", cl if slug not in screened else None)
        errs.extend(f"{_rel(run_dir, path)}: {e}" for e in found)
    if cfg["run"]["mode"] == "rigorous":
        errs.extend(f"{s}: not verified (rigorous mode verifies every rated product)"
                    for s in rated if s in files and s not in verified)
    return errs, []


def g6(run_dir, cfg):
    try:
        resolve.resolve_run(run_dir, cfg)
    except resolve.ResolveError as e:
        return list(e.errors), []
    cells, err = _fresh(run_dir, "cells.json", provenance.resolve_inputs(run_dir), "resolve")
    if err:
        return [err], []
    notes = []
    warnings = (provenance.read_result(run_dir, "warnings.json") or {}).get("warnings", [])
    if warnings:
        kinds = {}
        for w in warnings:
            kinds[w["kind"]] = kinds.get(w["kind"], 0) + 1
        notes.append(f"{len(warnings)} warning{'s' if len(warnings) != 1 else ''} in results/latest/warnings.json "
                     f"({', '.join(f'{k}: {n}' for k, n in sorted(kinds.items()))}): check each is understood")
    return [], notes


def g7(run_dir, cfg):
    cells = provenance.read_result(run_dir, "cells.json")
    if cells is None:
        return ["results/latest/cells.json not found: run resolve"], []
    data, err = _fresh(run_dir, "quotes.json", provenance.cells_sha(run_dir), "quotes")
    if err:
        return [err.replace("inputs changed", "cells changed")], []
    positive = rubric.positive_levels(cfg["levels"])
    errs = []
    for slug in sorted(cells["cells"]):
        for i in sorted(cells["cells"][slug]):
            if cells["cells"][slug][i]["level"] not in positive:
                continue
            res = data["results"].get(slug, {}).get(i)
            if res is None:
                errs.append(f"{slug} {i}: not checked")
            elif res not in quotes.PASSING:
                errs.append(f"{slug} {i}: {res}")
    return errs, []


def g8(run_dir, cfg):
    errs = provenance.stale(run_dir)
    report = os.path.join(run_dir, "report.md")
    if os.path.exists(report):
        numbers = provenance.read_result(run_dir, "numbers.json")
        if numbers is None:
            errs.append("results/latest/numbers.json not found: run compile")
        else:
            with open(report, encoding="utf-8") as f:
                text = f.read()
            errs.extend(f"report.md: {e}" for e in figures.check(text, figures.flatten_numbers(numbers["numbers"])))
    return errs, []


def _combo_inputs(run_dir):
    combos, err = _fresh(run_dir, "combos.json", provenance.compile_inputs(run_dir), "compile")
    if err:
        return None, None, [err]
    scores, err = _fresh(run_dir, "scores.json", provenance.compile_inputs(run_dir), "compile")
    return combos, scores, [err] if err else []


def _entries(combos):
    """(label, combination) for every headline and top combination."""
    for variant, head in sorted(combos["headline"].items()):
        for key, c in sorted(head.items()):
            if c:
                yield f"headline {variant} {key}", c
    for variant, e in sorted(combos["variants"].items()):
        for n, c in enumerate(e["top"], 1):
            yield f"variant {variant} top {n}", c


def g9(run_dir, cfg):
    combos, _, errs = _combo_inputs(run_dir)
    if errs:
        return errs, []
    tol = cfg["tie_tolerance"]
    for label, c in _entries(combos):
        if len(c["members"]) < 2 or "marginal" not in c:
            continue
        zero = sorted(m for m, v in c["marginal"].items() if v == 0.0)
        for m, v in sorted(c["marginal"].items()):
            if 0 < v <= tol:
                errs.append(f"{label}: marginal of {m} is {v}, inside the tie tolerance {tol}: "
                            "report 0.0 and flag the tie")
        for m in zero:
            if not c.get("tie") or m not in c.get("tie_members", []):
                errs.append(f"{label}: {m} has marginal 0.0 but the combination is not flagged as a tie")
    return errs, []


def _base(scores, name):
    if name in scores["products"]:
        return name
    return scores.get("addons", {}).get(name, {}).get("base")


def g10(run_dir, cfg):
    combos, scores, errs = _combo_inputs(run_dir)
    if errs:
        return errs, []
    tier = cfg["maturity"]["gate_tier"]
    for variant, head in sorted(combos["headline"].items()):
        if variant not in ALLOWED_FOR_HEADLINE:
            errs.append(f"headline {variant}: only strict and lenient may carry a headline")
            continue
        for key, c in sorted(head.items()):
            if not c or not (key.startswith("best_gated") or key == "best_single_gated"):
                continue
            field, tier_field = ("gated_alt", "maturity_alt") if "_alt" in key else ("gated", "maturity")
            for m in c["members"]:
                p = scores["products"].get(_base(scores, m))
                if p is None:
                    errs.append(f"headline {variant} {key}: {m} is not a scored product")
                elif not p[field]:
                    errs.append(f"headline {variant} {key}: {m} is below the gate tier {tier} "
                                f"(tier {p.get(tier_field) or p.get('maturity') or 'unknown'})")
    return errs, []


def g11(run_dir, cfg):
    combos, _, errs = _combo_inputs(run_dir)
    if errs:
        return errs, []
    margin = cfg["beat_margin"]
    for variant, head in sorted(combos["headline"].items()):
        for key, c in sorted(head.items()):
            v = c.get("vs_best_single_gated") if c else None
            if not v:
                continue
            label = f"headline {variant} {key}"
            diff, thr, verdict = v["diff"], v["threshold"], v["verdict"]
            single = head.get("best_single_gated")
            if single and abs(round(c["score"] - single["score"], 1) - diff) > 1e-9:
                errs.append(f"{label}: diff {diff} does not match the scores {c['score']} and {single['score']}")
            if thr < margin:
                errs.append(f"{label}: threshold {thr} is below beat_margin {margin}")
            expected = "beats" if diff > thr else "trails" if diff < -thr else "tie"
            if verdict != expected:
                if verdict == "beats":
                    errs.append(f"{label}: verdict 'beats' with diff {diff} does not exceed threshold {thr}")
                elif verdict == "trails":
                    errs.append(f"{label}: verdict 'trails' with diff {diff} does not fall below -{thr}")
                else:
                    errs.append(f"{label}: verdict {verdict!r} with diff {diff} should be {expected!r} "
                                f"at threshold {thr}")
    return errs, []


GATES = {"G0": g0, "G1": g1, "G2": g2, "G3": g3, "G4": g4, "G5": g5, "G6": g6, "G7": g7, "G8": g8,
         "G9": g9, "G10": g10, "G11": g11}


def _run_one(run_dir, cfg, gate):
    if not applicable(cfg, gate):
        return {"status": "n/a", "errors": [], "notes": [f"not applicable in {cfg['run']['mode']} mode"]}
    try:
        errs, notes = GATES[gate](run_dir, cfg)
    except NotApplicable as e:
        return {"status": "n/a", "errors": [], "notes": [str(e)]}
    except FileNotFoundError as e:
        errs, notes = [f"{os.path.relpath(e.filename, run_dir) if e.filename else e} not found"], []
    return {"status": "fail" if errs else "pass", "errors": errs, "notes": notes}


def run(run_dir, cfg, stage="all"):
    """Run the gates of a stage (or all) and record the outcome in manifest.json.

    Returns {"stage", "gates": {gate: {"status": pass|fail|n/a, "errors", "notes"}}, "ok"}.
    """
    stage = normalise_stage(stage)
    names = ORDER if stage == "all" else STAGE_GATES[stage]
    gates = {g: _run_one(run_dir, cfg, g) for g in names}
    ok = all(v["status"] != "fail" for v in gates.values())
    if gates:
        manifest.record_gates(run_dir, {g: v["status"] for g, v in gates.items()},
                              "15" if stage == "all" else stage, ok)
    return {"stage": stage, "gates": gates, "ok": ok}


def status(run_dir, cfg):
    """Stage reached and the state of every gate that applies in the run's mode."""
    m = manifest.read(run_dir)
    recorded = (m or {}).get("gates", {})
    gates = {g: recorded.get(g, {}).get("status", "open") for g in ORDER if applicable(cfg, g)}
    return {"stage": (m or {}).get("stage"), "mode": cfg["run"]["mode"], "gates": gates,
            "open": [g for g, s in gates.items() if s not in ("pass", "n/a")]}
