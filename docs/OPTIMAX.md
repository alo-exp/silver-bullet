# Optimax and the context stack

Silver Bullet delegates the context stack (Graphify for repository structure, agentmemory for
cross-session memory, LeanCTX for reads, search and sandboxed analysis) to **Optimax**, a separate
plugin from the `alo-labs/agent-plugins` marketplace. Silver Bullet detects Optimax, offers to install
it, and verifies it. It does not install, wire or repair the stack itself: that is the Optimax skill
`context-stack`, run by the agent with your consent.

This is additive. The existing five-tool consent flows and gates are unchanged and still apply when
Optimax is not installed. RTK and Context Mode are not part of Optimax: their consent flows run
whether or not Optimax is installed (Silver Bullet 0.55.0 retires them; see the changelog).

## Supported hosts

| Host | Optimax | Stack skill |
|------|---------|-------------|
| Claude Code | supported | `/optimax:context-stack` |
| Codex | supported | `$context-stack` |
| Kay | as Codex: Kay runs as the Codex runtime, so Silver Bullet asks the `codex` CLI (set `SB_CODEX_BIN` if yours is named differently) and looks for the plugin under `$KAY_HOME/.codex` unless `CODEX_HOME` is set | `$context-stack` |
| OpenCode, Pi, Goose, Hermes | not supported | none |

On an unsupported host Silver Bullet prints one informational line and never tries to install
anything.

## Minimum version

Silver Bullet accepts Optimax **0.7.5** or newer (compared numerically: 0.7.10 is newer than 0.7.5).
An older install is reported as `below_floor`, with the update command.

## What Silver Bullet does

| Where | What |
|-------|------|
| `scripts/install-claude.sh`, `scripts/install-codex.sh` | After Silver Bullet's own install, offers Optimax. By default it prints the exact commands. `--with-optimax` installs it; `--no-optimax` skips the step. At a terminal the installer asks `[y/N]`; in CI or without a terminal it never installs on its own. A failed Optimax step never fails the Silver Bullet install. |
| `/sb:init`, `/sb:update` | The "Ensure Optimax" step: detect, ask you, install through the adapter, then point at the stack skill. When Optimax is installed at the minimum version, the old per-tool Graphify, agentmemory and LeanCTX consent flows are skipped (marked superseded in the skills); the RTK and Context Mode flows still run. The recommended-tools reconciler then runs with `--exclude graphify,agentmemory,leanctx,cross_tool`, so it leaves the Optimax tools alone even when an earlier consent for them is still recorded. |
| `bash scripts/sb-doctor.sh` | Check **D23**: PASS when Optimax is installed and `stack.py verify` passes with a readable report; WARN when it is missing, too old, or the stack verify fails or its report cannot be read; INFO when the host CLI is unavailable or the host is unsupported. `--fix` never installs it. |
| Session start | When Optimax is missing or too old, one line is added to the startup context (startup and clear only, once per project per day). The agent mentions it and asks you; it installs nothing. While the cached check (under a day old) says Optimax is installed, session start asks no Graphify, agentmemory or LeanCTX consent question. |

## Install commands

Claude Code:

```bash
claude plugin marketplace add alo-labs/agent-plugins
claude plugin install optimax@alo-labs
```

Codex:

```bash
codex plugin marketplace add alo-labs/agent-plugins
codex plugin add optimax@alo-labs-codex
```

Then ask the agent to run `/optimax:context-stack` (Codex: `$context-stack`). It installs and wires
Graphify, agentmemory and LeanCTX, asking for your consent first. On Codex, open `/hooks` and trust
`optimax@alo-labs-codex:hooks/hooks.json:session_start:0:0` and
`optimax@alo-labs-codex:hooks/hooks.json:pre_tool_use:0:0`: Codex trusts hooks by hash, so a hook
you have not trusted does not run.

Update commands: Claude Code `claude plugin marketplace update alo-labs && claude plugin update optimax@alo-labs`;
Codex `codex plugin marketplace upgrade alo-labs-codex && codex plugin add optimax@alo-labs-codex`.

## What Silver Bullet never does

- It never passes `--yes` to an Optimax command and never runs a mutating `stack.py` command
  (`install`, `update`, `wire`, `repair`, `retire`, `migrate`). The only `stack.py` command it runs
  is the read-only `verify --json`.
- It never writes under the Optimax plugin directory.
- It never installs Optimax without your answer: the installers need `--with-optimax` or a `y` at a
  terminal, the skills ask first, and the session-start line only tells the agent to ask you. The
  installers ask only when stdin is a terminal (that is where the answer is read); stdout may be
  redirected to a log, so it is not checked.
- It never lets an Optimax problem fail an install, an update, a doctor run or a session.

## Switches

| Setting | Effect |
|---------|--------|
| `--with-optimax`, `--no-optimax` | Installer flags (not combinable). |
| `SB_OPTIMAX_SKIP_INSTALL=1` | The adapter never installs, even with `--yes`. |
| `SB_OPTIMAX_NOTICE_DISABLED=1` | Silences the session-start line and skips its host CLI call. |
| `SB_OPTIMAX_NOTICE_TIMEOUT` | Seconds the session-start check waits for the host CLI (default 3). |
| `SB_OPTIMAX_TIMEOUT`, `SB_OPTIMAX_VERIFY_TIMEOUT` | Seconds for `plugin list` (20) and `stack.py verify` (90). |
| `SB_CLAUDE_BIN`, `SB_CODEX_BIN` | The host CLI to run, for unusual installs and tests. |

## Cost of the session-start line

The host CLI (`plugin list --json`) is asked at most once a day, and once an hour after an answer
that could not be read. Every other session reads a one-line cache,
`${SB_RUNTIME_STATE_DIR}/optimax-detect-cache`, and a project is told at most once a day through a
marker, `${SB_RUNTIME_STATE_DIR}/optimax-notice-<project hash>`. Neither file is written through a
symlink. A hung CLI is cut off after `SB_OPTIMAX_NOTICE_TIMEOUT` seconds (3 by default), plus a
2-second grace before it is killed: at worst about 5 seconds, once a day (once an hour while the
CLI's answer cannot be read).

## Files

`scripts/lib/optimax.sh` (adapter: `sb_optimax_floor`, `sb_optimax_detect`, `sb_optimax_install`,
`sb_optimax_stack_verify`, `sb_optimax_ensure`), `scripts/lib/optimax_probe.py` (read-only parsing of
`plugin list --json` and `stack.py verify --json`), `hooks/lib/optimax-notice.sh` (session-start line).
