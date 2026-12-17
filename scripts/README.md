# scripts/

Every executable in `scripts/`, grouped by purpose. Each file's header comment has the details and usage. Installed hooks and skills call many of these by path through the plugin root (`${CLAUDE_PLUGIN_ROOT}/scripts/...`), so do not move or rename a script without updating every caller; `tests/docs/test-doc-facts.sh` checks that this page lists every top-level script and no missing ones.

## Runtime CLI and workflow helpers

Called by skills and hooks while Silver Bullet runs in a project.

| Script | Purpose |
|--------|---------|
| `silver-bullet` | Runtime CLI; `silver-bullet invoke-skill <name>` records a skill invocation on hosts without a recordable Skill tool (Codex) |
| `workflows.sh` | Composed-workflow lifecycle helper for `.planning/workflows/<id>.md` |
| `verify-tests.sh` | The `verify-tests` gate: runs `verify_commands` or stack defaults, then writes the freshness marker |
| `semantic-compress.sh`, `tfidf-rank.sh` | Assemble a ranked context summary for the current phase goal (TF-IDF chunk ranking) |
| `extract-phase-goal.sh` | Print the current phase goal from `.planning/` |
| `stamp-interface-state.sh` | Create `.planning/interface/STATE.md` from its template |
| `silver-add.sh` | Fingerprint, dedupe and file findings for `sb:add` (local, GitHub or custom tracker) |
| `silver-scan.sh`, `silver-scan.py` | `sb:scan` engine: scan, file, record and reject deferred items |
| `resolve-instruction-ledger.sh` | Sanctioned writer for instruction-ledger leaf status (direct edits are blocked) |
| `review-fix-ladder.py`, `_review_fix_ladder_impl.py` | Native-subagent review-fix ladder encoder for `sb:review-fix-ladder` (rungs, run lifecycle, Policy C, hook entry) |
| `deploy-gate-snippet.sh` | Deploy gate snippet for project CI/deploy scripts; keeps a fallback `REQUIRED_DEPLOY` list CI compares with the template |

## Install, setup and tool stack

| Script | Purpose |
|--------|---------|
| `install-claude.sh`, `install-codex.sh` | Install or refresh Silver Bullet for one host (from this checkout, or `--public-release` from the marketplace) |
| `uninstall-cursor-legacy.sh` | One-time cleanup of what an older Silver Bullet left in the Cursor config directory (Cursor is no longer a supported host); `--dry-run` previews, nothing is installed |
| `install-recommended-tools-global.sh` | Always-on rules / instruction artifacts for the recommended tools |
| `reconcile-recommended-tools.sh` | Canonical five-tool reconciliation engine (Graphify, agentmemory, Context Mode, LeanCTX, RTK) |
| `sb-consent.sh` | Record and query your per-user consent (install, wire, enforce) for the opt-in tool stack; the store lives outside every repository (see [docs/CONSENT.md](../docs/CONSENT.md)) |
| `install-leanctx-sb.sh` | Host-aware LeanCTX install in library mode |
| `optimize-five-tool-stack.sh`, `optimize-rtk-context-mode.sh` | Apply the five-tool routed profile, or the RTK + Context Mode host optimization |
| `enable-alumnium.sh`, `enable-rtk-context-mode.sh` | Verify Alumnium, RTK and Context Mode install and wiring |
| `graphify-am-global-setup.sh`, `sb-optimize-stack.sh`, `sb-verify-synergy.sh` | Graphify + agentmemory global setup, optimization and synergy audit (`--write-setup-report` writes `SETUP_REPORT.md`) |
| `install-omniroute-launchagent.sh` | macOS LaunchAgent for the OmniRoute proxy |
| `start-minimax-openai-proxy.sh`, `minimax-openai-proxy.mjs` | Local proxy that fixes MiniMax responses for Alumnium |
| `prune-stale-claude-user-hooks.sh` | Remove stale Silver Bullet entries (SB hook scripts that no longer exist) from the Claude user settings; other hooks and files are never touched |

## Diagnostics and migration

| Script | Purpose |
|--------|---------|
| `sb-bootstrap.sh` | Onboarding probe with next steps |
| `sb-diagnostics.sh` | Capability tier, hook config, jq, Graphify, package version (`SB_DIAG_FORMAT=json`) |
| `sb-doctor.sh` | Install and project-activation audit behind `/sb:doctor` (`--deep`, `--dry-run`, `--fix=...`) |
| `sb-prerequisite-repair.sh` | Report-only prerequisite repair (prints the jq install command, refreshes the plugin cache alias), called from `session-start` |
| `phase-lock.sh` | Phase-ownership lock helper; the phase-lock hooks run this plugin copy, never a script from the project |
| `sb-migrate-config.sh`, `sb-migrate-initiated.sh`, `sb-migrate-orchestrator-parent.sh`, `sb-migrate-project.sh` | Merge `.silver-bullet.json` forward and migrate legacy projects |

