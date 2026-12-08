# Silver Bullet install — runtime `codex`

The context stack (Graphify, agentmemory, LeanCTX) is installed by Optimax, not by Silver Bullet:
see `docs/OPTIMAX.md`.

## Marketplace install

- Public `alo-labs/agent-plugins` marketplace (`alo-labs-codex` catalog) via
  `bash scripts/install-codex.sh --public-release`
- Dev: `bash scripts/install-codex.sh --purge-legacy-skills`

## Hook merge

None needed: Codex loads the plugin's own hooks, and `scripts/install-codex.sh` seeds their
trust. `scripts/lib/install-claude/merge-hooks.py` writes Claude settings only and declines a
Codex install path. Kay, which reads only `~/.codex/hooks.json`, gets the merge from
`install-codex.sh` (`KAY_HOME` set, or `SB_CODEX_MERGE_USER_HOOKS=1`).

## Runtime notes

- Keep prompts runtime-neutral; use the current approval model
- Refer to the project instruction file as AGENTS.md where applicable
