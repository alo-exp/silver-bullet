# Stage 12: Score and sensitivity

## Purpose
Compute scores from the resolved cells, with a sensitivity band and weight sensitivity, and write every figure to one place. Only figures in that place may appear in the report.

## Inputs
Resolved cells, `checklist.json`, `run-config.json`, maturity tiers, licence classes.

## Steps
1. Run `sr.py compile --run <dir>`. It writes `results/latest/scores.json`, `combos.json` (if enabled) and `numbers.json`, each with `inputs_sha256`. It computes:
   - score per product, per group, and per variant;
   - must-gaps (must items below partial);
   - the sensitivity band: the larger of the move if the rater's levels replace the final ones and the move if the verifier's levels do;
   - weight sensitivity: must-only and uniform weights, with the rank order under each;
   - tie groups.
2. Read the output. Check: Do the totals match a spot calculation by hand for one product? Is each product's version pin the one rated? Are screened products flagged as screening grade and excluded from the headline pool?
3. Check weight sensitivity. If the top-ranked product changes under another weighting, the verdict is "depends on weights". Write that down.
4. Check the band. A gap smaller than the band is a tie.
5. Check variants. For each pre-registered variant (for example paid parts as none), confirm that it ran inside `compile` and appears in `numbers.json` as `variant.<name>.<slug>.total` and `variant.<name>.<slug>.delta`. A variant computed by hand is not a result.
6. Archive old results: `compile` moves earlier output to `results/archive/`. Run `sr.py stale --run <dir>`. Nothing in `results/latest/` may be orphaned or out of date.

## Commands
- `python3 <skill-dir>/scripts/sr.py compile --run <dir>`
- `python3 <skill-dir>/scripts/sr.py stale --run <dir>`

## Outputs
`results/latest/scores.json`, `results/latest/numbers.json`, `results/archive/`.

## Gate
Part of G8 (provenance): every figure exists in `numbers.json` with a matching `inputs_sha256`; no stale or orphan results files. The full G8 check also runs on the report (stage 14).

## Mode and lane differences
- Quick: scores are screening grade. Band and weight sensitivity are listed as not computed (no verifier), with the weights only.
- Standard: band if a verifier ran. Weight sensitivity always.
- Rigorous: all of it, plus variants.
- Lane C and D: `compile` runs in the sandbox on saved files.

## Lessons this stage guards against
- **A figure from chat later superseded.** Worked example (past run): a first-pass figure given in chat (21.2) was later replaced by the properly computed one (39.2). Nothing enters the report that is not in `numbers.json`. Chat figures are provisional.
- **Stale summary files.** An old summary kept an old figure for a product that had moved. `stale` fails on orphan or old-hash files. Never cite a file outside `results/latest/`.
- **Weight sensitivity.** Two other weightings show whether the verdict is robust.
- **Compile ignoring rulings.** `compile` reads only resolved cells. If a score looks off, check `warnings.json`.
- **Variants by hand.** A hand-computed variant has no provenance. Put it in the config and run it.
- **Version drift.** The scores belong to the pinned versions. The report says which.
