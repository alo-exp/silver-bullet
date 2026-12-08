---
title: "/sb:clarify"
summary: "Turn a vague idea into a brief you can decide on."
order: 32
group: "Workflows: plan"
keywords: [clarify, idea, scope, brief, options, interview]
---

`/sb:clarify` frames a request, lays out the options and converges on a recommendation, so the next step is clear. It writes a timestamped brief under `.planning/`.

## When to use it

- "I want to build..." or "I have an idea..." when the scope is still open.
- Choosing between approaches before any planning.
- A requirements document whose decisions are scattered or unclear.

With `--spec` (or `--next spec`, recorded as `next=spec`), it runs the full spec interview instead and still writes only the brief. It never writes `SPEC.md` or `REQUIREMENTS.md`; [/sb:spec](silver-spec.md) compiles those from the brief.

## Where it fits

This command is the atomic flow `AF-CLARIFY`, whose work product is: resolved scope, assumptions, boundaries, and next route.

It is a step in `WF-SILVER-CONTENT`, `WF-SILVER-DEEP-RESEARCH`, `WF-SILVER-DEEP-RESEARCH-MULTI-AI`, `WF-SILVER-FEATURE`, `WF-SILVER-NEW-WORKFLOW`, `WF-SILVER-UI`.

## Example

```text
/sb:clarify I want a todo feature but I'm not sure what the scope should be
```
