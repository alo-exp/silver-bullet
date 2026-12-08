---
title: "/sb:compare"
summary: "Compare two or more named solutions with a weighted matrix and a report."
order: 37
group: "Workflows: plan"
keywords: [compare, comparison, vendors, matrix, evaluate, alternatives]
---

`/sb:compare` evaluates two or more solutions that you name. It runs the deep-research engine in its comparison mode: a short interview about what you need, evidence for each solution, a weighted matrix and a `report.html` under `research/` that opens without a server.

## When to use it

- You already know the candidates, such as three tools, platforms or frameworks.
- You want an evidence-backed matrix rather than a market survey.

It needs at least two solutions and asks before going past twelve. For a survey of the whole market, use [/sb:deep-research](silver-deep-research.md).

## Where it fits

This command is the atomic flow `AF-DECIDE`, whose work product is: decision record with rationale, tradeoffs, and risks.

It is a step in `WF-SILVER-DEEP-RESEARCH`, `WF-SILVER-DEEP-RESEARCH-MULTI-AI`, `WF-SILVER-FEATURE`, `WF-SILVER-NEW-WORKFLOW`, `WF-SILVER-RETRO`, `WF-SILVER-UI`.

## Example

```text
/sb:compare Backstage Port Cortex
```
