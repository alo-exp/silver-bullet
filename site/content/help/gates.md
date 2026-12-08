---
title: When a gate blocks you
summary: Why Silver Bullet stopped a step, and what to run so the step can go ahead.
order: 40
group: Use it
keywords: [blocked, gate, hard stop, commit blocked, completion blocked, planning floor, delivery floor, override, ci red]
---

A block is Silver Bullet doing its job: a step was about to run before the steps that should come first. The message names what is missing. In most cases the agent runs the missing step and tries again without your help.

## The two floors

Silver Bullet checks two lists of steps, called floors.

- **The planning floor** guards source edits, `git commit`, `git push` to a working branch and the end of a session. By default it needs `/sb:quality-gates`, `/sb:context` and `/sb:plan`. In the DevOps workflow, the blast-radius check and the DevOps quality gate come first.
- **The delivery floor** guards `gh pr create`, `gh pr merge`, deploy commands and `gh release create`. It needs the full list: execution, verification, review and triage, security, validation, fresh tests, branch finish, the completion audit and ship.

So commits work in the middle of a task while pull requests and releases are blocked. That is the design: fast in the middle, strict at the edges.

## Common messages

| Message | What to do |
| --- | --- |
| `HARD STOP` on a file edit | The planning floor is not complete. Let the agent run the missing steps, or send a small change through `/sb:fast` |
| `COMMIT BLOCKED — Planning incomplete` | The same planning floor, on a commit or push |
| `COMPLETION BLOCKED` on a pull request, merge, deploy or release | The delivery floor is not complete. The message lists the missing steps; ask `/sb` for the next one |
| `TEST GATE STALE` | Tests ran, but a source file changed since. Run `/verify-tests` again |
| A push or pull request blocked while CI is red | Fix CI first. A commit is never blocked by red CI, so you can always commit the fix |
| `ORCHESTRATOR DIRECTIVE` | The orchestrator expects a named step before anything else. Run it |
| `ENFORCEMENT CONTRACT CHANGED` | `.silver-bullet.json` or `silver-bullet.md` changed during the session. Review the change, then revert it or restart the session |
| `STATE TAMPER BLOCKED` | Something tried to write Silver Bullet's own state files. Only the hooks write them |

[Troubleshooting](troubleshooting.md#a-gate-blocks-your-work) has the full list, with the less common messages.

## Red CI and a fix to push

While the newest GitHub Actions run on the branch has failed, pushes, pull requests and releases are blocked. A push goes through when every file it changes is under `.github/workflows/` or `tests/`, or is `package.json`, because that is a CI fix. Otherwise fix the failure and let CI go green. As a last resort a person can allow pushes for 30 minutes from their own terminal; [troubleshooting](troubleshooting.md#ci-is-red) shows how.

## When a step cannot be done

If the orchestrator asks for a step that cannot be done in this situation, start your next message with this line:

```text
SB OVERRIDE: <why the step cannot be done here>
```

It must be the first line, in capitals, with a reason of at least 12 characters and two real words. Silver Bullet logs the override in `.planning/orchestrator-override-log.jsonl` and clears the directive. It is an audited exception, not a way to skip the process.

## Why the gates cannot simply be switched off

Hooks watch the commands the agent actually runs, not what it says it did. A gate that the agent could switch off would stop nothing, so the agent is blocked from writing the state files and markers. Small work is meant to go through `/sb:fast`, which keeps the process light. The [enforcement](../docs/enforcement.md) page explains the model, and [known limits](../docs/known-limits.md) says what it cannot prevent.
