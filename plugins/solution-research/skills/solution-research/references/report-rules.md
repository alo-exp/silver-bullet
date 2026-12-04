# Report rules

Applies at stage 14 and again at stage 15. The template is `assets/report.template.md`.

## Number provenance
- Every figure with a decimal point comes from `results/latest/numbers.json`. `sr.py figures-check report.md` fails if a figure is not there or not inside `<!-- nocheck: reason -->`.
- Use `nocheck` only for figures that are not run results: a version number, a date, a price, a star count taken from the facts file, a quote from a source. Give a reason that a reader can check.
- Never retype a figure from chat, from memory, or from an older file. Copy it from `numbers.json`.
- If a figure is wrong or missing, fix the cause (config, ratings, compile) and re-run `compile`. Do not edit the report number.
- Interim numbers shown to the user in chat are provisional. Label them so. They never go into the report unless they appear in `numbers.json`.
- Worked example (past run): a first-pass figure given in chat for a variant was later replaced by a different figure once the variant was computed properly. The report carried only the computed one and said the earlier chat figure was superseded.
- Stale files: `results/latest/` holds the current run. Older files move to `results/archive/`. `sr.py stale` fails on any results file that is not part of the current inputs hash. A summary file that disagrees with `numbers.json` is stale. Delete or archive it, and never cite it.
- Counts (rows, cells, queries) come from the files that hold them. Count with a script, not by eye.

## Confidence wording
- **High:** the result holds under every sensitivity check (band, weights, variants, tier readings), rests on verified cells, and no member is below the gate.
- **Medium:** the result holds in the main reading but a variant, a weight scheme or a licence reading narrows it, or it rests on one judgement call.
- **Low:** the result depends on integration credit with no connector, on young or dormant members, on screened-only products, or on a gap inside the band.
- Do not write "clearly" or "significantly" about a gap inside the margin. Say "tie".
- Say what the confidence covers. A band covers reviewer disagreement, not licence readings or scope.
- Never present agreement between models or reviewers as proof.

## Limits (always present)
- Reading, not testing: say whether anything was installed or run. "None" means not found in the sources searched.
- Every deferred ledger row, by name.
- Blocked or rate-limited sources, with what they could have changed.
- Candidates found by one angle only, and the angles not tried.
- Judgement calls that move scores, with the size of each move.
- Licence and legal ambiguity: flagged for counsel. This is research, not legal advice. Give both readings.
- Version drift: pinned versions and dates; any newer release found at the final gate.
- Weights are assigned, not measured. Say which sensitivity schemes were run.
- Combination scores assume integration work and separate data.
- Add-on and plugin searches that were uneven or scope-limited.

## What changed since (updates)
When a run updates an earlier one:
- Keep the earlier `results/` in `results/archive/` with its date.
- Add a "What changed since [date]" section near the top: a table of what moved (ratings, scores, candidates, rules, verdicts), the old value, the new value and the reason.
- Re-triage ledger rows that an amendment touched. Re-rate only cells that depend on the change.
- New candidates enter through discovery and the ledger gate like any other. An incremental addition is rated on the whole checklist or its items are rated and flagged "added later".
- If a rule changed, say so and show the verdict under both rules.
- If the verdict did not change, say so in one line.

## Writing
- Plain English. Short sentences. Define a term at its first use. Give counts, not adjectives.
- Verdict first. Then the numbers that support it. Then the practical weight. Then the method and limits.
- Name the edition and version rated.
- Tables for comparisons. Short lists for facts. Prose for judgement.
- Group scores show where each candidate is strong or weak, so the reader sees what the total hides.
- Paraphrase and link. Quote rarely, briefly and with the source. Do not paste vendor text.
- No model names, no tool vendor names for the run's own agents, no local machine paths. Use relative paths to run files.
- A "What no one covers" list helps the reader: capabilities no rated product delivers.
- A "Candidates found but not rated" section shows the reader that discovery was honest.

## Final checks before delivery
- `sr.py gate all` passes for the mode.
- Every ledger row has a disposition and every deferred row is named in Limits.
- No file in `results/latest` is stale.
- The headline comes from the gated pool and says "tie" unless G11 is met.
- Security notes are summarised if any attempt was logged.
