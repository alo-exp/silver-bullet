---
title: "/sb:fast"
summary: "The fast path for small, bounded changes, sized before it starts."
order: 44
group: "Workflows: build"
keywords: [fast, small change, typo, quick fix, config, trivial]
---

`/sb:fast` keeps small work small. It sorts each request into one of three tiers before anything is edited, so a typo does not get a feature cycle and a real change does not slip through as a typo.

## How it sizes the work

| Tier | Looks like | What runs |
| --- | --- | --- |
| Trivial | Up to three files, no logic and no application code | A direct edit with verification |
| Medium | Four to ten files, a logic change in up to three files, or a dependency update | Quality gate, context, plan, validation, execution and verification |
| Complex | More than ten files, cross-cutting work, a schema change or a new capability | Handed on to [/sb:feature](silver-feature.md) |

A logic change in source code is never trivial, whatever its size.

## What it runs

Catalog workflow `WF-SILVER-FAST`: `AF-FAST-PATH` → `AF-QUALITY-GATE` → `AF-ORIENT` → `AF-PLAN` → `AF-VALIDATE` → `AF-EXECUTE` → `AF-VERIFY`.

| Step | What it produces |
| --- | --- |
| `AF-FAST-PATH` | Minimal safe workflow route for narrow low-risk work. |
| `AF-QUALITY-GATE` | Quality dimension gate results and required repairs. |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |

## Example

```text
/sb:fast fix the typo in the README install section
```

This is trivial: one file and no logic. The edit is made, verified and committed.
