# Pre-Release Quality Gate

Before ANY release (`/silver-create-release`), the following **four effective stages**
MUST be completed in order in the **current session**. Skipping a stage or declaring it
complete without meeting the criteria is a violation.

> **Session reset:** `session-start` clears `${SB_RUNTIME_HOME_ROOT}/.silver-bullet/quality-gate-state`
> on every session. Each release cycle must earn its gate markers in the current session.

> **Security split (non-substitutable):**
> - **SENTINEL** (`audit-security-of-skill` v2.3) audits **prose** skills (`skills/*/SKILL.md`)
> - **`security` skill** audits **executable code** (`hooks/`, `scripts/`, `scripts/lib/`)
> - **ENHANCED adversarial** (`ENHANCED-REVIEW-PROMPT.md`) is the repo-wide manifest gate (includes M-G code invariants during DISCOVERY, but does **not** replace per-skill SENTINEL)

This gate runs AFTER normal workflow finalization (testing, documentation, branch cleanup,
deployment readiness) and BEFORE `/silver-create-release`.

---

## Live-test wrapper and model policy (mandatory)

Every live pre-release test — including tri-host smoke, RC validation cells, enterprise E2E
rows, and five-tool live scenarios — MUST be initiated through the corresponding
`/sb:agent-*` wrapper with this fixed model mapping:

| Host | Required wrapper | Required model |
|------|------------------|----------------|
| Codex | `/sb:agent-codex` | **GPT-5.6 Luna Low** |
| Claude | `/sb:agent-claude` | **Haiku 4.5** |

The wrapper is the live-test acceptance boundary. Do not replace it with a raw host CLI,
silently substitute another model, or treat a raw CLI transcript as wrapper evidence.
Offline and structural tests are exempt; their live counterparts are not.

---

## Stage 1 — Adversarial Release Gate (ENHANCED)

Replaces the former Stage 1 (code review loop) and Stage 2 (big-picture consistency audit).

### Entry criteria

- `git diff` and `git diff --cached` empty on the release branch
- GitHub CI green for HEAD checked single-shot (`bash scripts/pre-release-gate.sh`) within this session (or immediately before Round 1) — never a local full-suite run

### Execution

1. Load `.planning/phases/launch-readiness-adversarial-review/ENHANCED-REVIEW-PROMPT.md` as the sole adversarial playbook.
2. Minimum round sequence: **D1 → R2 → D3** (more rounds if fixes found).
3. Each DISCOVERY round: all manifest rows `REVIEWED` or documented `SKIP`.
4. Exit: **2 consecutive DISCOVERY clean rounds** — zero accepted CRITICAL/HIGH/MEDIUM,
   `LAUNCH-REVIEW.md` frontmatter `status: clean`, `discovery_clean_streak: 2`,
   `manifest_completion: "1177/1177"`, `git_clean: true`, plus the reviewed
   input set recorded in the frontmatter (`reviewed_inputs` file list with
   per-file `sha256` hashes, or `reviewed_commit_sha`) and a `rounds:` list
   whose last two entries are clean DISCOVERY rounds over that input. The
   validator recomputes every recorded hash against the current tree and
   compares the recorded commit with HEAD; a replaced input fails.

### Hook marker

```bash
echo "adversarial-review-clean" >> "${SB_RUNTIME_HOME_ROOT}/.silver-bullet/quality-gate-state"
```

### Validation

```bash
bash scripts/validate-launch-review.sh
```

---

## Stage 2 — SENTINEL Per-Skill Audit (Prose Skills)

Mandatory **1 clean SENTINEL pass per canonical** `skills/*/SKILL.md` (one per skill;
count them with `ls skills/*/SKILL.md | wc -l`). Rendered bundle copies (`agents/claude/`,
`host-bundles/codex/`) are covered by sync parity when `diff` against canonical is
empty; diverged copies require their own pass.

### Pass criteria (per skill)

