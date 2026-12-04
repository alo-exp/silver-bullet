# Using Perplexity's GitHub Connector for Multi-AI Reviews

**Date:** 2026-10-13
**Source:** Hands-on use during a client site (<org>/<repo>) review round, run by Claude Code (Opus 5.5) driving Perplexity in the in-app browser.
**Status:** Research note, input for a future Silver Bullet (SB) workflow.

## Context
- The owner connected Perplexity to their GitHub account (2026-10-13) and asked to use the connection for multi-model reviews of a built website.
- Setup used:
  - An orphan branch `<review-branch>` in <org>/<repo>, holding a reviewer brief, one text file per page, a page index (PAGES.md) and a sitemap/navigation document.
  - In each Perplexity chat: model chosen (GPT-6.1 Sol, Gemini 3.8 Flash), web search off, GitHub added via the `@GitHub` mention.
  - The prompt named the repository, branch and files.
- Earlier rounds pasted text slices or attached files. Screenshot attachments hit Perplexity's weekly file-upload limit partway through.

## Findings

### What worked
- **It reads the actual repository.** A test chat, with web search off and GitHub enabled, listed a source directory of the repository correctly and quoted line 1 of a data file exactly. It also reported the file's SHA.
- **It handles many files in one turn.** GPT-6.1 Sol read the brief, the index and 18 page files from `refs/heads/<review-branch>` in one answer. Its findings quoted exact text, and it stated which branch it had read.
- **No upload limit.** Connector reads did not count against the weekly file-upload limit that blocked the screenshot attachments. This is the main efficiency gain over pasting or attaching.
- **Different model families complement each other.** GPT and Gemini overlapped on the real problems (repeated sections, Title Case slips) and each found issues the other missed.

### Limits
- **No images.** Asked to open a JPEG in the repository, the model got only file metadata ("successfully downloaded binary file" plus a SHA), not the pixels. Visual review still needs attachments.
- **Static only.** It cannot build, run tests or reproduce behavior, so runtime claims are inference.
- **It invents things.** Gemini proposed a made-up legal entity name, accounting standards and badge assets. It also reported text-export artifacts as defects (flattened links, chart labels). Every finding must be verified against the source.
- **Coverage is unclear.** You can't see which files the model actually opened. Ask for a "files read" list and give an explicit file list.
- **Access is account-wide.** The connector sees every repository the GitHub account can reach, including private ones. Limit the GitHub app to selected repositories for confidential work, and state the allowed repository and branch in the prompt.
- **The interface is fiddly to automate.**
  - The `@GitHub` mention must be added through the composer's autocomplete.
  - Pasting text over the chip removes it.
  - The model selector sometimes reset between chats.
  - It works through browser automation, but not as cleanly as an API.
- **Untested:**
  - pull-request or diff review (Perplexity suggested "Review my latest pull request");
  - posting review comments back to GitHub;
  - behavior on large repositories or very long diffs.

## Recommended Workflow (Draft, for SB)
1. **Freeze the target.** Push a review branch or open a PR, and pin the commit SHA in the prompt.
2. **Brief the reviewers.** Write a short `REVIEWER-BRIEF.md` with the conventions, architecture and settled decisions, so reviewers don't re-raise them, plus a "principle challenge" channel for disagreements.
3. **Scope explicitly.**
   - Name the files or the diff.
   - Require `file:line` citations and a "files read" list.
   - Give a severity scale (Critical, Major, Minor, Polish) and require a specific fix for each finding.
4. **Diversify models.** Use two or three models from different families, each in a fresh chat, with web search and memory off. Never use "Best" or auto-routing models.
5. **Add a no-invention rule.** Reviewers must not propose names, standards, facts or APIs that aren't in the supplied files. Where something is missing, they say what the owner must supply.
6. **Triage independently.**
   - The orchestrating agent checks each finding against the source, the build or the tests.
   - It logs accepted and rejected findings with reasons.
   - Fixes ship as bounded work packages.
7. **Iterate.** Run another cycle on the fixed version, and stop when a round turns up no new Critical, Major or Minor issues.
8. **Keep it advisory.** Build, test, lint and security gates stay in CI. Multi-AI review is a second opinion, not a gate.
9. **Housekeeping.** Delete review branches, gists and threads when the work is done, and restrict the connector's repository scope.

## Open Questions for the SB Workflow
- Can PR or diff review through the connector replace branch-file review for code changes?
- Should screenshots for visual review be stitched or composited to stay within upload limits?
- Is there a scriptable way (an API or saved prompts) to avoid driving the UI with browser automation?
