---
title: "Planning maintenance"
summary: "Change phases, threads and the backlog without starting implementation work."
order: 60
group: "Workflows: operate and learn"
keywords: [phase, roadmap, backlog, thread, migration, planning]
---

Planning maintenance keeps `.planning/` accurate between delivery cycles: adding, inserting, removing or reordering phases, filing deferred work, managing threads and migrating planning artifacts. `/sb` routes these requests here, and the commands below run the individual steps.

| Command | What it does |
| --- | --- |
| `/sb:phase` | Adds, inserts, removes or reorders phases in the roadmap |
| `/sb:add` | Files deferred or discovered work to your issue tracker or local backlog |
| `/sb:remove` | Removes a tracked work item by its ID: closes the issue as not planned, or marks the local entry removed |
| `/sb:thread` | Keeps a topic or decision chain across sessions |
| `/sb:migrate` | Moves an older project to the current Silver Bullet conventions |
| `/sb:undo` | Safely reverts the commits of a phase or plan, after checking what depends on them |
| `/sb:rem` | Records a knowledge or learnings insight in this month's notes |
| `/sb:scan` | Scans past sessions for deferred work, open questions and learnings, and files the ones you approve |

The roadmap and other managed planning files are changed only through these commands; a direct edit is blocked by the planning-file guard.

## What it runs

Catalog workflow `WF-PROCESS-MAINTENANCE`: `AF-PHASE-MANAGE` → `AF-DOCUMENT` → `AF-VALIDATE`.

| Step | What it produces |
| --- | --- |
| `AF-PHASE-MANAGE` | Phase, backlog, thread, or state transition record. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |

## Example

```text
/sb:phase --insert 4 "Observability dashboard"
```
