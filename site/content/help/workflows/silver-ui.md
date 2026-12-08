---
title: "/sb:ui"
summary: "The feature chain for screens and components, with a design contract and a UI review."
order: 42
group: "Workflows: build"
keywords: [ui, frontend, component, screen, design contract, accessibility]
---

`/sb:ui` runs the feature chain for interface work. A design contract (`UI-SPEC.md`) is written before the code, and a UI review checks the result for layout fidelity, accessibility and responsive behaviour before the usual review and delivery checks.

## When to use it

- New or changed screens, pages, layouts and components.
- Design-system, animation and responsive work.
- Any change to what users see.

## What it runs

Catalog workflow `WF-SILVER-UI`: `AF-BOOTSTRAP` (optional) → `AF-ORIENT` (optional) → `AF-CLARIFY` (optional) → `AF-DECIDE` (optional) → `AF-SPECIFY` (optional) → `AF-QUALITY-GATE` → `AF-PLAN` → `AF-DESIGN-CONTRACT` → `AF-EXECUTE` → `WF-POST-EXEC-GATES`.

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

Before execution: `sb:quality-gates`, `sb:context`, `sb:plan`, `sb:ui-contract` and `sb:validate`. When the project has no `SPEC.md` yet, `sb:clarify --spec` and `sb:spec` come first. After execution, `sb:ui-review` runs before the review triad and the ship checks.

## Example

```text
/sb:ui add responsive sidebar navigation to the dashboard
```

The contract fixes the component's API and layout rules, the agent builds against it, and the UI review checks the result at each breakpoint before review and tests.
