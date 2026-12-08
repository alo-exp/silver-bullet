---
title: "/sb:spec"
summary: "Spec compiler: turns the newest brief into the spec and requirements."
order: 34
group: "Workflows: plan"
keywords: [spec, specification, requirements, acceptance criteria, compiler]
---

`/sb:spec` is the spec compiler. It compiles the newest clarify brief, plus any ingested draft, into the canonical spec and requirements, then reviews them before planning reads them. Execution then has accepted criteria to trace back to.

## When to use it

- Scope that is ambiguous or spans several user stories.
- Work that needs acceptance criteria before planning.
- A new version of an existing `.planning/SPEC.md`.

It does not interview you and does not write code. The interview lives in [/sb:clarify](silver-clarify.md) with `--spec`.

## Where it fits

This command is the atomic flow `AF-SPECIFY`, whose work product is: specification, requirements, and ingestion evidence.

It is a step in `WF-SILVER-CONTENT`, `WF-SILVER-FEATURE`, `WF-SILVER-UI`.

The spec carries acceptance criteria, what is out of scope, the assumptions and the sources it was built from.
