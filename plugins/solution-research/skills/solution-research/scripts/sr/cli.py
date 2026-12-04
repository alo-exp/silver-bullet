"""Command line of the solution-research scripts: `sr.py <command> [args] --run <run folder>`.

Exit codes: 0 pass, 1 failure (the reasons are printed one per line), 2 usage error. `--run` may stand anywhere on
the line. Output goes to stdout; usage errors go to stderr.
"""
import argparse
import json
import os
import sys

from sr import brief as brief_mod
from sr import checklist, combo, compiler, config, estimate, figures, gate, ledger, licence, manifest, maturity
from sr import provenance, quotes, resolve, validate, verify_quotes

SKILL_DIR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BRIEFS_DIR = os.path.join(SKILL_DIR, "assets", "briefs")
ASSUMED = "assumed: no interactive approval possible"


class Usage(Exception):
    """A wrong command line: exit 2."""


class Failure(Exception):
    """A failed check or gate: exit 1, with the reasons."""

    def __init__(self, lines):
        super().__init__("; ".join(lines))
        self.lines = list(lines)


def _split_run(argv):
    """(argv without --run, run folder or None): --run may be given anywhere, as '--run X' or '--run=X'."""
    rest, run, i = [], None, 0
    while i < len(argv):
        a = argv[i]
        if a == "--run":
            if i + 1 >= len(argv):
                raise Usage("--run needs a folder")
            run, i = argv[i + 1], i + 2
        elif a.startswith("--run="):
            run, i = a[len("--run="):], i + 1
        else:
            rest.append(a)
            i += 1
    return rest, run


class _Parser(argparse.ArgumentParser):
    stream = None                      # where --help text goes (main sets it to its stdout)

    def error(self, message):
        raise Usage(message)

    def print_help(self, file=None):
        super().print_help(file or _Parser.stream or sys.stdout)


def _briefs():
    if not os.path.isdir(BRIEFS_DIR):
        return []
    return sorted(n[:-3] for n in os.listdir(BRIEFS_DIR) if n.endswith(".md"))


def build_parser():
    p = _Parser(prog="sr.py", description="solution-research run tools (put --run <dir> anywhere).")
    sub = p.add_subparsers(dest="command", metavar="<command>")
    sub.required = True

    def add(name, help_, **kw):
        s = sub.add_parser(name, help=help_, description=help_, **kw)
        s.add_argument("--json", action="store_true", help="print the result as JSON where the command has one")
        return s

    s = add("init", "validate run-config.json, hash it and preregistration.md, write manifest.json")
    g = s.add_mutually_exclusive_group()
    g.add_argument("--approved-by", help="who approved the preregistration")
    g.add_argument("--assumed", action="store_true", help="no one can approve interactively: record the assumption")
    s = add("amend", "log a change to the frozen rules, re-hash, list ledger rows to re-triage")
    s.add_argument("--reason", required=True)
    s.add_argument("--approved-by", required=True)
    s = add("ledger", "ledger merge | ledger gate (G1)")
    s.add_argument("action", choices=["merge", "gate"])
    s = add("checklist", "checklist check (G2)")
    s.add_argument("action", choices=["check"])
    s = add("licence", "check licence/<slug>.json (G3)")
    s.add_argument("slug", help="product slug (or the path of its licence record)")
    s = add("maturity", "tier from a facts file (M1 to M5)")
    s.add_argument("facts", help="facts file, or a product slug when --run is given")
    s = add("brief", "render assets/briefs/<name>.md for a subagent")
    s.add_argument("name", choices=_briefs() or None)
    s.add_argument("--slug", required=True, help="product, discovery angle, adjudication batch or feature group")
    s.add_argument("--range", help="id range, for rate, screen and verify")
    s.add_argument("--out", help="write the brief to this file instead of printing it")
    s = add("validate", "validate an agent output file")
    s.add_argument("file")
    s.add_argument("--kind", choices=sorted(validate.SCHEMAS))
    add("resolve", "merge original, verifier, adjudication and consistency levels into results/latest/cells.json")
    s = add("quotes", "re-check every positive cell's quote (G7)")
    s.add_argument("--offline", action="store_true", help="check against pages/<slug>/ only")
    add("compile", "scores, sensitivity, combinations and numbers.json")
    s = add("figures-check", "every decimal figure of a report must be in numbers.json (G8)")
    s.add_argument("report")
    add("stale", "fail on orphan or old-hash results files (G8)")
    s = add("estimate", "items x products x passes, by mode")
    s.add_argument("--products", type=int, help="override the number of rated products")
    add("status", "stage reached and open gates")
    s = add("gate", "run the gates of a stage (01 to 15) or all")
    s.add_argument("stage")
    return p


