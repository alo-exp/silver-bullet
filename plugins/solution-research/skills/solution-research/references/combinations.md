# Combinations

Use this when the question asks whether several products together can replace or beat one product, or which stack to run. Skip it for a plain landscape or shortlist. Set `combination.enabled` in `run-config.json`, fixed at preregistration.

## What a combination score means
A combination score is not a measured system. It is a count of which checklist items some member covers, discounted because the members do not share data. Say this in the report. A combination that wins on paper may need custom integration work, run several systems and keep several copies of the contact or customer record.

## Rules (all pre-registered)
- **Pool.** Rated and verified products only. Screen-only products stay out. Up to `max_size` members.
- **Family map.** Two members of one family are never combined: a product and its own add-ons or editions, a fork and its upstream, two products from one vendor suite. `families` in the config maps each slug to a family. Add-on modules of a primary (a community plugin set, a marketplace pack) are rated as part of the primary's own entry, not as a second member.
- **Primary.** One member is the primary. It must meet the primary predicate: the items that make it the hub (for example, it holds the core records and performs the core job). `primary_predicate.required_items` lists them and `min_level` is the least level that passes.
- **Connector cap.** Every other member's cell counts at most `member_cap_level` (default integration) unless a documented connector exists between that member and the primary. A connector counts only if it is documented by the project or vendor, covers the data or event the item needs, is maintained, and supports the pinned versions of both. Third-party iPaaS listing pages, placeholders, "coming soon" notes, and connectors that only store credentials do not count.
- **Member API.** A member earns integration credit only if it has a documented API. Pre-register the checklist item that proves it in `combination.api_item` and the least level in `api_min_level`. A member with no documented API contributes nothing, even at integration level.
- **Engine-local items.** Items that only work if one engine owns the data and the logic (for example, journey logic, workflow state, scoring that depends on the contact record) are capped tighter for members. `engine_local_items` lists them. A member's level on such an item counts at most as integration, even with a connector, unless the preregistration says otherwise.
- **Variants.** Strict: every member contribution counts as integration. Lenient: a documented connector passes the member's level through. Raw: nothing capped, an upper bound that is not a plan. Report strict and lenient in the verdict. Report raw only as an upper bound.
- **Add-on overlays.** An add-on set that raises a primary (a plugin pack, a marketplace bundle) is a file `addons/<name>.json` in the run folder: `{"base": "<slug of a rated product>", "lenient": {"<item id>": "<level>"}, "strict": {"<item id>": "<level>"}}`. An optional `name` overrides the file name. Overlays are raise-only: a listed level replaces the base product's level for that item only when it is higher, so an overlay never lowers a score. The `lenient` overlay applies in the lenient and raw pools, the `strict` overlay in the strict pool. The overlay is scored as its own pool entry (`score.<name>.lenient.total` and `score.<name>.strict.total` in `numbers.json`), is in the same family as its base so the two are never combined, and is ignored when the base is not a pooled product. Each overlay level needs the same evidence as any cell.
- **Check every pair.** For each primary and member pair in the pool, search for a connector and record the result, including "none found" with the searches. Add the pairs to `connectors.pairs` and log the change with `sr.py amend`. Do not assume a connector from a listing.

## Marginal contribution (G9)
- For each member of a leading combination, `sr.py compile` computes the score with that member removed and the best replacement.
- A claim that a product "lifts" or "is needed for" a combination is allowed only when its marginal contribution is above `tie_tolerance`.
- Look at tied combinations. If a tied combination without the member scores the same, the member is not needed. Say so.
- Worked example (past run): a product was said to lift Mautic-led combinations. Equally scoring combinations without it existed. The claim was dropped, and the report said the product was optional.

## Ties
- A tie group is every combination within `tie_tolerance` of the best. List them all. Do not pick one because it reads better.
- Say which members are common to every tied combination and which are interchangeable.

## Beat rule (G11)
- A side "beats" another only when the score difference is greater than the larger of `beat_margin` and the combined sensitivity band.
- The combined band is the sum of the members' bands plus the band of the side compared with. This is the worst case, with every member moving against the combination at once. Show the working.
- A gap inside the margin is a "tie". Write "tie", not "slightly ahead".
- Report beats against each relevant comparator: the reference product alone, the reference product with its add-ons (strict and lenient), and the reference-led combination.

## Maturity gate on the headline (G10)
- The headline combination and the headline single product come from the gated pool only: products at or above `maturity.gate_tier`.
- Ungated results stay in the tables, labelled as ungated, with each member's tier shown.
- If the best ungated combination rests on young or dormant members, say so in the verdict line, not only in a table.
- Where a tier is a judgement call, run the headline under both readings and show both.

## Combination realism
For every combination shown, state in the practical weight table:
- the number of systems to run and the infrastructure each needs;
- whether members share a contact or customer record (almost always no);
- who owns the master data and which system is the source of truth;
- consent, unsubscribe and audit trails: kept per system, so they diverge;
- licence class of each member and any member below the gate;
- the integration work the score assumes (items counted as integration);
- single-maintainer or weeks-old members;
- who supports each part.
A combination that leaves several systems with separate data is a different product from a single system. Do not present the two as equivalent.

## Pool-composition checks
- Does the best combination depend on one product? Re-run without it and report the next best.
- Does the best combination depend on a product that was screened and not verified? Then it is not eligible.
- Did the pool exclude candidates for lack of time? Name them in Limits.
