---
title: "/sb:bugfix"
summary: "Diagnosis first: find the cause, pin it with a test, then fix and ship."
order: 43
group: "Workflows: build"
keywords: [bug, fix, debug, regression, crash, failing test]
---

`/sb:bugfix` is for anything that used to work and no longer does. It starts with diagnosis rather than code: the failure is triaged, a cause is found and proved, the fix is planned, and a failing regression test pins the bug before any fix code is written.

## When to use it

- Bugs, crashes, errors and regressions.
- A test that was green and is now red.
- A plan or session that failed partway through, when the cause is visible.

A bug report takes precedence over [/sb:feature](silver-feature.md) and [/sb:ui](silver-ui.md). When the cause is unknown and has to be reconstructed from logs and artifacts, use [/sb:forensics](silver-forensics.md).

## What it runs

Catalog workflow `WF-SILVER-BUGFIX`: `AF-DEBUG` → `AF-QUALITY-GATE` → `AF-ORIENT` → `AF-PLAN` → `AF-EXECUTE` → `WF-POST-EXEC-GATES`.

| Step | What it produces |
| --- | --- |
| `AF-DEBUG` | Root-cause diagnosis and fix strategy for failing behavior. |
| `AF-QUALITY-GATE` | Quality dimension gate results and required repairs. |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `WF-POST-EXEC-GATES` | The shared checks after the code: UI quality where it applies, the [review triad](silver-review-triad.md), verification, security, validation, the pre-ship quality gate and [ship readiness](silver-ship-readiness.md). |

`sb:debug` and `sb:plan` come before the first source edit, with the quality-gates and context passes run ahead of the plan so the planning floor is met. After execution the bug fix goes through the same checks as a feature.

## Example

```text
/sb:bugfix the login form returns a 500 when the password field is empty
```

Diagnosis forms and tests a hypothesis about the cause. The fix is then planned, a failing regression test is written, and the fix makes it pass before the review and delivery checks run.
