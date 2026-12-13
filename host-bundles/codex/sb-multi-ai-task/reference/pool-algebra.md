# Pool selection algebra (`multi-ai-task-v2`)

## Pool dimensions

| Dimension | Values | Mutex |
|-----------|--------|-------|
| Cursor pool (the cursor-agent backend; Cursor is a backend, not a host) | `none`, `default` | — |

Backends: `cursor` (the cursor-agent CLI), `codex` (Codex CLI, for `gpt-5.6-luna-medium`),
`claude` (Claude CLI, for `claude-opus-4.8-medium`). The default pool resolves through all three.

## Resolution order

1. Expand pools to canonical logical IDs.
2. If `--include-only` is present, replace the candidate set.
3. Normalise aliases to canonical IDs; a canonical ID and its alias count once (first
   occurrence wins).
4. Apply `--exclude` (exclusion wins over inclusion).
5. Apply GLM-5.2 subscription routing (below).
6. Reject an empty set and unknown IDs.

## Default dry-run (6 slots)

- Cursor: `default` → the six `cursor_default_pool` logical slots in
  `model-family-registry-v1.json`

## GLM-5.2 routing

GLM-5.2 is served only by the Cursor backend.

| Subscription | `glm-5.2` |
|--------------|-----------|
| `subscribed` / `auto` | Cursor pool |
| `unsubscribed` | Skipped — recorded in the run manifest / dry-run report as `skipped` with reason "no available backend"; never routed elsewhere, never an error |
| `unknown` | Block dispatch; offer declare / exclude / abort |

## Budget defaults

| Field | Default | Enforced in v1 |
|-------|---------|----------------|
| `max_agents` | 11 | Yes — before any worker starts (`--max-agents`) |
| `concurrency` | 6 | Yes — parallel worker bound (`--concurrency`) |
| `max_cost_usd` | 25.00 | Recorded only; the CLIs report no usage |
| `max_total_tokens` | 2000000 | Recorded only; the CLIs report no usage |

v1 reads budget values from CLI flags only; preferences files are not consulted.

`max_agents` counts unique resolved logical IDs once per run (phase repetitions and retries do not increment).
