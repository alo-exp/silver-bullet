---
title: "/sb:deep-research-multi-ai"
summary: "Deep research with evidence gathered by several models in parallel."
order: 38
group: "Workflows: plan"
keywords: [multi ai, multi model, research, triangulate, parallel]
---

`/sb:deep-research-multi-ai` is the opt-in, multi-model variant of [/sb:deep-research](silver-deep-research.md). Your agent still drives each research phase once; retrieval, cross-checking and critique that can run independently are sent to several models through [/sb:multi-ai-task](silver-multi-ai-task.md), and the results are reconciled into one synthesis.

## When to use it

Use the ordinary deep research by default. Choose this one when independent evidence from several models is worth the extra cost and the reconciliation work.

## What it runs

Catalog workflow `WF-SILVER-DEEP-RESEARCH-MULTI-AI`: `AF-CLARIFY` → `AF-DECIDE` → `AF-MULTI-AI-TASK` → `AF-DOCUMENT` → `AF-VALIDATE`.

| Step | What it produces |
| --- | --- |
| `AF-CLARIFY` | Resolved scope, assumptions, boundaries, and next route. |
| `AF-DECIDE` | Decision record with rationale, tradeoffs, and risks. |
| `AF-MULTI-AI-TASK` | Parallel multi-model task dispatch with manifests, ledger, and result index. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |
