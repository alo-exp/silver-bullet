# Modes

A mode fixes the effort, the independence of the reviews and the gates. Choose it at intake, record it in `run-config.json`, and show the `sr.py estimate` result to the user before the run starts. The user can change the mode at preregistration. After G0, a change of mode is an amendment.

| | Quick | Standard | Rigorous |
|---|---|---|---|
| Time | 20 to 60 minutes | 2 to 6 hours | 1 to 4 days |
| Grade | Screening grade | Reviewed | Independently verified and audited |
| Candidates | Up to about 8 shortlisted | Up to about 15 rated or screened | Every credible candidate, with a recorded disposition |
| Checklist | 15 to 40 items from the user's needs and two sources | 60 to 150 items from at least three products | 150 or more items from at least three products and a merge pass |
| Landscape | deep-research quick, or a short sequential search | deep-research standard | hyperresearch full run |
| Discovery | One or two angles, plus the missed-candidate probe if time allows | At least four angles | At least four angles, a second independent probe, regional sources |
| Rating | One screening pass per product | One rating pass per product, verification of finalists | Two raters and two verifiers per finalist, adjudication, consistency pass, calibration |
| Subagent runs per product | 1 | 3 to 5 | 6 to 8 |
| Licence and maturity | Facts noted, not gated | Gated (G3) | Gated (G3), maturity tier gate on the headline |
| Combinations | Not run | If the question needs them | If the question needs them, full G9 to G11 |
| Gates | G0, G1, G5, G7, G8 | G0 to G3, G5 to G8 (plus G9 to G11 if `combination.enabled`) | G0 to G11 (G9 to G11 if `combination.enabled`) |
| Report label | "Screening grade, not verified" on every score | "Reviewed" | "Verified" |

## Quick
- For a first look, a short list, or a decision that is cheap to reverse.
- Scores are screening grade. Say so beside every score and in the verdict line.
- No verifier. No combination search. No "beats" claim. Use words like "worth a closer look".
- Still required: preregistration (short), a ledger with dispositions, evidence and quotes on every positive cell, the quote check, and figures from `numbers.json`.
- Offer to continue as Standard from the same run folder. The ledger, checklist and pages carry over.

## Standard
- For a shortlist or vendor selection the user will act on.
- Adds: the licence and maturity gates, inventories, verification of the finalists, adjudication, the sensitivity band, weight sensitivity.
- Calibration is optional. Run it if two or more raters share a product.
- Screening may still be used for the long tail. Screened products are labelled and kept out of the headline and the combination pool.

## Rigorous
- For a decision that is costly to reverse, a published comparison, or a claim that one option beats another.
- Adds: two raters per product by id range, blind calibration (G4), two verifiers, adjudication, a consistency pass, an audit sample of confirmed cells, a second discovery probe, finalist due diligence, an adversarial review of the draft.
- About 6 to 8 subagent runs per product: inventory (1), rating (2), verification (2), adjudication and consistency (1 to 2 shared), plus add-on or plugin search where it applies.
- Lane C and lane D cannot run it. Refuse, and offer to emit the config and the rendered briefs to continue in lane A.

## Independence rules (all modes that verify)
- The verifier is a separate agent from the rater, and gets no rater reasoning before forming a view.
- Use the routing policy the host provides for model and effort choice. Do not name models in any file. If the host has no policy, use the default.
- Vary the evidence path: if the rater read docs, the verifier reads code, and the other way round.
- The adjudicator is a third agent and rules under one written rule set.
- The same adjudicator rules a feature group across all products, so one reading applies to all.
- In a single-context lane, passes are sequential. They are not independent. Say so in the report.

## Gates by mode
- `mode_gates` in `run-config.json` lists the gates of each mode (defaults in the table above). A change is an amendment.
- G9 to G11 do not come from `mode_gates`. They apply only when `combination.enabled` is true and the mode is not quick. Standard and Rigorous runs without combinations skip them.
- `sr.py gate all` runs every gate that applies, writes each status (`pass`, `fail`, `n/a`) to `manifest.json`, and exits 1 on any failure. Details: `references/stages/15-final-gate.md`.
- A gate that does not apply is listed as "not applicable in this mode" in the report, not hidden.

## Estimates
`sr.py estimate` multiplies items, products and passes, and adds subagent runs. Show it as a range. Ask for approval before spending more than the Quick envelope. If the estimate is far above the user's time, offer a lower mode or a smaller checklist, and record the choice.
