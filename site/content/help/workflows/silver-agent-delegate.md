---
title: "Agent delegation"
summary: "Hand one bounded task to the other agent, under your agent's supervision."
order: 48
group: "Workflows: build"
keywords: [delegate, agent, codex, claude code, opencode, pi, subagent, supervision]
---

Agent delegation hands one bounded task to another agent while your current agent stays responsible for it. `/sb:agent-codex` runs the task in Codex and `/sb:agent-claude` runs it in Claude Code; either can be the supervisor. `/sb:agent-opencode` runs it in the OpenCode CLI and `/sb:agent-pi` in the Pi CLI, with Claude Code or Codex supervising.

## How it works

1. Your agent writes a concrete brief with the evidence that will count as success.
2. It turns on the delegation guard and launches the other agent in the project folder.
3. It checks in at checkpoints and steps in when the work drifts or stalls.
4. It verifies the returned work and claims itself.
5. It records the evidence and turns the guard off.

It is supervised execution for one task, not a way to hand off a whole workflow.

## What it runs

Catalog workflow `WF-AGENT-DELEGATE-ENTRY`: `AF-AGENT-DELEGATE`.

| Step | What it produces |
| --- | --- |
| `AF-AGENT-DELEGATE` | Audited delegation result with evidence-backed success claim. |
