# Prompt templates

Fill in the bracketed parts. Delete a bracketed line marked *optional* when it doesn't apply. Write prompts to `<run>/prompts/` and send each one with its own `ask` call.

**`[Editor notes]` slot.** Every Mode 1 prompt has one. Use it for facts you verified that the model must not get wrong, settled points and owner decisions, one per line, for example: `Editor notes (verified by the coordinating editor): - Source X, p. 12, says 4.1%, not 4.7%. - Owner decision: scope is EU only.` Delete the slot when there is nothing to say. Never put reviewer text you have not verified there.

## Review headers (Mode 2)

Copy one header into `<run>/header.md` and keep it unchanged for the whole review, so that every reviewer answers the same question. If there are no fixed policies, write `- None beyond the objective.` `build_prompt.sh` appends the artifact (or the code scope) and the decision ledger.

Each send also gets a short per-round preamble, `<run>/prompts/round-K.md`, which `build_prompt.sh header.md draft-vNN.md ledger.md prompts/send-K.txt --preamble prompts/round-K.md` puts first:

```
REVIEW REQUEST (cycle [C], round [R]; reviewer: [MODEL LABEL]; version [V])
Treat yourself as a NEW, independent reviewer. Review the CURRENT version from scratch; do not defer to earlier reviews.
Changes since the last review: [one line per change, or "first review"]
[optional, for a model that has returned a partial or intro-only answer before (Kimi has): Give the complete review in a single answer.]
[optional, code review only, when the user declined a push: Commit [SHA] lacks these local fixes: [one line each]. Do not report them as open.]
```

The unique first line makes each answer easy to find and audit, and is what you compare a captured answer against when resuming. Number rounds by send order, continuously across cycles. In Panel mode the cycle is 1 and rounds run 1–N in send order.

`verdicts.mjs` reads the **last non-empty line outside code fences** as the verdict, and flags INCONSISTENT when that line says NO FURTHER FEEDBACK while a Critical, High or Medium heading lists anything other than "None". Keep both instructions in the headers.

### Artifact review (document, deck, methodology, spec, plan, design)

```
You are one of several independent AI reviewers of [ARTIFACT NAME], reviewing as [ROLE, e.g. a senior partner reviewing for a C-level buyer]. Review the artifact strictly against its objective: [ONE-SENTENCE OBJECTIVE]. Use web search where it helps to check facts, and cite sources for factual claims with their URLs. Use only the artifact and the facts stated in this prompt: do not assume the organisation's location, jurisdiction, industry or other context that the artifact does not state. [optional, if files are attached: The artifact under review is "[FILE NAME vN]"; the sources are [FILE NAMES]. Verify every number and claim against the sources — do not assume.]

Review for: accuracy of every number and claim, logic, completeness, consistency, overclaims, legal or reputational risk, terminology and wording.

Constraints (owner decisions). You may argue against them, but label such points "Owner decision challenge":
- [FIXED POLICY 1]
- Recommendations must be implementable with [AVAILABLE DATA / RESOURCES].

Respond in exactly this structure:

## 1. Findings by severity
Group under **Critical**, **High**, **Medium**, **Low**. For each finding give: the location (section, slide or page), the exact current text, the problem, the evidence (source and page), and a concrete rewrite or change. Under any severity with no findings, write "None".

## 2. Design recommendations
Concrete, implementable recommendations, prioritised.

## 3. Optional enhancements
Up to three changes that would most increase persuasiveness or clarity. These are optional and are not findings.

## 4. Questions for the owner
Only questions whose answer would change your recommendations. If there are none, write "None".

## 5. Verdict
End with exactly one line, as the last line of your answer: `VERDICT: NO FURTHER FEEDBACK` (no remaining material findings) or `VERDICT: HAS FEEDBACK`.

The decision ledger below lists settled decisions and findings that earlier reviewers raised and that were adopted or rejected. Do not re-raise any of them unless you have new evidence; if you do, say what is new.
```

### Code review (through Perplexity's GitHub connector)

Start the prompt with `@GitHub` so Perplexity routes it through the user's GitHub connector, and name the exact repository, commit and paths. The commit is the one you pushed to the review branch with the user's approval. The `=== ARTIFACT UNDER REVIEW ===` section then holds the scope (what changed, where, and what the code must do), not the code itself. Paste small excerpts only when line-level context matters.

