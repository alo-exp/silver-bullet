---
title: "/sb:canary"
summary: "Watch a release after it goes out, and record what the live system shows."
order: 52
group: "Workflows: ship"
keywords: [canary, runtime watch, post deploy, monitoring, rollback, smoke test]
---

`/sb:canary` is the check after a deploy. A green deploy command is not proof that users are safe, so it watches the released system and records the evidence: HTTP checks, browser checks for console errors and broken flows, logs and metrics where they are available, and rollback readiness.

## When to use it

- After a production deploy or a release.
- After a risky runtime change, such as a configuration or feature-flag change.

## What it runs

Catalog workflow `WF-SILVER-CANARY`: `AF-BLAST-RADIUS` → `AF-VERIFY` → `AF-SHIP`.

| Step | What it produces |
| --- | --- |
| `AF-BLAST-RADIUS` | Change blast-radius analysis and rollback/risk controls. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-SHIP` | Branch, PR, CI, deploy, or ship-readiness outcome. |

The record goes in `.planning/CANARY.md`, ending in PASS, PASS_WITH_WARNINGS or BLOCK. Repeated failures, 5xx responses, broken core flows or a missing rollback path are a BLOCK, and a confirmed production failure is handed to [/sb:incident](silver-incident.md).

## Example

```text
/sb:canary watch checkout for 30 minutes after the v3.2 deploy
```
