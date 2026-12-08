---
title: Silver Bullet Docs
summary: How Silver Bullet is built and why, for contributors and technical readers.
order: 0
keywords: [docs, architecture, contributors, overview, internals, design]
---

Silver Bullet is an Agentic Process Orchestrator: a plugin that turns software delivery practice into workflows, artifacts and gates, and enforces them with hooks inside Claude Code and Codex. These pages explain how it is built. To use it in a project, start with [Help](../help/index.md).

Most of these pages are published straight from the `docs/` folder of the repository, so the site and the repository say the same thing.

## The three pillars

| Pillar | Where | What it does |
| --- | --- | --- |
| Skills | `skills/<name>/SKILL.md` | The instructions for each workflow and step, loaded through the host's skill tool |
| Hooks | `hooks/*.sh` and `hooks/hooks.json` | Enforcement on the host's hook events: before and after each tool call, at session start and at stop |
| Configuration | `.silver-bullet.json` and its template | The skill lists behind each gate, the state paths and the source patterns |

[Architecture](architecture.md) describes how they fit together.

## The process model

The catalog in `docs/apo-catalog.json` is the single authority for the process. It defines atomic flows, such as plan, execute, review and ship, composes them into workflows, and splits each flow into steps. Every flow step has its own verification loop, which records evidence before the flow can complete. The [flow contracts](flow-contracts.md) and the [composition matrix](composition-matrix.md) are generated from the catalog.

## Enforcement

Hooks observe real tool use and state changes. Twelve layers enforce the process, and two floors decide what each step needs: the planning floor for edits, commits and the end of a session, and the delivery floor for pull requests, deploys and releases. [Enforcement](enforcement.md) explains the layers, the two floors and the security model. The [orchestrator contract](orchestrator.md) covers how the parent session drives workers, and the [hook reference](hooks.md) lists every registered hook.

## Limits

Silver Bullet runs next to an agent that has a shell as the same user, so it cannot be tamper-proof against that user. [Known limits](known-limits.md) says what it aims for instead and which risks remain.

## Contributing

The [testing](testing.md) page explains the suites and how to run them, [CI/CD](ci-cd.md) describes the GitHub Actions workflows, and the [release process](release.md) covers how a version ships. [CONTRIBUTING.md](https://github.com/alo-exp/silver-bullet/blob/main/CONTRIBUTING.md) has the development setup and the pull request checklist.

## This website

The site is built with the Ālo Labs site kit from the `site/` folder. Its landing page is `site/landing.html`; the Help pages are Markdown under `site/content/help/`, and most Docs pages are published from `docs/` through `site/site.config.yaml`.
