---
title: "/sb:deep-research"
summary: "Research with sources for technology choices, spikes and comparisons."
order: 36
group: "Workflows: plan"
keywords: [research, deep research, compare, spike, decision, architecture]
---

`/sb:deep-research` answers the questions that come before a plan: which technology, which approach, which vendor. It clarifies the decision, runs evidence-based research with citations and claim checks, writes the result under `research/`, and hands off to the workflow that will build it.

## When to use it

- "How should we...", "which technology...", "should we use X or Y".
- Spikes and architecture decisions.
- Any task where you need information before you can plan.

Research comes first: when a request matches both research and building, the research runs and then hands off.

## What it runs

Catalog workflow `WF-SILVER-DEEP-RESEARCH`: `AF-CLARIFY` → `AF-DECIDE` → `AF-DOCUMENT` → `AF-VALIDATE`.

| Step | What it produces |
| --- | --- |
| `AF-CLARIFY` | Resolved scope, assumptions, boundaries, and next route. |
| `AF-DECIDE` | Decision record with rationale, tradeoffs, and risks. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |

Before the research: `sb:clarify`. After it: `sb:ensure-docs` and `sb:validate`. For a market survey with a shortlist, it produces a weighted matrix and a `report.html` you can open straight from disk. To compare options you have already named, use [/sb:compare](silver-compare.md).

## Example

```text
/sb:deep-research what internal developer portal should we adopt for our service catalog?
```
