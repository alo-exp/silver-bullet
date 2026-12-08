---
name: "sb:update"
title: "Update"
description: "This skill should be used when the user runs `/sb:update` or asks to update Silver Bullet — checks GitHub for the latest release, shows the changelog since the installed version, and installs the update after confirmation."
version: 0.1.0
---

# /sb:update — Update Silver Bullet

**Plugin root**: `PLUGIN_ROOT` is the Silver Bullet plugin root, the installed Silver Bullet package `$HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/current` (this skill is installed at `$HOME/.codex/skills/sb-update/SKILL.md`; use that package directory as `PLUGIN_ROOT`). Run Silver Bullet scripts and read its templates through `${PLUGIN_ROOT}`, never relative to the project working directory: a downstream project does not contain them.

Check GitHub for the latest Silver Bullet release, display what changed since your installed version, and install the update.

## Process

### Step 1: Read installed version

Read `$HOME/.codex/plugins/installed_plugins.json`. Try these keys in order:

- `silver-bullet@alo-labs` (primary host / host marketplace)
- `silver-bullet@alo-labs-codex` (Codex marketplace)
- `silver-bullet@silver-bullet` (legacy installation)

Use the first key that exists; read its `version` field (e.g. `0.24.1`). If none exist, treat installed version as `0.0.0`.

Display:
```
## Silver Bullet Update

Checking for updates...
**Installed:** vX.Y.Z
```

### Step 2: Check latest version from GitHub

```bash
curl -fsSL https://api.github.com/repos/alo-exp/silver-bullet/releases/latest \
  | jq -r '.tag_name' | sed 's/^v//'
```

If the curl fails or returns empty, output:
```
Couldn't check for updates (offline or GitHub unavailable).

To update manually: reinstall via the active host's plugin manager or package refresh path, or clone from https://github.com/alo-exp/silver-bullet
```
Then exit.

**Validate the version string before proceeding.** After extracting `$LATEST`, verify it is a valid semver (`MAJOR.MINOR.PATCH` — digits only, no pre-release suffix):

```bash
if [[ -z "$LATEST" ]] || ! [[ "$LATEST" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "GitHub returned an unexpected version string: '${LATEST:-<empty>}'"
  echo "Expected semver format (e.g. 0.23.6). Aborting to prevent path/ref corruption."
  exit
fi
```

If validation fails, output the message above and exit. Do not proceed — passing a malformed version string to the marketplace install command can cause an incorrect or failed install.

### Step 3: Compare versions

Parse both as semver (MAJOR.MINOR.PATCH) and compare numerically.

**If installed == latest:**
```
## Silver Bullet Update

**Installed:** vX.Y.Z
**Latest:** vX.Y.Z

You're already on the latest version.
```
Exit.

**If installed > latest (dev build):**
```
## Silver Bullet Update

**Installed:** vX.Y.Z
**Latest:** vA.B.C

You're ahead of the latest release (development build).
```
Exit.

### Step 4: Fetch changelog and confirm

Fetch the changelog:
```bash
curl -s https://raw.githubusercontent.com/alo-exp/silver-bullet/main/CHANGELOG.md
```

Extract entries between the installed version and the latest version (inclusive of latest, exclusive of installed). Show all intermediate versions.

Display:
```
## Silver Bullet Update Available

**Installed:** vX.Y.Z
**Latest:** vA.B.C

### What's New
────────────────────────────────────────────────────────────

[extracted changelog entries]

────────────────────────────────────────────────────────────

⚠️  **Note:** The update installs the new release via the active host's marketplace or package manager.
On hosts without live Bash rewrite, use the repo's host package refresh path instead of the primary host marketplace command.
Your project files (project instruction file, silver-bullet.md, hooks, config) are never
touched during Steps 1–8 — only the active host's plugin cache and registry are updated.
See **Step 9** for optional project scaffolding migration.
```

Ask the user directly:
- Question: "Proceed with update to vA.B.C?"
- Options:
  - "A. Yes, update now" — install via marketplace and clean up stale entries
  - "B. No, cancel" — exit without changes

If user cancels, exit.

### Step 5: Install the update

Run the host-appropriate install command. Silver Bullet is a **plugin**, not an MCP server — install it through the host's plugin manager:

```bash
# the active host agent / task host (plugin host): run inside the agent, not the shell
/plugin install alo-exp/silver-bullet
# Codex host: ./scripts/install-<runtime>.sh --purge-legacy-skills
```

If the command fails (non-zero exit code), display the error output and exit without proceeding to cleanup:

```
Update failed. The host install did not complete successfully.
Please try again or install manually via the active host's plugin manager or package refresh path.
```

Do not modify the registry or attempt cleanup if the install step fails.

### Step 6: Remove stale legacy entries

After the marketplace install succeeds, clean up any residual legacy installations.

**6a. Remove stale registry entry:**

Check whether `installed_plugins.json` contains the legacy `silver-bullet@silver-bullet` key. If it does, remove it atomically:

```bash
REG="$HOME/.codex/plugins/installed_plugins.json"
if jq -e '.plugins["silver-bullet@silver-bullet"]' "$REG" > /dev/null 2>&1; then
  TMP="$(mktemp "${REG}.XXXXXX")"
  jq 'del(.plugins["silver-bullet@silver-bullet"])' "$REG" > "$TMP" && mv "$TMP" "$REG"
fi
```

