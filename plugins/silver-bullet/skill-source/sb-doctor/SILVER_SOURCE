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
- When five-tool stack reports drift, missing Graphify index, or MCP reload pending

## Process

### Step 1: Run the doctor script

From the project root (or pass an explicit path):

```bash
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh"
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --deep          # adds bounded expensive probes (Graphify MCP stdio handshake as WARN)
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --dry-run       # reconciler plan only — no writes
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=local     # project-scope repair via reconciler doctor-fix
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=host      # host hooks/MCP/routes (user runs it and confirms)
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
| **WARN** | Non-blocking; remediation listed (`reload_required`, suspended opt-in) |
| **FAIL** | Must fix before relying on SB enforcement |

**Overall PASS** requires zero FAIL lines. WARN is allowed.

**D10 checks** use `${PLUGIN_ROOT}/scripts/reconcile-recommended-tools.sh` for Graphify, agentmemory, RTK, Context Mode, LeanCTX, Alumnium (when opted in), search_cli (when opted in), and cross-tool route/heartbeat convergence. Per-tool IDs: `D10-graphify`, `D10-agentmemory`, `D10-rtk`, `D10-context_mode`, `D10-leanctx`, `D10-alumnium`, `D10-search_cli`, `D10-routes`. When Alumnium or search_cli is not opted in (`enabled_by_user` null/false), the matching `D10-*` check is PASS N/A (pending/disabled) — the default tree must not FAIL solely because those keys are unset.

When a tool is opted in (`enabled_by_user`) on a supported host, default `sb-doctor` D10 verifies **installation and configuration** (not live MCP session tools). CONFIGURED (MCP key / hook line) is not LIVE (this-chat tools). PATH-only is not Health PASS.

#### D10 F4 coverage table

| tool | class | Setup | Health | Diagnosis | `--fix` action | N/A rule | host support | docs_pin |
|------|-------|-------|--------|-----------|----------------|----------|--------------|----------|
| graphify | five-tool (project+host) | CLI + `graphify-mcp`; MCP `graphify`; real `graphify-out` index. No invented `graphify doctor`. | CLI+MCP+index. Skill vs package skew is WARN (`skill_package_skew`); `--fix` none (operator `graphify install`). PATH-only is not Health. | `D10-graphify`, `missing_cli`, `skill_package_skew` | `--fix=local` index; `--fix=host` MCP. Skew: none | not opted in → PASS N/A | Claude, Codex | docs/GRAPHIFY.md |
| agentmemory | five-tool (project+host) | CLI; MCP `agentmemory` / `user-agentmemory`; export dir. | HTTP health of the **opted-in** instance (identity). Health URL alone without identity is WARN (`health_identity_unproven`). | `D10-agentmemory`, `missing_cli` | `--fix=host` MCP; start server; scaffold export | not opted in → PASS N/A | Claude, Codex | docs/AGENTMEMORY.md |
| rtk | five-tool (host) | CLI; `min_version` 0.42.0; `rtk hook claude`; RTK before Context Mode; no LeanCTX shell rewrite. | CLI+version+hook. `min_version` below pin is FAIL. Vendor skip (`vendor_skip`) is not Health; remaining checks decide. | `D10-rtk`, `missing_cli`, `min_version`, `vendor_skip` | `--fix=host` | not opted in → PASS N/A | Claude, Codex hooks | docs/RTK.md |
| context_mode | five-tool (host) | Node `min_node_version` 22.5; CLI; MCP `context-mode` / `user-context-mode`; instruction fragment. No invented CLI `min_version` pin. | Node+CLI+MCP+vendor `CONTEXT_MODE_PLATFORM=<host> context-mode doctor` on default path. Node below pin → FAIL `min_version`/`node_version`. | `D10-context_mode`, `min_version`, `vendor_skip` | `--fix=host` | not opted in → PASS N/A | Claude, Codex | docs/CONTEXT-MODE.md |
| leanctx | five-tool (host) | CLI; MCP `leanctx` (or `lean-ctx` / `user-leanctx`); `lctx_` prefix; overlap MCP off. Never `lean-ctx init --agent *`. `min_version` 3.9.9. | CLI+version+MCP. Duplicate `leanctx` and `lean-ctx` keys → D10 FAIL `duplicate_key`. | `D10-leanctx`, `missing_cli`, `min_version`, `duplicate_key`, `vendor_skip` | `--fix=host` | not opted in → PASS N/A | Claude, Codex | docs/LEANCTX.md |
| alumnium | extra-tool (host) | CLI `alumnium`; MCP `alumnium` / `user-alumnium` (`npx -y alumnium mcp`). | CLI+MCP. Vendor `alumnium doctor` if non-interactive. | `D10-alumnium`, `missing_cli`, `vendor_skip` | `--fix=host` | not opted in → PASS N/A | Claude, Codex | docs/ALUMNIUM.md |
| search_cli | extra-tool (packages) | Registry-pinned Homebrew `paperfoot/tap/search-cli` 0.9.0. Never merge project `install_commands`. `required_when_enabled: false`. | PATH **plus** non-secret `search --version`. Provider-missing is WARN (`provider_missing`) on ready Health. | `D10-search_cli`, `missing_cli`, `provider_missing`, `version_drift`, `unsupported_package_manager` | `--fix=packages` upgrades older to pin; must not downgrade newer | `enabled_by_user` null/false → PASS N/A. Never FAIL; do not scaffold the key. | Claude + Codex | https://github.com/paperfoot/search-cli/blob/v0.9.0/README.md@v0.9.0 (formula https://github.com/paperfoot/homebrew-tap/blob/main/Formula/search-cli.rb@0.9.0) |
| cross_tool / D10-routes | derived (host) | SB mutex + ten route owners + heartbeat. | `no_five_tool_consent` → **PASS** (not PASS N/A, not WARN). Unsupported host → WARN; do not recommend `--fix=host`. Other drift FAILs. | `D10-routes`, `no_five_tool_consent`, `unknown_key` | `--fix=host` only for repairable drift | no five-tool consent → PASS | Claude + Codex for convergence | docs/code-intelligence-contract.md@b0f961d |

Opted-in unknown JSON key → WARN `unknown_key` and doctor exit **nonzero**; other components are not FAIL-poisoned. Unknown component id → PASS N/A reason `unsupported`; no installer; no `--fix` suggestion.

Omni / OmniRoute is planned WS7, not D10 Graphify — footnote only, not an F4 schema row. Future ids (`busy`, `provider_expired`) belong there, not this table.

**CONFIGURED ≠ LIVE:** MCP keys in the host MCP config and hook lines in the host hooks config prove **configuration**, not that the host has loaded those MCP tools in **this chat**. `reload_required` means config was written but this session has not proven tool liveness. Do not treat bash `command -v` or a JSON key as live MCP. `--deep` Graphify stdio handshake is WARN only.

### Step 3: Fix FAILs inline

```bash
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=local    # project index, export roots, consent-scoped repairs
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=host     # hooks, MCP merge, route ownership
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=all      # bounded dependency-ordered convergence
```

| Check | Typical fix |
|-------|-------------|
| D2/D3 plugin stale | `/sb:update` or `bash "${PLUGIN_ROOT}/scripts/install-${SILVER_BULLET_RUNTIME}.sh"` |
| D4 hooks missing | Reinstall the plugin with `bash "${PLUGIN_ROOT}/scripts/install-${SILVER_BULLET_RUNTIME}.sh"` (`/sb:init` §3.7.5 only removes duplicate hook copies and never adds hooks) |
| D6 config stale | `bash "${PLUGIN_ROOT}/scripts/sb-migrate-config.sh"` or `/sb:migrate` |
| D10-* five-tool | `bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" --fix=local|host|packages|all` |
| D10-routes drift | `--fix=host` or `bash "${PLUGIN_ROOT}/scripts/optimize-five-tool-stack.sh" --host claude --project-root "$(pwd)"` |
| D13 manifest paths | Host install script for active runtime |
| D20 stack mutex | `--fix` clears mutex + scaffolds agentmemory export root |
| D23 Optimax | none: the doctor prints the install or update command and `/optimax:context-stack` (Codex: `$context-stack`) for the user to run |

Log friction in `$HOME/.codex/.silver-bullet/sb-friction-log.md` when doctor surfaces hook or install issues.

### Step 4: Re-run until PASS

```bash
bash "${PLUGIN_ROOT}/scripts/sb-doctor.sh" && echo "doctor PASS"
```

## Check catalog (D1–D20, D23 + D10-*)

- D1 `jq` on PATH
- D2 plugin registry version ≥ project template `config_version`
- D3 plugin cache `current` symlink + hooks manifest
- D4 host hooks manifest
- D5 project activation (`sb_initiated: true`)
- D6 `config_version` freshness
- D7 project `silver-bullet.md` carries every template section
- D9 workflow tracker
- **D10-*** reconciler results (five-tool stack + Alumnium when opted in + D10-routes + optional D10-deep-*)
- D11 hook smoke
- D12 `$HOME/.codex/.silver-bullet` writable
- D13 cross-host manifest paths + expected cache bundle
- D14 foreign agent namespaces in plugin cache
- D15 Claude agent description token budget (Claude only)
- D16 repo install surface
- D17 host-agnostic SB core
- D20 stack compression mutex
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
