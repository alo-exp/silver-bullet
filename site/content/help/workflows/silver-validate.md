---
title: "/sb:validate"
summary: "Check that the plan covers the spec before execution starts."
order: 35
group: "Workflows: plan"
keywords: [validate, gap analysis, coverage, plan, spec]
---

`/sb:validate` reads the spec and the current plans, checks that every acceptance criterion is covered, surfaces open assumptions and orphan tasks, and writes `.planning/VALIDATION.md` with BLOCK, WARN and INFO findings.

It does not change `SPEC.md` or the plan. Its job is to stop execution from starting while known gaps remain.

## Where it fits

This command is the atomic flow `AF-VALIDATE`, whose work product is: gap analysis with pass/fail status and repair inputs.

It is a step in `WF-POST-EXEC-GATES`, `WF-PROCESS-MAINTENANCE`, `WF-SILVER-DEEP-RESEARCH`, `WF-SILVER-DEEP-RESEARCH-MULTI-AI`, `WF-SILVER-DEVOPS`, `WF-SILVER-FAST`, `WF-SILVER-FORENSICS`, `WF-SILVER-NEW-WORKFLOW`, `WF-SILVER-RELEASE`, `WF-VALIDATE-SUBSTEP`.

Most workflows run it as the last step before execution. A BLOCK finding has to be resolved before the first source edit.