| Criterion | Requirement |
|-----------|-------------|
| Clean pass | 1 consecutive SENTINEL run with zero unresolved CRITICAL/HIGH/MEDIUM after Step 8 self-challenge |
| Verdict | `Deploy with mitigations`, `Deploy with monitoring`, or `Deploy freely` — not `Block` |
| Evidence | `docs/audits/sentinel-skills/SENTINEL-audit-<skill-name>.md` or linked prior audit with content-hash parity |

### Tracking

- Human-readable: `docs/audits/sentinel-skills/MANIFEST.md`
- Machine-readable: `docs/audits/sentinel-skills/manifest.json`
- Scaffold: `bash scripts/generate-sentinel-skills-manifest.sh` (writes a
  clean row only when a valid report backs it; `--list-stale` names every
  skill that needs a fresh audit)
- Audit policy: `scripts/sentinel-audit-policy.json` — each report records
  `Audit policy version` and `SENTINEL version`; a report made under an
  older policy fails validation, so a policy bump invalidates cached proof.
  Each manifest row records the skill `content_sha256` and its
  `audit_report`; the validator recomputes the hash, requires the report to
  exist, name that skill and hash, and be clean. An unchanged skill with a
  valid referenced prior report passes without a re-audit.

### Hook marker (aggregate)

```bash
echo "sentinel-skills-clean" >> "${SB_RUNTIME_HOME_ROOT}/.silver-bullet/quality-gate-state"
```

Optional per-skill lines: `sentinel-clean:<skill-name>` (one per canonical skill when complete).

### Validation

```bash
bash scripts/validate-sentinel-skills-manifest.sh
```

---

## Stage 3 — Code Security (`security` skill)

Structured review of **executable shell/Python surfaces only**:

- `hooks/*.sh`, `hooks/lib/*.sh`
- `scripts/*.sh`, `scripts/lib/*`

Invoke the `security` skill; record in `${SB_RUNTIME_HOME_ROOT}/.silver-bullet/state`
(already in `required_deploy`). Run **after** Stage 2 so skill-driven hook changes are covered.

**Not in scope:** `skills/*/SKILL.md` prose — use SENTINEL (Stage 2).

---

## Stage 4 — Public Content Refresh + Verification Bundle

### 4a — Public-facing content (mandatory before release)

**Required for every plugin release** (patch, minor, or major). This stage is
**distinct** from `silver-bullet.md` §8.2 site-only publishes — those may land on
`main` without a version bump or `gh release create`, but **cannot** substitute for
Stage 4a when shipping a plugin release.

You MUST complete the entire checklist below **before** `git tag`, `gh release create`,
or `/silver-create-release`. Do not record `quality-gate-stage-3` until every item is
done and both freshness tests pass.

#### Gate entry (mandatory)

Run both scripts; both MUST pass before you record the Stage 4a marker.
`bash scripts/pre-release-gate.sh` invokes these tests automatically, then checks
GitHub CI for exactly HEAD single-shot — use it as the single entry point before tag/release.
The full suite runs on GitHub CI, never locally here.

```bash
bash tests/scripts/test-site-content-freshness.sh
bash tests/scripts/test-site-doc-freshness.sh
```

**100% site scan:** automated tests do not cover every release claim. You MUST
also manually review **all** pages under `site/` (the homepage `site/landing.html`,
every Help page in `site/content/help/`, the Docs pages in `site/content/docs/`, and
the repository docs they publish in place through `externalDocs`) for accuracy against
the version being shipped: claims, workflow catalog SDLC order, feature lists. Log
updated pages in the release audit artifact when gaps are found.

Re-run both after all content edits in this stage (or confirm they still pass).

#### Checklist

Complete every item for the version being shipped:

- [ ] **`package.json` version** — the site reads it at build time
  (`version: { file: ../package.json, key: version }` in `site/site.config.yaml`);
  the content freshness test fails if a page types a release number instead
- [ ] **Changelog** — root [`CHANGELOG.md`](../../CHANGELOG.md) has the release
  section; the homepage links to it, so there is no separate public changelog page
