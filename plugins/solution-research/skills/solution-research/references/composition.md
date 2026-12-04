# Composition with other research tools

This skill owns the checklist, ratings, gates, scores and report. Other tools help find things. None of them produces evidence for a cell.

| Tool | Where it fits | Not for |
|---|---|---|
| hyperresearch full run | Rigorous landscape (stage 03), and due diligence on finalists | Quick, Standard, any cell evidence |
| hyperresearch primitives (`hpr fetch`, `hpr fetch-batch`, `hpr scholar`, `hpr escalation`) | Optional page fetching, specialist source discovery and the browser lane | Any step that needs the run's own page snapshots, unless the text is copied into `pages/` |
| deep-research skill | Quick and Standard landscape (stage 03) | Cell evidence |
| perplexity skill | A missed-candidate probe (stage 04) and the final adversarial review (stage 15) | Cell evidence, rating, scoring |

Rule: a report, an answer or a summary from any of these is a lead. Follow it to the primary source. Only a saved page with a verbatim quote counts.

## hyperresearch full run (Rigorous only)
- Use it for the landscape question: what exists, how the category is divided, who the leaders are, which stacks people run, what the buyers' trade-offs are.
- Give it a query that names the category, the use case and the dates. Do not give it the checklist or the user's confidential context.
- It writes a vault and a final report. Copy the final report to `landscape/summary.md`. Copy the list of sources it fetched to `landscape/sources.md`. Do not point later stages at the vault.
- Finalist due diligence: for each finalist, run a short hyperresearch pass on the product's maturity, risks, funding or maintainer health, security history, and migration stories. The output goes into `landscape/dd-<slug>.md`. It informs the practical weight section. It does not change a rating.
- If `hpr` or the step skills are missing, say so in one line, run the deep-research skill instead, and note the downgrade.

## hpr primitives
- `hpr fetch` and `hpr fetch-batch` fetch pages as notes. They are an optional backend. When used, copy each page's text into `pages/<slug>/<sha1(url)>.txt` with the three header lines. The vault is not the evidence store.
- `hpr scholar` finds academic and specialist sources. It is rarely useful here. Use it for regulatory or standards questions.
- `hpr escalation` queues pages that a headless fetch cannot read. A browser fetcher drains the queue one item at a time. It never solves CAPTCHAs or logins. Items that need a human go in the ledger `blocked` list, and the item is `unverified`.
- Never let a primitive run login flows, sign-ups or forms. Rule one applies.

## deep-research skill (Quick and Standard)
- Run it at quick or standard depth for the landscape. Copy the report to `landscape/summary.md`.
- It cites sources. Follow each cited page that you rely on and save it under `pages/`.
- It is not a substitute for discovery. Its candidate list is an input to the ledger.

## perplexity skill
- **Missed-candidate probe (stage 04).** After the angles are merged, ask: "what other products in this category would an expert name that this list lacks?" Give it the category words and the list of names, not the user's context. Treat every name as a lead. Each new name enters the ledger with `discovered_via: perplexity-probe`.
- **Final adversarial review (stage 15).** Give the roster the report text, the checklist, and the rules. Ask for factual errors, unsupported claims, hidden assumptions, missing candidates and overclaims. This is a review loop on the report. You make the edits. Verify every finding against the primary sources before applying it. Decline findings that conflict with the preregistration.
- Requires the user's authorization for the third-party tool. If the skill is missing or the user declines, skip it and say so in the report.
- Never paste secrets or private user details into it.

## Handoffs
| From | To | File |
|---|---|---|
| landscape tool | stage 04 and 05 | `landscape/summary.md`, `landscape/sources.md` |
| discovery agents | ledger | `discovery/raw/<angle>.json` |
| probe | ledger | `discovery/raw/probe-<n>.json` (write the names in the same shape) |
| fetch tools | evidence | `pages/<slug>/<sha1(url)>.txt` |
| due diligence | report practical weight | `landscape/dd-<slug>.md` |
| review loop | report | edits applied by the lead, with a note in the run log |

## Fallbacks
- No hyperresearch: use deep-research, then a plain search with a stated limit.
- No deep-research: do a short sequential search yourself and write `landscape/summary.md` with the sources listed.
- No perplexity: use a self-review pass with the rules in `report-rules.md`, and say that no adversarial review was run.
