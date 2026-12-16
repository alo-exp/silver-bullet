# Hook Reference

> Generated from `hooks/hooks.json` and `docs/hooks-purpose.json` by `scripts/generate-hook-reference.py`.
> Do not edit by hand: change those files, then run `python3 scripts/generate-hook-reference.py`.
> `tests/docs/test-hook-reference.sh` fails when this file is stale.

`hooks/hooks.json` registers **97 hook commands** backed by **62 scripts** across 8 events. No registrations are async: the host waits for each hook up to its timeout (in seconds). The `#` column is the position in `hooks.json`; hosts may run the hooks that match one event in parallel, so do not rely on hook order.

## How hooks are wired

- **Claude Code** reads `hooks/hooks.json` from the plugin root; commands use `${CLAUDE_PLUGIN_ROOT}`.
- **Codex** loads the same manifest from the plugin package. `scripts/install-codex.sh` rewrites the paths and routes each command through `hooks/codex-hook-adapter.sh`.
- Matchers name tools from every host: `Bash` (Claude) and `exec_command` (Codex) are shell calls; `apply_patch` is the Codex edit tool; `MCP` is the generic MCP call; `Task|Subagent|Agent` are subagent spawns.
- Enforcement hooks first check that the project is activated (`.silver-bullet.json` and `silver-bullet.md` at the project root, see `hooks/lib/sb-project-gate.sh`); outside an SB project they exit 0 (a missing `jq` included).
- Unexpected errors fail open: almost every hook installs an `ERR` trap that exits 0 (some print a notice or a no-op payload first). Exceptions: `phase-archive.sh` denies the `phases clear` it guards when archiving fails, and `review-fix-ladder-guard.sh` denies or blocks (instead of failing open) when it cannot check an event while a ladder run is live.
- A missing `jq` does not fail open everywhere. `session-start` warns that enforcement is disabled and most hooks exit 0. In an SB project (`hooks/lib/jq-gate.sh`), `completion-audit.sh` still blocks the commands its classifier calls delivery (commit, push, PR, merge, release, deploy), and `dev-cycle-check.sh`, `forbidden-skill-check.sh`, `planning-file-guard.sh`, `uat-gate.sh` and `workflow-chain-guard.sh` block what they cannot evaluate, except shell commands that install or probe `jq` (a package-manager install with value-less flags only (no `--config-file=`, `--setopt=`, `-c=` and the like) and at most harmless installer env prefixes such as `DEBIAN_FRONTEND=`; `apt`/`apt-get update` is the only metadata refresh; Codex argv arrays `[bash, -lc, SCRIPT]` are unwrapped) or, when `python3` is available, are read-only, so the agent can always recover; the block message lists the install commands. Outside an SB project nothing is blocked.

## Registrations by event

### SessionStart

Session startup, `/clear` and compaction (`startup|clear|compact`).

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `startup\|clear\|compact` | `session-start` | 15 |
| 2 | `startup\|clear\|compact` | `spec-session-record.sh` | 10 |
| 3 | `startup\|clear\|compact` | `review-fix-ladder-guard.sh` | 10 |
| 4 | `resume` | `session-start` | 15 |

### PreToolUse

