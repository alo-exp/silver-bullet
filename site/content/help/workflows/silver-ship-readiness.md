---
title: "Ship readiness"
summary: "The last checks that prove a branch is ready for a pull request or a deploy."
order: 54
group: "Workflows: shared steps"
keywords: [ship, pull request, completion audit, branch finish, readiness]
---

Ship readiness is the shared end of every delivery workflow. After the pre-ship quality gate passes, it finishes the branch, audits that every claimed outcome is supported by evidence, and only then ships.

The steps can be run on their own as `/sb:branch-finish`, `/sb:completion-audit` and `/sb:ship`. If the audit finds a gap, the work is fixed and audited again before shipping.

## What it runs

Catalog workflow `WF-SHIP-READINESS`: `AF-BRANCH-FINISH` → `AF-COMPLETION-AUDIT` → `AF-SHIP`.

| Step | What it produces |
| --- | --- |
| `AF-BRANCH-FINISH` | Branch hygiene, commit readiness, and traceability evidence. |
| `AF-COMPLETION-AUDIT` | Completion audit proving claimed outcomes are supported. |
| `AF-SHIP` | Branch, PR, CI, deploy, or ship-readiness outcome. |

The hooks enforce the same thing from the outside: a pull request, deploy or release is blocked until the delivery evidence is recorded. See [Gates](../gates.md).
