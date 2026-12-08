# Silver Bullet install — runtime `claude`

The context stack (Graphify, agentmemory, LeanCTX) is installed by Optimax, not by Silver Bullet:
see `docs/OPTIMAX.md`.

## Marketplace install

- Add marketplace `https://github.com/alo-labs/agent-plugins`
- `/plugin install silver-bullet@alo-labs`
- Or: `bash scripts/install-claude.sh`

## Hook merge

`python3 scripts/lib/install-claude/merge-hooks.py "$INSTALL_PATH"`

With the plugin installed, Claude Code runs `hooks/hooks.json` itself, so the merge only removes
SB copies from `settings.json` (they would run every hook twice). It registers hooks in
`settings.json` (`$CLAUDE_CONFIG_DIR`, default `~/.claude`) only for manual installs.

## Project instruction template

`scripts/lib/install-claude/templates/CLAUDE.md.base`
