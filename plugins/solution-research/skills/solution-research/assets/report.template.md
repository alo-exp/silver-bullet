# [Question as a title, ending with a question mark]

Snapshot: [date]. Mode: [quick, standard or rigorous]. Run folder: `[run folder name]`.
Checklist: `checklist.json` ([n] items, [n] groups: [n] must, [n] should, [n] nice).
Scope: [use case, deployment, editions counted, in one or two lines].

Every decimal figure below comes from `results/latest/numbers.json`. A figure that does not is inside a nocheck comment with its reason.
Write each figure as the number only. Do not retype a number from chat or from an older file.

**[Verdict in one bold sentence. Say "tie" unless the beat rule in G11 is met.]**
- **[Headline pool]:** [best single product and best combination from the gated pool, with scores and the gap].
- **[Ungated]:** [best ungated result, why it is not the headline, which members are below the gate tier].
- **[Reference product or option]:** [where it stands].
- [One line on what the result does not show.]

## What changed since [previous snapshot date]
Delete this section on a first run. On an update, use a table: item, before, now, why. List changed ratings, changed scores, new candidates, new rules, and verdict changes. Link the archived results.

## Verdict in numbers
State the beat rule once: a beat needs a gap above max(margin, combined sensitivity band). Define the band in one sentence.
One table per pool (gated, ungated): comparison, side A score, side B score, gap, margin needed, result (Beats, Tie, Loses). Show the working of any combined band in a numbered list.

## Licence rule and maturity gate
The use case, the classes admitted, the tiers, the gate. Notes on every judgement call (for example a tier that fits no rule cleanly). Both readings where it matters.

## Single products
Table: product, licence class, maturity tier, score, band, gap to reference, must-gaps. Then group scores. Say which products were verified and which were screened only. Name the edition rated and the pinned version.

## Where each candidate is strong or weak
Group score table. Two or three plain lines per leading candidate.

## Combinations (omit if not used)
Rules in short: pool, primary, connector cap, variants. Table of the best combinations (strict, lenient, raw). Marginal contribution of each member. Ties listed in full. What the score assumes (integration work, no shared records).

## Practical weight
Table: option, systems to run, infrastructure, shared data record, licence class, stars or users, contributors, tier and last release, risk notes. Say who owns the master data in a combination.

## What no one covers
Checklist items with no positive rating in any rated product.

## Candidates found but not rated
Every ledger row that was screened, excluded, deferred or merged, grouped by disposition, one line each with the reason. Deferred rows are repeated in Limits.

## Discovery coverage
Angles searched, number of queries and rows, hosts that blocked or rate-limited the run (not bypassed), languages and regions covered, and the second-probe result.

## How it was done
Numbered steps with counts: discovery, checklist, rating, verification, adjudication, consistency, quote check, combinations. Give counts, not adjectives.

## Confidence
High, Medium, Low, each with one line and the reason. Use the wording rules in `references/report-rules.md`. Do not call anything high confidence when it rests on integration credit, young projects or a gap inside the band.

## Limits
- Reading, not testing: [state whether anything was installed or run].
- What "none" means: not found in the sources searched.
- Deferred candidates: [name every deferred row].
- Blocked sources and what they could have changed.
- Licence and legal ambiguity: flagged for counsel, not legal advice.
- Version drift: pinned versions and dates, and whether a newer release exists.
- Judgement calls that move scores, with the size of the move.

## Files
Relative paths only: checklist, config and preregistration, licence and maturity rule, results/latest files, ledger, matrix with quotes, adjudication rulings, security notes, archived results.

<!-- Quotes: paraphrase and link. Do not paste vendor text into the published report beyond a short quote (under 15 words) with its source. -->