```
@GitHub Review the code in repository [OWNER/REPO] at commit [PUSHED SHA] (branch [REVIEW BRANCH]), focusing on [PATHS / PR #N diff]. Read the files through the GitHub connector. Do not guess at code you have not opened, and list the files you read. Use only the repository and the facts stated in this prompt.

You are one of several independent AI reviewers. Judge the code against this objective: [WHAT THE CODE MUST DO]. Constraints: [FIXED DECISIONS, e.g. the public API must not change; no new dependencies].

Respond in exactly this structure:

## 1. Findings by severity
Group under **Critical**, **High**, **Medium**, **Low**. For each finding give: the file and line, the defect, a concrete failure scenario (inputs → wrong result), and the fix. Under any severity with no findings, write "None".

## 2. Design recommendations
Structural improvements, tests that should exist, and simplifications, prioritised.

## 3. Questions for the owner
Only questions whose answer would change your findings. If there are none, write "None".

## 4. Verdict
End with exactly one line, as the last line of your answer: `VERDICT: NO FURTHER FEEDBACK` or `VERDICT: HAS FEEDBACK`.

Do not repeat a point that the decision ledger lists as already fixed or rejected unless you have a new argument.
```

### Decision ledger (`<run>/ledger.md`)

Appended in order, kept terse, and re-sent every round. When you decline a recurring suggestion for a stable reason, add it to **Settled decisions**. Unconfirmed or provisional owner decisions never go there.

```
## Panel
<exact model labels, Thinking, Search; runs that deviated or failed>
## Settled decisions (do not re-raise without new evidence)
- S1. <point> — <decision and reason>
## Owner decisions (date)
- O1. ...
## Editor decisions (owner may override)
- E1. ...
## vNN — rK <model> — adopted / rejected / polish
- <finding> [severity] → adopted: <change> | rejected: <reason + evidence> | polish queue
```

### Panel summary (`<run>/summary-vV.md`)

- **Verdict table:** each model's verdict, finding counts by severity, and whether the run was valid (meta checks).
- **Consolidated findings,** deduplicated across models and ordered by your severity. For each: which models raised it, the location, the issue, your verification status (verified, rejected with evidence, or needs an owner decision) and the recommended change.
- **Disagreements** between models, and how the evidence settles them.
- **Owner questions,** merged.
- **Rejected claims** with reasons; **optional enhancements** kept apart from findings.

## Research prompts (Mode 1, one thread)

