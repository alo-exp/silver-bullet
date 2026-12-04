# Stage 14: Report

## Purpose
Write the answer for the reader. Verdict first, numbers from the run only, limits stated, no pasted vendor text.

## Inputs
`results/latest/*`, the ledger, the licence and maturity records, `assets/report.template.md`, `references/report-rules.md`.

## Steps
1. Copy `assets/report.template.md` to `report.md`. Fill it in order: verdict, what changed since (updates only), verdict in numbers, licence and maturity, single products, strengths and weaknesses, combinations, practical weight, what no one covers, candidates found but not rated, discovery coverage, how it was done, confidence, limits, files.
2. Take every decimal figure from `results/latest/numbers.json`. A figure that is not a run result goes inside `<!-- nocheck: reason -->`.
3. Write "tie" for any gap inside max(margin, band). Write the verdict under the gated pool. Show the ungated result with its tiers and say why it is not the headline.
4. State confidence as High, Medium or Low with reasons (`report-rules.md`). Say what each covers.
5. Fill Limits completely: reading versus testing, every deferred row by name, blocked sources, judgement calls with the size of their effect, legal flags, version drift, weights, combination assumptions, scope limits of any add-on search.
6. Write the "Candidates found but not rated" section from the ledger by script, not by memory.
7. Paraphrase and link. Do not paste vendor text. Quote rarely, briefly and with the source.
8. Remove all machine paths, model names and local tool names. Use relative paths.
9. Run `sr.py figures-check <dir>/report.md --run <dir>` and `sr.py stale --run <dir>`. Fix the causes. Do not edit numbers by hand to pass the check.
10. In an update run, add the "What changed since" section from the archived and the latest numbers.

## Commands
- `python3 <skill-dir>/scripts/sr.py figures-check <report.md> --run <dir>`
- `python3 <skill-dir>/scripts/sr.py stale --run <dir>`
- `python3 <skill-dir>/scripts/sr.py gate 14 --run <dir>`

## Outputs
`report.md`.

## Gate
G8: every decimal figure in the report is in `numbers.json` or inside a nocheck comment; no orphan or old-hash results files.

## Mode and lane differences
- Quick: a short report. Label every score "screening grade, not verified". Skip combinations and the band.
- Standard: the full template, minus sections that do not apply (say which).
- Rigorous: the full template, plus the audit sample result and the adversarial review summary.
- Lane C and D: state "sequential passes, not independent" in the confidence section and cap confidence at Medium.

## Lessons this stage guards against
- **Chat figure superseded.** Only `numbers.json` supplies figures.
- **Stale summary files.** `stale` catches them. Never cite a file outside `results/latest/`.
- **Quote reuse.** Paraphrase and link. The snapshots are private working files.
- **Confidence inflation.** Do not say "clearly ahead" for a gap inside the margin. Do not say High on integration credit.
- **Legal ambiguity.** Say "flagged for counsel, not legal advice", give both readings.
- **Hidden deferrals.** Deferred rows are named in Limits, not left in the ledger only.
- **Incremental additions.** An update names what changed since, with old and new values.
- **Leader-shaped reading.** Group scores show where each candidate is strong. A total alone hides it.
- **Overclaiming a combination.** Show the integration work and the separate data. The score assumes both.
