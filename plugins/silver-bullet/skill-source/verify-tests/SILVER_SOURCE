---
name: verify-tests
title: "SB: Verify Tests"
description: This skill should be used to run the project's test execution gate before final delivery; it runs configured verify commands or stack defaults and writes the freshness marker consumed by SB hooks
argument-hint: ""
version: 0.1.0
user-invocable: false
---

# /verify-tests — Test Execution Gate

Run the project's test execution gate. This skill executes the configured verify commands from `.silver-bullet.json` when present, otherwise it falls back to stack defaults, and it writes the freshness marker that Silver Bullet's final-delivery hooks require.

## Use When

- Before `gh pr create`, deploy, or `gh release create`
- After the last source change before declaring work complete
- Whenever the user asks to run tests, rerun tests, or verify the test suite

## Workflow

1. Display a short banner showing the project root and that the test gate is starting.
2. Run `bash scripts/verify-tests.sh` from the current project.
3. If the command succeeds, report the commands executed and the marker path.
4. If the command fails, surface the first failing command and stop. Do not claim the gate passed.

## GitHub mode (authorised observation of full GitHub results)

A project may opt in — `--github` on the command line, or `"verify": {"mode": "github"}` in its `.silver-bullet.json` — to having `/verify-tests` observe the required workflows' **GitHub** results on the unchanged candidate commit (or the main commit `M`) and record them itself, with **no local test run**. The default stays local, so downstream projects keep today's behaviour. In GitHub mode the script:

- runs **no** local test command;
- refuses on a dirty tree (changed or untracked files included), on a `--repo` that does not match the `origin` remote, and when HEAD moves during the check;
- requires the required workflows (CI and Secret Scan by default; `--workflows "CI,Secret Scan"` overrides) to be completed with conclusion `success` for exactly that HEAD SHA, with every job of those runs `success` — a missing, pending, cancelled, or skipped required job blocks;
- accepts **push-event** runs for the candidate branch SHA, so the first pull request does not depend on a not-yet-open PR check;
- writes the freshness marker only on success, recording the SHA, repo, run IDs, and observation time. The marker consumer treats a GitHub-mode marker older than `--max-age` minutes (default 360) or for another SHA as expired.

## Output Contract

- On success: report that the test execution gate passed and mention the marker file written under `$HOME/.codex/.silver-bullet/`
- On failure: show the failing command and the first error line if available

## Notes

- The gate uses `.silver-bullet.json` `verify_commands` when present.
- If no project-specific commands are configured, the runner uses stack defaults such as `tests/run-all-tests.sh`, `npm test`, `pytest`, `cargo test`, or `go test ./...` depending on the repo.
- The marker is invalidated automatically when source files change or a new session starts.
