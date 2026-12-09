---
title: "Review-fix ladder"
summary: "Review and fix the same work again and again, with stronger models each round, until it comes back clean."
order: 54
group: "Workflows: shared steps"
keywords: [review fix ladder, rfl, review, fix, ladder, rungs, haiku, sonnet, opus, clean review, pre-ship]
---

The review-fix ladder is the strictest review Silver Bullet runs. It reviews the files you choose with a series of reviewer subagents, each one a stronger model or a higher effort than the last. After every review your agent fixes what the reviewer found, and the ladder moves up only when the work comes back clean twice in a row.

Use it when a review has to be thorough rather than quick:

- before you ship something launch-critical, such as a spec, a release plan or a public page;
- on a bounded set of files or planning artifacts that you want to be confident in;
- for an alignment check of the whole repository, once you have confirmed that the whole repository is the scope.

It runs in Claude Code only. On Codex it stops with a message that the ladder is not yet verified there, and nothing is started.

## How to start it

The ladder is not in the slash-command menu. Ask for it by name and say what to review:

```text
/sb run the review-fix ladder on docs/specs/
Run the review-fix ladder on site/content/help/install.md
```

If you do not name any files, the agent asks whether you mean the whole repository or specific files and folders. It never assumes the whole repository.

## What happens

1. **Scope and charter.** The agent locks the scope to the paths you named and writes a review charter: the goal, the key tasks and the checks that count as evidence.
2. **Your approval.** Before the first review it shows the key tasks as a short list and asks you to type `RFL APPROVE <run-id>`. Nothing is reviewed until you do, and it asks again if the scope or the tasks change.
3. **One rung at a time.** A read-only reviewer subagent reviews the scope and reports every remaining problem, from blockers to nits. The reviewer never edits anything.
4. **Triage and fix.** Your agent fixes every finding that is not wrong, including the small ones. It rejects a finding only when it can show the finding is mistaken, never because it seems minor.
5. **Verify.** A separate check confirms that the fixes landed and introduced nothing new.
6. **Report.** After every rung you get a table of findings by severity, what was accepted or rejected and why, and what was fixed.
7. **Climb.** A rung is done after two clean reviews in a row with no changes in between. Then the next, stronger rung starts.

At the end you get a summary of every rung: the findings each reviewer reported and accepted, the checks that passed, and any risk that remains.

## The rungs

The default ladder has six rungs, from the lightest model to the strongest:

| Rung | Model | Effort |
| --- | --- | --- |
| 1 | Haiku | xhigh |
| 2 | Sonnet | high |
| 3 | Sonnet | xhigh |
| 4 | Opus | low |
| 5 | Opus | medium |
| 6 | Opus | high |

You can change the ladder with a `rungs:` line in your own message, for example `rungs: +opus:xhigh -haiku:xhigh` to add one rung and drop another, or `rungs: sonnet:high opus:high` to replace the list. A project can add rungs for every run with `"review_fix_ladder": {"rungs": "+opus:xhigh"}` in `.silver-bullet.json`, but only you can remove one.

## Why the agent cannot shortcut it

The ladder is enforced by a hook, not left to the agent's discipline. Each reviewer is launched under a ticket that fixes its model, effort and brief; the hook captures the reviewer's verdict straight from the tool result, so the agent cannot write or soften it; and the agent cannot edit the files under review while a reviewer is working. Stopping is blocked while a rung is unfinished. Run records are kept in `.planning/rfl-<id>/`.

## Pausing and ending a run

- **Usage limits.** A reviewer shares your account, so if you hit a usage limit the run pauses. When the limit resets, ask the agent to resume the run; a new session also reminds you that it is waiting.
- **A rung that fails to run.** A reviewer that cannot start or times out is retried, skipped after two failed attempts, and tried once more at the end. A skip never counts as a clean review.
- **Ending early.** Only you can end an unfinished ladder: type `RFL ABORT <run-id>` on a line of its own.

## Where it fits

This command is the atomic flow `AF-REVIEW-TRIAGE`, whose work product is: triaged findings, applied fixes, and dismissed-risk rationale.

It is a step in `WF-POST-EXEC-GATES`, `WF-REVIEW-TRIAD`, `WF-SILVER-NEW-WORKFLOW`, `WF-SILVER-RELEASE`.

The ladder is the strictest way to run that triage step of the [review triad](silver-review-triad.md): instead of one review and one round of fixes, it repeats review, fix and verify on every rung. A release or a new workflow can run it in place of a single review round.
