# Stage 04: Discovery and the ledger

## Purpose
Find every credible candidate, and give every row a disposition. Nothing found is allowed to vanish.

## Inputs
`landscape/summary.md`, `preregistration.md`, `run-config.json` (`discovery`).

## Steps
1. Choose angles (at least four in Standard and Rigorous): code host search, package and image registries, curated lists, "alternatives to X" pages, forums and discussions, app and plugin marketplaces, analyst and review sites, regional hosts and non-English sources, vendor integration pages, published stacks. Add the adjacent categories from the landscape.
2. Render the discovery brief for each angle: `sr.py brief discovery --run <dir> --slug <angle>`. One subagent per angle, one output file each, in parallel. In lanes with no subagents, run the angles one after another.
3. Validate each output: `sr.py validate <dir>/discovery/raw/<angle>.json`.
4. Merge: `sr.py ledger merge --run <dir>`. It merges `discovery/raw/*.json` into `ledger.json`, dedupes by upstream repository or domain, and keeps `discovered_via` for every row.
5. Triage every row. Valid dispositions:
   - `rated` (full path) or `screened` (single pass, labelled);
   - `excluded:<code>` with evidence (duplicate, fork, not-a-product, out-of-category, abandoned, no-public-source, licence-not-admitted, other);
   - `deferred:<reason>`, named in the report Limits;
   - `merged-into:<slug>`.
6. Probe for what was missed. Run a second pass with different vocabulary. Add the missed-candidate probe from `composition.md` if available. Add each new name through the same raw file shape.
7. Run `sr.py ledger gate --run <dir>`. Fix every row it lists.
8. Choose who gets full rating, screening or nothing: the shortlist rule belongs in the preregistration (for example a score bar for promotion from screening). Apply it as written.

## Commands
- `python3 <skill-dir>/scripts/sr.py brief discovery --run <dir> --slug <angle>`
- `python3 <skill-dir>/scripts/sr.py validate <file>`
- `python3 <skill-dir>/scripts/sr.py ledger merge --run <dir>`
- `python3 <skill-dir>/scripts/sr.py ledger gate --run <dir>`

## Outputs
`discovery/raw/*.json`, `ledger.json`.

## Gate
G1: every ledger row has a disposition from the list above. An excluded row has evidence. Deferred rows are named in the report Limits when a report exists.

## Mode and lane differences
- Quick: one or two angles, a short list, the probe if time allows. Rows still need dispositions.
- Standard: four angles or more.
- Rigorous: four angles or more, a second independent probe, regional hosts, and a saturation note per angle.
- Lane C and D: sequential angles; web search only.

## Lessons this stage guards against
- **Found but never carried forward.** A strong candidate that appeared in discovery and then disappeared from the work. The disposition gate stops this. It is run again at the final gate.
- **Discovery noise.** Forks, mirrors, templates, tutorial repos and listicles flood results. Collapse forks to the upstream. Treat listicles as sources of leads. Record exclusions with a code, not silence.
- **Do not exclude on immaturity here.** Young or dormant products are listed and tiered at stage 06. The gate tier controls the headline later.
- **Rate limits and blocks.** A blocked host is a coverage gap, not a failure to hide. Record it in `blocked`, do not bypass, and name it in Limits.
- **Single-angle bias.** One search channel misses products. Several angles, regional hosts and a probe widen recall.
- **Incremental additions.** On an update run, new candidates enter here and carry a flag "added later". Re-run the gate.
- **Adjacent categories.** Include them so combinations can use them.