Before a tool runs; a hook can deny the call.

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `.*` | `debug-dump.sh` | 5 |
| 2 | `Bash\|Skill\|exec_command\|mcp__.*` | `phase-archive.sh` | 10 |
| 3 | `Bash\|Skill\|exec_command\|mcp__.*` | `completion-audit.sh` | 15 |
| 4 | `Bash\|Skill\|exec_command\|mcp__.*` | `ci-status-check.sh` | 30 |
| 5 | `Bash\|Skill\|exec_command` | `spec-floor-check.sh` | 10 |
| 6 | `Bash\|Skill\|exec_command` | `forbidden-skill-check.sh` | 10 |
| 7 | `Bash\|Skill\|exec_command` | `uat-gate.sh` | 10 |
| 8 | `Edit\|Write\|MultiEdit\|apply_patch` | `phase-lock-claim.sh` | 10 |
| 9 | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | `planning-file-guard.sh` | 10 |
| 10 | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | `instruction-file-guard.sh` | 10 |
| 11 | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | `workflow-chain-guard.sh` | 10 |
| 12 | `Task\|Subagent\|Agent` | `orchestrator-directive-guard.sh` | 10 |
| 13 | `Task\|Subagent\|Agent` | `subagent-stop-enforcement.sh` | 10 |
| 14 | `Task\|Subagent\|Agent` | `review-fix-ladder-guard.sh` | 10 |
| 15 | `Edit\|Write\|MultiEdit\|apply_patch\|NotebookEdit` | `review-fix-ladder-guard.sh` | 10 |
| 16 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `subagent-stop-enforcement.sh` | 10 |
| 17 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `site-preview-preflight.sh` | 10 |
| 18 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `compression-marker-guard.sh` | 10 |
| 19 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `orchestrator-directive-guard.sh` | 10 |
| 20 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `agent-delegation-guard.sh` | 10 |
| 21 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `trivial-file-guard.sh` | 10 |
| 22 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `graphify-gate.sh` | 10 |
| 23 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `agentmemory-gate.sh` | 10 |
| 24 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `alumnium-gate.sh` | 10 |
| 25 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `leanctx-gate.sh` | 10 |
| 26 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `stack-compression-coordinator.sh` | 10 |
| 27 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `rtk-gate.sh` | 10 |
| 28 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `context-mode-gate.sh` | 10 |
| 29 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `token-compression-tools-gate.sh` | 10 |
| 30 | `Edit\|Write\|MultiEdit\|apply_patch` | `site-chrome-guard.sh` | 10 |
| 31 | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | `dev-cycle-check.sh` | 15 |
| 32 | `Read\|Grep` | `stack-compression-coordinator.sh` | 10 |
| 33 | `Read\|Grep` | `context-mode-read-deny.sh` | 10 |
| 34 | `WebFetch` | `stack-compression-coordinator.sh` | 10 |
| 35 | `MCP` | `stack-compression-coordinator.sh` | 10 |
| 36 | `mcp__.*lean-?ctx.*\|mcp__.*context[-_]mode.*` | `stack-compression-coordinator.sh` | 10 |
| 37 | `Skill` | `dependency-skill-check.sh` | 10 |
| 38 | `Bash\|exec_command` | `site-regression-gate.sh` | 120 |
| 39 | `Bash\|exec_command` | `industry-tooling-hint.sh` | 5 |
| 40 | `Bash\|exec_command` | `roadmap-freshness.sh` | 10 |

### PostToolUse

After a tool runs; a hook can report, record state, or ask the agent to stop.

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `Write\|Edit\|MultiEdit\|apply_patch` | `record-site-session.sh` | 10 |
| 2 | `Write\|Edit\|MultiEdit\|apply_patch` | `trivial-file-clear.sh` | 5 |
| 3 | `Bash\|exec_command\|NotebookEdit\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | `trivial-file-clear.sh` | 10 |
| 4 | `Task\|Subagent\|Agent` | `subagent-stop-enforcement.sh` | 10 |
| 5 | `Task\|Subagent\|Agent` | `review-fix-ladder-guard.sh` | 10 |
| 6 | `Skill\|Bash\|exec_command` | `subagent-stop-enforcement.sh` | 10 |
| 7 | `Skill` | `semantic-compress.sh` | 30 |
| 8 | `Skill\|Bash\|exec_command` | `record-skill.sh` | 10 |
| 9 | `Skill\|Bash\|exec_command` | `record-quality-gate.sh` | 10 |
| 10 | `Skill\|Bash\|exec_command` | `flow-advance.sh` | 15 |
| 11 | `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | `phase-lock-heartbeat.sh` | 10 |
| 12 | `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | `dev-cycle-check.sh` | 15 |
| 13 | `.*` | `compliance-status.sh` | 15 |
| 14 | `.*` | `timeout-check.sh` | 10 |
| 15 | `Bash\|exec_command` | `completion-audit.sh` | 15 |
| 16 | `Bash\|exec_command` | `pr-traceability.sh` | 10 |
| 17 | `Bash\|exec_command` | `session-log-init.sh` | 10 |
| 18 | `Bash\|exec_command` | `ci-status-check.sh` | 30 |
| 19 | `Bash\|exec_command` | `record-graphify-query.sh` | 10 |
| 20 | `Bash\|exec_command` | `record-agentmemory-usage.sh` | 10 |
| 21 | `Bash\|exec_command` | `record-token-compression-usage.sh` | 10 |
| 22 | `Bash\|exec_command` | `record-leanctx-usage.sh` | 10 |
| 23 | `Bash\|exec_command` | `record-site-session.sh` | 10 |
| 24 | `mcp__.*screenshot.*\|browser_take_screenshot\|MCP` | `record-site-visual-evidence.sh` | 10 |
| 25 | `MCP` | `record-leanctx-usage.sh` | 10 |
| 26 | `MCP` | `record-recommended-mcp.sh` | 10 |
| 27 | `mcp__.*agentmemory.*\|mcp__.*graphify.*\|mcp__.*lean-?ctx.*` | `record-leanctx-usage.sh` | 10 |
| 28 | `mcp__.*agentmemory.*\|mcp__.*graphify.*\|mcp__.*lean-?ctx.*` | `record-recommended-mcp.sh` | 10 |

### PostToolUseFailure

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `Task\|Subagent\|Agent` | `review-fix-ladder-guard.sh` | 10 |

### SubagentStart

When a subagent starts.

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `.*` | `subagent-start.sh` | 10 |

### Stop

When the agent tries to end its turn; a hook can block the stop.

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `.*` | `review-fix-ladder-guard.sh` | 10 |
| 2 | `.*` | `stop-check.sh` | 15 |
| 3 | `.*` | `outcomes-check.sh` | 10 |
| 4 | `.*` | `instruction-ledger-gate.sh` | 10 |
| 5 | `.*` | `site-regression-gate.sh` | 120 |
| 6 | `.*` | `live-publish-evidence-gate.sh` | 15 |
| 7 | `.*` | `v-loop-rollup-gate.sh` | 15 |
| 8 | `.*` | `site-visual-evidence-gate.sh` | 15 |
| 9 | `.*` | `subagent-stop-enforcement.sh` | 10 |
| 10 | `.*` | `phase-lock-release.sh` | 10 |

### SubagentStop

When a subagent finishes.

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `.*` | `stop-check.sh` | 15 |
| 2 | `.*` | `outcomes-check.sh` | 10 |
| 3 | `.*` | `instruction-ledger-gate.sh` | 10 |
| 4 | `.*` | `site-regression-gate.sh` | 120 |
| 5 | `.*` | `phase-lock-release.sh` | 10 |

### UserPromptSubmit

Before each user prompt is processed; hooks add context or record the requested route.

| # | Matcher | Script | Timeout |
|---|---------|--------|---------|
| 1 | `.*` | `record-requested-skill.sh` | 10 |
| 2 | `.*` | `prompt-reminder.sh` | 10 |
| 3 | `.*` | `outcomes-check.sh` | 10 |
| 4 | `.*` | `instruction-ledger-gate.sh` | 10 |
| 5 | `.*` | `record-site-session.sh` | 10 |
| 6 | `.*` | `subagent-stop-enforcement.sh` | 10 |
| 7 | `.*` | `review-fix-ladder-guard.sh` | 10 |
| 8 | `.*` | `record-quality-gate.sh` | 10 |

## Hook scripts

| Script | Registered on | Purpose |
|--------|---------------|---------|
| `agent-delegation-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | While an `/sb:agent-*` delegation is active, blocks parent-session edits. |
| `agentmemory-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in (`recommended_tools.agentmemory`): requires a recent agentmemory capture/retrieval before substantive work. |
| `alumnium-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in (user consent to Alumnium): checks that the Alumnium MCP server is wired before browser/visual work (browser-test edits and browser-tool commands only). |
| `ci-status-check.sh` | PreToolUse `Bash\|Skill\|exec_command\|mcp__.*`; PostToolUse `Bash\|exec_command` | Checks the latest GitHub Actions run for the branch. Pre: blocks `git push`, `gh pr create/merge` and `gh release create` while CI failed or was cancelled. Post: warns after `git commit`. CI-fix commits and the `ci-red-override` flag bypass it. |
| `completion-audit.sh` | PreToolUse `Bash\|Skill\|exec_command\|mcp__.*`; PostToolUse `Bash\|exec_command` | Two-tier delivery gate. Commits, pushes and commit plumbing need `skills.required_planning`; `gh pr create/merge`, deploy commands and `gh release create` need `skills.required_deploy` plus the release gates (live matrices, quality-gate markers, RC matrix, green CI on the release commit). |
| `compliance-status.sh` | PostToolUse `.*` | Prints workflow progress (flow N/M, or recorded-skill count) after every tool call. Informational only. |
| `compression-marker-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Blocks writes whose new content contains a LeanCTX compression artifact (a line starting with `[lean-ctx:` or a `.plan.md [NL]` header, i.e. pasted `ctx_read` output). Sentences that mention the marker, removing a marker, files under `docs/` and files that already contain the marker are allowed. |
| `context-mode-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in (`recommended_tools.context_mode`): checks Context Mode install and MCP/hook wiring. |
| `context-mode-read-deny.sh` | PreToolUse `Read\|Grep` | Opt-in (user consent to Context Mode, installed and wired): redirects the first full Read/Grep of a file larger than 5 KB to the sandboxed ctx_* tools; repeating the Read is allowed. |
| `debug-dump.sh` | PreToolUse `.*` | Debug only: when the `debug-dump` flag file exists in the runtime state dir, appends each PreToolUse payload to `hook-dump.jsonl` there. Never blocks. |
| `dependency-skill-check.sh` | PreToolUse `Skill` | Inert compatibility stub: every path allows, it enforces nothing. Kept so the Skill matcher surface stays stable; forbidden execution modes are blocked by `forbidden-skill-check.sh`. |
| `dev-cycle-check.sh` | PreToolUse `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*`; PostToolUse `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | Planning-floor gate: blocks source edits (file tools, `NotebookEdit`, MCP file writes, apply_patch, and shell writes resolved by the shell analysis) until workflow admission or the `required_planning` skills are recorded. Enforces nothing outside an SB project. Also blocks file-tool edits under the host plugin cache and the host plugin registry and shell writes it can see by name. It does not predict what other shell commands write: at every decision it verifies the keyed integrity record (`hooks/lib/integrity.sh`) of the skill state, the trivial marker, the contract and instruction files and reads the required lists and the trivial bypass from the record, so a change made any other way falls back to the strict defaults. patch / git apply / git am are tree writes that need the planning floor. Prints one JSON document per call; PostToolUse only invalidates the fresh-test-run record. |
| `flow-advance.sh` | PostToolUse `Skill\|Bash\|exec_command` | Advances the autonomous orchestrator flow queue after a skill or tracked command completes. |
| `forbidden-skill-check.sh` | PreToolUse `Bash\|Skill\|exec_command` | Blocks forbidden skills (the Skill tool or the Codex `invoke-skill` adapter): the built-in list (`executing-plans`, `subagent-driven-development`) plus `skills.forbidden`. |
| `graphify-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in (`recommended_tools.graphify`): requires a recent Graphify query before substantive work. |
| `industry-tooling-hint.sh` | PreToolUse `Bash\|exec_command` | Optional reminders about industry tooling for shell commands; active only when `hooks.industry_tooling.enabled` is true. |
| `instruction-file-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | Blocks creating a brand-new root `CLAUDE.md` or `AGENTS.md` (any case) with the file tools, MCP file-write tools, apply_patch or shell writes (unreadable commands are refused); existing files may be reconciled in place. |
| `instruction-ledger-gate.sh` | Stop `.*`; SubagentStop `.*`; UserPromptSubmit `.*` | Maintains the nested per-session instruction ledger; at Stop, blocks while ledger items remain open. |
| `leanctx-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in (`recommended_tools.leanctx`): checks LeanCTX install, wiring and usage freshness. |
| `live-publish-evidence-gate.sh` | Stop `.*` | At Stop, after a site push or a LIVE claim, requires live-page evidence for the current HEAD, written by `scripts/site-live-evidence.sh` (profile projects only). |
| `orchestrator-directive-guard.sh` | PreToolUse `Task\|Subagent\|Agent`; PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Orchestrator parent mode: blocks edits, shell commands and Task spawns until the skill named by the pending directive has been invoked. |
| `outcomes-check.sh` | Stop `.*`; SubagentStop `.*`; UserPromptSubmit `.*` | Tracks the per-prompt outcome checklist; at Stop, blocks while outcomes are incomplete. |
| `phase-archive.sh` | PreToolUse `Bash\|Skill\|exec_command\|mcp__.*` | Archives `.planning/phases/` directories before a real `phases clear` invocation (or a shell delete of the whole phases directory) runs; never skips new phases when an earlier archive exists. Fails closed: if archiving fails, the clear is denied. |
| `phase-lock-claim.sh` | PreToolUse `Edit\|Write\|MultiEdit\|apply_patch` | Claims the `.planning/phases/<NNN>/` lock (via `scripts/phase-lock.sh` (plugin root)) before a session edits a phase's files. |
| `phase-lock-heartbeat.sh` | PostToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Refreshes heartbeats for the phase locks this session holds (throttled to once per 5 minutes per phase). |
| `phase-lock-release.sh` | Stop `.*`; SubagentStop `.*` | Releases this session's phase locks at Stop. A SubagentStop that carries an agent_id releases nothing, so a finishing subagent never drops its parent session's locks. Never blocks. |
| `planning-file-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | Blocks direct edits to SB-managed planning artifacts (`.planning/ROADMAP.md`, `STATE.md`, phase `*-PLAN.md`/`*-SUMMARY.md`, ...) by the file tools (and MCP file-write tools), every apply_patch path and shell writes (a copy, extract or move over a directory that holds them included; unreadable commands are refused); they change only through the owning SB skill. Overrides are the user's: `planning-edit-override` is created from a terminal, and `roadmap-edit-override` works only while `sb:phase` or `sb:undo` is recorded. `.planning/REQUIREMENTS.md` alone may be written with a file tool by its owner, `sb:spec` or `sb:ingest`, while that skill is the one invoked last (sealed by `record-skill.sh`). |
| `pr-traceability.sh` | PostToolUse `Bash\|exec_command` | After `gh pr create`, appends the spec traceability block to the PR body and records the PR URL in `SPEC.md`. |
| `prompt-reminder.sh` | UserPromptSubmit `.*` | Injects a compact compliance reminder (missing skills, active workflow position, opted-in tool notes) before each prompt. |
| `record-agentmemory-usage.sh` | PostToolUse `Bash\|exec_command` | Records a successful agentmemory CLI or loopback REST retrieval (run on its own) for the opt-in agentmemory gate. |
| `record-graphify-query.sh` | PostToolUse `Bash\|exec_command` | Records successful Graphify queries for the opt-in Graphify gate. |
| `record-leanctx-usage.sh` | PostToolUse `Bash\|exec_command`; PostToolUse `MCP`; PostToolUse `mcp__.*agentmemory.*\|mcp__.*graphify.*\|mcp__.*lean-?ctx.*` | Records LeanCTX CLI/MCP usage for the opt-in LeanCTX gate. |
| `record-quality-gate.sh` | PostToolUse `Skill\|Bash\|exec_command`; UserPromptSubmit `.*` | Records completed pre-release quality stages in the trusted quality-gate ledger (`hooks/lib/quality-gate-ledger.sh`): on PostToolUse exit 0 for the stage validators (stage 1 launch review, stage 2 SENTINEL manifest, stage 4a both site freshness tests, stage 4b full suite rerun) and for the `security` skill when the sealed skill state proves completion; validator-only green runs record nothing and say why. On UserPromptSubmit, a first-line `SB APPROVE <stage> <sha-prefix>` from the owner appends an approval entry bound to that sha in the ledger only, never in the skill state file. |
| `record-recommended-mcp.sh` | PostToolUse `MCP`; PostToolUse `mcp__.*agentmemory.*\|mcp__.*graphify.*\|mcp__.*lean-?ctx.*` | Records agentmemory and Graphify MCP retrieval calls (from the tool's own server) for the opt-in gates. |
| `record-requested-skill.sh` | UserPromptSubmit `.*` | Records the SB route requested in the user prompt (for example `/sb:feature`) in the state file. |
| `record-site-session.sh` | PostToolUse `Write\|Edit\|MultiEdit\|apply_patch`; PostToolUse `Bash\|exec_command`; UserPromptSubmit `.*` | Records edits under the profile's site directory (file tools, notebooks, MCP writes, shell writes and shell commands that change the site tree) and, after the command ran, final-delivery pushes, so the site gates know a site session is active; inert without `site_profile`. |
| `record-site-visual-evidence.sh` | PostToolUse `mcp__.*screenshot.*\|browser_take_screenshot\|MCP` | Records the screenshot a browser MCP tool took (an image file under the project or a temporary directory, written after the latest site edit, bound to the session) as site visual evidence. |
| `record-skill.sh` | PostToolUse `Skill\|Bash\|exec_command` | Records completed skill invocations (host Skill tool, or `silver-bullet invoke-skill` receipts on Codex) in the state file. |
| `record-token-compression-usage.sh` | PostToolUse `Bash\|exec_command` | Records token-compression CLI usage (RTK) for the opt-in usage-freshness gate. |
| `review-fix-ladder-guard.sh` | SessionStart `startup\|clear\|compact`; PreToolUse `Task\|Subagent\|Agent`; PreToolUse `Edit\|Write\|MultiEdit\|apply_patch\|NotebookEdit`; PostToolUse `Task\|Subagent\|Agent`; PostToolUseFailure `Task\|Subagent\|Agent`; Stop `.*`; UserPromptSubmit `.*` | Review-fix-ladder guard, inert unless this session started or resumed a run: validates each ladder subagent spawn against its ticket, captures its result, protects encoder-owned artifacts, blocks Stop while a run is active, records a user-typed `RFL ABORT <run-id>`, and prints a fixed resume notice at session start. |
| `roadmap-freshness.sh` | PreToolUse `Bash\|exec_command` | Blocks a `git commit` (any form: `git -C`, `git add … && git commit`, `commit -a`, pathspecs) that brings in a phase `SUMMARY.md` whose `ROADMAP.md` checkbox is not ticked. |
| `rtk-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in (`recommended_tools.rtk`): checks RTK install, version and host hook wiring (it does not rewrite commands itself). |
| `semantic-compress.sh` | PostToolUse `Skill` | After phase skills, assembles a ranked context summary for the current phase goal (`semantic_compression` config). |
| `session-log-init.sh` | PostToolUse `Bash\|exec_command` | When the session mode is written, creates the `docs/sessions/` log skeleton; in autonomous mode starts the timeout sentinel. |
| `session-start` | SessionStart `startup\|clear\|compact`; SessionStart `resume` | Injects the core rules, resets branch- and worktree-scoped state, clears the trivial marker and stale gate files, and probes prerequisites (warns when `jq` is missing). |
| `site-chrome-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|apply_patch` | Blocks inline `<nav>`/`<footer>` in site HTML (chrome comes from the site's shared layout) and unmarked font edits in `site/tokens.css`; reads Edit, Write, MultiEdit and apply_patch content, not shell writes. |
| `site-preview-preflight.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Before writes under the profile's site directory (file tools and shell), checks that the profile's local preview server is healthy. |
| `site-regression-gate.sh` | PreToolUse `Bash\|exec_command`; Stop `.*`; SubagentStop `.*` | Runs the profile's committed site regression scripts at Stop and before a real `git push` when the site was edited in the session. |
| `site-visual-evidence-gate.sh` | Stop `.*` | At Stop, requires a browser screenshot taken after the latest edit of an active site session. |
| `spec-floor-check.sh` | PreToolUse `Bash\|Skill\|exec_command` | Spec floor: blocks `sb:plan` (Skill tool or Codex `invoke-skill`) without a minimum viable `SPEC.md`; advisory for `sb:fast`. |
| `spec-session-record.sh` | SessionStart `startup\|clear\|compact` | Captures spec version and Jira ID from `.planning/SPEC.md` for `pr-traceability.sh`. |
| `stack-compression-coordinator.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command`; PreToolUse `Read\|Grep`; PreToolUse `WebFetch`; PreToolUse `MCP`; PreToolUse `mcp__.*lean-?ctx.*\|mcp__.*context[-_]mode.*` | Five-tool stack coordinator: routes Read/Grep/shell/WebFetch/MCP surfaces to their owning tool and blocks double compression. |
| `stop-check.sh` | Stop `.*`; SubagentStop `.*` | Stop/SubagentStop gate: blocks a task-complete declaration while `required_planning` skills are missing, and enforces doc-scheme finalization when `docs/doc-scheme.md` exists. |
| `subagent-start.sh` | SubagentStart `.*` | Injects the worker banner and tool requirements into subagent sessions. |
| `subagent-stop-enforcement.sh` | PreToolUse `Task\|Subagent\|Agent`; PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command`; PostToolUse `Task\|Subagent\|Agent`; PostToolUse `Skill\|Bash\|exec_command`; Stop `.*`; UserPromptSubmit `.*` | Tracks Task worker spawns and returns; at Stop, blocks a parent session whose workers ran but `sb:completion-audit` is not recorded. |
| `timeout-check.sh` | PostToolUse `.*` | Autonomous mode only: warns on wall-clock timeout and on 30/60/100 tool calls without a recorded skill. |
| `token-compression-tools-gate.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Opt-in: requires recent RTK usage before commits, PRs and releases (shell delivery commands only), and enforces the stack mutex. |
| `trivial-file-clear.sh` | PostToolUse `Write\|Edit\|MultiEdit\|apply_patch`; PostToolUse `Bash\|exec_command\|NotebookEdit\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | Deletes the legacy trivial-session marker after any file write. |
| `trivial-file-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|Bash\|apply_patch\|exec_command` | Blocks agents from creating the legacy trivial marker (any spelling of its path: `~`, `$HOME`, `cd` + relative, cp/mv/ln/tee/dd); small changes go through `/sb:fast`. |
| `uat-gate.sh` | PreToolUse `Bash\|Skill\|exec_command` | Blocks `sb:release` (Skill tool or Codex `invoke-skill`) and milestone completion when `UAT.md` is missing, failing or stale against the spec version. |
| `v-loop-rollup-gate.sh` | Stop `.*` | At Stop, blocks when active site-session V-loops lack evidence (derived from the state, never remembered). |
| `workflow-chain-guard.sh` | PreToolUse `Edit\|Write\|MultiEdit\|NotebookEdit\|Bash\|apply_patch\|exec_command\|mcp__.*(write\|edit\|create\|move\|rename\|patch\|replace\|delete\|append\|save\|insert\|copy\|upload\|apply\|_mv\|mv_\|_put\|put_\|update\|modify\|set_\|touch\|truncate\|unlink\|_rm\|rm_)[A-Za-z0-9_]*` | Inside a composed workflow (`.planning/workflows/<id>.md`), blocks implementation writes (file tools and shell writes into source) until the pre-execution chain is recorded; the planning skills' own artifacts (`.planning/**`, `docs/specs/**`) are never gated. |

## Other files in hooks/

These files are not registered in `hooks/hooks.json`.

| File | Role |
|------|------|
| `codex-hook-adapter.sh` | Codex adapter: `scripts/install-codex.sh` rewrites installed hook commands to run through it (`codex-hook-adapter.sh <event> --timeout <seconds> <hook>`); it buffers stdin/stdout, applies a budget just below the hook's own `hooks.json` timeout (override `SB_CODEX_HOOK_SUBPROC_TIMEOUT`), blocks a PreToolUse/Stop/SubagentStop hook that times out or dies from a signal (fail closed) and never drops a hook's deny. |
| `core-rules.md` | Core enforcement rules that `session-start` injects into context. |
| `core-rules.sha256` | Integrity pin for `core-rules.md`, checked by `hooks/lib/core-rules-integrity.sh` before injection. |
| `hooks.json` | The registration manifest itself (Claude Code plugin format; Codex reads the same file from the plugin package). |
| `kay-project-hook-bridge.sh` | Project-level hook bridge for the Kay (Codex-compatible) runtime; the live-test harness registers it in `~/.kay/config.toml` (`tests/live/lib/kay-codex-isolation.sh`). It runs the tool hooks (and SessionStart hooks on session.start for the state reset); Kay has no Stop gating (see RUNTIME-COMPATIBILITY.md, Kay limits). |
| `run-hook.cmd` | Windows/Unix polyglot wrapper: `run-hook.cmd <script> [args]` finds Git for Windows bash (or bash on PATH) and runs the hook. |

## Shared libraries (hooks/lib/)

Hooks source these helpers; none of them is registered as a hook. Each file's header comment describes it.

- **Runtime paths and hook plumbing:** `runtime-paths.sh`, `hook-bootstrap.sh`, `hook-output.sh`, `hook-subproc-timeout.sh`, `hook-audit.sh`, `jq-gate.sh`, `tool-input.sh`, `tool-input/`, `shell-analysis.sh`, `path-canonical.sh`, `stop-coalesce.sh`, `ups-coalesce.sh`, `rtk-compat.sh`, `cert-bypass.sh`
- **Project activation, state and safety:** `sb-project-gate.sh`, `project-active.sh`, `branch-scope.sh`, `trivial-bypass.sh`, `nofollow-guard.sh`, `session-epoch.sh`, `plugin-cache-guard.sh`, `core-rules-integrity.sh`, `capability-tier.sh`, `enforcement-tier-gate.sh`, `prerequisite-probe.sh`, `check-sb-update.sh`, `session-ledger.sh`, `phase-path.sh`
- **Required skills and workflow tracking:** `required-skills.sh`, `skill-discovery.sh`, `workflow-utils.sh`, `quality-gates-mode.sh`, `prompt-classifier.sh`, `outcomes-gate.sh`, `instruction-ledger.sh`
- **Delivery gates:** `completion-audit/`, `artifact-substance-gate.sh`, `doc-scheme-gate.sh`, `evidence-schema-gate.sh`, `enterprise-policy.sh`, `github-run-list.sh`, `ci-decision.sh`, `e2e-matrix-routing.sh`
- **Orchestrator, delegation and review ladder:** `orchestrator-directive.sh`, `orchestrator-event-log.sh`, `orchestrator-parent.sh`, `orchestrator-scheduler.sh`, `orchestrator-skill-atom.sh`, `orchestrator-state.sh`, `agent-delegation-state.sh`
- **Opt-in recommended tools (five-tool stack):** `recommended-tools.sh`, `recommended-tools-registry.sh`, `graphify-gate.sh`, `agentmemory-gate.sh`, `alumnium-gate.sh`, `context-mode-gate.sh`, `context-mode-read-deny.sh`, `leanctx-gate.sh`, `rtk-gate.sh`, `token-compression-tools-gate.sh`, `stack-compression-coordinator.sh`, `stack-optimizer.sh`, `graphify-am-global.sh`, `rtk-cm-global.sh`
- **Site sessions:** `site-session.sh`
- **Other:** `agent-writes.sh`, `contract-unlock.sh`, `integrity-anchor.sh`, `integrity.sh`, `opt-in-gate.sh`, `orchestrator-io.sh`, `plain-read-only.sh`, `planning-floor.sh`, `quality-gate-ledger.sh`, `session-key.sh`, `skill-gates.sh`, `state-seal.sh`, `tool-path-fields.sh`, `user-consent.sh`

`hooks/lib/completion-audit/` holds the modules `completion-audit.sh` sources (command classification, planning tier, deploy tier, change class, gate runners, state helpers). `hooks/lib/tool-input/` holds the Python helpers `tool-input.sh` calls to parse tool payloads (command strings, write targets, patch paths, RTK unwrapping); they share `shell_analysis.py`, the shell-command analyzer that `shell-analysis.sh` loads with `sb_tool_input_load` (delivery actions and tier, read-only verdict, write targets, opaque and unseen parts); completion-audit loads it once per call, the other gates start it through the accessors until they adopt the load.
