---
title: "/sb:devops"
summary: "Infrastructure and CI/CD, with blast-radius review before the plan."
order: 49
group: "Workflows: build"
keywords: [devops, infrastructure, terraform, ci, pipeline, kubernetes, iac]
---

`/sb:devops` is for infrastructure, pipelines and operations work. It starts by asking what depends on the change and how to roll it back, then applies quality gates built for infrastructure as code before the plan.

## When to use it

- Terraform, Pulumi and other infrastructure as code.
- CI/CD pipelines and GitHub Actions.
- Kubernetes, containers, cloud resources and deploy configuration.

To promote something already built, use [/sb:deploy](silver-deploy.md).

## What it runs

Catalog workflow `WF-SILVER-DEVOPS`: `AF-BLAST-RADIUS` → `AF-DEVOPS-ROUTE` → `AF-QUALITY-GATE` → `AF-SECURE` → `AF-ORIENT` → `AF-PLAN` → `AF-VALIDATE` → `AF-EXECUTE` → `WF-POST-EXEC-GATES`.

| Step | What it produces |
| --- | --- |
| `AF-BLAST-RADIUS` | Change blast-radius analysis and rollback/risk controls. |
| `AF-DEVOPS-ROUTE` | DevOps provider/toolchain route and required gates. |
| `AF-QUALITY-GATE` | Quality dimension gate results and required repairs. |
| `AF-SECURE` | Security and AI-safety review evidence. |
| `AF-ORIENT` | Current codebase, planning, git, and runtime context map. |
| `AF-PLAN` | Accepted implementation or operations plan. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |
| `AF-EXECUTE` | Scoped implementation changes and local execution notes. |
| `WF-POST-EXEC-GATES` | The shared checks after the code: UI quality where it applies, the [review triad](silver-review-triad.md), verification, security, validation, the pre-ship quality gate and [ship readiness](silver-ship-readiness.md). |

Before execution: `sb:blast-radius`, `devops-skill-router`, `devops-quality-gates`, `security`, `sb:context`, `sb:plan` and `sb:validate`. The infrastructure quality gate checks seven dimensions that suit declarative work, in place of the product gate. Test-first development is skipped, because declarative resources have no red-green cycle.

## Example

```text
/sb:devops add a GitHub Actions pipeline that runs the test suite on every pull request
```
