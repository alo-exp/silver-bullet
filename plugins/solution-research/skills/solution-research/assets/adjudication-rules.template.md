# Adjudication rules for [run title]

Frozen at preregistration. Copy to `adjudicate/rules.md` in the run folder.
One reading for every product. If a rule here must change, log an amendment and re-rule every affected product.

Rubric: levels and weights are in `run-config.json`. Scope is in `preregistration.md`.

1. **Wording.** Parts joined by "and" or commas are all required for native. "Or" means any one alternative suffices. A parenthetical with "e.g.", "for example" or "such as" lists examples (one is enough). A parenthetical without those words lists required parts. A missing required part with the core present is partial. Read each item as the checklist words it, not as the vendor words it.
2. **Availability.** Released or default-branch features that are documented or plainly user-reachable count. Public beta counts. Early access, "contact us to enable", closed or private beta, alpha or experimental labels, roadmap, "coming soon", open pull requests, features behind flags that are off by default with no documentation for enabling them, and deprecated or removed features are none.
3. **Edition and licence scope.** Only the edition named in the edition rule counts. Code under a licence class that is not admitted for this use case is none, even if it runs without a key. Paid keys, paid plans and hosted-only features are none. Vendor-run add-ons carry the add-on flag.
4. **Code path decides between conflicting vendor statements** (products with public code). If admitted code ships ungated and runs in the standard deployment, it counts even where a pricing page or disclaimer says otherwise. If the code gates it (an entitlement check, a paywall component, a licence check), it does not. Read the gate itself, not the label.
5. **Provider accounts** the operator supplies (mail relay, SMS carrier, model API key, geolocation database) do not lower a level.
6. **Integration** means a specific third-party app, or a documented API or webhook route that needs custom code for that purpose. Generic connectors (Zapier, Make, n8n and similar) earn nothing. Infrastructure outside the product (reverse-proxy allow-lists, DNS, TLS terminated by the operator) is not a product feature: none.
7. **Deployment model.** State here which items a deployment choice satisfies by itself (for example, self-hosting settles a data-residency item). Such a choice satisfies no other item.
8. **Evidence.** A positive level needs a project page, repository file or release note whose text shows the capability. A quote that is present but does not show the capability is not evidence. Prefer the side that read code the other side did not. If neither side has adequate evidence: unverified.
9. **Free tiers.** If the free tier delivers the item as worded, rate it at that level and note the cap. Rate none only when the item wording needs the capped part.
10. **Young or thin projects.** Docs ahead of code do not count. A level based on documentation alone for a project with public code needs a code path or release note that confirms it.
11. **Run-specific rulings.** Add rulings here before the first rating, one line each, with the reason. Rulings added later go through `sr.py amend`.

Output rows: `adjudicate/<batch>.out.json` with `slug`, `id`, `final_level`, `url`, `quote`, `rendered`, `rule` (the number above), `reason`.