def _need_run(run, command):
    if not run:
        raise Usage(f"{command}: --run <dir> is required")
    if not os.path.isdir(run):
        raise Usage(f"run folder not found: {run}")
    return run


def _infer_run(path):
    """The run folder that holds a file (nearest ancestor with run-config.json), or None."""
    d = os.path.dirname(os.path.abspath(path))
    for _ in range(4):
        if os.path.exists(os.path.join(d, "run-config.json")):
            return d
        d = os.path.dirname(d)
    return None


def _cfg(run):
    try:
        return config.load(run)
    except config.ConfigError as e:
        raise Failure([f"run-config.json: {x}" for x in e.errors]) from None


def _dump(obj):
    return [json.dumps(obj, indent=1, sort_keys=True)]


def cmd_init(a, run):
    approved = a.approved_by or (ASSUMED if a.assumed else None)
    try:
        m = manifest.init(run, approved)
    except manifest.ManifestError as e:
        raise Failure([str(e)]) from None
    lines = [f"manifest.json written: mode {m['mode']}, config sha256 {m['config_sha256']}, "
             f"preregistration sha256 {m['preregistration_sha256']}"]
    if not approved:
        lines.append("not approved yet: G0 fails until init is run again with --approved-by <name> "
                     "(or --assumed when nobody can approve)")
    return lines


def cmd_amend(a, run):
    try:
        e = manifest.amend(run, a.reason, a.approved_by)
    except manifest.ManifestError as ex:
        raise Failure([str(ex)]) from None
    lines = [f"amendment logged: config {e['config_sha256_before'][:12]} -> {e['config_sha256_after'][:12]}, "
             f"preregistration {e['preregistration_sha256_before'][:12]} -> {e['preregistration_sha256_after'][:12]}"]
    lines.extend(f"re-triage: {s}" for s in e["retriage"])
    return lines


def cmd_ledger(a, run):
    if a.action == "merge":
        try:
            r = ledger.merge(run)
        except (OSError, ValueError, KeyError) as e:
            raise Failure([f"discovery files could not be merged: {e}"]) from None
        return [f"ledger.json: {r['rows']} rows ({r['added']} added, {r['merged']} merged)"]
    errs = ledger.gate(run, _cfg(run))
    if errs:
        raise Failure(errs)
    return [f"G1 pass: {len(_read_json(os.path.join(run, 'ledger.json'))['rows'])} ledger rows have a disposition"]


def cmd_checklist(a, run):
    errs, digest = checklist.check(run, _cfg(run))
    if errs:
        raise Failure(errs)
    n = len(_read_json(os.path.join(run, "checklist.json")))
    return [f"checklist ok: {n} items", f"checklist sha256 {digest}"]


def cmd_licence(a, run):
    cfg = _cfg(run)
    slug = os.path.basename(a.slug)[:-5] if a.slug.endswith(".json") else a.slug
    if not cfg["licence"]["enabled"]:
        return ["licence checks are switched off in run-config.json"]
    errs = licence.check(run, slug, cfg)
    if errs:
        raise Failure([f"{slug}: {e}" for e in errs])
    cls = _read_json(os.path.join(run, "licence", f"{slug}.json")).get("class")
    return [f"licence {slug}: ok (class {cls})"]


