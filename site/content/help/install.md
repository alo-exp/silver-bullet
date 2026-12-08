---
title: Install
summary: What Silver Bullet needs on your machine, and how to install it in Claude Code or Codex.
order: 20
group: Get started
keywords: [install, installation, prerequisites, marketplace, claude code, codex, jq, requirements, plugin]
---

Silver Bullet installs as a plugin from the Ālo Labs marketplace, `alo-labs/agent-plugins`. The plugin itself comes from the Silver Bullet repository at a released version.

## What you need

Install these on the machine that runs your coding agent:

| Tool | Why Silver Bullet needs it |
| --- | --- |
| Claude Code or Codex | The agent host that Silver Bullet runs inside |
| `bash` | The hooks are Bash scripts. They avoid Bash 4 features, so the bash that ships with macOS works |
| `jq` | Every hook reads JSON with `jq`. Without it most hooks only warn, but the core gates block |
| `git` | Branch-scoped state, the commit gates and the CI lookups |
| `python3` | Several hooks parse tool input with small Python helpers, and the diagnostics use it |
| `gh` (optional) | The CI gate and the release gate ask GitHub Actions for results. Without `gh` the CI check is skipped and `gh release create` stays blocked |

```bash
brew install jq python gh            # macOS (bash and git come with the OS and Xcode tools)
sudo apt install jq git python3 gh   # Debian and Ubuntu
```

Sign in to GitHub once with `gh auth login` if you use it.

## Claude Code

Claude Code is the primary host. Inside Claude Code, add the marketplace and install the plugin:

```text
/plugin marketplace add alo-labs/agent-plugins
/plugin install silver-bullet@alo-labs
```

You can also install straight from the repository with `/plugin install alo-exp/silver-bullet`. Start a new session afterwards so the hooks load.

## Codex

Codex is supported through the same marketplace, in its Codex catalog. In a terminal:

```bash
codex plugin marketplace add alo-labs/agent-plugins --sparse .agents/plugins
codex plugin add silver-bullet@alo-labs-codex
```

The package exposes the `/sb:` commands in the Codex picker. Where Codex has no callable skill tool, the agent records a step with `silver-bullet invoke-skill <name>` so the gates can see it ran.

## Check the install

In a new session, run:

```text
/sb:doctor
```

`/sb:doctor` audits the install and the project's activation for the host you are in, and says what to fix. Then run [`/sb:init`](quick-start.md#set-up-the-project) in each project you want Silver Bullet to manage.

## Optional DevOps plugins

The DevOps workflow works without extra plugins. If you install these, `/sb:init` detects them and the DevOps workflow uses them for provider-specific checks:

```text
/plugin marketplace add hashicorp/agent-skills
/plugin marketplace add awslabs/agent-plugins
/plugin marketplace add pulumi/agent-skills
```

## Which hosts get hard blocks

Hard blocks depend on the host delivering hook events. Claude Code and Codex both do. In a host with weaker hook support, Silver Bullet still guides the workflow, but it cannot stop a step. [Runtime compatibility](../docs/runtime-compatibility.md) lists what each host supports.
