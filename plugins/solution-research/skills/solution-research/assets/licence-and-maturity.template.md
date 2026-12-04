# Licence admission rule and maturity tiers for [run title]

Fixed at preregistration, before any rating. Copy to `licence-and-maturity.md` in the run folder.
This is a research rule, not legal advice. Where a licence is unclear, flag it for counsel and show both readings.

## Use case
State the user's use case in one line (own business only, client services, resale or hosted offering). The use case decides which classes are admitted.

## Classes
- **Class O.** OSI-approved licences.
- **Class P.** Any commercial use except a competing offering. Examples: AGPL or GPL with attribution or branding terms; a copyleft licence with a no-compete-hosting rider; source-available licences whose grant allows production use (read the Additional Use Grant, if any).
- **Class I.** Internal business use only (for example Commons Clause or Sustainable Use style licences).
- **Fail.** Volume caps the user could reach; paid-only; revocable or terminable-at-will grants; object-code-only distributions or binaries with non-public code; discretionary "contact us for commercial use"; proprietary licences with no public commercial grant.

## Admission by use case
Copy from `run-config.json` (`licence.admitted_classes`). Example: own business admits O, P and I; client services admits O and P; resale or hosted offering admits O.

## Evidence for each licence record (`licence/<slug>.json`)
- The licence file read at the pinned tag or commit, not the default branch.
- Verbatim quotes (at most 30 words each) of the grant, every restriction, any additional use grant and any change date.
- A scan for sub-licences: `ee/`, `enterprise/`, `.ee.`, SPDX headers, package manifests, licence-key checks.
- The licence of any binary or image if it differs from the source.
- Class (O, P, I or Fail) and the reason.

## Paid and enterprise parts
Code under a separate enterprise or commercial licence, or behind a licence-key check, is none even if it runs without a key. A vendor label ("Enterprise", "Pro") with no separate licence and no gate in the code is not a licence fact. Record both readings and rate on the code path.

## Maturity tiers
Reported beside scores. They do not change feature ratings. Facts come from the host API on the snapshot date. Thresholds are in `run-config.json` (`maturity`).
- **M1 age.** Created at least the minimum age before the snapshot (Established needs the longer age).
- **M2 stable release.** At least one non-prerelease release in the window, and the rated version is not labelled alpha, beta, rc or prerelease.
- **M3 bus factor.** At least the minimum number of human contributors with enough commits in the last 12 months (bots excluded), and the top contributor under the share limit.
- **M4 activity.** A commit within the commit window and a release within the release window.
- **M5 adoption.** At least two of: stars, outside issue or PR authors, package or image pulls, an independently verifiable named production user.
- **Established.** All five at the longer age, plus the minimum active contributors.
- **Maintained.** M1, M2 and M4, plus M3 or M5.
- **Early.** Active but fails M1 or M2.
- **Dormant.** Fails M4.

If the facts fit no tier cleanly (for example M1, M2 and M4 pass but neither M3 nor M5), assign the lower tier, flag it in the report and show the other reading.
Products with no releases fail M2 and M4 on the letter. If the project uses tags or the default branch only, record that and show the alternative tier.

## Gate
The headline uses products at or above the gate tier. Add-on modules get their own tier. Ungated figures stay in the tables, labelled as ungated.
