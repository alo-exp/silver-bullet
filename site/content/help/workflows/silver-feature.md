---
title: "/sb:feature"
summary: "The full feature chain, from scope and spec to a reviewed, tested pull request."
order: 41
group: "Workflows: build"
keywords: [feature, build, implement, enhance, new capability]
---

`/sb:feature` is the full chain for new features and real enhancements. It orients in the code, settles the scope and the spec, runs a quality gate and a plan, and only then lets the agent write code. After the code, it goes through review, verification, tests, security and the delivery checks.

## When to use it

- Adding, building or extending a capability that touches business logic.
- Work that needs acceptance criteria before anyone writes code.

If the work is mostly a screen or a component, [/sb:ui](silver-ui.md) is the more specific choice. If something is broken, use [/sb:bugfix](silver-bugfix.md).

## What it runs

Catalog workflow `WF-SILVER-FEATURE`: `AF-BOOTSTRAP` (optional) → `AF-ORIENT` (optional) → `AF-CLARIFY` (optional) → `AF-DECIDE` (optional) → `AF-SPECIFY` (optional) → `AF-QUALITY-GATE` → `AF-PLAN` → `AF-DESIGN-CONTRACT` (optional) → `AF-EXECUTE` → `WF-POST-EXEC-GATES`.

| Step | What it produces |
| --- | --- |
| `AF-BOOTSTRAP` | Initialized or migrated Silver Bullet project surface. |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-CLARIFY` | Resolved scope, assumptions, boundaries, and next route. |
| `AF-DECIDE` | Decision record with rationale, tradeoffs, and risks. |
| `AF-SPECIFY` | Specification, requirements, and ingestion evidence. |
| `AF-QUALITY-GATE` | Quality dimension gate results and required repairs. |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-DESIGN-CONTRACT` | UI/design contract or documented non-UI rationale. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `WF-POST-EXEC-GATES` | The shared checks after the code: UI quality where it applies, the [review triad](silver-review-triad.md), verification, security, validation, the pre-ship quality gate and [ship readiness](silver-ship-readiness.md). |

Before the first source edit the hooks require the quality gate, the context pass, the plan and validation (`sb:quality-gates`, `sb:context`, `sb:plan`, `sb:validate`). Pull requests and releases wait for the checks after the code, described on [Gates](../gates.md).

## Example

```text
/sb:feature add a dark mode toggle to the settings panel
```

A clear, single-phase request skips the longer clarification. It moves through orientation, quality gates, plan and execution, with tests first where they apply, and then through review, verification and ship.
