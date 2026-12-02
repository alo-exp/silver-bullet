# Stage 05: Checklist

## Purpose
Build the list of features the products are rated on, from the union of what several products really document plus the user's needs. A checklist taken from one product measures that product.

## Inputs
`landscape/summary.md`, the ledger, the user's needs from `intake.md`, `run-config.json` (weights).

## Steps
1. Choose at least three source products for the capability inventory (Standard and Rigorous). Include the market leader, at least one challenger, and at least one small, open-source or niche product. Quick mode uses the user's needs plus two sources.
2. For each source product, render and run the brief: `sr.py brief checklist-source --run <dir> --slug <product>`. Each agent writes `checklist/sources/<slug>.json` with one capability per entry, edition and gating noted, a quote, and an `unusual` flag. Validate each file.
3. Start the checklist from the user's own needs. Each need becomes one or more items, marked must.
4. Merge the source capabilities into atomic items. Rules:
   - one capability per item; split items joined by "and" when the parts can exist apart;
   - write the item as a user's job, not as a vendor's feature name;
   - give each item a group, an id (group letter and number), and a weight (must, should, nice) by the rule in the preregistration;
   - keep a mapping from every source capability to the item it landed in, or to "absorbed" or "dropped" with a reason.
5. Check balance. Count items per source product. A product that supplied most items has shaped the list. Add items from the others' differentiators (the `unusual` entries). Add items for the challengers' strengths before any rating.
6. Review wording. Parenthetical lists need "e.g." if they list examples. Parts joined by "and" are all required. Ambiguous items get a one-line clarification.
7. Write `checklist.json` and the mapping file. Run `sr.py checklist check --run <dir>`. It prints the checklist hash. Record the hash in the preregistration notes.
8. After this point a change to the checklist is an amendment. Items added later (incremental additions) are logged, flagged "added later", and rated like the rest.

## Commands
- `python3 <skill-dir>/scripts/sr.py brief checklist-source --run <dir> --slug <product>`
- `python3 <skill-dir>/scripts/sr.py validate <file>`
- `python3 <skill-dir>/scripts/sr.py checklist check --run <dir>`

## Outputs
`checklist/sources/*.json`, `checklist.json`, the mapping file, the checklist hash.

## Gate
G2: item ids are unique; every item has a group and a weight; every source capability is placed exactly once when a mapping file is present.

## Mode and lane differences
- Quick: 15 to 40 items, built from the user's needs and two sources. G2 is not required, but ids must be unique.
- Standard: 60 to 150 items from at least three products.
- Rigorous: the same plus a merge pass of "additions" found by inventory agents during rating, logged as amendments. Re-run G2.
- Lane C and D: sequential source passes; one product per pass.

## Lessons this stage guards against
- **Leader-shaped checklist.** A list from the market leader makes the leader look complete and hides challengers' strengths. Sources come from the leader, challengers and a niche product, and the user's needs come first.
- **Differentiators missed.** The `unusual` flag finds capabilities few products have. Items for them are added before rating, not after a challenger wins.
- **Weights and sensitivity.** Weights are assigned. Record who assigned them and why. The sensitivity run (stage 12) tests them.
- **Duplicate and overlapping items.** Overlap double-counts. Merge by capability, not by wording.
- **Dropped capabilities.** The mapping check proves that nothing was lost without a record.
- **Wording ambiguity.** Most disputed cells in past runs came from item wording. Fix wording here, once, for every product.
