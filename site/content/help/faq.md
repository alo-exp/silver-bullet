---
title: Questions and answers
summary: Short answers to the questions people ask first about Silver Bullet.
order: 90
group: Fix problems
keywords: [faq, questions, answers, cost, telemetry, licence, models, small changes]
---

## Does Silver Bullet change which model I use?

No. The model belongs to your host and to you. Silver Bullet runs the process around whatever model the session uses.

## Will it slow down small changes?

It should not. Small, bounded changes go through `/sb:fast`, which keeps the steps short. The full chain is for features, infrastructure and releases, where skipping a step costs more than running it.

## Can the agent switch the gates off?

It is built to stop that. Only the hooks write Silver Bullet's state, and an attempt to edit it is blocked. When a step truly cannot be done, you clear it with a logged `SB OVERRIDE`. Silver Bullet guards against a confused or hurried agent; it is not a sandbox against a malicious one. See [known limits](../docs/known-limits.md).

## Does it send data anywhere?

No. Silver Bullet has no telemetry. The CI gate asks GitHub for your workflow runs through your own `gh` login, and the update check reads the newest release from GitHub.

## Which hosts does it support?

Claude Code and Codex. Both deliver the hook events that hard blocks need. See [runtime compatibility](../docs/runtime-compatibility.md).

## What is the licence?

The Business Source License 1.1. The source is available in the [repository](https://github.com/alo-exp/silver-bullet), and the [licence text](https://github.com/alo-exp/silver-bullet/blob/main/LICENSE) sets out what it allows.

## Does it work on an existing codebase?

Yes. `/sb:init` detects the project and its stack. If you already have a `CLAUDE.md` or `AGENTS.md`, it adds a reference to Silver Bullet's rules and keeps your instructions.

## Why is it called Silver Bullet?

After Fred Brooks's 1986 essay, which argued that no single technique gives an order-of-magnitude improvement. Silver Bullet agrees: it is not one technique, but a coordinated process that makes delivery depend less on the agent's memory and on your vigilance.
