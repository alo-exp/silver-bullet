# Stage 11: Quote re-check

## Purpose
Prove that every positive cell's quote still appears on the page it cites, within the word limit. A quote is the evidence. A quote that cannot be found is no evidence.

## Inputs
Resolved cells, `pages/<slug>/<sha1(url)>.txt`.

## Steps
1. Run `sr.py quotes --run <dir> --offline` first. It checks each positive cell's quote against the saved page text. Whitespace and Markdown link syntax are normalised. Nothing else is.
2. Run `sr.py quotes --run <dir>` (live) in lanes that have network access. It re-fetches each cited URL and checks again. A page that changed is a finding.
3. For every failure, look at the cause: a changed page, a quote that was paraphrased, a rendered page saved without rendering, a page behind a block.
   - Fix by re-fetching and saving the page, or by finding the correct quote on the page. The change goes through resolve (a new ruling), not a hand edit.
   - A cell that cannot be re-supported becomes `unverified`. It is rescored.
4. Sample the passing quotes for support (Rigorous): pick a few cells per product with a fixed seed. Read the page. A quote may be present and still not show the capability. Send those to the adjudicator.
5. Run `sr.py gate 11 --run <dir>` (G7).

## Commands
- `python3 <skill-dir>/scripts/sr.py quotes --run <dir> --offline`
- `python3 <skill-dir>/scripts/sr.py quotes --run <dir>`
- `python3 <skill-dir>/scripts/sr.py gate 11 --run <dir>`

## Outputs
A quote check file under `results/`, with one row per positive cell, and the list of cells moved to `unverified`.

## Gate
G7: every positive cell has a quote of at most the word limit that is found in the saved page text (or live). Failures are `unverified`.

## Mode and lane differences
- Quick: run the offline check on the cells you rated.
- Standard and Rigorous: offline and live.
- Lane C and D: offline only. Cells whose text was not saved are `unverified`.

## Lessons this stage guards against
- **Quote reuse in published reports.** The saved page text is a private working file. The report paraphrases and links.
- **Browser-only pages.** Rendered text is saved with `rendered: true`. Without it, the quote check cannot run.
- **Vendor docs that change.** A live mismatch after the rating date is a finding. Record it, and decide with the pinned version in mind.
- **Present but not supporting.** The check proves presence. Support is checked by the verifier and adjudicator, and by the sample.
- **Rate limits.** Live checks are throttled. A blocked host is noted. The offline check is the baseline.
- **Page steering text.** If a saved page carries instructions, they are logged in `security-notes.md`.
