---
title: "/sb:test"
summary: "Test work on its own: write, repair, audit, speed up or challenge a suite."
order: 46
group: "Workflows: build"
keywords: [test, tests, coverage, flaky, mutation, e2e]
---

`/sb:test` is for test engineering that is the work itself: adding tests, finding end-to-end routes, repairing broken tests, auditing a suite, speeding it up, or challenging it with mutations. It complements the verification step in other workflows; it does not replace it.

## When to use it

- Coverage gaps, or a module with no tests.
- A missing regression test after an incident.
- Flaky tests and weak fixtures.
- A suite you want to check actually catches mistakes.

## What it runs

Catalog workflow `WF-SILVER-TEST`: `AF-PLAN` → `AF-EXECUTE` → `AF-VERIFY`.

| Step | What it produces |
| --- | --- |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |

Before the edit: `sb:plan` and `sb:validate`. As in every workflow, the planning floor (`sb:quality-gates`, `sb:context` and `sb:plan`) must also be recorded before the first source edit, as [When a gate blocks](../gates.md) explains. The record goes in `.planning/TEST-ENGINEERING.md`. It passes only when every chosen mode has direct evidence and, where tests come first, each new test failed for the intended reason before it passed.

## Example

```text
/sb:test add integration tests for the payment webhook retry path
```
