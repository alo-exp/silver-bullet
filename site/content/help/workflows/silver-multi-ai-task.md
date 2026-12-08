---
title: "/sb:multi-ai-task"
summary: "Send one bounded task to several models, within a budget, and reconcile the results."
order: 39
group: "Workflows: plan"
keywords: [multi ai, multi model, parallel, dispatch, budget]
---

`/sb:multi-ai-task` dispatches a bounded piece of work to several model backends. Your agent remains the only workflow driver: each worker receives a neutral work item, returns a result in a checked format, and the results are reconciled the same way every time.

## When to use it

Only when independent perspectives clearly improve the result. Ordinary tasks stay on the smallest safe single-agent workflow.

## What it runs

Catalog workflow `WF-SILVER-MULTI-AI-TASK`: `AF-MULTI-AI-TASK`.

| Step | What it produces |
| --- | --- |
| `AF-MULTI-AI-TASK` | Parallel multi-model task dispatch with manifests, ledger, and result index. |

It confirms that you opted in, resolves which backends are allowed on your host, applies your budget, concurrency and timeout limits, and records a dispatch ledger, the work items and a result index as evidence.
