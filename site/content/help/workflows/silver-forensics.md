---
title: "/sb:forensics"
summary: "Reconstruct what went wrong in a session that failed, stalled or was abandoned."
order: 56
group: "Workflows: operate and learn"
keywords: [forensics, post mortem, investigation, stalled session, root cause]
---

`/sb:forensics` is for failures whose cause is unknown and has to be pieced together from evidence: a session that finished but left things broken, one that timed out or was abandoned, a verification step that failed for no clear reason, or a stall.

If the error is live and the cause is visible, use `/sb:debug` or [/sb:bugfix](silver-bugfix.md) instead. If people are affected now, use [/sb:incident](silver-incident.md).

## What it runs

Catalog workflow `WF-SILVER-FORENSICS`: `AF-DEBUG` → `AF-DOCUMENT` → `AF-VALIDATE`.

| Step | What it produces |
| --- | --- |
| `AF-DEBUG` | Root-cause diagnosis and fix strategy for failing behavior. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |

It classifies the failure, follows the matching investigation path through the session logs and `.planning/` artifacts, and writes a report under `docs/sb:forensics/` with the path taken and the next step.

## Example

```text
/sb:forensics the last session timed out during phase 3 and verification never ran
```
