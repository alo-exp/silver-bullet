---
title: "/sb:refactor"
summary: "Change the structure without changing behaviour, and prove nothing regressed."
order: 45
group: "Workflows: build"
keywords: [refactor, restructure, rename, extract, cleanup, behaviour preserving]
---

`/sb:refactor` is for moving, splitting, renaming, simplifying or untangling code while its external behaviour stays the same. It takes a baseline with the existing tests first and proves afterwards that the behaviour held.

## When to use it

- Extracting a module or reorganising packages.
- Rename sweeps and dead-code removal.
- Moving to a new pattern, with tests that prove parity.

If the change adds features or alters an API or anything users see, it is not a refactor: use [/sb:feature](silver-feature.md).

## What it runs

Catalog workflow `WF-SILVER-REFACTOR`: `AF-PLAN` → `AF-EXECUTE` → `AF-VERIFY` → `WF-POST-EXEC-GATES`.

| Step | What it produces |
| --- | --- |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `WF-POST-EXEC-GATES` | The shared checks after the code: UI quality where it applies, the [review triad](silver-review-triad.md), verification, security, validation, the pre-ship quality gate and [ship readiness](silver-ship-readiness.md). |

Before the edit: `sb:plan` and `sb:validate`. As in every workflow, the planning floor (`sb:quality-gates`, `sb:context` and `sb:plan`) must also be recorded before the first source edit, as [When a gate blocks](../gates.md) explains. The record goes in `.planning/REFACTOR.md`, with the goal, the non-goals and the baseline. It passes only when the behaviour evidence is fresh and the diff matches the stated goal without unrelated churn.

## Example

```text
/sb:refactor extract the billing module into packages/billing with no API changes
```
