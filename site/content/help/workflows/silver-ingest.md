---
title: "/sb:ingest"
summary: "Bring tickets, designs and documents into the spec through your connectors."
order: 33
group: "Workflows: plan"
keywords: [ingest, jira, figma, google docs, confluence, import]
---

`/sb:ingest` pulls upstream context, such as Jira tickets, Figma designs, Google Docs and Confluence pages, into `.planning/SPEC.md` and `.planning/DESIGN.md`. It also fetches a spec from another repository at a pinned version.

It never calls those services itself. All access goes through the connectors you have set up in your agent, and a source it cannot reach is recorded where its content was expected, so the agent does not invent requirements to fill the gap.

## Where it fits

This command is the atomic flow `AF-SPECIFY`, whose work product is: specification, requirements, and ingestion evidence.

It is a step in `WF-SILVER-CONTENT`, `WF-SILVER-FEATURE`, `WF-SILVER-UI`.

Ingested material is a draft, not the spec. Next, `/sb:clarify --spec` runs the spec interview over it and [/sb:spec](silver-spec.md) compiles the result.

The run is resumable: `.planning/INGESTION_MANIFEST.md` lists every artifact with its status, so a later run skips what succeeded and retries what failed.
