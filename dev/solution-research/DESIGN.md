# solution-research: accepted design (2026-12-02)

Source: Advisor review (Opus, high) of the method used in
`<research-dir>/2026-11-29-oss-vs-union/` and
`<research-dir>/2026-11-27-ma-feature-matrix/union/`, accepted by the lead with
the decisions in "Lead decisions" below. This file is the contract for the builders. It is not shipped in the skill.

## Layout

```
dev/solution-research/             development files, outside the plugin root so a plugin install never carries them
  DESIGN.md                       this file (not shipped)
  tests/                          not shipped
  build.sh                        builds dist/solution-research.skill (zip, skill dir at root, no tests/__pycache__)
  install.sh                      Claude Code symlink; Codex copy with content-sha stamp; --check detects drift
  dist/solution-research.skill    (ignored by the repository)
plugins/solution-research/skills/solution-research/
                                  the skill dir (symlinked into ~/.claude/skills, copied to ~/.codex/skills, zipped)
    SKILL.md                      router, 220-300 lines, < 500
    references/
      environments.md             capability probe -> lane A (Claude Code) / B (Codex) / C (Claude.ai) / D (ChatGPT = C rules)
      composition.md              roles + handoffs of hyperresearch (full run, hpr primitives), deep-research, perplexity
      modes.md                    quick / standard / rigorous: contents, time, independence, which gates
      rubric.md                   levels, weights, scoring, evidence rules, wording rule
      combinations.md             primary rule, connector cap, strict/lenient, beat margin, ties, marginal contribution
      security-and-evidence.md    untrusted content, injection logging, quotes <= 30 words, no sign-ups/logins/forms, page snapshots
      report-rules.md             number provenance, confidence wording, limits, "what changed since"
      stages/01-intake.md ... 15-final-gate.md   one per stage, read fresh when the stage starts
    assets/
      run-config.template.json
      preregistration.template.md
      adjudication-rules.template.md
      licence-and-maturity.template.md
      briefs/{discovery,checklist-source,inventory,rate,verify,adjudicate,consistency,screen}.md
      report.template.md
    scripts/
      sr.py                       single CLI entry (stdlib only, Python 3.9+)
      sr/{__init__,config,schema,ledger,checklist,licence,maturity,rubric,resolve,combo,sensitivity,quotes,manifest,figures,brief,estimate,gate}.py
```

## Stages (stage file -> gate)

01 intake (question tool, 2 rounds of <= 4 questions; non-interactive: template defaults recorded as assumptions) ->
02 preregistration (`sr.py init --approved-by NAME`, or `--assumed` when non-interactive, hashes run-config.json + preregistration.md; later changes use `sr.py amend`; G0) ->
03 landscape (deep-research / hyperresearch / anthropic deep-research by lane and mode) ->
04 discovery + ledger (`sr.py ledger merge`, `sr.py ledger gate`; G1) ->
05 checklist (`sr.py checklist check`; G2) ->
06 licence + maturity (`sr.py licence`, `sr.py maturity`; G3) ->
07 inventory -> 08 rate (+ blind calibration; G4 rigorous) -> 09 verify -> 10 adjudicate + consistency (`sr.py resolve`; G6) ->
11 quote re-check (`sr.py quotes [--offline]`; G7) -> 12 score + sensitivity (`sr.py compile`) ->
13 combinations + marginal contribution + gated headline (`sr.py compile`; G9-G11) ->
14 report (template, `sr.py figures-check`, `sr.py stale`; G8) -> 15 final gate (`sr.py gate all`, optional perplexity adversarial review).

## sr.py CLI contract (both builders code against this)

All commands take `--run <dir>` (the run folder). Exit 0 = pass, 1 = gate failure (reasons printed one per line), 2 = usage error.

