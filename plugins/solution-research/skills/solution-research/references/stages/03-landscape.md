# Stage 03: Landscape

## Purpose
Learn how the category is divided, who leads, what the terms are, what stacks people run, and what buyers trade off. The landscape seeds discovery queries and the checklist. It is a map, not evidence.

## Inputs
`preregistration.md`, `intake.md`.

## Steps
1. Write the landscape query: category name, use case, deployment, date. Use category words only. Do not include the user's name, company, client or internal project.
2. Run the tool for the mode and lane (see `composition.md`):
   - Quick: the deep-research skill at quick depth, or a short sequential search.
   - Standard: the deep-research skill at standard depth.
   - Rigorous: a full hyperresearch run, with its report copied across.
   - Lane C, D: web search and fetch, done in sequence.
3. Write `landscape/summary.md` with these sections:
   - taxonomy: the sub-types of the category and the boundaries;
   - leaders and challengers, with one line each;
   - adjacent categories that overlap (their products are candidates for combinations);
   - vocabulary: the terms vendors use, the terms users use, and the synonyms;
   - named stacks and common pairings that people run;
   - buyer trade-offs and known pitfalls;
   - sources list with URLs.
4. Write `landscape/sources.md` with every URL the summary relies on.
5. Review the summary for leader bias. Did it describe the category in the leader's words? If so, add the challengers' words.
6. Check that it contains no scores and no ratings. If it does, remove them. They are not evidence.

## Commands
None required. `python3 <skill-dir>/scripts/sr.py status --run <dir>` shows progress.

## Outputs
`landscape/summary.md`, `landscape/sources.md`. In Rigorous mode, `landscape/dd-<slug>.md` files appear later for finalists.

## Gate
The summary has the sections above and a sources list. It has no scores. Nothing else gates this stage.

## Mode and lane differences
- Quick: half a page is enough.
- Standard: a page or two.
- Rigorous: the hyperresearch report, plus a short note of what it found and what it could not reach.
- Lanes B: `$hyperresearch` if installed. Lanes C and D: no hyperresearch.

## Lessons this stage guards against
- **Leader-shaped vocabulary.** A landscape written in the leader's terms makes discovery queries and the checklist leader-shaped. Add the terms used by users and challengers.
- **Landscape as evidence.** A summary is a lead. Following it to the primary page is stage 07 and stage 08's work.
- **Stale summary files.** Date the summary. If a later stage contradicts it, correct it or mark it superseded. A stale file that disagrees with the ledger confuses later readers.
- **Missing adjacent categories.** Combination answers often come from the next category over. Name those categories here so discovery searches them.
- **Privacy.** Do not leak the user's context into outside queries.
