---
title: Workflows
summary: Every /sb command, what it runs and when to use it.
order: 30
group: Use it
keywords: [workflows, commands, sb, sb:feature, sb:bugfix, sb:fast, sb:ui, sb:devops, router, routes]
---

You rarely need to pick a workflow yourself. Run `/sb` with a plain request and it routes the task. Call a workflow by name when you already know which one you want, or when you want to skip the routing step.

## Start with /sb

`/sb` reads your request, works out what kind of task it is, and composes the smallest workflow that is still safe for it. It is the portable entry point on every host. More in [/sb](silver-router.md).

```text
/sb add a login form to the auth page
/sb the export job crashes on empty files
/sb fix the typo in the README
```

Each workflow is built from the same atomic flows, such as plan, execute, review and ship, so the steps you see are the same whichever way you start. Together they make up the APO catalog, [`docs/apo-catalog.json`](https://github.com/alo-exp/silver-bullet/blob/main/docs/apo-catalog.json); APO stands for Agentic Process Orchestrator.

## Plan and decide

### /sb:clarify

Turns a vague idea into a brief you can decide on. Use it before a spec when the scope is still open. More in [/sb:clarify](silver-clarify.md).

### /sb:spec

Compiles the spec and requirements from the newest brief, so execution has accepted criteria to trace back to. More in [/sb:spec](silver-spec.md).

### /sb:deep-research

Research with sources: comparisons, spikes and technology decisions, with citations and claim checks. More in [/sb:deep-research](silver-deep-research.md).

### /sb:compare

A head-to-head comparison of two or more named solutions, with a weighted matrix and a report. More in [/sb:compare](silver-compare.md).

### /sb:deep-research-multi-ai and /sb:multi-ai-task

Opt-in work spread across several models: parallel research with one synthesis, or a bounded task dispatched to several models within a budget. More in [/sb:deep-research-multi-ai](silver-deep-research-multi-ai.md) and [/sb:multi-ai-task](silver-multi-ai-task.md).

## Build and fix

### /sb:feature

The full feature chain. It orients in the code, clarifies scope, writes or reads the spec, runs a quality gate and a plan, then executes and goes through review, verification, tests, security and the delivery checks. Use it for new features and real enhancements. More in [/sb:feature](silver-feature.md).

### /sb:ui

The feature chain with a design contract before the code and a UI review after it. Use it for screens, components and front-end work. More in [/sb:ui](silver-ui.md).

### /sb:bugfix

Diagnosis first. It triages the failure, finds the cause and plans the fix, writes a failing regression test, then fixes and goes through the same review and delivery checks as a feature. Use it for bugs, crashes, errors and regressions. More in [/sb:bugfix](silver-bugfix.md).

### /sb:fast

The fast path for small, bounded changes. It sorts the change into trivial, medium or complex: a trivial change gets a direct edit, a medium one gets a short plan and verification, and a complex one is sent on to `/sb:feature`. More in [/sb:fast](silver-fast.md).

### /sb:refactor

Changes the structure without changing behaviour. It takes a baseline with tests first and proves afterwards that nothing regressed. More in [/sb:refactor](silver-refactor.md).

### /sb:test

Test work on its own: writing tests, finding end-to-end routes, repairing broken tests, auditing a suite and challenging it with mutations. More in [/sb:test](silver-test.md).

### /sb:devops

For infrastructure and CI/CD. It starts with a blast-radius assessment (what depends on this and how to roll it back) and quality gates adapted to infrastructure as code. Use it for Terraform, pipelines, cloud resources and deploy configuration. More in [/sb:devops](silver-devops.md).

## Ship

### /sb:release

Release preparation: quality gates, an audit, gap closure, documentation and the ship steps, then release notes and the release with `/sb:create-release`. More in [/sb:release](silver-release.md).

### /sb:deploy

Deployment with platform detection, a check of the deploy command, health checks and rollback readiness. More in [/sb:deploy](silver-deploy.md).

### /sb:canary

Watches a release or a risky change after it goes out, and records what it saw. More in [/sb:canary](silver-canary.md).

## Operate and learn

### /sb:incident

Incident response: the postmortem, corrective actions and what the process should learn from it. More in [/sb:incident](silver-incident.md).

### /sb:retro

A retrospective over a release, a date range, a cluster of incidents or the workflow history. More in [/sb:retro](silver-retro.md).

### /sb:forensics

Reconstructs what happened in a session that failed, stalled or was abandoned, and writes a report. More in [/sb:forensics](silver-forensics.md).

### /sb:benchmark

Compares agents, models, prompts or approaches on the same tasks. More in [/sb:benchmark](silver-benchmark.md).

## Other commands you will meet

| Command | What it does |
| --- | --- |
| `/sb:init` | Sets up a project for Silver Bullet |
| `/sb:doctor` | Audits the install and the project's activation |
| `/sb:update` | Moves to a newer release |
| `/sb:quality-gates` | Runs the quality gate on its own |
| [`/sb:validate`](silver-validate.md) | Checks that the plan covers the spec, with BLOCK, WARN and INFO findings |
| `/sb:ship` | Branch and pull request readiness |
| `/sb:handoff` | Writes a handoff for the next session |
| [`/sb:content`](silver-content.md) | Public content and documentation work |
| [`/sb:new-workflow`](silver-new-workflow.md) | Creates, converts or audits a workflow |
| [`/sb:agent-claude`, `/sb:agent-codex`, `/sb:agent-opencode`, `/sb:agent-pi`](silver-agent-delegate.md) | Hands one task to another agent as a supervised worker |
| `/sb:review-stats` | Summarises past reviews: pass rates, rounds and common findings |
| `/sb:clear-stack-state` | Clears a stuck context-compression lock when the optional tool stack blocks tool calls |

## Step commands

Every workflow is made of steps that you can also run on their own, for example to redo one step after a fix. You rarely need them, because the workflows above call them in order.

| Command | What it does |
| --- | --- |
| `/sb:context` | Captures the context of a phase: decisions, assumptions, constraints and open questions |
| `/sb:spike` | Runs two to five short feasibility experiments before you commit to an approach |
| `/sb:plan` | Writes the phase plan, with waves, acceptance criteria and verification steps |
| `/sb:execute` | Carries out the plan in waves, test first, and records the evidence |
| `/sb:debug` | Systematic debugging: reproduce, form hypotheses, find the root cause, add a regression guard |
| `/sb:ui-contract` | Writes the design contract for a screen before it is built |
| `/sb:ui-review` | Reviews a built screen for visual quality, accessibility, responsiveness and performance |
| `/sb:blast-radius` | Maps what an infrastructure change touches and how to roll it back |
| `/sb:review-request` | Packages a review: scope, risks, artifacts and instructions for the reviewer |
| `/sb:review` | Code review, with the findings recorded and a fix loop |
| `/sb:review-triage` and `/sb:triage` | Sorts review findings, files the valid ones and routes the fixes |
| `/sb:verify` | Checks finished work against the plan, the spec, the tests and the acceptance criteria |
| `/sb:secure` | Checks that the security and threat mitigations are covered |
| `/sb:domain-audit` | Runs the quality contract packs for a domain, such as API, data, accessibility or CI |
| `/sb:completion-audit` | Checks a claim that a phase, task, review or release is done, independently |
| `/sb:ensure-docs` | Brings the documentation up to date with the project's documentation scheme |
| `/sb:worktree` | Sets up, finishes and cleans up an isolated git worktree for a branch |
| `/sb:branch-finish` | Finishes a branch before the pull request or merge: status, tests, docs and cleanup |
| `/sb:create-release` | Writes the release notes and publishes the GitHub release |

Two shared parts of the catalog run inside the delivery workflows: the [review triad](silver-review-triad.md) and [ship readiness](silver-ship-readiness.md). For launch-critical work, ask for the [review-fix ladder](silver-review-fix-ladder.md), which repeats review and fix with stronger models until the work comes back clean. Changes to phases, threads and the backlog go through [planning maintenance](silver-process-maintenance.md), and [/sb:ingest](silver-ingest.md) brings outside context into the spec.

The full catalog, with every atomic flow and step, is in the [flow contracts](../../docs/flow-contracts.md).
