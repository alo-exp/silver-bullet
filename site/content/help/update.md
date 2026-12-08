---
title: Update Silver Bullet
summary: How to move to a new release, and how to bring a project's files up to date afterwards.
order: 70
group: Use it
keywords: [update, upgrade, new version, sb:update, migrate, release, refresh]
---

## Update the plugin

Run this in a session:

```text
/sb:update
```

`/sb:update` checks GitHub for the newest release, shows what changed since the version you have, and installs the update through your host's plugin manager once you agree. After the update it finishes any optional-tool consent or install still pending for the current project, which can change that project's `.silver-bullet.json`. If the project's setup is older than the new plugin, it offers to migrate it, and changes nothing more unless you agree.

Silver Bullet also checks for a newer release when a session starts, and offers the update if there is one.

Start a new session after an update so the new hooks load, then run `/sb:doctor` to confirm the install.

## Bring a project up to date

A new release may bring new settings or new templates. To refresh a project's files, run `/sb:init` again in the project: it keeps what you have and adds what is missing. Projects set up by much older releases can use `/sb:migrate` to move to the current conventions.

`/sb:doctor` reports a project whose settings file is older than the installed plugin expects.

## What changed

Each release is listed in the [changelog](https://github.com/alo-exp/silver-bullet/blob/main/CHANGELOG.md) and on the [releases page](https://github.com/alo-exp/silver-bullet/releases).
