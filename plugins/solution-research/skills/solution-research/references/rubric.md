# Rubric

The levels, points and weights are fixed in `run-config.json` at preregistration. This file explains how to apply them. The wording and availability rules here are copied into the adjudication rules, so every product gets one reading.

## Levels
| Level | Default points | Meaning |
|---|---|---|
| native | 3 | Built in, and documented as the full item. |
| partial | 2 | Built in, but a named part of the item is missing. |
| integration | 1 | Only through a specific third-party app, or a documented API or webhook route that needs custom code for this purpose. |
| none | 0 | Not found after a recorded search, or not in the rated edition. |
| unverified | 0 | Could not be decided, or the source was blocked, or the quote failed the check. |

Weights: must 3, should 2, nice 1 by default. A score is the weighted points over the weighted maximum, as a percentage. A must-gap is a must item rated below partial.

## Wording rule
- Parts joined by "and" or commas are all required for native.
- "Or" means any one alternative is enough.
- A parenthetical with "e.g.", "for example" or "such as" lists examples. One is enough.
- A parenthetical without those words lists required parts.
- A missing required part with the core present is partial.
- Read the checklist item as written. Do not read it as the vendor words the feature.
- Check the wording rule on every native. Parenthetical lists and add-on flags are the cells most often rated too high.

## Availability rule
Counts: released or default-branch features that are documented or plainly user-reachable; public beta.
Does not count: early access, "contact us to enable", closed or private beta, alpha or experimental labels, roadmap, "coming soon", open pull requests, features behind default-off flags with no documented way to enable them, deprecated or removed features. These are none, with the status in the note.

## Edition and gating
- Rate one named edition per product. Pin it (name, version, date).
- A feature in another edition, a paid tier, a hosted-only tier or an add-on is none for this edition. For hosted products that sell add-ons, the preregistration may rate the top tier with add-ons. Then every add-on cell carries `addon: true` and the report shows scores with and without add-ons.
- For products with public code, the code path decides. Admitted code that ships ungated and runs in the default deployment counts even if a pricing page says otherwise. Code behind an entitlement check, licence-key check or paywall component does not count.
- Read the gate. Do not trust a label either way. A vendor "Enterprise" label with no separate licence and no gate is a licence ambiguity: rate on the code, flag it, and report the other reading as a variant.
- Entitlement-gated or paid modules may sit in the open tree. Some are switched on by default in a free install (zero-price entitlements switched on at first start). Others are locked. Read the bootstrap or entitlement code before ruling. Record the ruling once, apply it to the whole product, and report the stricter reading as a variant.
- Free tiers: rate the level the free tier delivers and note the cap. Rate none only if the item wording needs the capped part.
- Operator-supplied provider accounts (mail relay, SMS carrier, model API key) do not lower a level. Infrastructure outside the product (reverse-proxy rules, DNS, TLS at the operator's proxy) is not a feature.
- A deployment choice can satisfy an item by itself (self-hosting settles a data-residency item). List those items in the preregistration. A deployment choice satisfies no other item.
- Edition confusion: names such as community, core, open, free, standard, cloud and enterprise are used differently by every vendor. Never rate on a name. Rate on what the pinned edition ships.

## Evidence rule
- Every native, partial or integration needs a url and a verbatim quote of at most 30 words that shows the capability. The page text is saved.
- Source code is evidence when the quoted line clearly shows the user-facing capability. Say "source" in the note.
- A none needs a note of what was searched: docs pages, table-of-contents sections, and for public-code products the repository code-search terms and what they returned.
- Never infer from another product. Never rate from a summary of a summary.

## Docs-richness asymmetry
Well-documented products collect credit for everything their docs say. Thinly documented products lose credit for what their code does. The cure:
- A code search is required before any none on a public-code product.
- A docs claim on a public-code product is confirmed in code, a migration, a route or a release note before native. In Quick mode this applies to screening-grade scores only as a stated limit.
- Closed products have no code to search. Search the docs, API reference, release notes and community answers, and say so.

## Docs ahead of code
Young projects, and any project with a roadmap in its README, describe features the code does not have. Typical signs: a docs page with no matching route, a button with no handler, a settings key never read, an unsubscribe link with no endpoint behind it, a roadmap item written in the present tense. Rate what the code delivers.

## Calibration and correlated errors
- Rater and verifier can make the same mistake when they read the same source with the same search terms, or when they are the same kind of agent reading the same docs. Two agreeing reviews are not proof.
- Blind calibration: each rater first rates a few items on a reference product without opening earlier results. Large disagreement with the reference product's earlier ratings means the earlier ratings or the readings need a consistency pass.
- Verifiers are told to use a different evidence path, to search for counter-evidence on every none, and to say when they share the rater's blind spot.
- Rigorous mode adds an audit sample: the adjudicator re-checks a random share of cells that the verifier confirmed. If the audit changes more than a few cells, widen it.

## Weight sensitivity
Weights are assigned, not measured. Always report the ranking under the stated weights, under must-only weights and under uniform weights. If the order of the top candidates changes, the verdict is "depends on weights" and the report says which candidates move.

## Sensitivity band
A band shows how far a product's score moves if the final ratings are replaced by the rater's ratings or by the verifier's ratings. The band is the larger of the two moves. It covers disagreement between reviewers. It does not cover licence readings or scope choices. Those are reported as variants.

## Variants
A variant is a named, pre-registered alternative reading (for example "paid or vendor-labelled parts as none", "core code only"). It is produced by `sr.py compile` from `run-config.json`. Variants are reported beside the main reading. They are never used in combinations unless the preregistration says so. A figure found by hand, outside `compile`, is not a result.

Each entry of `variants` in `run-config.json` has this shape:
- `name`: unique, required.
- `products` (optional): slugs the variant applies to. Without it, every scored product.
- `set_level` (default `"none"`): the level that every matched cell takes. It must be one of the configured levels.
- `where`: one condition or a list. A condition is `{"field": ..., "equals" | "not_equals" | "in" | "not_in": ...}`. A field is read from the resolved cell (for example `addon`) and from the rater's item for that product (for example a flag such as `entitlement_gated`). A cell matches when any condition in the list matches.

`compile` writes, for each variant and product, `variant.<name>.<slug>.total` (the score under the variant) and `variant.<name>.<slug>.delta` (the change from the main score) to `numbers.json`. `scores.json` also lists the cells it changed.

## Entitlement-gated cells
`licence.entitlement_gated` in `run-config.json` is fixed at preregistration:
- `"none"` (default): a cell whose evidence is flagged `entitlement_gated` is none, and so is a cell under an enterprise path (`licence.enterprise_path_patterns`).
- `"keep"`: the entitlement flag does not lower the level. Use it only when a ruling has read the gate and found the feature on in the free default install. `sr.py resolve` writes an `entitlement-gated-kept` warning for each such cell. The enterprise-path rule still applies. Report the stricter reading as a variant.
The code path decides which setting is honest for a product. Do not choose it per product after seeing scores.

## Version pins and drift
- Pin the version or commit and the date for each product before rating. Raters, verifiers and adjudicators all use the pin.
- Before the final gate, check whether a newer release exists. If it does, record it in Limits. If the change is large (new major version, features added or removed in the checklist areas), schedule an update run rather than silently mixing versions.
