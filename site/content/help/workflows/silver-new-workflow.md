---
title: "/sb:new-workflow"
summary: "Create, convert or audit a workflow in the catalog."
order: 40
group: "Workflows: plan"
keywords: [new workflow, workflow authoring, catalog, atomic flow, audit]
---

`/sb:new-workflow` authors workflows and atomic flows. It has three modes:

- **Create** builds a new workflow from reusable atomic flows.
- **Convert** turns an existing process into a catalog workflow.
- **Audit** checks an existing workflow for compliance, read-only.

Create and Convert hand each atomic flow to its own worker, with planning and review before anything is written. Audit runs inline and changes nothing.

## What it runs

Catalog workflow `WF-SILVER-NEW-WORKFLOW`: `AF-CLARIFY` → `AF-ORIENT` → `AF-DECIDE` → `AF-PLAN` → `AF-REVIEW-TRIAGE` → `AF-EXECUTE` → `AF-VERIFY` → `AF-VALIDATE` → `AF-DOCUMENT`.

| Step | What it produces |
| --- | --- |
| `AF-CLARIFY` | Resolved scope, assumptions, boundaries, and next route. |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-DECIDE` | Decision record with rationale, tradeoffs, and risks. |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-REVIEW-TRIAGE` | Triaged findings, applied fixes, and dismissed-risk rationale. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |

The full runbook is [Authoring a workflow](../../docs/new-workflow.md).
