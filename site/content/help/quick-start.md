---
title: Quick start
summary: Install Silver Bullet, set up a project and run your first task.
order: 10
group: Get started
keywords: [quick start, first run, getting started, tutorial, sb:init, first task, setup]
---

This page takes you from nothing to a first task that Silver Bullet runs end to end. You need a project in a git repository and one of the supported agent hosts, Claude Code or Codex.

## Check your machine

Silver Bullet's hooks are Bash scripts that read JSON, so the machine that runs your agent needs `bash`, `jq`, `git` and `python3`. The GitHub CLI, `gh`, is optional but recommended: the CI and release gates use it.

```bash
brew install jq python gh            # macOS
sudo apt install jq git python3 gh   # Debian and Ubuntu
```

[Install](install.md#what-you-need) explains what each tool is for.

## Install the plugin

In Claude Code, run these inside the agent:

```text
/plugin marketplace add alo-labs/agent-plugins
/plugin install silver-bullet@alo-labs
```

In Codex, run these in a terminal:

```bash
codex plugin marketplace add alo-labs/agent-plugins --sparse .agents/plugins
codex plugin add silver-bullet@alo-labs-codex
```

Start a new session afterwards so the hooks load. In the new session, `/sb:doctor` checks that the install and the hooks are in place.

## Set up the project

Open your project and run:

```text
/sb:init
```

`/sb:init` detects the project and its stack, then writes `.silver-bullet.json` (the settings) and `silver-bullet.md` (the rules the agent follows), plus the workflow and documentation files the gates use. If the project already has a `CLAUDE.md` or `AGENTS.md`, it adds a reference to the rules there and keeps the rest of your file.

The hooks stay inert in any project that has not been set up. Both `.silver-bullet.json` and `silver-bullet.md` must exist before Silver Bullet enforces anything, so other repositories on your machine are left alone.

## Choose a session mode

At the start of a session Silver Bullet asks how to run:

- **Interactive**, the default, stops at each phase for your approval. Start here while you learn what each step does.
- **Autonomous** runs the workflow from start to finish and reports the decisions it made and any real blockers at the end.

If your host runs with all permissions accepted automatically, Silver Bullet picks autonomous mode and does not ask.

## Run your first task

Describe the work in plain words after `/sb`:

```text
/sb add a rate limiter to the public API and ship it safely
```

`/sb` reads the request and composes a workflow for it. For a feature that means clarifying scope, writing a spec, a quality gate and a plan before any code, then execution, review, tests, a security pass and the delivery checks. For a typo it means the short fast path.

Along the way you may see a hook stop the agent, for example `COMMIT BLOCKED — Planning incomplete`. That is Silver Bullet working: the message names the missing step, and the agent runs it before trying again. [When a gate blocks you](gates.md) lists the messages.

## What to read next

- [Workflows](workflows/index.md), to call a workflow directly when you already know what you need.
- [When a gate blocks you](gates.md), for what each block means.
- [Settings you may change](settings.md), to tell Silver Bullet which files count as source.
