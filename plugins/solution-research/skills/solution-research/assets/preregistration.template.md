# Preregistration: [run title]

Written before any product is rated. `sr.py init --approved-by NAME` hashes this file and `run-config.json` (`--assumed` when nobody can approve interactively).
After that, a change is an amendment (`sr.py amend --reason R --approved-by U`) and is logged. A second `init` is refused.
Plain words. Short sentences. Fill every section. Write "none" where a section does not apply.

## 1. Question
- The decision this run informs:
- The question in one sentence:
- Question type (landscape, alternatives to a named product, combination replacement, build-vs-buy):
- Reference product, if any (the product others are compared with):
- Who reads the result and what they will do with it:

## 2. Scope
- Category definition (what is in, what is out):
- Use case (own business only, client services, resale or hosted offering, other):
- Deployment (self-hosted, hosted, either):
- Editions that count (see section 6):
- Constraints (budget, region, data residency, compliance, languages, stack):
- Snapshot date (all facts are as of this date):

## 3. Mode, lane and cost
- Mode (quick, standard, rigorous) and why:
- Lane (A Claude Code, B Codex, C Claude.ai, D ChatGPT) and capabilities found:
- Estimate from `sr.py estimate` (items, products, passes, subagent runs, time):
- Approved by, and when:

## 4. Rating rules (frozen)
- Levels and points (copy from `run-config.json`):
- Weights and what makes an item must, should or nice:
- Wording rule: parts joined by "and" or commas are all required for native. "Or" means any one suffices. A parenthetical with "e.g.", "for example" or "such as" lists examples. A parenthetical without those words lists required parts. A missing required part with the core present is partial.
- Availability rule (copy from `run-config.json`):
- Integration rule: a specific third-party app, or a documented API or webhook route that needs custom code for this purpose. Generic connectors and "you could build it" earn nothing.
- Operator-supplied provider accounts (mail relay, SMS, model API keys) do not lower a level.
- Infrastructure outside the product is not a product feature.
- Deployment-model rule: which items a deployment choice satisfies by itself, and which it does not:
- Code path decides between conflicting vendor statements (for products with public code).
- Evidence rule: url, verbatim quote of at most 30 words, saved page text. A "none" needs a note of what was searched, including a code search for open-source products.
- Never infer from another product. Do not install or run anything (unless section 9 says otherwise).

## 5. Checklist
- Sources the checklist is built from (at least three products, including one that is not the market leader, plus the user's own needs):
- Group list:
- How must, should and nice are assigned:
- Rule for additions found later (merge pass, logged as an amendment):

## 6. Licence, edition and maturity
- Licence admission for this use case (copy from `run-config.json`; the classes are O, P, I and Fail):
- Edition rule (which edition is rated, how paid or gated parts are treated):
- Entitlement-gated modules, `licence.entitlement_gated` ("none": a gated feature counts as none; "keep": the level stands where the ruling read the gate and found it on in the free default install; the code path decides) and why:
- Maturity thresholds and gate tier (copy from `run-config.json`):
- Facts source and date for maturity:
- Legal ambiguity: flag for counsel. This run gives no legal advice.

## 7. Combination rules (skip if not used)
- Primary predicate (items a primary member must hold):
- Family map (members that count as one family):
- Connector rule and engine-local items:
- Maximum size, strict and lenient variants:
- Beat margin and tie tolerance, and the sensitivity band that can raise the margin:
- Headline pool (gate tier):

## 8. Decision rules
- What counts as "beats", "ties" and "loses":
- What would change the verdict:
- Weight sensitivity schemes to report:
- Variants to report beside the main reading, each as `{name, products?, set_level, where}` (for example gated parts as none):

## 9. Method limits
- Hands-on testing (default: none; reading only):
- Sources that are expected to block (rate-limited hosts, bot walls, login-only):
- What the run will not cover:

## 10. Approval
- Approved by (user, or "assumptions recorded, no interactive approval"):
- Assumptions made for questions the user did not answer:
- Date:
