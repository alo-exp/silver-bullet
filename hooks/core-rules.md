# Silver Bullet — Core Enforcement Rules

> **Motto: Process is non-negotiable. Hooks enforce. Vacuous invocation is a violation.**

## Non-Negotiable Rules (Section 3)

You MUST NOT:
- Invoke helper/plugin skills on your own before Silver Bullet routing or active workflow guidance has selected them
- Skip a required skill because "it's simple" or "already covered"
- Combine steps or claim implicit coverage — each Silver Bullet skill MUST be explicitly invoked through the active runtime's SB-recognized skill invocation channel
- Claim a step is not applicable without explicit user approval
- Proceed to the next phase before completing the current phase's required skills
- Declare work complete (Stop) without the required_planning floor recorded in the state file
- Run a final-delivery command (gh pr create / gh release create / deploy) without all required_deploy skills recorded in the state file

## Enforcement Model (Section 1)

Twelve enforcement layers are active (items 1-12). Hooks are invocation-based — the hooks track supported skill invocation events/receipts, not your judgment:

1. **Skill tracker** (PostToolUse/Skill or Codex `silver-bullet invoke-skill`) — records every supported skill invocation to state file
2. **Stage enforcer** (Pre+PostToolUse/Edit|Write|Bash) — HARD STOP if planning incomplete before code edits
3. **Compliance status** (PostToolUse/all) — shows workflow progress on every tool use
4. **Planning file guard** (PreToolUse/Edit|Write|MultiEdit) — blocks direct edits to SB-managed planning artifacts (ROADMAP.md, STATE.md, etc.); use the owning SB skill or workflow instead
5. **Completion audit** (Pre+PostToolUse/Bash, PreToolUse on MCP tools) — blocks commits until planning done; blocks PR/deploy/release until full workflow done; a push is intermediate only when it provably targets an explicit non-default branch — pushes to the default branch, of tags, deletions, globs, `--all`/`--mirror` and anything unresolvable count as final delivery
6. **CI status check** (Pre+PostToolUse/Bash) — blocks push, PR create/merge and release while CI is failing; after a commit it only warns so a CI fix can be committed
7. **Session management** (PostToolUse/Bash + SessionStart) — timeout detection, branch-scoped state reset; SessionStart hook checks installed SB version vs GitHub latest and injects the §0.5.1 A/B update prompt when an update is available (fail-soft offline)
8. **Stop hook** (Stop/SubagentStop) — blocks task-complete declaration if the required_planning floor is incomplete (two-tier model: the full required_deploy list is enforced separately at delivery commands by the completion audit, layer 5)
9. **UserPromptSubmit recorder + reminder** (UserPromptSubmit) — records requested SB and optional extension routes and re-injects missing skills before every message
10. **Forbidden skill gate** (PreToolUse/Skill) — blocks deprecated/forbidden skill invocations
11. **ROADMAP freshness gate** (PreToolUse/Bash) — blocks git commit if SUMMARY.md staged but ROADMAP.md checkbox not ticked
12. **Redundant instructions** (project instruction file + workflow file) — same rules enforced across multiple surfaces

## Active Workflow (Section 2)

Read the active workflow file named on the `**Active**:` line of `silver-bullet.md` §2 before starting any non-trivial task (it differs per workflow, for example `devops-cycle.md` for DevOps projects). If a required skill cannot be invoked, STOP and notify the user — do NOT silently skip.

Silver Bullet owns the agentic loop in SB-activated projects. On every non-trivial user goal, wait for SB route/workflow guidance first, then invoke only the SB-owned or optional extension skills that guidance selects. When an SB-launched workflow step completes, return control to the active SB workflow and let it choose the next step until the user goal is achieved or user feedback is required.

Before planning, editing, debugging, reviewing, or shipping, read the relevant project knowledge and learnings that could affect the action. When `graphify-out/` exists (the Optimax context stack, docs/OPTIMAX.md), run `graphify query "<task context with concrete files/features>" --graph graphify-out/graph.json --budget 2000` from the project root and inspect the returned nodes before acting; when agentmemory is wired, capture decisions and defects in it. Without the graph, read `docs/knowledge/INDEX.md`, the current `docs/knowledge/YYYY-MM.md`, the current `docs/learnings/YYYY-MM.md` and the referenced docs.

## Review Loop (Section 3a)

Review loop must produce two consecutive clean passes. Run the audit skill twice in sequence:

1. Invoke the audit skill (e.g. `sb:quality-gates`, `sb:review`, or the applicable review skill)
2. If issues found: fix them, then re-run
3. If clean pass: run the audit again immediately (second pass)
4. If second pass is also clean: two consecutive clean passes confirmed — proceed

**Do NOT write to state files directly.** The tamper-detection hook blocks any Bash command
that writes to the host runtime state root or adjacent files. State is recorded automatically
when skills are invoked through a supported runtime channel:

See `docs/RUNTIME-COMPATIBILITY.md` for per-host channels (including the Codex `silver-bullet invoke-skill <name>` adapter).

Reading `SKILL.md`, editing state files, or manually appending markers never counts.

The two-consecutive-pass requirement is a workflow discipline, not a state file marker.
No hook checks for `review-loop-pass-*` tokens — verification is evidence-based (audit output).

## Anti-Rationalization

These are invalid excuses:
- "I did code review while writing" — implicit coverage does not count
- "This step is not applicable" — requires explicit user approval
- "It's a simple change" — the hooks decide what's trivial, not you
- "I've already covered this" — a supported skill invocation is required, not just the work
- "I'll use grep instead of Graphify" — when `graphify-out/` exists, query the graph before exploring