def _read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def cmd_maturity(a, run):
    path = a.facts
    if not os.path.isfile(path) and run:
        path = os.path.join(run, "maturity", f"{a.facts}.facts.json")
    if not os.path.isfile(path):
        raise Usage(f"facts file not found: {a.facts}")
    cfg = _cfg(run) if run else config.defaults()
    try:
        facts = _read_json(path)
    except ValueError as e:
        raise Failure([f"{a.facts} is not valid JSON: {e}"]) from None
    _, errs = validate.validate_data(facts, cfg, "facts")
    if errs:
        raise Failure(errs)
    result = maturity.assess(facts, cfg["maturity"])
    if a.json:
        return _dump(result)
    return [f"tier: {result['tier']}"] + result["reasons"]


def cmd_brief(a, run):
    values = {"run": os.path.abspath(run), "slug": a.slug, "range": a.range.upper() if a.range else None}
    try:
        text = brief_mod.render(BRIEFS_DIR, a.name, values)
    except brief_mod.BriefError as e:
        raise Failure([str(e)]) from None
    if a.out:
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        with open(a.out, "w", encoding="utf-8") as f:
            f.write(text)
        return [f"brief written to {a.out}"]
    return text.rstrip("\n").split("\n")


def cmd_validate(a, run):
    if not os.path.exists(a.file):
        raise Failure([f"file not found: {a.file}"])
    run = run or _infer_run(a.file)
    cfg = _cfg(run) if run else None
    kind, errs = validate.validate_file(a.file, cfg, run, a.kind)
    if errs:
        raise Failure(errs)
    return [f"ok: {kind}"]


def cmd_resolve(a, run):
    try:
        res = resolve.run(run, _cfg(run))
    except resolve.ResolveError as e:
        raise Failure(e.errors) from None
    except OSError as e:
        raise Failure([f"{os.path.relpath(e.filename, run) if e.filename else e} not found"]) from None
    cells = sum(len(v) for v in res["cells"].values())
    lines = [f"resolved {len(res['cells'])} products, {cells} cells, {len(res['warnings'])} warnings"]
    for w in res["warnings"]:
        extra = ", ".join(f"{k} {v}" for k, v in sorted(w.items()) if k not in ("slug", "id", "kind"))
        lines.append(f"warning: {w['slug']} {w['id']} {w['kind']}" + (f" ({extra})" if extra else ""))
    return lines


def cmd_quotes(a, run):
    cfg = _cfg(run)
    try:
        out = quotes.run(run, cfg, offline=a.offline, fetcher=None if a.offline else verify_quotes.get_text)
    except FileNotFoundError as e:
        raise Failure([str(e)]) from None
    lines = [f"{k}: {v}" for k, v in sorted(out["summary"].items())]
    bad = [f"{slug} {i}: {res}" for slug, per in sorted(out["results"].items()) for i, res in sorted(per.items())
           if res not in quotes.PASSING]
    if bad:
        raise Failure(lines + bad)
    return lines or ["no positive cells to check"]


def cmd_compile(a, run):
    try:
        scores, combos, numbers = compiler.compile_run(run, _cfg(run))
    except (compiler.CompileError, combo.SearchSpaceError) as e:
        raise Failure([str(e)]) from None
    ranking = ", ".join(f"{s} {scores['products'][s]['total']}" for s in scores["ranking"])
    lines = [f"ranking: {ranking}" if ranking else "ranking: no pooled products",
             "wrote results/latest/scores.json" + (", combos.json" if combos is not None else "") +
             f", numbers.json ({len(numbers)} numbers)"]
    for slug, why in sorted(scores["excluded"].items()):
        lines.append(f"excluded: {slug} ({why})")
    return lines