## Sync, render and generate

| Script | Purpose |
|--------|---------|
| `set-readme-release.sh` | Writes README's release state (version badge and Current Release line): `published <version>` or `pending <version> <latest published>` |
| `sync-codex-package.sh` | Render `skills/` into `agents/claude/`, `host-bundles/codex/` and `plugins/silver-bullet/skill-source/`, refresh the package symlinks and template mirror |
| `render-agent-bundle.py` | The per-host skill renderer used by the sync scripts |
| `sync-templates.sh`, `codex-sanitize-package.sh` | Mirror `templates/` byte-for-byte into `plugins/silver-bullet/templates/`; `codex-sanitize-package.sh` rewrites a Codex install copy (never the checkout) |
| `sync-runtime-mirrors.sh` | Verify and repair the `scripts` and `hooks` symlinks of the plugin package (`--check` for drift) |
| `generate-hook-reference.py` | Generate `docs/HOOKS.md` from `hooks/hooks.json` (`--check` for freshness) |
| `generate-apo-artifacts.py`, `generate-apo-catalog.py` | Generate the catalog views from `docs/apo-catalog.json`, and catalog data |
| `generate-sentinel-skills-manifest.sh` | Scaffold the SENTINEL per-skill audit manifest (clean rows only from valid reports; `--list-stale` names skills needing a fresh audit) |
| `sentinel-audit-policy.json` | Current SENTINEL audit policy version; bumping it invalidates cached audit proof |
| `site-preview.sh` | Build `site/` with the site kit and serve it on `127.0.0.1:8765` in the background (`start`, `stop`, `status`, `restart`); the site profile's `preview_script` |
| `site-live-evidence.sh` | Fetch the site profile's `live_url`, match `--marker` texts and record live-publish evidence for the current HEAD (the sanctioned writer; the state directory is protected) |

## Validate and audit

| Script | Purpose |
|--------|---------|
| `lint-shell.sh` | ShellCheck over all first-party Bash (`--all`, `--list`); used by `make lint` and CI |
| `audit-protected-reads.py` | Protected-read audit: every place in hooks, scripts and skills that reads the state file, the trivial marker, the config, `silver-bullet.md`, the roadmap or an instruction file directly, classified Y/A/X/N (`--json`, `--markdown`, `--check [FIXTURE]` (default `tests/fixtures/integrity-audit.json`), `--rev REV`); `tests/hooks/test-integrity-audit.sh` fails on an N row, output in `docs/PROTECTED-READS.md` |
| `check-repo-invariants.sh` | Repository invariants CI's `validate` job checks: manifests and versions, hook executability and references, template placeholders, required-skill lists, workflow mirror (`--list`, `--check NAME`) |
| `check-github-protections.sh` | Release precondition: verifies the effective GitHub rulesets (PR and strict required checks on the default branch, signed commits, immutable `v*` tags with creation limited to repository admins; no excluding `ref_name`, no bypass actors on the counted PR/checks rules); `--repo OWNER/REPO` or `--rulesets-file FILE`, optional `--min-approvals N`, `--default-branch NAME` |
| `check-release-claims.sh` | README and CHANGELOG claim only published releases: Current Release is pending (naming the latest published release) until the version's GitHub Release exists; `--repo OWNER/REPO` or `--published-file FILE`; `--slug OWNER/REPO` pins release links (else package.json `repository`) |
| `check-git-key-drift.sh` | Non-blocking drift check: lists the `git help -c` keys of the installed git that the vendored snapshot lacks (so they get classified in the push-gate mechanism tables); `--update` rewrites the snapshot |
| `validate-plugin-mirror.sh` | The plugin package mirrors source hooks and skills |
| `validate-host-agnostic-core.sh`, `validate-host-install-surface.sh`, `validate-host-skill-surface.sh` | Host-neutral core, per-host install layout, namespaced skill surfaces |
| `validate-claude-agent-token-budget.sh` | Claude agent descriptions stay under the host token budget |
| `validate-workflow-authoring.sh`, `audit-workflow-compliance.sh`, `audit-atomic-flow-compliance.sh`, `run-apo-authoring-compliance.sh`, `check-apo-invariants.py` | Catalog and workflow authoring compliance |
| `validate-evidence-findings.sh`, `validate-evidence-findings.py` | Normalized finding tables in quality artifacts |
| `validate-graphify-artifacts.sh` | Committed Graphify artifacts are present and valid |
| `validate-launch-review.sh`, `validate-sentinel-skills-manifest.sh` | Release-gate exit criteria for the adversarial review and SENTINEL stages |
| `validate-github-release-notes.sh` | A GitHub Release body meets the release-notes rules |
| `verify-public-release.sh` | Read-only check that the public tag, release, marketplace manifests and site all match a released version |
| `claims-audit.sh` | Homepage claims are registered in `docs/testing/claims-registry.json` |

