---
name: "sb:doctor"
title: "Doctor"
description: "This skill should be used when the user runs `/sb:doctor` or `/sb:doctor` (alias) or asks to audit whether the local Silver Bullet installation and project activation are correct for the active host — run before `/sb:init` update, after `/sb:update`, and during CI diagnostics."
aliases: ["sb:doctor"]
version: 0.2.0
---

# /sb:doctor — Install and Activation Audit

**Plugin root**: `PLUGIN_ROOT` is the Silver Bullet plugin root, the installed Silver Bullet package `$HOME/.codex/plugins/cache/alo-labs-codex/silver-bullet/current` (this skill is installed at `$HOME/.codex/skills/sb-doctor/SKILL.md`; use that package directory as `PLUGIN_ROOT`). Run Silver Bullet scripts and read its templates through `${PLUGIN_ROOT}`, never relative to the project working directory: a downstream project does not contain them.

`/sb:doctor` is an alias of `/sb:doctor`. Both resolve to `${PLUGIN_ROOT}/scripts/sb-doctor.sh` and forward `--fix` / `--dry-run`. Do not implement a second doctor.

Audits whether local SB installation is correct for the active host and whether the current project is on the current enforcement surface. **Default and `--deep` are read-only.** Repair requires `--fix=SCOPE`.

## When to Use

- Before Wave 1+ implementation work or after `/sb:update`
- When hooks appear inactive or plugin version is stale
- After migrating a project with `/sb:migrate` + `/sb:init` update mode
- When an opted-in tool (Alumnium, search-cli) is missing or misconfigured

## Process

### Step 1: Run the doctor script

From the project root (or pass an explicit path):

```bash
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh"
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --dry-run       # reconciler plan only — no writes
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=local     # project-scope repair via reconciler doctor-fix
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=host      # host hooks and MCP (user runs it and confirms)
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=packages  # package installs only (user confirms)
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix           # same as --fix=all (user confirms)
```

JSON output (schema 2.0.0 — includes full reconciler component evidence):

```bash
SB_DOCTOR_FORMAT=json bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh"
```

### Step 2: Interpret results

| Level | Meaning |
|-------|---------|
| **PASS** | Check satisfied |
| **WARN** | Non-blocking; remediation listed (suspended opt-in, advisory evidence) |
| **FAIL** | Must fix before relying on SB enforcement |

**Overall PASS** requires zero FAIL lines. WARN is allowed.

**D10 checks** use `${PLUGIN_ROOT}/scripts/reconcile-recommended-tools.sh` for the opt-in tools Silver Bullet still manages: Alumnium and search_cli. Per-tool IDs: `D10-alumnium`, `D10-search_cli`. When a tool is not opted in (no consent, `docs/CONSENT.md`), its `D10-*` check is PASS N/A (pending/disabled). Graphify, agentmemory and LeanCTX belong to Optimax and are checked by D23; RTK and Context Mode are no longer part of Silver Bullet.

When a tool is opted in on a supported host, default `sb-doctor` D10 verifies **installation and configuration** (not live MCP session tools). CONFIGURED (MCP key) is not LIVE (this-chat tools). PATH-only is not Health PASS.

#### D10 F4 coverage table

| tool | class | Setup | Health | Diagnosis | `--fix` action | N/A rule | host support | docs_pin |
|------|-------|-------|--------|-----------|----------------|----------|--------------|----------|
| alumnium | extra-tool (host) | CLI `alumnium`; MCP `alumnium` / `user-alumnium` (`npx -y alumnium mcp`). | CLI+MCP. Vendor `alumnium doctor` if non-interactive. | `D10-alumnium`, `missing_cli`, `vendor_skip` | `--fix=host` | not opted in → PASS N/A | Claude, Codex | docs/ALUMNIUM.md |
| search_cli | extra-tool (packages) | Registry-pinned Homebrew `paperfoot/tap/search-cli` 0.9.0. Never merge project `install_commands`. `required_when_enabled: false`. | PATH **plus** non-secret `search --version`. Provider-missing is WARN (`provider_missing`) on ready Health. | `D10-search_cli`, `missing_cli`, `provider_missing`, `version_drift`, `unsupported_package_manager` | `--fix=packages` upgrades older to pin; must not downgrade newer | `enabled_by_user` null/false → PASS N/A. Never FAIL; do not scaffold the key. | Claude + Codex | https://github.com/paperfoot/search-cli/blob/v0.9.0/README.md@v0.9.0 (formula https://github.com/paperfoot/homebrew-tap/blob/main/Formula/search-cli.rb@0.9.0) |