def cmd_figures_check(a, run):
    run = run or _infer_run(a.report)
    if not run:
        raise Usage("figures-check: --run <dir> is required (or put the report inside the run folder)")
    _need_run(run, "figures-check")
    if not os.path.exists(a.report):
        raise Failure([f"file not found: {a.report}"])
    numbers = provenance.read_result(run, "numbers.json")
    if numbers is None:
        raise Failure(["results/latest/numbers.json not found: run compile"])
    with open(a.report, encoding="utf-8") as f:
        errs = figures.check(f.read(), figures.flatten_numbers(numbers["numbers"]))
    if errs:
        raise Failure([f"{a.report}: {e}" for e in errs])
    return ["figures ok: every decimal figure is in numbers.json"]


def cmd_stale(a, run):
    errs = provenance.stale(run)
    if errs:
        raise Failure(errs)
    return ["no stale or orphan results files"]


def cmd_estimate(a, run):
    est = estimate.estimate(run, _cfg(run), a.products)
    if a.json:
        return _dump(est)
    runs, passes = est["subagent_runs"], est["cell_passes"]
    return [f"mode: {est['mode']}", f"checklist items: {est['items']}",
            f"products rated: {est['products_rated']}, screened: {est['products_screened']}",
            f"cells: {est['cells']}",
            "cell passes: " + ", ".join(f"{k} {v}" for k, v in passes.items()) + f" (total {est['total_cell_passes']})",
            "subagent runs: " + ", ".join(f"{k} {v}" for k, v in runs.items() if v) + f" (total {est['subagent_runs_total']})"]


def cmd_status(a, run):
    st = gate.status(run, _cfg(run))
    if a.json:
        return _dump(st)
    return [f"stage: {st['stage'] or 'none'} (last stage whose gates passed)", f"mode: {st['mode']}",
            "gates: " + ", ".join(f"{g} {s}" for g, s in st["gates"].items()),
            "open gates: " + (", ".join(st["open"]) or "none")]


def cmd_gate(a, run):
    try:
        stage = gate.normalise_stage(a.stage)
    except ValueError as e:
        raise Usage(str(e)) from None
    res = gate.run(run, _cfg(run), stage)
    if a.json:
        lines = _dump(res)
    else:
        lines = []
        for g, v in res["gates"].items():
            if v["status"] == "pass":
                lines.append(f"{g} pass")
            elif v["status"] == "n/a":
                lines.append(f"{g} n/a: {v['notes'][0]}")
            else:
                lines.extend(f"{g} fail: {e}" for e in v["errors"])
            if v["status"] != "n/a":
                lines.extend(f"{g} note: {n}" for n in v["notes"])
        if not res["gates"]:
            lines.append(f"stage {stage} has no gates")
    if not res["ok"]:
        raise Failure(lines)
    return lines


COMMANDS = {"init": cmd_init, "amend": cmd_amend, "ledger": cmd_ledger, "checklist": cmd_checklist,
            "licence": cmd_licence, "maturity": cmd_maturity, "brief": cmd_brief, "validate": cmd_validate,
            "resolve": cmd_resolve, "quotes": cmd_quotes, "compile": cmd_compile, "figures-check": cmd_figures_check,
            "stale": cmd_stale, "estimate": cmd_estimate, "status": cmd_status, "gate": cmd_gate}
# Commands that can work without --run: maturity (a facts file), validate and figures-check (infer the run).
_RUN_OPTIONAL = {"maturity", "validate", "figures-check"}


def main(argv=None, stdout=None, stderr=None):
    out, err = stdout or sys.stdout, stderr or sys.stderr
    argv = list(sys.argv[1:] if argv is None else argv)
    try:
        try:
            rest, run = _split_run(argv)
            _Parser.stream = out
            a = build_parser().parse_args(rest)
            if run is not None or a.command not in _RUN_OPTIONAL:
                _need_run(run, a.command)
            lines = COMMANDS[a.command](a, run)
            code = 0
        except Failure as f:
            lines, code = f.lines, 1
    except Usage as u:
        print(str(u), file=err)
        return 2
    except SystemExit as e:                      # --help
        return e.code if isinstance(e.code, int) else 0
    for line in lines:
        print(line, file=out)
    return code
