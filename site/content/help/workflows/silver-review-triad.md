---
title: "Review triad"
summary: "The three review steps every delivery workflow runs after the code."
order: 53
group: "Workflows: shared steps"
keywords: [review, code review, triage, findings, review triad]
---

The review triad is a shared part of the catalog, not a command of its own. Every delivery workflow runs it after execution: a review request that packages the scope and evidence, the review itself across code, artifacts and domain checks, and triage that fixes each finding or records why it was dismissed.

The steps can be run on their own as `/sb:review-request`, `/sb:review` and `/sb:review-triage`. Triage loops until every finding is fixed or explicitly accepted. For launch-critical work, the [review-fix ladder](silver-review-fix-ladder.md) runs review and fix again and again with stronger models until the work comes back clean.

## What it runs

Catalog workflow `WF-REVIEW-TRIAD`: `AF-REVIEW-REQUEST` → `AF-REVIEW` → `AF-REVIEW-TRIAGE`.

| Step | What it produces |
| --- | --- |
| `AF-REVIEW-REQUEST` | Review request package with scope and evidence pointers. |
| `AF-REVIEW` | Review findings across code, artifacts, and domain gates. |
| `AF-REVIEW-TRIAGE` | Triaged findings, applied fixes, and dismissed-risk rationale. |