- [ ] **Homepage** — [`site/landing.html`](../../site/landing.html) updated if user-facing
  claims, workflow tables or enforcement layers changed in this release, with
  [`docs/testing/claims-registry.json`](../testing/claims-registry.json) kept in step
- [ ] **Help** — update every affected page in `site/content/help/` (new skills, hooks,
  behaviours); a new or changed catalog workflow needs its page in
  `site/content/help/workflows/`, whose composition line the freshness test compares
  with `docs/apo-catalog.json`
- [ ] **Build** — in `site/`, `npm test`, `npm run build` and `npm run doctor` pass
  (the site's search index is rebuilt from the pages by the build)

**Also verify or update when applicable:**

- GitHub repo description and topics (`gh repo edit`)
- Root `README.md` (version, step counts, enforcement layers)

#### Hook marker (only after checklist complete)

```bash
echo "quality-gate-stage-3" >> "${SB_RUNTIME_HOME_ROOT}/.silver-bullet/quality-gate-state"
```

Do **not** write this marker until the checklist is complete and both freshness tests
pass.

### 4b — Verification bundle (single pass, GitHub-checked)

After all fixes from Stages 1–4a **are recorded** (ledger entries for 1, 2, 3, 4a plus both
owner approvals):

1. Invoke `/verify-tests` (records freshness marker)
2. Invoke `/sb:verify` (release scope) and `/sb:completion-audit` (release claim)
3. Run pre-release feature overlay + tri-host install smoke:
   `RTK_DISABLED=1 bash scripts/run-enterprise-e2e-pre-release-overlay.sh --with-tri-host-smoke`
4. Run mandatory tri-host skill surface + routing smoke (isolated env per host;
   includes `validate-host-agnostic-core.sh`):
   `HOST_API_KEY=... RTK_DISABLED=1 bash scripts/run-pre-release-host-smoke.sh`
   Isolation: a fake `HOME` per host.
5. Run outcome validation overlay dry-run:
   `RTK_DISABLED=1 bash scripts/run-enterprise-e2e-validation-overlay.sh --dry-run`
6. Dispatch or re-run GitHub CI for exactly HEAD `M` (pushed branch), then record Stage 4b
   through the trusted recorder — never a local suite, never a hand-written marker:

```bash
bash scripts/pre-release-gate.sh --stage-4b
```

   This checks the required runs for `M` single-shot (no polling; pending exits non-zero
   with the run URL), requires the winning run to be newer than every earlier recorded
   stage, and appends the ledger entry itself (`sb_quality_gate_append` from
   `scripts/check-release-github-ci.sh --record-stage-4b`) only when priors + approvals exist.
   The overlays and host smoke above stay where they are.

Do **not** invoke `/sb:create-release` until the stage-4b ledger entry and the
`/verify-tests` freshness marker are present (`sb_quality_gate_verify <M>` passes).

---

## Hook enforcement summary

On `gh release create`, `hooks/completion-audit.sh` requires these markers in
`quality-gate-state` when `release.require_pre_release_quality_gate` is true:

| Marker | Stage |
|--------|-------|
| `adversarial-review-clean` | 1 — ENHANCED adversarial |
| `sentinel-skills-clean` | 2 — SENTINEL per-skill |
| `quality-gate-stage-3` | 4a — public content |
| (ledger stage-4b entry) | 4b — fresh GitHub rerun via `check-release-github-ci.sh` (`pre-release-gate.sh --stage-4b`) |

Optional automated checks at release time:

- `scripts/validate-launch-review.sh`
- `scripts/validate-sentinel-skills-manifest.sh`

**Retired markers:** `quality-gate-stage-1`, `quality-gate-stage-2`, `quality-gate-stage-4`
(absorbed into adversarial + per-skill SENTINEL gates above).

### Trusted ledger (recorded by SB enforcement, not the agent)

The markers above were hand-written by the agent, so nothing proved a stage actually ran.
`hooks/record-quality-gate.sh` now records each stage in an append-only, hash-chained,
HMAC-signed ledger (`hooks/lib/quality-gate-ledger.sh`) under the SB state directory
(`quality-gate-ledger.jsonl`, `quality-gate-ledger.key`, both `0600`). An entry is appended
only after the real event is proven: the shell analysis of the tool payload shows the stage
validator actually ran (not merely named — `echo`/`cat` of its path records nothing, and a
chained or piped call whose exit status belongs to another command records nothing) and
exited `0`, with its required artifact present (stage 1 `LAUNCH-REVIEW.md`, stage 2 the
SENTINEL manifest, stage 4a both site freshness tests, stage 4b the fresh GitHub rerun), or
the `security` skill completed with a sealed skill-state record (stage 3, via the Skill tool
or the `silver-bullet invoke-skill` adapter on Codex). Each entry binds the stage, the full
commit SHA, the project (toplevel realpath + origin URL), the policy version
(`config_version`), the performer session/run id, the exact command and its exit code, the
sha256 of its stdout, artifact hashes, the time, and the previous entry's HMAC. Validator-only
green runs, missing artifacts, missing exit codes and out-of-order stages record nothing and
say why. The ledger and key are protected by the state-tamper guard, including by name before
they exist.

Owner approvals for the manual parts are typed by the user on the first line of a prompt —
`SB APPROVE 4a <first 7+ chars of HEAD sha>` (manual site scan; `site-scan` and
`4a-site-scan` are accepted aliases) or `SB APPROVE manual-review <prefix>` (the stage 1
human adversarial review; `adversarial` is an accepted alias) — and are appended as approval
entries bound to that sha, in the ledger only, never in the skill state file. As with
`SB OVERRIDE`, an approval is honoured only from a real user prompt: the payload must carry
a host `session_id` and must not be a worker payload (`agent_id` present). Approvals, stage
entries and the key live in the ledger/key files, outside the general skill state.

`sb_quality_gate_verify <sha>` passes only when stages 1, 2, 3, 4a and 4b exist for exactly
that sha and project in order (4b after the others and after both owner approvals — the 4a
site-scan approval and the manual-review approval), the chain and
HMACs verify, entries are younger than `release.quality_gate_max_age_hours` (default 24 h;
a later fresh entry renews an expired one), the policy version is current, and every recorded
artifact hash still matches the file at that sha (working tree and the blob at that sha).
`sb_quality_gate_status <sha>` prints the
per-stage state. Restart never clears the ledger; a restored older ledger, a tampered entry,
a forged HMAC, a different project or a deleted key all fail verification, and the recorder
refuses to re-key silently over an existing ledger.

The deploy tier is the consumer: its mandatory release decision (`ca_release_decision` in
`hooks/lib/completion-audit/release-decision.sh`, called from
`hooks/lib/completion-audit/deploy-tier.sh`) calls `sb_quality_gate_verify` for the release commit
(the commit the tag points at) whenever the project enables the pre-release quality gate, and
treats the hand-written markers as insufficient on their own. The markers are diagnostics only
now: when the ledger does not verify for that sha the release is blocked even if every marker is
present; the markers and the plugin validators are still required alongside the ledger when
`require_pre_release_quality_gate` is on.

---

## RC Validation Matrix

When `release.require_rc_matrix` is true, run `bash scripts/run-rc-validation-matrix.sh` **locally on the
operator machine** before release. Four cells: codex and **claude** × fresh/upgrade. Claude and
Codex live TUI delegates require operator-local CLIs and user API keys — **not available in GitHub CI**
(no first-party Anthropic/Codex keys; third-party proxy out of scope). The release gate requires four
operator-local markers under `${SB_RUNTIME_STATE_DIR}/rc-validation/` (`pass` or audited `skip`).

CI: [`.github/workflows/rc-validation.yml`](../../.github/workflows/rc-validation.yml) is optional/non-blocking
(like `e2e-live.yml`) — codex/claude structural install only. See `docs/testing/RC-VALIDATION-MATRIX.md`.
Legacy `run-release-live-matrix.sh` is optional diagnostics. Bypass: `SB_SKIP_RC_MATRIX=1`.

---

## Live Matrix Release Gate

Before `gh release create` or `/silver-create-release`:

1. Run `bash scripts/run-release-live-matrix.sh`
2. Run `tests/e2e-live/run-e2e-live-tests.sh` (or documented SKIP)
3. Confirm matching `matrix=` markers plus `inline-full-surface` exist (the accepted
   combinations are listed in `hooks/lib/completion-audit/deploy-tier.sh`)
4. Run `bash scripts/verify-release-commit-ci.sh` — CI + Secret Scan green on HEAD

The live harnesses default to the Claude runtime (`matrix=claude-only` markers);
`scripts/run-sb-live-tests-kay.sh` produces Kay-backed `matrix=codex-only` markers instead.
Full Claude/native-Codex parity is optional diagnostic coverage.

Mandatory tri-host skill surface + routing smoke (before live matrix):

```bash
HOST_API_KEY=... RTK_DISABLED=1 bash scripts/run-pre-release-host-smoke.sh
```

Isolated temp homes per host; host CLI auth via `HOST_API_KEY` +
`AGENT_CLI_CREDENTIAL_STORE=memory` (never macOS Keychain). Host isolation uses
official mechanisms only: fake `HOME`, host config dir, `--plugin-dir`, and
`--workspace` (no undocumented host config redirects). Writes
`pre-release-host-smoke` on success into the runtime state dir the operator had before isolation (the isolated state dirs are removed on exit).

Structural stages inside the smoke script (mandatory):

- `scripts/validate-host-agnostic-core.sh` — SB core must not embed foreign host references
- `scripts/validate-host-install-surface.sh` — per-host bundle layout
- `scripts/validate-host-skill-surface.sh` — namespaced skill surfaces

---

## Anti-Skip

You are violating this rule if you release without completing all four stages in the
**current session**, recording all required markers, and recording Stage 4b from a
fresh GitHub run for HEAD after all fixes. Running verification commands manually is NOT a substitute for invoking
SB skills so `record-skill.sh` tracks them.

If any stage surfaces a blocker that cannot be resolved, log it under "Needs human review"
and surface to the user before proceeding.

---

## Stage 5 — Post-Release Host Verification (mandatory after `gh release create`)

After the GitHub Release is published, verify the **just-released** build on both
operator-local hosts before declaring the release complete.

### Execution

```bash
bash scripts/post-release-host-verify.sh --version <version>
```

`post-release-refresh.sh` delegates to the same orchestrator for backward compatibility.

Per host (codex, claude) on the **operator machine** (not isolated for install):

1. **Clean uninstall** — remove SB plugin cache dirs; strip SB-only hook entries from
   host hook manifests (`~/.codex/hooks.json`, Claude plugin scopes).
   **Do not** remove rtk, context-mode, or other non-SB hooks.
2. **Fresh install** — `RTK_DISABLED=1 bash scripts/install-<host>.sh` from the released
   tag checkout (or `--public-release` when validating marketplace-only paths).
3. **Smoke** — operator-home `sb-diagnostics.sh` + isolated RC fresh cell:
   `bash scripts/run-rc-validation-matrix.sh --host <host> --mode fresh`
4. **Marker** — write `~/.{codex,claude}/.silver-bullet/post-release-verify/{host}`
   with `status=pass|fail`, `version`, and `timestamp`.

### Hook marker (aggregate)

Optional session marker after both hosts pass:

```bash
echo "post-release-host-verify" >> "${SB_RUNTIME_HOME_ROOT}/.silver-bullet/quality-gate-state"
```

### Validation

```bash
bash tests/scripts/test-post-release-host-verify.sh
```

See `skills/silver-create-release/SKILL.md` Step 7.6 and `docs/testing/RC-VALIDATION-MATRIX.md`.
