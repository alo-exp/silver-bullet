# Release Process

This page is the single description of how a Silver Bullet plugin release is cut. The detailed checklists for the pre-release quality stages are in [docs/internal/pre-release-quality-gate.md](internal/pre-release-quality-gate.md); the hook that enforces the release gates is described in [ENFORCEMENT.md](ENFORCEMENT.md#release-gates). Site/help-only publishes are not releases (see [docs/internal/site-publishing.md](internal/site-publishing.md)).

## Versioning Policy

- **Patch** (`v0.X.Y`): Bug fixes, doc updates, no enforcement changes
- **Minor** (`v0.X.0`): New features, new enforcement rules, new skills added to `required_deploy` (breaking — blocks existing users' PRs, deploys and releases until they invoke the new required skills; see [CICD.md](CICD.md#breaking-change-policy-for-required-skills))
- **Major** (`vX.0.0`): Reserved for architectural changes

## Order of Work

| Step | What | Command or evidence |
|------|------|---------------------|
| 1 | Version bump and changelog | `package.json` and every release-identity surface; root `CHANGELOG.md` |
| 2 | Pre-release gate (fast local checks + checked GitHub CI) | `bash scripts/pre-release-gate.sh` |
| 3 | Pre-release quality stages 1–4 | Trusted ledger entries (`sb_quality_gate_verify`); 4b via `bash scripts/pre-release-gate.sh --stage-4b` |
| 4 | Host smoke and live matrices | `run-pre-release-host-smoke.sh`, `run-release-live-matrix.sh`, `tests/e2e-live/run-e2e-live-tests.sh` |
| 5 | In-repo marketplace manifests (nothing is published) | `bash scripts/sync-release-marketplace-versions.sh <version>` |
| 6 | Push the release commit; wait for green CI | `bash scripts/verify-release-commit-ci.sh` |
| 7 | Tag and publish the GitHub Release | `git tag -a`, `git push origin vX.Y.Z`, `gh release create` |
| 8 | Publish the unified marketplace | `bash scripts/sync-release-marketplace-versions.sh --publish <version>` |
| 9 | Post-release | Announcement workflow, `bash scripts/post-release-host-verify.sh` |

The `sb:create-release` skill walks through steps 6–9 and waits for green CI before tagging. Nothing reaches the public marketplace before step 8: the marketplace must never advertise a version whose tag does not exist or whose commit is not green.

**Repository protections.** Before any release step, `bash scripts/check-github-protections.sh --repo alo-exp/silver-bullet` must print `OK`. It checks the effective GitHub rulesets: `main` takes changes only through a pull request that is up to date and green on `validate`, `test (claude)`, `test (codex)`, `test-macos`, `coverage` and `gitleaks` from GitHub Actions; commits on `main` are signed; `v*` tags can never be moved or deleted, and only repository admins can create one. Counted rulesets must be `active`, must not exclude the ref they protect (release-tag rulesets must not exclude any ref), and the pull-request and required-checks rules count only from rulesets with no bypass actors (every required context must be pinned to GitHub Actions by a strict rule); `--default-branch NAME` overrides the branch read from the repository (or `main` in `--rulesets-file` mode), and a ruleset with no `bypass_actors` field is a read error.

**Never cut a release on red CI.** v0.51.0 shipped while the validate job failed on `tests/hooks/test-completion-audit.sh` (an enterprise-policy block shadowed 44 delivery-gate assertions). That must not recur.

## 1. Version Bump and Changelog

Update `package.json`, then reconcile every release-identity surface:

- Claude and Codex plugin/marketplace manifests
- `templates/silver-bullet.config.json.default` (`config_version`) and the Codex plugin `config_version`
- `scripts/lib/agent-plugins-catalog.json`, including the tagged Codex ref
- the README badge and **Current Release** block, in the pending form until the GitHub Release exists: `bash scripts/set-readme-release.sh pending <version> <latest published>` (the release commit switches it to the published form, Step 5b of `sb:create-release`)
- the supported release series in root `SECURITY.md`

`bash tests/scripts/test-release-version-alignment.sh` derives the expected value from `package.json` and fails on drift in any of these surfaces. `bash scripts/check-release-claims.sh --repo alo-exp/silver-bullet` compares README and CHANGELOG with the published GitHub Releases and fails on any claim that an unpublished version is released (an install instruction, a release link, the badge, or a release link to another repository; `--slug OWNER/REPO` pins the expected slug, otherwise it is derived from `package.json`'s `repository`).

Update the root `CHANGELOG.md` with features, fixes, and breaking changes: one `## [X.Y.Z] — YYYY-MM-DD` heading per release with `###` subsections. The website links to this file for its changelog and reads the version from `package.json` at build time, so the release needs no site edit for either. `docs/CHANGELOG.md` is the task log, not the release notes surface.

## 2. Pre-Release Gate (fast local checks + checked GitHub execution)

```bash
bash scripts/pre-release-gate.sh            # site freshness + one-shot GitHub CI check for HEAD + RC matrix
bash scripts/pre-release-gate.sh --stage-4b # Stage 4b: fresh GitHub check for HEAD, recorded in the trusted ledger
```

The full suite never runs locally during release preparation, polling or approval — it runs on GitHub CI from the pushed branch. The gate stops at the first failure:

1. **Stage 4a site freshness (local)** — `tests/scripts/test-site-content-freshness.sh` and `tests/scripts/test-site-doc-freshness.sh`.
2. **GitHub CI check (single-shot, no polling)** — the shared evaluator (`hooks/lib/ci-decision.sh`) via `scripts/check-release-github-ci.sh` (the same required-mode logic as `scripts/verify-release-commit-ci.sh`) for exactly HEAD `M`: every required job of `ci.yml` (`validate`, `test (claude)`, `test (codex)`, `test-macos`, `coverage`) and `secret-scan.yml` (`gitleaks`) must be completed green, and the winning run must be newer than every earlier recorded quality-gate stage for `M` — a green run from before stages 1–4a cannot satisfy a later rerun. Pending/missing/red exits 1 at once with the run URL, and a denied/invalid/transient fetch also exits 3 at once (no sleeping or polling locally; an unavailable or empty requirement set counts as transient); re-run the gate when CI settles. An unparsable quality-gate ledger refuses in the gate instead of downgrading to a plain green check. At tag time `bash scripts/verify-release-commit-ci.sh` remains the polling waiter.
3. **RC validation matrix** — `bash scripts/run-rc-validation-matrix.sh` (codex, claude × fresh/upgrade on the operator machine; writes the four markers under `${SB_RUNTIME_STATE_DIR}/rc-validation/`). See `docs/testing/RC-VALIDATION-MATRIX.md`. With `--require-live` (or `SB_RC_MATRIX_REQUIRE_LIVE=1`) every non-live outcome fails acceptance — missing/unavailable CLI, unauthenticated CLI, structural cells, wrong wrapper, zero cells, missing log, any skip — while structural diagnostics still run in non-live mode under the distinct `structural` status. Pass `--sha <M>` to bind the run to the exact commit and `--results <file>` for the sanitised JSON summary (written before cleanup); inline proof counts only when produced after the live run in the same pass.

`scripts/sync-release-marketplace-versions.sh` runs this gate at startup. Bypasses are logged, not silent: `SB_SKIP_PRE_RELEASE_GATE=1` skips the whole gate and `SB_SKIP_RC_MATRIX=1` makes the RC script exit without writing markers (so the release gate still blocks); each use is printed and appended to `${SB_RUNTIME_STATE_DIR}/release-bypass-log.jsonl`.

## 3. Pre-Release Quality Stages

Four stages must pass in the **current session** (`session-start` clears the quality-gate state file, `${SB_RUNTIME_HOME_ROOT}/.silver-bullet/quality-gate-state`). Each records a marker that `completion-audit.sh` checks on `gh release create` when `release.require_pre_release_quality_gate` is true.

| Stage | Gate | Marker | Validation |
|-------|------|--------|------------|
| 1 | ENHANCED adversarial review: two consecutive clean DISCOVERY rounds over the review manifest | `adversarial-review-clean` | `bash scripts/validate-launch-review.sh` |
| 2 | SENTINEL per-skill audit: one clean pass per `skills/*/SKILL.md` | `sentinel-skills-clean` | `bash scripts/validate-sentinel-skills-manifest.sh` |
| 3 | Code security: the `security` skill over `hooks/` and `scripts/` | (recorded in the state file; part of `required_deploy`) | — |
| 4a | Public content refresh: the homepage and Help pages under `site/` reviewed against the release, freshness tests | `quality-gate-stage-3` | the two site freshness tests |
| 4b | Verification bundle: `/verify-tests`, `/sb:verify`, `/sb:completion-audit`, the pre-release overlays and host smoke, then a fresh GitHub run for `M` recorded via `bash scripts/pre-release-gate.sh --stage-4b` | trusted-ledger stage-4b entry (command `bash scripts/check-release-github-ci.sh --sha <M> --require-fresh-after-stages --record-stage-4b`) | `bash scripts/pre-release-gate.sh --stage-4b` |

**Security split (non-substitutable):** SENTINEL audits prose skills; `security` audits executable code. Automated site tests do not replace the manual 100% site scan in Stage 4a.

## 4. Host Smoke and Live Matrices

```bash
HOST_API_KEY=... RTK_DISABLED=1 bash scripts/run-pre-release-host-smoke.sh   # Claude, Codex skill surface + routing
bash scripts/run-release-live-matrix.sh
bash tests/e2e-live/run-e2e-live-tests.sh
```

When `release.require_plugin_runtime_matrix` is true (this repository; the template leaves it off), `gh release create` needs matching `matrix=` markers from the release live matrix, the E2E live suite and the enterprise inline marker (`matrix=inline-full-surface`). That marker is written by a complete Claude supervised enterprise matrix run (`scripts/run-enterprise-e2e-matrix.sh` with no row arguments: all 22 rows passed, none skipped, not a dry run) or by the E2E live suite's inline journey (`SB_E2E_LIVE_INCLUDE_LEGACY_JOURNEY=1`). It carries `commit=<full sha>` and `written_at=`; the supervised matrix writes it only on a clean working tree (no uncommitted or untracked files, apart from the declared harness outputs, the round ledger `.planning/enterprise-e2e/ROUND-*-LEDGER.md` and the tracked row-pass registry `.planning/enterprise-e2e/.row-pass-registry.json`: `ENTERPRISE_E2E_HARNESS_OUTPUTS` in `scripts/enterprise-e2e/matrix.sh`) whose HEAD did not move during the run. The gate is tree-based, not ancestry-based: the marker's commit must exist in the checkout (a shallow clone fails closed: `git fetch --unshallow`), and every path that differs between it and the released commit (`git diff --raw -z --no-renames`: a rename is a delete plus an add; a symlink, type or mode change rejects) must be allowed by `scripts/lib/release-surface-allowlist.txt`: prose files (changelog, README, SECURITY, `site/**/*.html`, the round ledger and the row-pass registry) may change freely; structured JSON files (package.json, the plugin and marketplace manifests, the Codex manifest, the plugin catalog, the config template and `.silver-bullet.json`) only when they are deeply equal after deleting the listed version/ref/sha fields. Run the matrices BEFORE the release commit; the release commit (version bump, changelog, ledger) may then change only those; a squash or rebase merge with the same tree is fine. A hook, skill, script, template body, manifest path or test changed after the matrix run invalidates it. Known limits: the state-tamper guard in `dev-cycle-check.sh` is lexical (it denies shell redirects and obvious writes into the state directory but cannot stop every way of writing a file), and the gate's re-verification binds the marker to a tree; it does NOT prove that a matrix ran, so a marker forged to name the released commit passes. There is no signature seal: its key would sit in a file the agent can read. A run of the default hook-failure matrix removes that marker. The accepted combinations are listed in `hooks/lib/completion-audit/deploy-tier.sh`. `scripts/run-release-live-matrix.sh` refuses to start without a `verify-tests` marker (it checks that the file exists, not its age).

The live harnesses default to the Claude runtime (`SB_LIVE_RUNTIMES` / `SB_E2E_LIVE_RUNTIMES` default to `claude` in `tests/live/run-live-tests.sh`, `tests/e2e-live/run-e2e-live-tests.sh` and `tests/run-all-tests.sh`). `scripts/run-sb-live-tests-kay.sh` runs the Kay (Codex-compatible) path instead; `scripts/run-sb-live-tests-claude.sh` and `scripts/run-sb-live-tests-codex.sh` pin the other runtimes. Live pre-release runs go through the host's `/sb:agent-*` wrapper; the maintainer's current wrapper and model policy for those runs is recorded in [docs/internal/pre-release-quality-gate.md](internal/pre-release-quality-gate.md). Model choice is otherwise a host concern ([RUNTIME-COMPATIBILITY.md](RUNTIME-COMPATIBILITY.md#model-selection-boundary)).

## 5. In-Repo Marketplace Manifests

```bash
bash scripts/sync-release-marketplace-versions.sh <version>
```

It runs the local pre-release gate, then aligns this repository's Claude and Codex marketplace and package manifests with the release. Nothing leaves the machine: commit the result as part of the release commit. Without `--publish`, the per-host scripts it calls (`sync-marketplace-version.sh`, `sync-codex-marketplace-version.sh`) do the same for one host; each refuses a version that differs from its manifest (`package.json` for Codex).

## 6. Green CI on the Release Commit

After pushing the release commit, wait for GitHub Actions:

```bash
GITHUB_REPOSITORY=alo-exp/silver-bullet bash scripts/verify-release-commit-ci.sh
```

One shared evaluator (`hooks/lib/ci-decision.sh`) decides "is CI green for this commit?" for this script, the announcement script, the `ci-status-check.sh` hook and the `gh release create` gate. Matching is by workflow **path**, event and branch — never by display name: the requirement set is `.github/workflows/ci.yml` (`push` on `main`, jobs `validate`, `test (claude)`, `test (codex)`, `test-macos`, `coverage`) and `.github/workflows/secret-scan.yml` (`push` on `main`, job `gitleaks`). The newest run wins; a terminal failure stops at once instead of polling to the deadline, and `denied`/`invalid` fetch failures exit 3 at once (a permission or payload problem will not fix itself by waiting). Green is re-read once more fresh before exit 0, so a rerun started after the first green read is caught. Exit codes: `0` green, `1` red or deadline, `2` usage, `3` denied/invalid. `completion-audit.sh` independently blocks `gh release create` until it can confirm the release commit is non-red under the generic (downstream) acceptance.

## 7. Tag and Release

```bash
git tag -a vX.Y.Z -m "Release vX.Y.Z"
git push origin vX.Y.Z
bash scripts/validate-github-release-notes.sh --file notes.md
gh release create vX.Y.Z --verify-tag --title "vX.Y.Z" --notes-file notes.md
```

Validate the notes file **before** `gh release create`: publishing starts the announcement workflow at once, so notes rejected afterwards have already gone out. The validator rejects generic bodies such as `See CHANGELOG.md for details.` and requires at least one categorized `#`–`###` heading from the CHANGELOG's categories (Features, Added, Changed, Fixes, Bug Fixes, Fixed, Docs, Documentation, Tests, Security, Breaking Changes, and so on, in any letter case), so a CHANGELOG entry used as the notes passes. `--tag vX.Y.Z` re-checks a published release. `--verify-tag` makes `gh` refuse to create the tag on GitHub when it was not pushed; the hook requires the pushed remote tag either way, so keep it.

On `gh release create`, `completion-audit.sh` requires all `required_deploy` skills, the `required_release` skills, and the release gates enabled in `.silver-bullet.json` (`release.require_plugin_runtime_matrix`, `release.require_pre_release_quality_gate`, `release.require_rc_matrix`) — see [ENFORCEMENT.md](ENFORCEMENT.md#release-gates). Downstream projects choose their own release settings; this repository enables all three because Silver Bullet is itself a multi-host plugin.

The release decision is mandatory at **every** delivery stage (tag push, Release creation, marketplace publication), each with the literal shapes and stage boundaries in [ENFORCEMENT.md](ENFORCEMENT.md#release-gates): the tag push needs the full shared checks (integrity, approved installed version, deploy+release skills, owner approval, quality-gate ledger, configured matrices, green exact-SHA CI); Release creation always needs the remote tag at that sha (equal to the local tag when one exists), whatever flags are given; marketplace publication additionally needs the published Release. Computed tag names (`git push origin "$TAG"`, `gh release create "v$(cat VERSION)"`, a computed `--publish` version) block with `cannot determine` — use the literal spellings below.

### Mac single-paste handoff

When the cloud session cannot sign or has no write access to the remote, the release block prints exactly one command to run yourself on your Mac (single paste, from the release checkout):

- Tag push: `git push origin vX.Y.Z`
- Release creation: `gh release create vX.Y.Z --verify-tag --title "vX.Y.Z" --notes-file notes.md`
- Marketplace publication: `bash scripts/sync-release-marketplace-versions.sh --publish X.Y.Z`

Run only that one command per stage, in order (push the tag, publish the Release, then the marketplace); re-running the cloud session afterwards re-checks the same gates against the now-current remote state (tag-only resume).

## 8. Publish the Unified Marketplace

```bash
GITHUB_REPOSITORY=alo-exp/silver-bullet bash scripts/sync-release-marketplace-versions.sh --publish vX.Y.Z
```

It refuses to publish unless the tag `vX.Y.Z` exists locally and on `origin` (the same tag object), peels to the approved release commit on source `main`, has a public (non-draft; prerelease only with `SB_ALLOW_PRERELEASE_RELEASE=1`) GitHub Release whose `target_commitish` is that commit, `package.json` is at that version, the in-repo manifests from step 5 are aligned, and `scripts/verify-release-commit-ci.sh` reports `CI` and `Secret Scan` green for the tag's commit. The central policy (`agent_plugins_validate_release_target` in `scripts/lib/agent-plugins-common.sh`, shared by all three sync scripts) also requires the destination to be the canonical `alo-labs/agent-plugins` checkout (`AGENT_PLUGINS_REPO_URL` may name the test remote) on `main` with its `HEAD` equal to the fetched `origin/main`, and refuses a version older than the one already advertised. It then prepares both manifests in one checkout, validates the prepared pair (both `source.sha` fields equal the release commit), makes ONE signed commit holding both, and pushes it as a separate explicit step that re-verifies the recorded destination parent; an uncertain push fails and is reported, never retried blindly. A failed signature, host update, or validation publishes nothing. Exit codes: `0` success (including already-current and already-landed re-runs), `1` refusal or failure.

## 9. Post-Release

Release closure requires:

- The published GitHub Release triggers `.github/workflows/announce-release.yml`, which waits for the release commit's CI to settle (`scripts/verify-release-announcement-ci.sh`) and posts the release card to the `silver-bullet-updates` Google Chat thread. The reusable announcement prompt for other Ālo Labs plugins lives in `docs/internal/google-chat-release-announcement-prompt.md`.
- `bash scripts/post-release-host-verify.sh --version vX.Y.Z` (or `post-release-refresh.sh`, which delegates to it) verifies the released build on **codex and claude**, entirely inside an isolated HOME it creates (announced as `SB_POST_RELEASE_ISOLATED_ROOT`; the operator's home is never written): per host it removes only the SB install, reinstalls from a detached clone of the release tag (never the working tree, so later commits and uncommitted edits are not what gets verified; `--public-release` installs through the marketplace path), checks the installed payload reports the released version (a stale cached payload fails), confirms a seeded user setting survives the install, runs that clone's `sb-diagnostics.sh` plus an RC fresh cell, and writes a marker with the version and the tagged commit under the isolated root's `post-release-verify/` dir. A failing install, an absent host CLI, a skipped mandatory stage (`--skip-smoke` included), a wrong/stale payload or a lost user setting is a failure and never prints green diagnostics. Absent CLIs and skipped stages may be reported as unavailable only under `SB_DIAGNOSTICS_ONLY=1`, whose markers never read `status=pass` and so cannot satisfy release acceptance. It refuses a version whose tag does not exist locally (`git fetch --tags`). Limit to one host with `--host`.
- Confirm plugin cache update works via `/sb:update`.
- Update the site if Stage 4a missed anything.
- Verify what went live: `bash scripts/verify-public-release.sh --version X.Y.Z`. It reads the public repo, tag, release, both marketplace manifests and the site, and writes nothing. Exit 0 means consistent, 3 means pending (the marketplace or site has not caught up yet and the release is under two hours old), 1 is an incident, and 2 is a usage or input error. `.github/workflows/public-release-check.yml` runs the same check daily and opens one `release-incident` issue when it fails; the date of its last successful run shows in the Actions tab. GitHub can skip or disable a schedule, so check that date after each release.

## Plugin Update Mechanism

Users update via `/sb:update` which:
1. Reads installed version from `${SB_RUNTIME_HOME_ROOT}/plugins/installed_plugins.json`
2. Resolves GitHub repo from `package.json` in the cache
3. Fetches latest release, compares versions
4. Clones new release into plugin cache
5. Updates registry entry (old cache preserved for rollback)

See `docs/internal/update-command-instructions.md` for full implementation guide.

## CI Pipeline

[CICD.md](CICD.md) describes the GitHub Actions workflows (`ci.yml`, `secret-scan.yml`, `pages.yml`, `announce-release.yml` and the optional `e2e-live.yml` and `rc-validation.yml`). `bash tests/run-all-tests.sh` is the local equivalent of the CI test jobs.

## Pinned distribution

Every distribution entry installs the release tag, never a branch (R13-02). `sync-marketplace-version.sh` (Claude) and `sync-codex-marketplace-version.sh` write `source.ref = v<version>`. Once the tag exists the Claude script also writes `source.sha` (the tag's commit) and the Claude `--publish` path writes both into the unified `alo-labs/agent-plugins` marketplace; the Codex script writes `ref` only. Before tagging, only `ref` is written, so the in-repo manifest never carries a stale sha. Pre-tag window: the release commit is pushed (skill Step 5c) before the tag (Step 7), so until the tag lands the default branch's in-repo entry names a `ref` that does not exist and installs through it fail; the published `agent-plugins` entry is unaffected because it is bumped only after the tag. Keep the window short and do not leave a red release CI unresolved. `tests/scripts/test-release-version-alignment.sh` fails unless every in-repo marketplace entry and every `scripts/lib/agent-plugins-catalog.json` row pins `v<package.json version>` and any `sha` is the tag's commit.

## Plugin payload

The public install path is the separate manifest repo `alo-labs/agent-plugins`: its Claude and Codex entries install from `alo-exp/silver-bullet` with `path: plugins/silver-bullet`, pinned by `ref` and `sha` that are bumped at each release. The older `claude-plugins` and `codex-plugins` repos are deprecated and point at `agent-plugins`. `.gitattributes` also marks development-only trees `export-ignore` (`research/`, `candidates/`, `dev/`, `.planning/` except `.planning/scripts/`, which the phase-lock hooks run, `.agentmemory/`, `graphify-out/graph.json`, `*.bak`) so GitHub source tarballs stay slim; a plain clone or the in-repo marketplace entry still fetches the full tree.

## Private data

`bash scripts/check-repo-invariants.sh --check personal-data` (part of CI) fails on a tracked text file (and on PDF links) that holds a personal home-directory path (`/Users/<name>/`, `/home/<name>/`, `/mnt/c/Users/<name>/`, `C:\Users\<name>\`, the flattened `Users-<name>-` forms, escaped and URL-encoded spellings), an email address outside the allowlist, or a token whose SHA-256 is listed in `.github/personal-data-hashes.txt` (the maintainer's username and name parts, in any separator form). Generic and CI accounts (`runner`, `azureuser`, `linuxbrew`, ...), placeholder domains, bot and role mailboxes pass. The hash file is obfuscation, not secrecy (the name is public in author fields), must list only already-public tokens, and does not cover base64/hex encodings, glued tokens or homoglyphs beyond Unicode folding; escapes (`\u`, `%XX`, `&#NN;`, `\n`), zero-width characters and fullwidth forms are decoded first. `.github/personal-data-allow.txt` lists audited exceptions (`home`, `email`, and `file <glob> <context hash>` entries): a `file` entry exempts only the quoted string or line with that hash, never the rest of the file and never a name inside a home-directory-shaped path (`users_<n>_`, `~<n>`, `/Users/<n>`); an unknown directive in it is an error, and the file is scanned like any other. The check reports file and line, never the value. Use `/Users/<user>/` style placeholders. AI CLI captures (`*.err`, `*.out`, run `*.log`, `*-stdout.txt`, `*.stdout`, ...) under `.planning/`, `research/` and `docs/` are git-ignored, as are `SETUP_REPORT.md` and quota plans. Git history was not rewritten, so earlier commits still contain the removed data. The workflow-hardening check also rejects `pull_request_target`/`workflow_run` workflows that check out the pull request head, and parses `.github/workflows/*.yml` with PyYAML (`requirements-dev.txt`; CI installs it) and fails when PyYAML is missing or a file does not parse.

## Third-party actions

Every `uses:` in `.github/workflows/*.yml` is pinned to the full commit SHA of its release tag, with the tag kept as a comment (`uses: actions/checkout@<sha> # v7.0.1`). Dependabot (`.github/dependabot.yml`, `github-actions` ecosystem) proposes bumps and rewrites both the SHA and the comment, so a pin moves only through a reviewed pull request; before merging one, check each new SHA against its tag (below).

| Action | Tag | Pinned commit |
|--------|-----|---------------|
| `actions/checkout` | `v7.0.1` | `3d3c42e5aac5ba805825da76410c181273ba90b1` |
| `actions/setup-node` | `v7.1.0` | `949feb2413d6458794dcd2491c4babbbce0c15c1` |
| `actions/setup-python` | `v7.1.0` | `6d4fd22b20465ccc0f7354476588e8df7c9ca0e0` |
| `actions/upload-artifact` | `v7.0.2` | `cf430e030ddbb5b0abf93d22962f4752f3646cd9` |
| `actions/configure-pages` | `v6.0.0` | `45bfe0192ca1faeb007ade9deae92b16b8254a0d` |
| `actions/upload-pages-artifact` | `v5.0.0` | `fc324d3547104276b827a68afc52ff2a11cc49c9` |
| `actions/deploy-pages` | `v5.0.1` | `368f82528645a54fb793d4d04e342629a3f51346` |

To re-resolve a tag: `git ls-remote https://github.com/actions/<name> refs/tags/<tag>` (the commit id of a lightweight tag; for an annotated tag use the `^{}` line). Still unpinned: `apt-get install` of `shellcheck`, `jq`, `git` and `expect` in ci.yml, e2e-live.yml and rc-validation.yml.

## Scalability

**Fixed** — process doc rewritten when release process changes. Not append-only.
