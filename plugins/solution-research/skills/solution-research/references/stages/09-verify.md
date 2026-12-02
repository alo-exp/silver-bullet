# Stage 09: Verify

## Purpose
A second, independent reviewer confirms or overturns every rating from primary sources. The verifier assumes the rating is wrong until checked, and searches hardest on the none cells.

## Inputs
`assess/<slug>-*.json`, the checklist, the inventory, the licence record, the rules.

## Steps
1. Split the ids into the same ranges as rating. Render the brief: `sr.py brief verify --run <dir> --slug <product> --range <range>`. One subagent per product and range. The verifier is a different agent from the rater. Use the host's routing policy for model and effort. Do not name models.
2. Tell the verifier to use a different evidence path (code if the rater read docs, docs and release notes if the rater read code) and its own search terms.
3. Validate each output: `sr.py validate <dir>/verify/<slug>-<range>.json`.
4. Count verdicts. Confirmed, changed, uncertain. Queue every changed and every uncertain cell for adjudication (stage 10).
5. Flag cells for review even if confirmed, when the risk of a shared error is high:
   - positives resting on one docs page for a public-code product;
   - natives on items with parenthetical lists;
   - cells where the rater's note says "docs only", "ambiguous gate" or "blocked";
   - the calibration items;
   - an audit sample of confirmed cells (Rigorous): choose with a fixed seed, record the seed, and send them to the adjudicator as ordinary cells.
6. Check the dispute rate. In past runs it was low (about 2 percent) for open-source products and higher (about 14 percent) for hosted suites. A rate near zero for a product with thin docs is suspect.
7. Do not edit rating files. The verifier's output stands alone.

## Commands
- `python3 <skill-dir>/scripts/sr.py brief verify --run <dir> --slug <product> --range <range>`
- `python3 <skill-dir>/scripts/sr.py validate <file>`

## Outputs
`verify/<slug>-<range>.json`, and `adjudicate/<batch>.in.json` listing the cells to rule on.

## Gate
Every rated id has a verdict. No file is missing, malformed or partial. (G5 covers the rating. G6 is closed in stage 10.)

## Mode and lane differences
- Quick: no verification. The report says so.
- Standard: verify finalists only. Screened products stay labelled.
- Rigorous: two verifiers per product, by range, plus the audit sample.
- Lane C and D: a sequential, deliberate second pass. State that it is not independent.

## Lessons this stage guards against
- **Correlated rater and verifier errors.** Two reviews of one source agree and are both wrong. A different evidence path, a different agent and an audit sample reduce this. Say which cells share a source.
- **Docs-richness asymmetry.** Search the code for thinly documented products before confirming a none.
- **Vendor docs that overclaim.** Confirm positives against code.
- **Quote present but not showing the capability.** Quote presence does not equal support. The verifier reads the page.
- **Malformed subagent output.** A file that does not parse, drops ids or repeats ids is rejected by `sr.py validate`. Re-run that range. Do not patch by hand.
- **Rate limits.** Mark blocked cells `uncertain` with the block noted. They go to adjudication or stay `unverified`.
- **Page steering text.** Logged and ignored.
