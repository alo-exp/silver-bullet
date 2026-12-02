# Stage 13: Combinations, marginal contribution and the gated headline

## Purpose
Test whether a set of products together can match or beat the reference, under pre-registered rules, and choose the headline from the gated pool. Skip this stage when `combination.enabled` is false.

## Inputs
Resolved cells, scores, maturity tiers, `run-config.json` (`primary_predicate`, `families`, `connectors`, `engine_local_items`, `combination`, `beat_margin`, `tie_tolerance`), `references/combinations.md`.

## Steps
1. Build the pool: rated and verified products only. Screen-only products stay out. Put each add-on set in `addons/<name>.json` as `{base, lenient: {id: level}, strict: {id: level}}`. It is a raise-only overlay on the base product's levels and counts as the base's family (`references/combinations.md`).
2. Check connectors for every primary and member pair in the pool. Search for a documented, maintained, version-compatible connector that moves the data or event the items need. Record each pair with the searches and the result, including "none found". Add the pairs to `connectors.pairs` in `run-config.json`, and log with `sr.py amend --reason "connector evidence"`. Treat directory listings, placeholders and credential-only connectors as no connector.
3. Run `sr.py compile --run <dir>` again. It reads `addons/*.json` and adds `combos.json`: the top combinations (strict, lenient, raw), the marginal contribution of each member, tie groups, the combined bands, and the gated headline block.
4. Check the primary predicate. Is the primary one that holds the core records and performs the core job? A member that does not meet the predicate is never primary.
5. Check ties. List every tied combination. Say which members are in all of them and which are interchangeable.
6. Check marginal contribution (G9). A claim that a member "lifts" a combination needs marginal contribution above `tie_tolerance`. If a tied combination without the member scores the same, the member is optional.
7. Check the headline pool (G10). The headline combination and single product come from products at or above the gate tier. Where a tier is a judgement call, run the headline under both readings and show both.
8. Check the beat rule (G11). A side beats another only if the difference exceeds the larger of the margin and the combined band. Otherwise, write "tie".
9. Write the practical weight table: systems, infrastructure, shared record, data owner, licence class, tier, integration work assumed, risk notes.
10. Run `sr.py gate 13 --run <dir>`.

## Commands
- `python3 <skill-dir>/scripts/sr.py amend --run <dir> --reason "connector evidence" --approved-by "<name>"`
- `python3 <skill-dir>/scripts/sr.py compile --run <dir>`
- `python3 <skill-dir>/scripts/sr.py gate 13 --run <dir>`

## Outputs
`results/latest/combos.json` and the updated `numbers.json`; the practical weight table for the report.

## Gate
G9 to G11 apply when `combination.enabled` is true and the mode is not quick. They check the values in `combos.json`, not the report text.
- G9: contribution claims need marginal contribution above the tie tolerance.
- G10: the headline comes from the gated pool only.
- G11: "beats" only when the difference exceeds max(margin, band). Else "tie".

## Mode and lane differences
- Quick: not run.
- Standard: run if the question needs it. Pool limited to verified products.
- Rigorous: full run with strict, lenient and raw, all connector pairs checked.
- Lane C and D: not available unless the pool is tiny. Offer to continue in lane A.

## Lessons this stage guards against
- **A product said to lift combinations when tied combinations without it scored the same.** The marginal contribution check removes this claim. (Worked example from a past run: one product appeared in several top combinations, but combinations without it tied. The report called it optional.)
- **Combination realism and data ownership.** A combination is several systems with separate data. The practical weight table shows it.
- **Connector assumptions.** A connector exists only if the evidence says so. A placeholder or an iPaaS listing is not one.
- **Young members.** The best ungated combination often rests on young or dormant products. The headline uses the gated pool and says so.
- **Gaps inside the band.** "Beats by 0.5 over the margin" is a tie in practice, and the report says so.
- **A strong candidate found in discovery and never carried forward.** The ledger gate has already checked dispositions. Confirm that every verified product is in the pool, or has a stated reason for being out. (Worked example from a past run: a top-scoring product found in discovery was not carried forward into the stages that followed.)
- **Judgement tiers.** Show the alternative tier's result beside the main one.