| Command | Does |
|---|---|
| `init --approved-by NAME` or `init --assumed` | validate run-config.json against schema, write manifest.json with sha256 of config + preregistration + approver (`--assumed` records that nobody could approve interactively; with neither flag G0 fails until approved). Refused once approved: use `amend` |
| `amend --reason R --approved-by U` | append to amendments.jsonl, re-hash, list ledger rows needing re-triage |
| `ledger merge` | merge discovery/raw/*.json into ledger.json, dedupe by upstream repo/domain, keep discovered_via |
| `ledger gate` | G1: every row has a disposition in {rated, screened, excluded:<code>, deferred:<reason>, merged-into:<slug>}; excluded has evidence; deferred rows named in report Limits if report exists |
| `checklist check` | G2: unique ids, group + weight present, source capabilities placed exactly once (if mapping file present); prints hash |
| `licence <slug>` | G3 check of licence record (class in O/P/I/Fail, quote, pinned ref, sub-licence scan flag) |
| `maturity <facts.json>` | pure tier from facts (M1-M5 per config thresholds); prints tier + reasons |
| `brief <name> --slug S [--range R]` | render assets/briefs/<name>.md with run paths; fails on unfilled `{{...}}` |
| `validate <file>` | schema-validate an agent output (assess/verify/adjudicate/inventory/ledger row) |
| `resolve` | precedence original < verifier changed < adjudication < consistency; every ruling applied; error on unknown product/cell or conflicting rulings; adjudication over verifier-confirmed cell applied + warnings.json |
| `quotes [--offline]` | re-check every positive cell's quote against pages/<slug>/<sha1(url)>.txt (offline) or live; word limit; failures -> unverified |
| `compile` | scores, groups, must gaps, sensitivity band (rater/verifier swap) + weight sensitivity (must-only, uniform), combinations (strict/lenient), marginal contribution, tie groups, gated headline; writes results/latest/{scores,combos,numbers}.json with inputs_sha256 |
| `figures-check <report.md>` | G8: every decimal figure in report is in numbers.json or inside `<!-- nocheck: reason -->` |
| `stale` | G8: fails on orphan or old-hash results files |
| `estimate` | items x products x passes, mode-aware |
| `status` | current stage + open gates from manifest.json |
| `gate <stage|all>` | run the gates for a stage and write each status to manifest.json. `mode_gates` in run-config.json picks G0-G8 per mode (quick: G0,G1,G5,G7,G8); G9-G11 apply only when `combination.enabled` and the mode is not quick, and check combos.json, not the report |

Run folder layout: `run-config.json, preregistration.md, manifest.json, amendments.jsonl, landscape/, discovery/raw/, ledger.json, checklist.json, licence/, maturity/, inventory/, assess/, verify/, adjudicate/, pages/<slug>/<sha1(url)>.txt (line1 URL, line2 fetched_at, line3 rendered flag), results/latest/, results/archive/, security-notes.md, report.md`.

## Hard gates

G0 preregistration hashed/approved; G1 ledger dispositions; G2 checklist; G3 licence (Fail never rated); G4 calibration (rigorous);
G5 coverage + evidence; G6 resolution; G7 quote re-check; G8 provenance (figures-check, stale); G9 contribution claims need
marginal > tie tolerance; G10 headline from gated pool only; G11 "beats" only when diff > max(margin, band), else "tie".

## Lead decisions

1. Accept the advisor design above. Composition: hyperresearch full run only for rigorous-mode landscape and finalist due
   diligence; hpr primitives (fetch, scholar, escalation) as optional backends; deep-research for quick/standard landscape;
   perplexity for a missed-candidate probe and final adversarial review; never any of them as cell evidence.
2. ChatGPT supports SKILL.md uploads (Business/Enterprise/Edu; help.openai.com article 20001066). Lane D = lane C rules.
3. Codex: one copy in ~/.codex/skills (not ~/.agents/skills), stamped with content sha; Claude Code: symlink.
4. Never name models in the skill; defer to the active routing policy (optimax, subagent-model-ladder or host default).
5. TDD is mandatory for scripts: characterisation baseline for code moved unchanged from the 2026-11-29 tools, then a
   red/green cycle per generalised behaviour, plus a golden regression against the 2026-11-29 run.
6. No machine paths, user names or model names in shipped files.
