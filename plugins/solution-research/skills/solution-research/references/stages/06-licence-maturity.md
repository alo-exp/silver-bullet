# Stage 06: Licence and maturity gates

## Purpose
Decide which products' code and terms are admitted for the user's use case, and tier each product by maturity. Licence decides what may count. Maturity is reported beside scores and gates the headline.

## Inputs
The ledger, `licence-and-maturity.md`, `run-config.json` (`licence`, `maturity`), the inventories (stage 07 can run first for products that need the repository tree).

## Steps
1. For each product with public code, read the licence at the pinned tag or commit. Quote the grant and every restriction (verbatim, at most 30 words each). Scan for sub-licences: `ee/`, `enterprise/`, `.ee.`, headers, manifests, licence-key checks. Note any binary or image licence that differs.
2. Class each product: O, P, I or Fail. Check admission against the use case in `run-config.json`.
3. A Fail product is never rated. Record it with `excluded:licence-not-admitted` and the quote. A product whose class is not admitted for this use case but admitted for another is `excluded` with a note, so the user can re-run for another use case.
4. Closed or hosted products: licence classes do not apply. Record the edition and the terms that matter (a usage cap the user could reach, a term that bars the use case). Set `licence.enabled` to false in the config at preregistration when no product has public code, and say so.
5. Legal ambiguity: when the licence text and the vendor's label disagree, or a rider may or may not be enforceable, record both readings, rate on the admitted reading, and flag for counsel. This is research. It is not legal advice.
6. Collect maturity facts on the snapshot date for every product that will be rated (the inventory brief writes `maturity/<slug>.facts.json`).
7. Run `sr.py maturity <facts.json>` for each. It prints the tier (Established, Maintained, Early, Dormant) and the test results (M1 to M5) with reasons.
8. Where facts fit no tier cleanly, or a no-release project would fail on the letter, record the other reading and the reason. Use the lower tier in the main table and show the alternative.
9. Add-on modules (plugins, community packs) get their own tier and licence check.

## Commands
- `python3 <skill-dir>/scripts/sr.py licence <slug> --run <dir>`
- `python3 <skill-dir>/scripts/sr.py maturity <facts.json> --run <dir>`

## Outputs
`licence/<slug>.json` (class, quotes, pinned ref, sub-licence scan flag, ambiguity note), `maturity/<slug>.json` (tier and tests).

## Gate
G3: every product that goes to rating has a valid licence record with class O, P or I admitted for the use case, a quote, a pinned ref and the sub-licence scan flag. A Fail is never rated.

## Mode and lane differences
- Quick: note the licence and the age and release date. Do not gate. Say so.
- Standard and Rigorous: full gate.
- Lane C and D: facts come from public pages. The host API may be unreachable. Record which facts were read from pages and which are missing.

## Lessons this stage guards against
- **Immature projects.** A project weeks old or with no releases may score well on docs. The tier is shown beside the score, and the headline uses the gated pool only.
- **Legal ambiguity.** A vendor label and a licence text can disagree. Show both readings, flag for counsel.
- **Entitlement-gated and paid modules.** Paid features can sit in the open tree. Class the licence of each directory and read the gate. A feature under an enterprise licence is none even if it runs without a key. (Worked example from a past run: a product's free install switched on every zero-price module at first start with no payment or key, so those modules counted on the code path. Its paid and platform parts did not.)
- **Edition confusion.** Pin the edition. Use the licence record of that edition.
- **Judgement tiers.** A project with no releases but daily commits fails the letter of the tests. Show both tiers and say which one the headline used.
- **Rated before the rule.** The licence rule is frozen at preregistration. Do not admit a licence class after seeing a product's score.