**6b. Remove stale cache directory:**

Check whether `$HOME/.codex/plugins/cache/silver-bullet/silver-bullet/` exists. If it does, remove it:

```bash
if [[ -z "$HOME" ]]; then
  echo "WARNING: HOME is unset — skipping stale cache cleanup."
else
  STALE_CACHE="$HOME/.codex/plugins/cache/silver-bullet/silver-bullet"
  if [[ -d "$STALE_CACHE" && ! -L "$STALE_CACHE" && "$STALE_CACHE" == "${HOME}/"* ]]; then
    rm -rf "$STALE_CACHE"
  fi
fi
```

Do NOT remove `$HOME/.codex/plugins/cache/silver-bullet/alo-labs/` — that is the newly installed version.

If either cleanup step fails, log the error but do not abort — the install already succeeded.

### Step 7: Display result

```
╔═══════════════════════════════════════════════════════════╗
║  Silver Bullet Updated: vX.Y.Z → vA.B.C                   ║
╚═══════════════════════════════════════════════════════════╝

Installed via the active host's package manager / marketplace (silver-bullet@alo-labs).

⚠️  Restart the host coding agent to pick up the new skills and hooks.

[View full changelog](https://github.com/alo-exp/silver-bullet/blob/main/CHANGELOG.md)
```

### Step 8: Ensure Optimax

Run this before the recommended-tools reconciliation below. It never fails the update; see `docs/OPTIMAX.md`.

```bash
source "${PLUGIN_ROOT}/hooks/lib/runtime-paths.sh"   # detects the host: Codex, OpenCode, Pi, ...
SB_HOST="$SB_RUNTIME_NAME"
source "${PLUGIN_ROOT}/scripts/lib/optimax.sh"
sb_optimax_detect "$SB_HOST"        # JSON; .state is installed|missing|below_floor|unknown|unsupported
```

- `installed`: run `sb_optimax_stack_verify "$SB_HOST"` (read-only) and report it; on `failed` or `unverified` give its `hint`.
- `missing` or `below_floor`: ask the user (the questions UI) whether to install or update Optimax. On yes run `sb_optimax_install "$SB_HOST" --yes` (or with `--update`), then tell the user to run `/optimax:context-stack` (Codex: `$context-stack`). On no, print `sb_optimax_command_text "$SB_HOST"` and continue.
- `unknown`: say so in one line and continue. `unsupported` (Optimax runs only on Claude Code and Codex): say so in one line, install nothing, continue.

Never pass `--yes` to an Optimax stack command and never run a mutating `stack.py` command (`install`, `update`, `wire`, `repair`, `retire`, `migrate`) from Silver Bullet; the only one it runs is the read-only `verify --json`.

Silver Bullet itself no longer installs, wires or gates Graphify, agentmemory, LeanCTX, RTK or Context Mode (removed in 0.55.0). Tell a user upgrading from an earlier version that they can remove what an older Silver Bullet set up for RTK and Context Mode with Optimax's `stack.py retire` (Claude Code and Codex) or `bash "${PLUGIN_ROOT}/scripts/cleanup-legacy-stack.sh"` (OpenCode and Pi); never run either for them.

### Step 8a: Host snapshot reconciliation (after plugin update)

Re-run the host installer from the updated plugin checkout (`bash "${PLUGIN_ROOT}/scripts/install-claude.sh"` or `bash "${PLUGIN_ROOT}/scripts/install-codex.sh"`), then reconcile the opt-in tools Silver Bullet still manages (Alumnium and search-cli; consented tools only):

```bash
source "${PLUGIN_ROOT}/hooks/lib/runtime-paths.sh"   # detects the host
SB_HOST="$SB_RUNTIME_NAME"
bash "${PLUGIN_ROOT}/scripts/reconcile-recommended-tools.sh" --project-root "$(pwd)" --host "$SB_HOST" --mode apply --scope all --entry-point update --format text
```

Then verify (read-only):

```bash
bash "${PLUGIN_ROOT}/scripts/reconcile-recommended-tools.sh" --project-root "$(pwd)" --host "$SB_HOST" --mode verify --scope all --format text
```

### Step 9: Project scaffolding migration (opt-in)

After plugin install succeeds, compare the **project's** `.silver-bullet.json` `config_version` to `${PLUGIN_ROOT}/templates/silver-bullet.config.json.default`.

**If project version is older** (minor/patch behind template):

Display a migration summary (new fields since the user's version: `recommended_tools`, `hooks.evidence_schema`, `multi_agent`, `orchestrator_mode`, etc.).

Ask the user:
- **A) Migrate project scaffolding now** — run structural + instruction refresh
- **B) Skip (plugin only)** — warn that dogfood may stay on stale enforcement

**On A:**
1. Invoke **`/sb:migrate`** — workflow tracker, orchestrator parent mode, config defaults merge.
2. Invoke **`/sb:init`** in **update mode** — refresh `silver-bullet.md` from template, remove duplicate SB hook copies from the host settings, conflict detection.
3. Bump `config_version` in `.silver-bullet.json` (preserve user customizations).
4. Run **`/sb:doctor`** automatically; surface every FAIL for inline fix.

**On B:** Warn that hooks, template parity, and orchestrator rules may not match the installed plugin until migration runs.

**Note:** Step 9 is the only path that touches project files during `/sb:update`. Steps 1–8 still update only the host plugin cache/registry.
