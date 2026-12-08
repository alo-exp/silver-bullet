---
title: Optional tools
summary: The optional tools Silver Bullet can install and enforce, and how your consent controls them.
order: 60
group: Optional tools
keywords: [optional tools, graphify, agentmemory, rtk, context mode, leanctx, alumnium, search-cli, consent, recommended tools]
---

Silver Bullet works without any extra tools. It can also recommend, install, wire and enforce seven optional ones. Each is off until you say yes.

## The tools

| Tool | What it does for a session | More |
| --- | --- | --- |
| Graphify | A knowledge graph of the repository, queried before planning, editing and review | [Graphify](../docs/graphify.md) |
| agentmemory | Captures decisions and context from a session for later sessions | [agentmemory](../docs/agentmemory.md) |
| RTK | Compresses shell output before it reaches the context | [RTK](../docs/rtk.md) |
| Context Mode | Compacts tool results and recovers state after compaction | [Context Mode](../docs/context-mode.md) |
| LeanCTX | A parallel compression route beside the others | [LeanCTX](../docs/leanctx.md) |
| Alumnium | Browser and visual testing in plain language | [Alumnium](../docs/alumnium.md) |
| search-cli | Wider retrieval for `/sb:deep-research` | [search-cli](../docs/search-cli.md) |

Savings from the retrieval and compression tools depend on the host, the repository and the session. Silver Bullet does not claim a fixed reduction.

## How you turn one on

A project can recommend a tool in `.silver-bullet.json` with `recommended_tools.<tool>.enabled_by_user: true`. That is only a recommendation: the session shows a notice, and the tool's gate stays off until you agree.

`/sb:init` and `/sb:update` ask for your consent, then install and wire the tool. Your answer is stored per user, outside every repository, so a repository you clone can never switch a tool on for you.

## Turn one off

Set `enabled_by_user` to `false` for the tool in `.silver-bullet.json` to turn it off for the project, or withdraw your consent for it. [Consent for optional tools](tool-consent.md) shows the commands to check, grant, decline and revoke consent.

## When a tool gate blocks

When you have agreed to a tool, its gate expects the tool to be used. If the tool is not installed or not wired, the gate blocks. Install and wire it, or turn it off for the project as above.
