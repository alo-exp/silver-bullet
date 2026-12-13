# Dual interaction modes for `/sb:agent-*`

Canonical spec for the interaction-modes plan (`agent_interaction_modes_17ed9bf7`). Implementation library: [`scripts/lib/agent-mode.sh`](../../scripts/lib/agent-mode.sh). Interactive ctl: [`scripts/agent-mode/ctl.sh`](../../scripts/agent-mode/ctl.sh).

## Modes

1. **Interactive** — parent drives the child TUI/session like a user (live follow-ups, `control/` fifos, `events.jsonl`).
2. **Non-interactive (NI)** — prompt in, result out; native one-shot (`claude --print`, `codex exec`, `pi -p` — with `--provider $PI_PROVIDER --model $PI_MODEL` only when those are set, otherwise Pi uses the user's default Pi model).

Permission `--mode permissive|strict` is orthogonal. `--delegation-mode` is orthogonal. Do not smash host `--mode` with interaction values (`mode-conflict`).

## Host choice for `/sb:agent-*`

The caller names the host (`/sb:agent-codex`, `/sb:agent-claude`, `/sb:agent-pi`); there is no model-family router any more. It was a review-fix-ladder encoder feature (`--default-host-route`), removed when the ladder moved to native read-only Claude subagents (`skills/silver-review-fix-ladder/SKILL.md`). Do not smash host `--mode` permission flags.

## Resolver (locked)

explicit pin > live session / continuity (D3) > classifier > NI.

- Session continuity **requires** interactive when requested mode is `auto`.
- Pin always wins, including over D3.
- Auto-selected NI that misses acceptance gets **one** interactive retry (D4).
- No silent interactive→NI downgrade when interactive is pinned or D4-mandatory.
- D3 TUI miss → `mode-unavailable` (not silent NI).
- Auto classifier-heuristic interactive + TUI miss → NI `tui-unavailable` plus `fallback_drop:<flag>` (I-66). That hop is **terminal NI** (not D4, I-67).

Shared flag: `--interaction-mode auto|interactive|non-interactive` (default `auto`). Aliases: `--interactive`, `--non-interactive`. Legacy: `--use-print`/`--use-exec` → NI pin; `--use-interactive` → interactive pin.

Env: `SB_AGENT_INTERACTION_MODE`. Concrete leftover env without argv pin → `mode-conflict` `leftover-env-pin`. CLI wins and unsets leftover env when argv pin/`--interaction-mode` is present.

## Artifacts

`.planning/agent-<host>/<task-id>/`

- `mode.json` `{requested, classified, resolved, reason[], turns?, wave_started_at?}` — both modes. `classified` is `null` when pinned. `turns`/`wave_started_at` interactive-only.
- `events.jsonl` + `control/` — interactive only (never NI).
- `session.json` `{status: live|dead, conversation_id, pid?, pid_started_at?, updated_at, turns?, wave_started_at?}`.
- Closed `reason[]`: `tui-unavailable` | `mode-unavailable` | `mode_fallback:interactive→non-interactive:<cause>:<via>` | `fallback_drop:<flag>` (`attach`|`control-dir`|`max-turns`|`auto-policy`) | `incomplete` | `result-missing` | `escalate-unavailable` | `escalated` | `d3-process-alive` | `d3-continue` | `d3-in-wave-cursor` | `classifier-interactive` | `classifier-ni` | `pin`.

## Host matrix

| Host | NI | Interactive |
|------|----|-------------|
| Claude | `claude --print` | expect PTY (`scripts/claude-interactive-invoke.expect`) |
| Codex | `codex exec` | Python PTY (`scripts/codex-interactive-invoke.py`) |
| Pi | `pi -p` (with `--provider $PI_PROVIDER --model $PI_MODEL` only when set; otherwise the user's default Pi model) | 2s TUI probe; else `tui-unavailable` / `mode-unavailable` |

## Ctl (interactive)

`scripts/agent-mode/ctl.sh send|key|snapshot|status|abort` over `control/cmd.fifo` + `reply.fifo`. `stop` is an alias of `abort`.

## AF-AGENT-DELEGATE

Seed fields: `interaction_mode`, `max_turns`, `max_wall_sec`, `idle_sec`, `attach`, `no_escalate`, `allow_mode_fallback`, `control_dir`, `auto_policy`. `{interaction_mode:auto, allow_mode_fallback:true}` is `fallback-not-pinned`.