An unknown `recommended_tools` key → WARN `unknown_key` and doctor exit **nonzero**; other components are not FAIL-poisoned. Unknown component id → PASS N/A reason `unsupported`; no installer; no `--fix` suggestion. The keys of the tools Silver Bullet managed before 0.55.0 (`graphify`, `agentmemory`, `rtk`, `context_mode`, `leanctx`) are ignored.

**CONFIGURED ≠ LIVE:** MCP keys in the host MCP config prove **configuration**, not that the host has loaded those MCP tools in **this chat**. Do not treat bash `command -v` or a JSON key as live MCP.

### Step 3: Fix FAILs inline

```bash
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=local    # consent-scoped project repairs
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=host     # hooks and MCP merge
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=all      # bounded dependency-ordered convergence
```

| Check | Typical fix |
|-------|-------------|
| D2/D3 plugin stale | `/sb:update` or `bash "${PLUGIN_ROOT}/scripts/install-${SILVER_BULLET_RUNTIME}.sh"` |
| D4 hooks missing | Reinstall the plugin with `bash "${PLUGIN_ROOT}/scripts/install-${SILVER_BULLET_RUNTIME}.sh"` (`/sb:init` §3.7.5 only removes duplicate hook copies and never adds hooks) |
| D6 config stale | `bash "${PLUGIN_ROOT}/scripts/sb-migrate-config.sh"` or `/sb:migrate` |
| D10-* opt-in tools | `bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=local|host|packages|all` |
| D13 manifest paths | Host install script for active runtime |
| D23 Optimax | none: the doctor prints the install or update command and `/optimax:context-stack` (Codex: `$context-stack`) for the user to run |

Log friction in `$HOME/.codex/.silver-bullet/sb-friction-log.md` when doctor surfaces hook or install issues.

### Step 4: Re-run until PASS

```bash
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" && echo "doctor PASS"
```

## Check catalog (D1–D17, D23 + D10-*)

- D1 `jq` on PATH
- D2 plugin registry version ≥ project template `config_version`
- D3 plugin cache `current` symlink + hooks manifest
- D4 host hooks manifest
- D5 project activation (`sb_initiated: true`)
- D6 `config_version` freshness
- D7 project `silver-bullet.md` carries every template section
- D9 workflow tracker
- **D10-*** reconciler results for the opt-in tools (Alumnium, search-cli)
- D11 hook smoke
- D12 `$HOME/.codex/.silver-bullet` writable
- D13 cross-host manifest paths + expected cache bundle
- D14 foreign agent namespaces in plugin cache
- D15 Claude agent description token budget (Claude only)
- D16 repo install surface
- D17 host-agnostic SB core
- D23 Optimax context stack (read-only: detect, minimum version 0.7.5, `stack.py verify`; WARN when missing, too old or failing, INFO when the CLI is unavailable or the host is not Claude Code or Codex; `--fix` never installs it; see `docs/OPTIMAX.md`)

```bash
bash "${PLUGIN_ROOT}/scripts/validate-host-install-surface.sh"
bash "${PLUGIN_ROOT}/scripts/validate-host-agnostic-core.sh"
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --dry-run
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=all
```

## Tests

```bash
bash tests/scripts/test-silver-doctor.sh
```
