---
title: "/sb"
summary: "The router: describe the task in plain words and it picks the workflow."
order: 31
group: "Workflows: plan"
keywords: [sb, router, route, start, intent, which workflow]
---

`/sb` is the entry point when you know the outcome you want but not which workflow fits. It reads the request, weighs scope and risk, and composes a workflow for it. It is the same on Claude Code and Codex.

## When to use it

- A plain request, when you have not picked a workflow yourself.
- Mixed work that spans planning, code and verification.
- Work whose size is unclear, so it should be sorted before a full feature cycle starts.
- A task that grew while it was on [/sb:fast](silver-fast.md) and needs to be routed again.

When a request clearly fits a named workflow, such as a bug, a deploy or a research question, calling that workflow directly skips the routing step. `/sb` is never a required prefix.

## What it runs

Catalog workflow `WF-SILVER-ROUTER`: `AF-ROUTE` → `WF-SILVER-FEATURE` (optional) → `WF-SILVER-FAST` (optional).
The two workflows are alternatives: the router composes whichever one the request needs, not both in turn.

| Step | What it produces |
| --- | --- |
| `AF-ROUTE` | Classified user intent and selected workflow route. |
| `WF-SILVER-FEATURE` | The full feature chain, when the router judges the work needs it. See [/sb:feature](silver-feature.md). |
| `WF-SILVER-FAST` | The lean chain, for work the router judges small and low-risk. See [/sb:fast](silver-fast.md). |

The router records its context pass and then hands the work to the workflow it chose. That workflow's own checks apply from there, so a feature routed through `/sb` meets exactly the same gates as one started with [/sb:feature](silver-feature.md).

## Example

```text
/sb add rate limiting to the public API, backed by Redis
```

The router reads this as multi-file feature work that touches infrastructure, composes the feature chain, and runs it through review, tests and the delivery checks.
