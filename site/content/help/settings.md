---
title: Settings you may change
summary: The few keys in .silver-bullet.json that most projects change, and what each one does.
order: 50
group: Use it
keywords: [settings, configuration, .silver-bullet.json, src_pattern, active_workflow, verify_commands, required skills]
---

`/sb:init` writes `.silver-bullet.json` at the root of your project. Most projects change only a handful of its keys. The [configuration reference](../docs/configuration.md) describes every key and the code that reads it.

Changes take effect after you restart the session. The gates use the values recorded when the session started, and a change in the middle of a session is reported as `ENFORCEMENT CONTRACT CHANGED`.

## Which files count as source

| Key | Default | What it does |
| --- | --- | --- |
| `project.src_pattern` | `/src/` | Files whose path matches count as source, and editing them needs the planning floor |
| `project.src_exclude_pattern` | `__tests__\|\.test\.` | Source-like files to leave out, usually tests |

Common test layouts, such as `tests/`, `test/` and `*_test.*`, are always left out. If the gates fire on files that are not code, or stay quiet on files that are, adjust these two.

## Software or infrastructure

`project.active_workflow` is `full-dev-cycle` for application work or `devops-cycle` for infrastructure. In `devops-cycle`, YAML, JSON and TOML files count as infrastructure code, and the planning floor starts with the blast-radius check and the DevOps quality gate.

## What the test gate runs

`verify_commands` is a list of shell commands that `/verify-tests` runs instead of its defaults. Without it, Silver Bullet runs the usual command for your stack, such as `npm test`, `pytest`, `cargo test` or `go test ./...`.

```json
{
  "verify_commands": ["npm test", "npm run lint"]
}
```

## The two floors

`skills.required_planning` and `skills.required_deploy` list the steps behind the [two floors](gates.md#the-two-floors). A project's list replaces the default. Leave them as they are unless your team has agreed on a different process: removing a step removes its gate.

## Pushes to the default branch

`project.push_to_default_branch_tier` is `completion` by default, so a push to the default branch needs the full delivery floor, as a pull request would. Set it to `intermediate` only if your team pushes straight to the default branch on purpose.

## Optional tools

The `recommended_tools` section lets a project recommend tools such as Graphify or RTK. A recommendation is not consent: see [Optional tools](optional-tools.md).