## Release

| Script | Purpose |
|--------|---------|
| `pre-release-gate.sh` | Pre-release gate: site freshness (local), single-shot GitHub CI check for HEAD, RC matrix; `--stage-4b` records a fresh run in the trusted ledger |
| `check-release-github-ci.sh` | Single-shot GitHub CI check for exactly one commit (shared `ci-decision.sh` evaluator; `--require-fresh-after-stages`, `--record-stage-4b`); never polls, never runs tests locally |
| `run-pre-release-host-smoke.sh`, `run-tri-host-install-smoke.sh` | Isolated per-host install and routing smoke tests |
| `run-rc-validation-matrix.sh` | RC validation matrix (codex, claude × fresh/upgrade) |
| `run-release-live-matrix.sh` | Release live matrix |
| `sync-release-marketplace-versions.sh`, `sync-marketplace-version.sh`, `sync-codex-marketplace-version.sh` | Align marketplace manifests with the release version |
| `verify-release-commit-ci.sh`, `verify-release-announcement-ci.sh` | Wait for CI on the release commit before tagging / announcing |
| `post-release-host-verify.sh`, `post-release-refresh.sh` | Post-release uninstall, reinstall and smoke on each host |

See [docs/RELEASE.md](../docs/RELEASE.md) for the order.

## Live tests

| Script | Purpose |
|--------|---------|
| `run-sb-live-tests-claude.sh`, `run-sb-live-tests-codex.sh`, `run-sb-live-tests-kay.sh` | Run the live and E2E-live suites pinned to one runtime |
| `claude-interactive-invoke.expect`, `codex-interactive-invoke.expect`, `codex-interactive-invoke.py` | Drive interactive host TUIs for live tests |
| `agent-claude-autonomous-test.sh`, `sb-tri-criteria-e2e.sh`, `dogfood-orchestrator-parent-surface.sh` | Autonomous and orchestrator end-to-end drivers |

## Enterprise E2E

| Script | Purpose |
|--------|---------|
| `run-enterprise-e2e-live-test.sh`, `run-enterprise-e2e-matrix.sh` | Entry points for the enterprise live test and matrix (wrappers over `enterprise-e2e/`) |
| `run-enterprise-e2e-pre-release-overlay.sh`, `run-enterprise-e2e-validation-overlay.sh` | Feature-claim and outcome overlays on top of the matrix |
| `enterprise-e2e-certification-status.sh`, `enterprise-e2e-rcs.sh`, `export-enterprise-evidence.sh` | Certification status, release confidence score, evidence export |
| `monitor-enterprise-e2e-matrix.sh`, `monitor-enterprise-e2e-supervisor.sh`, `watch-enterprise-e2e-tui.sh` | Monitor and supervise matrix batches |
| `ENTERPRISE-E2E-OPERATOR-PROMPT.md` | Canonical operator prompt for the live test |

Runbook: [docs/ENTERPRISE-E2E-LIVE-TEST.md](../docs/ENTERPRISE-E2E-LIVE-TEST.md).

## Agent delegation

| Script | Purpose |
|--------|---------|
| `agent-claude-delegate.sh`, `agent-codex-delegate.sh`, `agent-opencode-delegate.sh`, `agent-pi-delegate.sh` | On-demand delegation wrappers behind `/sb:agent-<host>` |
| `agent-delegation-cleanup.sh` | Clear stale delegation state after a crash or cancel |

## Subdirectories

| Directory | Contents |
|-----------|----------|
| `agent-claude/`, `agent-codex/`, `agent-opencode/`, `agent-pi/` | Per-host delegation pieces: `preflight.sh`, `invoke.sh`, `monitor.sh`, `env.sh`, `lib.sh` |
| `agent-mode/` | Agent-mode control script and a mock interactive host for tests |
| `enterprise-e2e/` | The enterprise E2E harness (matrix, live test, preflight, smoke, checkpoints, config) |
| `lib/` | Sourced helpers: per-host installer libraries (`install-claude/`, `install-codex/`), recommended-tools and global-toolstack libraries, the five-tool runtime (`five_tool_runtime/`), host install guides, enterprise E2E and delegation helpers, review-fix-ladder Python modules |
