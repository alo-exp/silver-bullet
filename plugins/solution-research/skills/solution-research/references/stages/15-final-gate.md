# Stage 15: Final gate

## Purpose
Prove that the run is complete, consistent and fresh before it goes to the user. Optionally, run an adversarial review of the report.

## Inputs
The whole run folder.

## Steps
1. Run `sr.py gate all --run <dir>`. It runs every gate that applies (see "How the gates decide" below): by default Quick G0, G1, G5, G7, G8; Standard G0 to G3 and G5 to G8; Rigorous G0 to G11. It prints one line per failure and exits 1 on any. Fix every failure at its source. Do not edit around a gate.
2. Run `sr.py status --run <dir>`. It shows the stage reached and open gates.
3. Re-run `sr.py ledger gate --run <dir>`. Candidates added or changed since stage 04 must have dispositions. Deferred rows must be in the report Limits.
4. Version drift check. For each rated product, look for a release newer than the pin. Record it in Limits. If the change touches checklist areas, say whether the verdict may change, and offer an update run.
5. Read `security-notes.md`. Summarise any logged attempts in the report in one line.
6. Optional adversarial review (Standard and Rigorous; needs the user's authorization for the third-party tool): use the perplexity skill's review loop on `report.md`. Give it the report, the checklist and the rules. Verify every finding against primary sources before applying it. Decline findings that conflict with the preregistration, and log why. After edits, re-run `figures-check` and `stale`.
7. Check the headline sentence against `combos.json` by hand (G9 to G11 read `combos.json`, not the report): it comes from the gated pool, uses the `beats`, `trails` or `tie` verdict computed there, and says "tie" unless the diff exceeds the threshold.
8. Re-read the report as the reader. Is the verdict first? Is every deferred row named? Are limits honest?
9. Deliver: the report path, the verdict in two lines, confidence, and the three most important limits. Offer: an update run, a deeper mode, or an export of the config and briefs. In lane C or D, offer the run folder as a download.
10. Ask follow-up questions through the question tool (or numbered questions in lanes B, C and D).

## Commands
- `python3 <skill-dir>/scripts/sr.py gate all --run <dir>`
- `python3 <skill-dir>/scripts/sr.py status --run <dir>`
- `python3 <skill-dir>/scripts/sr.py ledger gate --run <dir>`
- `python3 <skill-dir>/scripts/sr.py figures-check <report.md> --run <dir>`
- `python3 <skill-dir>/scripts/sr.py stale --run <dir>`

## How the gates decide
`sr.py gate <stage|all>` records every gate's status (`pass`, `fail` or `n/a`) and the time in `manifest.json`. `sr.py status` reads them back; a gate not yet run shows as `open`. The stage advances only when all of its gates pass.

Which gates apply:
- `mode_gates` in `run-config.json` lists the gates per mode. It decides G0 to G8. A gate that is not listed for the mode, or whose subject is absent (no licence records because `licence.enabled` is false, no calibration items), prints `n/a` with the reason. Report it as not applicable. Do not hide it.
- G9, G10 and G11 are decided by `combination.enabled`, not by `mode_gates`: they apply only when `combination.enabled` is true and the mode is not quick.

What each gate checks:
- **G0** `manifest.json` exists, has an approver, and both hashes still match the files.
- **G1** every ledger row has an allowed disposition: an exclusion has a known code and evidence, a merge points at an existing row, and a deferred row is named in the report Limits when a report exists.
- **G2** checklist ids, groups and weights, and the source mapping.
- **G3** each rated product has a licence record: class, a quote of at most the word limit, a pinned tag or commit (not `main` or `latest`), a sub-licence scan, and a class admitted for the use case. A Fail is never rated.
- **G4** calibration (Rigorous). Each rater's calibration items are compared with the reference product's ratings. When the share of disagreeing cells exceeds `calibration.max_disagreement_share`, every disagreeing item needs a consistency ruling queued or done, or the gate fails and names the items.
- **G5** every assess and verify file validates and every id is rated once per product. A `none` needs a note of what was searched. In Rigorous mode every rated product must also have been verified.
- **G6** `resolve` runs clean on the current inputs and `cells.json` is fresh. G6 warnings, listed in `results/latest/warnings.json` (adjudication over a confirmed cell, ignored adjudications, kept entitlement flags), do not fail the gate. They are printed as notes with their counts by kind, and you must read each one.
- **G7** every positive cell has a quote result of `ok`, `ok-loose` or `saved-text` in `results/latest/quotes.json`, and that file matches the current cells. Any other result, or a cell never checked, fails. `saved-text` is the offline match against the saved page text.
- **G8** no stale or orphan results file, and every decimal figure in `report.md` is in `numbers.json` or inside a nocheck comment.
- **G9 to G11** check the invariants stored in `results/latest/combos.json`, not the prose of the report. G9: a member's marginal contribution is either above `tie_tolerance` or reported as 0.0 on a combination flagged as a tie (a value between 0 and the tolerance fails, as does 0.0 without the tie flag). G10: every member of a gated headline is at or above `maturity.gate_tier`. G11: each headline verdict (`beats`, `trails`, `tie`) matches its diff and its threshold, which may not be below `beat_margin`. The report must repeat the verdict that `compile` computed in `combos.json` (`vs_best_single_gated`). A report that says "beats" where `combos.json` says "tie" is wrong, even though the gate cannot read the prose: step 7 checks it by hand.

## Outputs
A passing `gate all`, an updated `manifest.json`, the final `report.md`.

## Gate
All gates for the mode pass. The ledger gate has been re-run after the last change.

## Mode and lane differences
- Quick: G0, G1, G5, G7, G8. State that the result is screening grade.
- Standard: add G2, G3, G6. G9 to G11 only if `combination.enabled` is true.
- Rigorous: all gates (G9 to G11 only if `combination.enabled` is true), the audit result, and the adversarial review if authorized.
- Lanes C and D: the gates for Standard or Quick run in the sandbox. Say which could not run.

## Lessons this stage guards against
- **Found but not carried forward.** The final ledger gate catches candidates that fell out of the work late.
- **Stale files.** A last `stale` check after any edit.
- **Version drift.** The pin is dated. Say how old.
- **Correlated errors.** The adversarial review and the audit sample are the last line.
- **Legal ambiguity.** Flagged, not resolved.
- **Rate limits.** Blocked sources are named with their effect.
- **Incremental update.** Archive results before an update run. Then re-run from the amended stage.
- **Quote reuse.** Last scan of the report for pasted vendor text.
