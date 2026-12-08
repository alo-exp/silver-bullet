---
title: "/sb:release"
summary: "Prepare and publish a release, after every delivery check has passed."
order: 50
group: "Workflows: ship"
keywords: [release, publish, version, changelog, tag, release notes]
---

`/sb:release` closes out a milestone and publishes it. It runs the quality gates and an audit, closes any gaps, updates the documentation, goes through the ship steps, and then writes the release notes and creates the release with `/sb:create-release`.

## When to use it

- Cutting a version: "release", "publish", "tag v...".
- Changelogs and release notes for a finished milestone.

It works at the milestone level, not for a single phase.

## What it runs

Catalog workflow `WF-SILVER-RELEASE`: `AF-QUALITY-GATE` → `AF-REVIEW-REQUEST` → `AF-REVIEW` → `AF-REVIEW-TRIAGE` → `AF-VERIFY` → `AF-SECURE` → `AF-VALIDATE` → `AF-BRANCH-FINISH` → `AF-COMPLETION-AUDIT` → `AF-SHIP` → `AF-RELEASE`.

| Step | What it produces |
| --- | --- |
| `AF-QUALITY-GATE` | Quality dimension gate results and required repairs. |
| `AF-REVIEW-REQUEST` | Review request package with scope and evidence pointers. |
| `AF-REVIEW` | Review findings across code, artifacts, and domain gates. |
| `AF-REVIEW-TRIAGE` | Triaged findings, applied fixes, and dismissed-risk rationale. |
| `AF-VERIFY` | Fresh verification evidence for behavior, tests, and artifacts. |
| `AF-SECURE` | Security and AI-safety review evidence. |
| `AF-VALIDATE` | Gap analysis with pass/fail status and repair inputs. |
| `AF-BRANCH-FINISH` | Branch hygiene, commit readiness, and traceability evidence. |
| `AF-COMPLETION-AUDIT` | Completion audit proving claimed outcomes are supported. |
| `AF-SHIP` | Branch, PR, CI, deploy, or ship-readiness outcome. |
| `AF-RELEASE` | Release notes, versioning decision, tag, and release artifact. |

Creating a release is a final-delivery step: the hooks require the full delivery evidence and the release gates, and red CI blocks it. See [Gates](../gates.md).

## Example

```text
/sb:release cut v2.4.0
```
