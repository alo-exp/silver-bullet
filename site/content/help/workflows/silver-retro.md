---
title: "/sb:retro"
summary: "Turn delivery history into process changes that are tracked."
order: 58
group: "Workflows: operate and learn"
keywords: [retro, retrospective, lessons, process improvement, postmortem]
---

`/sb:retro` reviews a stretch of delivery, such as a release range, a date range, a cluster of incidents or a milestone, using git history, CI, releases, reviews and the planning artifacts. Observed facts are kept apart from inferred causes.

## When to use it

- After a release or a milestone.
- After a cluster of incidents has been fixed.
- When the same blocker keeps coming back.

## What it runs

Catalog workflow `WF-SILVER-RETRO`: `AF-ORIENT` → `AF-DOCUMENT` → `AF-DECIDE`.

| Step | What it produces |
| --- | --- |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |
| `AF-DECIDE` | Decision record with rationale, tradeoffs, and risks. |

The report goes in `.planning/RETRO.md`. It passes only when every recommendation has a tracked work item, an accepted reason for no action, or an owner outside the project.

## Example

```text
/sb:retro review v2.3.0 to v2.4.1, focusing on review turnaround and incidents
```
