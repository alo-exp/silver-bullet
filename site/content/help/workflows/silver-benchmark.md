---
title: "/sb:benchmark"
summary: "Compare agents, models, prompts or approaches on the same task, fairly."
order: 59
group: "Workflows: operate and learn"
keywords: [benchmark, evaluate, models, agents, prompts, comparison]
---

`/sb:benchmark` runs a repeatable evaluation. It fixes the task and the scoring before any candidate runs, runs each candidate under the same constraints, and records cost, latency, correctness and the quality of the evidence.

## When to use it

- Choosing between models, agents or providers for a kind of task.
- Comparing prompt variants or implementation approaches.

## What it runs

Catalog workflow `WF-SILVER-BENCHMARK`: `AF-ORIENT` → `AF-EXECUTE` → `AF-VERIFY` → `AF-DOCUMENT`.

| Step | What it produces |
| --- | --- |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |

The report goes in `.planning/BENCHMARK.md`. A result counts only when the fixture, the rubric, the raw evidence and the reasoning are enough for another session to repeat the comparison.

## Example

```text
/sb:benchmark compare two prompt variants for the changelog writer on last month's pull requests
```
