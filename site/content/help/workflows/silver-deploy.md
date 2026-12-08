---
title: "/sb:deploy"
summary: "Deploy a reviewed build, with health checks and a rollback path on record."
order: 51
group: "Workflows: ship"
keywords: [deploy, rollout, production, staging, rollback, health check]
---

`/sb:deploy` rolls a reviewed artifact out to staging or production. It detects the platform from the repository, checks the deploy command, confirms the artifact matches the reviewed commit, prefers a dry run or staging first, and then verifies health and rollback readiness.

## When to use it

- Promoting a build that has been reviewed and tested.
- A coordinated rollout that needs its impact written down first.

It is not a shortcut around [/sb:devops](silver-devops.md) or [/sb:release](silver-release.md). If the artifact has not been built and reviewed, start there.

## What it runs

Catalog workflow `WF-SILVER-DEPLOY`: `AF-BLAST-RADIUS` → `AF-VERIFY` → `AF-SECURE` → `AF-SHIP`.

| Step | What it produces |
| --- | --- |
| `AF-BLAST-RADIUS` | Change blast-radius analysis and rollback/risk controls. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-SECURE` | Security and AI-safety review evidence. |
| `AF-SHIP` | Branch, PR, CI, deploy, or ship-readiness outcome. |

Before deploying: `sb:blast-radius`, `devops-quality-gates` and `sb:plan`. The record goes in `.planning/DEPLOYMENT.md`. Under the default supervised profile a deploy command is blocked until a person approves it from their own terminal; the agent never approves it for you. After a production deploy, [/sb:canary](silver-canary.md) watches the result.

## Example

```text
/sb:deploy promote the v2.4.1 API container to production after staging sign-off
```
