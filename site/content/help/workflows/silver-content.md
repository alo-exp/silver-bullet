---
title: "/sb:content"
summary: "Public docs, site copy and help pages, with sourced claims."
order: 47
group: "Workflows: build"
keywords: [content, docs, documentation, copy, help center, seo]
---

`/sb:content` is for written deliverables: public documentation, site and marketing copy, help pages, articles, search metadata and content migrations.

## When to use it

- Help pages, API references and developer guides.
- README, changelog and release-note writing.
- Site copy and product messaging.
- Docs that have fallen behind the code.

## What it runs

Catalog workflow `WF-SILVER-CONTENT`: `AF-CLARIFY` → `AF-SPECIFY` → `AF-EXECUTE` → `AF-VERIFY` → `AF-DOCUMENT`.

| Step | What it produces |
| --- | --- |
| `AF-CLARIFY` | Resolved scope, assumptions, boundaries, and next route. |
| `AF-SPECIFY` | Specification, requirements, and ingestion evidence. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-DOCUMENT` | Durable documentation, handoff, or knowledge-capture artifact. |

Before editing: `sb:clarify` and `sb:plan`. After: `sb:verify` and `sb:ensure-docs`. The record goes in `.planning/CONTENT.md`. It passes only when every edited claim has a source and the rendered output has been checked where that applies.

## Example

```text
/sb:content write a help page for the new export settings
```
