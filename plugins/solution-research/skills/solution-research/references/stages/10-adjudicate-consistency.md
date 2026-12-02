# Stage 10: Adjudicate, consistency pass and resolve

## Purpose
Settle every disputed cell under one written rule set, apply one reading across all products, and merge all rulings into final cell levels by one tool.

## Inputs
`assess/`, `verify/`, `adjudicate/rules.md`, `adjudicate/<batch>.in.json`, calibration disagreements.

## Steps
1. Build the adjudication batches: the verifier's changed and uncertain cells, the flagged cells from stage 09, and the audit sample. Group by feature group so one adjudicator rules a group across all products. Write each batch to `adjudicate/<batch>.in.json`.
2. Render the brief: `sr.py brief adjudicate --run <dir> --slug <batch>`. One subagent per batch. The adjudicator is a third agent. Validate each output: `sr.py validate <dir>/adjudicate/<batch>.out.json`.
3. Consistency pass. Collect cells where one reading must apply to every product: calibration disagreements with the reference product, parenthetical-list items, add-on flags, items rated by different agents on the same question. Write `adjudicate/consistency.in.json`. Render and run `sr.py brief consistency --run <dir> --slug <group>`. Validate the output.
4. Resolve. Run `sr.py resolve --run <dir>`. Precedence is original, then verifier changed, then adjudication, then consistency. Every ruling is applied. It errors on an unknown product or cell, and on conflicting rulings for one cell. It applies an adjudication over a verifier-confirmed cell and writes a warning to `warnings.json`.
5. Read `warnings.json`. Check that each warning is expected. The score step must read from the resolved cells only. No hand-merged files. If a score input ignores a ruling, fix the cause. Do not edit the number.
6. If rules had to change to settle a cell, amend (stage 02), and re-rule every affected product.
7. Run `sr.py gate 10 --run <dir>` (G6).

## Commands
- `python3 <skill-dir>/scripts/sr.py brief adjudicate --run <dir> --slug <batch>`
- `python3 <skill-dir>/scripts/sr.py brief consistency --run <dir> --slug <group>`
- `python3 <skill-dir>/scripts/sr.py validate <file>`
- `python3 <skill-dir>/scripts/sr.py resolve --run <dir>`
- `python3 <skill-dir>/scripts/sr.py gate 10 --run <dir>`

## Outputs
`adjudicate/*.out.json`, `adjudicate/consistency-*.out.json`, the resolved cells, `warnings.json`.

## Gate
G6: every ruling is applied; no unknown product or cell; no conflicting rulings; every warning is understood. The resolved cells are the only input to scoring.

## Mode and lane differences
- Quick: no adjudication.
- Standard: adjudicate changed and uncertain cells. A short consistency pass if calibration was run.
- Rigorous: full adjudication, the audit sample, and the consistency pass.
- Lane C and D: the same steps, done in sequence, with the not-independent caveat.

## Lessons this stage guards against
- **Compile ignoring adjudications.** A past run found that its scoring step ignored rulings on cells the verifier had confirmed, so those cells kept their higher level. `sr.py resolve` applies a ruling over a confirmed cell and warns. The score step reads only the resolved cells.
- **One reading across products.** An adjudicator that rules per product drifts. Rule per feature group across products, under one rule set.
- **Rules changing mid-run.** Amend, log, and re-rule everything affected.
- **Correlated errors.** The audit sample re-checks confirmed cells. If it changes more than a few, widen it.
- **Legal ambiguity.** Rule on the admitted reading. Flag for counsel. Show the other reading as a variant.
- **Entitlement gates.** The code path rule decides. The adjudicator reads the gate.
- **Malformed output.** Validation rejects it. Re-run the batch.
- **Calibration findings.** Disagreement with the reference product's old ratings may mean the old ratings were wrong. Re-decide them under the same rule as everyone else.
