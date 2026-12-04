# Stage 02: Preregistration

## Purpose
Freeze every rule that could be bent after seeing results: levels, weights, wording, availability, licence admission, edition rule, maturity gate, combination rules, margins, mode. A frozen rule cannot be tuned to favour a candidate.

## Inputs
`intake.md`, the templates in `assets/`.

## Steps
1. Create the run folder, for example `research/<date>-<topic>/`. Create these subfolders as the stages need them: `landscape/`, `discovery/raw/`, `checklist/sources/`, `licence/`, `maturity/`, `inventory/`, `assess/`, `verify/`, `adjudicate/`, `pages/`, `results/latest/`, `results/archive/`.
2. Copy `assets/run-config.template.json` to `run-config.json`. Fill the question, category, use case, mode, lane and snapshot date. Set levels, weights, the primary predicate, families, engine-local items, margins, maturity thresholds, gate tier, licence admission for the use case, edition rule, and calibration items. Leave combination settings off unless the question needs them.
3. Copy `assets/preregistration.template.md` to `preregistration.md` and fill every section. Copy `assets/adjudication-rules.template.md` to `adjudicate/rules.md` and `assets/licence-and-maturity.template.md` to `licence-and-maturity.md`. Add run-specific rulings now, not later.
4. Decide weight rules: what makes an item must, should or nice. State the weight sensitivity schemes to report (must-only, uniform).
5. State the decision rules: what counts as beats, ties and loses, and what the margin is.
6. List the variants to report beside the main reading (for example paid or vendor-labelled parts as none). Each variant is `{name, products?, set_level, where}` in `variants` of `run-config.json`: `where` picks cells by `field` and one of `equals`, `not_equals`, `in`, `not_in` (one condition or a list), `set_level` is the level they take (default `none`), `products` limits it to named products. `sr.py compile` reports each as `variant.<name>.<slug>.total` and `.delta` in `numbers.json`.
7. Entitlement-gated modules. Ask the user to pre-register `licence.entitlement_gated` in `run-config.json`. The rule is the code path: admitted code that ships ungated and runs in the default install counts, and code behind an entitlement, licence-key or paywall check does not (`references/rubric.md`). Explain the two settings and record the choice and its reason in the preregistration:
   - `"none"` (default): a cell whose evidence is flagged `entitlement_gated` becomes none, always. This is the strict reading.
   - `"keep"`: the flag does not lower the level, because a ruling has read the gate and found it switched on in the free default install. `sr.py resolve` writes an `entitlement-gated-kept` warning for every such cell, and G6 prints them as notes. Report the stricter reading as a variant.
   It cannot be changed silently after G0: a change is an amendment.
8. Run `sr.py estimate --run <dir>`. Show the user the items, products, passes, subagent runs and time. Ask for approval through the question tool (or record the assumption).
9. Approve and freeze. Run `sr.py init --run <dir> --approved-by "<name>"` once the user has approved, using the name they gave. When nobody can approve interactively (lane B without a question tool, a scheduled or non-interactive run), run `sr.py init --run <dir> --assumed` instead: it records "assumed: no interactive approval possible" as the approver, and the report says so. `init` validates the config against the schema and writes `manifest.json` with the sha256 of the config and the preregistration. Run without either flag it still writes the manifest, but G0 fails until it is approved.
   - `init` is refused when `manifest.json` already has an approver. After that, every change goes through `sr.py amend`. Do not delete `manifest.json` to get round it.

## Commands
- `python3 <skill-dir>/scripts/sr.py estimate --run <dir>`
- `python3 <skill-dir>/scripts/sr.py init --run <dir> --approved-by "<name>"`
- Non-interactive run: `python3 <skill-dir>/scripts/sr.py init --run <dir> --assumed`
- Later, a change: `python3 <skill-dir>/scripts/sr.py amend --run <dir> --reason "..." --approved-by "..."`

## Outputs
`run-config.json`, `preregistration.md`, `adjudicate/rules.md`, `licence-and-maturity.md`, `manifest.json`.

## Gate
G0: `manifest.json` exists, has an approver (`--approved-by`, or the recorded `--assumed` marker), and the hashes of `run-config.json` and `preregistration.md` still match the files. An edit after `init` fails G0 until it is logged with `sr.py amend`.

## Amendments
- After G0 any change to a rule, weight, level, threshold, edition rule or scope goes through `sr.py amend` (a second `init` is refused). It appends to `amendments.jsonl`, re-hashes, and lists the ledger rows that need re-triage.
- Re-triage those rows. Re-rate only the cells that depend on the change. Say in the report that the rule changed, and when.
- Facts discovered later (connector evidence, a product's version pin) are not rule changes. Log them anyway if they sit in the config.

## Mode and lane differences
- Quick: a short preregistration. Sections 4, 6 and 8 can be a few lines each.
- Rigorous: full sections, plus the audit sample rate and the second-probe plan.
- Lane C and D: the config and the preregistration are files in the sandbox. Offer them for download at the end.

## Lessons this stage guards against
- **Rules tuned after results.** The licence admission rule and the maturity gate were fixed before any new rating in the past run, and the report said so. That is why the verdict could be trusted.
- **Weight sensitivity.** Weights are assigned, not measured. Pre-register the alternative schemes so they are reported even when they hurt.
- **Edition confusion.** The edition rule says which edition is rated and how paid parts count.
- **Entitlement-gated modules in the open tree.** The user chooses `licence.entitlement_gated` before rating, so the reading is not picked to suit a result.
- **Combination claims.** Pre-register the beat margin, tie tolerance and primary predicate. Setting them after seeing combinations lets a result be made.
- **Cost surprises.** The estimate is approved before spending.
