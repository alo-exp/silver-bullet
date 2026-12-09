---
title: "/sb:incident"
summary: "Respond to a live failure, then write the postmortem and file the fixes."
order: 56
group: "Workflows: operate and learn"
keywords: [incident, outage, postmortem, rollback, hotfix, corrective action]
---

`/sb:incident` is for failures that are affecting people now. It establishes severity and whether to roll back before the investigation goes deep, records containment and recovery, and ends with a postmortem whose corrective actions are filed as tracked work.

## When to use it

- An outage, degraded service or customer-facing regression.
- A rollback or hotfix decision under time pressure.
- A security incident that needs containment first.

For a bug in development, use [/sb:bugfix](silver-bugfix.md). To reconstruct a failure with no live impact, use [/sb:forensics](silver-forensics.md).

## What it runs

Catalog workflow `WF-SILVER-INCIDENT`: `AF-BLAST-RADIUS` → `AF-DEBUG` → `AF-SECURE` → `AF-VERIFY` → `AF-DOCUMENT`.

| Step | What it produces |
| --- | --- |
| `AF-BLAST-RADIUS` | Change blast-radius analysis and rollback/risk controls. |
| `AF-DEBUG` | Root-cause diagnosis and fix strategy for failing behavior. |
| `AF-SECURE` | Security and AI-safety review evidence. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |

Before any edit: `sb:blast-radius`, `sb:debug` and `sb:plan`. The record goes in `.planning/INCIDENT.md`, with the timeline, the root cause and every corrective action filed through `sb:add`. Recurring process gaps feed [/sb:retro](silver-retro.md).

## Example

```text
/sb:incident the API returns 503s since the v2.4.1 deploy
```
