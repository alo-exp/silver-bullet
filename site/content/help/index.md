---
title: Silver Bullet Help
summary: How to install Silver Bullet, run your first task and get unblocked when a gate stops you.
order: 0
keywords: [help, start, overview, how to, guide, getting started]
---

Silver Bullet is a plugin for Claude Code and Codex. It puts a software delivery process around your coding agent: it picks a workflow for each task, and its hooks block a commit, pull request or release until the steps that should come first have run.

These pages are for the people who use Silver Bullet in their own projects. If you work on Silver Bullet itself, start with the [Docs](../docs/index.md).

## Start here

- [Quick start](quick-start.md): install, set up a project and run a first task in about ten minutes.
- [Install](install.md): what you need on your machine, and how to install on each host.
- [Workflows](workflows/index.md): every `/sb` command and when to use it.

Every workflow is composed from one catalog of atomic flows, [`docs/apo-catalog.json`](https://github.com/alo-exp/silver-bullet/blob/main/docs/apo-catalog.json), so the steps are the same whichever way a task starts.

## Day to day

- [When a gate blocks you](gates.md): what each block means and what to run next.
- [Settings you may change](settings.md): the few keys in `.silver-bullet.json` most projects touch.
- [Optional tools](optional-tools.md): Graphify, agentmemory, RTK, Context Mode, LeanCTX, Alumnium and search-cli.
- [Update Silver Bullet](update.md): move to a new release and refresh a project.

## When something goes wrong

- [Troubleshooting](troubleshooting.md): hooks that do not fire, a missing `jq`, red CI and stale state.
- [Questions and answers](faq.md): short answers to the questions people ask first.

## Get in touch

Report a bug or ask for a feature in the [issue tracker](https://github.com/alo-exp/silver-bullet/issues). For a security problem, follow the [security policy](https://github.com/alo-exp/silver-bullet/blob/main/SECURITY.md) instead of opening a public issue.
