# Stage 01: Intake

## Purpose
Turn the request into a question that can be answered, with the scope, use case and mode fixed. Ask only what the user alone can answer.

## Inputs
The user's request, any product they name, and the capability probe from Step 0.

## Steps
1. Read the request. Pull out: the category, the reference product (if "alternatives to X"), the decision it feeds, the use case, any constraints, any candidates the user already knows.
2. Classify the question type:
   - landscape or shortlist ("what options exist");
   - alternatives to a named product;
   - combination replacement ("can these tools together replace X");
   - build versus buy, or open source versus hosted.
3. Ask through the question tool, in at most two rounds of at most four questions. Put the recommended default first in each. Do not ask what a search can find.
   - Round 1: the decision this informs; the use case (own business, client services, resale or hosted offering); deployment and edition (self-hosted, hosted, free tier only); the mode (Quick, Standard, Rigorous) with the time each takes.
   - Round 2: the five to ten needs that matter most (these become must items); constraints (region, data residency, compliance, languages, existing stack, budget); candidates to include or exclude; the audience and format of the result.
4. No question tool (lanes B, C, D) or a non-interactive run: ask numbered questions in one message and stop, or use the template defaults. Record every default as an assumption, with the date, in the preregistration section 10.
5. Write the answers into a short intake note in the run folder (`intake.md`): question, type, use case, deployment, constraints, mode, lane, assumptions.
6. If the user changes the question later, treat it as an amendment (stage 02).

## Commands
None yet. The run folder is created in stage 02.

## Outputs
`intake.md` (or the same content held for stage 02).

## Gate
The question, use case, mode and lane are each stated, by the user or as a recorded assumption. Nothing else gates this stage.

## Mode and lane differences
- Quick: one round of questions is enough. Default the rest.
- Standard and Rigorous: both rounds. Rigorous also confirms the time budget.
- Lanes B, C and D: numbered questions, then stop.

## Lessons this stage guards against
- **Use case changes the answer.** A licence that is fine for a company's own use fails for resale or a hosted offering. Ask early.
- **Edition confusion.** "Open source" and "free" mean different editions at different vendors. Ask which edition and hosting the user means.
- **Reference product ambiguity.** "Alternatives to X" can mean the cheaper, the self-hosted, the simpler or the more complete. Ask what the user dislikes about X.
- **Silent scope drift.** Unrecorded answers get forgotten after a long run. Write them down.
- **Combination questions need a primary.** If the user asks whether tools can replace X, ask which of X's jobs must stay in one system.