Turn numbers match the turn plan in `state.md`. Every prompt after the first **pastes** what the model must work on, taken from the saved turn files, and tells the model to rely on that rather than on earlier turns of the thread. Assemble a prompt from a head file (the template's text down to its `[Editor notes]`) and the saved files, under the `=== … ===` separators the template shows, for example (run in `<run>`):

```bash
{ cat prompts/t03-head.md
  printf '\n=== ORIGINAL TASK ===\n'; cat prompts/task.md
  printf '\n=== CURRENT ARTIFACT (turn T02, %s) ===\n' "[MODEL LABEL]"; cat raw/turn-02-[model].md
} > prompts/t03.txt
```

Assembling a prompt is not a send; the `ask` that sends it still runs alone in its own Bash call. If a prompt would exceed 40,000 characters, attach the pasted material as a versioned file instead and name it in the prompt.

**Opening (T01, the first model, never Grok):**
```
RESEARCH (turn T01; model: [MODEL LABEL]). Task: [USER'S TASK, VERBATIM]. Deliverable: [FORM]. Cite sources for every researched factual claim with their URLs, separate evidence from assumptions, and flag uncertainties and conflicts between sources. If a cited edition, guideline or figure has been superseded, say so and cite its successor. Use only the facts stated in this task: do not assume the organisation's location, audience or industry beyond what is stated. [optional: Material: attached files [NAMES].] Finish by stating whether any material additions remain.
[Editor notes]
```

**Focused follow-up (same model):**
```
FOLLOW-UP (turn [Tnn]; model: [MODEL LABEL]). [Specific gap, unsupported claim or ambiguity, and what would resolve it.] Finish by confirming whether any further material additions remain.
[Editor notes]
```

**Cross-model review (T02 onward, one per later model, Grok last):**
```
CROSS-MODEL REVIEW (turn [Tnn]; model: [MODEL LABEL]). Below are the original task and the current [ARTIFACT] from turn [Tkk]. Rely on them, not on earlier turns of this thread. Research independently, validate the claims and citations, identify errors, omissions and missing perspectives, and explain any material disagreement with evidence rather than simply agreeing. Return the COMPLETE revised [ARTIFACT]: keep valid content and citations, integrate supported improvements, and mark unresolved issues. Finish by stating whether any material additions remain.
[Editor notes]

=== ORIGINAL TASK ===
[TASK, VERBATIM]
=== CURRENT [ARTIFACT] (turn [Tkk], [MODEL LABEL]) ===
[PASTED FROM raw/turn-kk-<model>.md]
```

**Unified answer (Grok, a separate send after its cross-model review):**
```
UNIFIED ANSWER (turn [Tnn]; model: [MODEL LABEL]). Below are the original task and the current [ARTIFACT] from turn [Tkk], after every model's cross-model review. Rely on them, not on earlier turns of this thread. Write the comprehensive unified answer, exhaustive within scope: incorporate the validated contributions, reconcile conflicts with evidence, keep the necessary caveats and citations, and give the full [ARTIFACT]. Finish by stating whether any material additions remain.
[Editor notes, including any disagreements still open]

=== ORIGINAL TASK ===
[TASK, VERBATIM]
=== CURRENT [ARTIFACT] (turn [Tkk], [MODEL LABEL]) ===
[PASTED FROM raw/turn-kk-<model>.md]
```

**Final review (each model in order, Grok last; every one reviews the same unified answer):**
```
FINAL REVIEW (turn [Tnn]; model: [MODEL LABEL]). Review the UNIFIED ANSWER from turn [TU], pasted below, for material gaps, factual or citation errors, and useful enhancements. Rely on it, not on earlier turns of this thread. Research independently and cite sources with their URLs. Do NOT return the full answer or [ARTIFACT]. Return only a change list, one entry per change, numbered R[nn]-1, R[nn]-2, … where [nn] is this turn's number. For each change give: the location, the current text, the problem, the evidence (source URL), and the exact replacement or addition. If you have no material changes, write "None". End with exactly one line: `CLOSURE: NO CHANGES` or `CLOSURE: CHANGES PROPOSED`.
[Editor notes]

=== UNIFIED ANSWER (turn [TU], [MODEL LABEL]) ===
[PASTED FROM raw/turn-UU-<model>.md]
```

**Final synthesis (Grok, a separate and mandatory send):**

Collect the change IDs from the saved change lists, for example with `grep -Eho 'R[0-9]{2}-[0-9]+' raw/turn-08-*.md raw/turn-09-*.md … | sort -u`, and check the result against the lists.

```
FINAL SYNTHESIS (turn [Tnn]; model: [MODEL LABEL]). Below are the UNIFIED ANSWER from turn [TU] and every final-review change list (turns [Ta]–[Tb]), [pasted verbatim | attached as the files NAMES | digested by the editor, keeping every change ID and its proposed text]. Rely on this material, not on earlier turns of this thread. The change IDs to decide are: [R08-1, R08-2, R09-1, …].

Start your answer with this table, with one row for every change ID above, in that order:
| ID | Decision (adopted / modified / rejected) | Reason and evidence |

Then return the final answer and the complete [ARTIFACT] with citations, integrating every adopted and modified change. Label any unresolved uncertainty. End with exactly one line: `CLOSURE: FINAL`.
[Editor notes: your verification of the changes, e.g. "R09-2: the cited page says X, so this change is wrong."]

=== UNIFIED ANSWER (turn [TU], [MODEL LABEL]) ===
[PASTED FROM raw/turn-UU-<model>.md]
=== FINAL REVIEW (turn [Ta], [MODEL LABEL]) ===
[PASTED FROM raw/turn-aa-<model>.md]
[… one section per final review, in turn order]
```

**Synthesis, second attempt (only once, when rows were missing or the model could not see the material):** send the same prompt with this line in front:
```
FINAL SYNTHESIS, SECOND ATTEMPT (turn [Tnn]a). Your previous answer [had no row for: IDS | said it could not see the earlier turns or attachments]. Everything you need is below; give a row for every change ID.
```
