# Content contract for content/ (Docs and Help)

This file is managed by the Ālo Labs site kit and is rendered from `site.config.yaml`: `alo-site doctor` fails when it is edited, and `alo-site upgrade <version>` rewrites it. It is for contributors writing pages, and it is not published. Paths are relative to the site folder, the one that holds `site.config.yaml`.

## Layout
- `content/docs/**/*.md` becomes `/docs/<path>/` (Docs: How Silver Bullet is built and why, for contributors and technical readers.)
- `content/help/**/*.md` becomes `/help/<path>/` (Help: How to install Silver Bullet, use it day to day and fix what goes wrong.)
- `index.md` in a section folder is that section's landing page. A section without one gets a generated list of its pages.
- File and folder names are lowercase kebab-case; the path (without `.md`) is the URL slug.

## Frontmatter (YAML, required at the top of every page)
```yaml
---
title: Install the project       # required, plain text, becomes the page h1
summary: One sentence that says what the page answers.   # required
order: 20                        # required integer; sidebar sort within the section
keywords: [install, setup, quick start]   # required list, 3-12 search terms including synonyms
group: Getting started           # optional sidebar group heading
---
```
Give the landing page `order: 0` and the rest 10 to 99. Pages of the same group sit together in the sidebar, in `order`.

## Markdown
- GitHub-flavoured Markdown: headings, lists, tables, fenced code blocks with a language, blockquotes, emphasis, inline code.
- Do not write an h1 (`# ...`); the title is the h1. Start sections at `##`, then `###`. Heading text must be unique within a page; its id is the lowercase heading with spaces turned into hyphens, as on GitHub.
- No raw HTML (it is shown as text). No images (none are published).
- Links to another content page: the relative path to its `.md` file, with an optional anchor: `[quick start](../help/quick-start.md#install)` or `[architecture](architecture.md)`. The build rewrites them and fails on a missing page or heading.
- Links to files in the repository: the full GitHub URL, for example `https://github.com/alo-exp/silver-bullet/blob/main/README.md`.
- External links: full `https://` URLs are allowed in text links (citations). Never embed external resources.
- Credit only Ālo Labs as the maker.

## External doc sources
27 pages are not files in this folder. The build reads them from the repository at build time, so a revision there is published by the next deployment; do not copy them here. The list is `externalDocs` in `site.config.yaml`:

| Source | Page | Link to it as |
| --- | --- | --- |
| `docs/TROUBLESHOOTING.md` | `/help/troubleshooting/` | `help/troubleshooting.md`, written relative to the linking page |
| `docs/CONSENT.md` | `/help/tool-consent/` | `help/tool-consent.md`, written relative to the linking page |
| `docs/ARCHITECTURE.md` | `/docs/architecture/` | `docs/architecture.md`, written relative to the linking page |
| `docs/ENFORCEMENT.md` | `/docs/enforcement/` | `docs/enforcement.md`, written relative to the linking page |
| `docs/ORCHESTRATOR.md` | `/docs/orchestrator/` | `docs/orchestrator.md`, written relative to the linking page |
| `docs/HOOKS.md` | `/docs/hooks/` | `docs/hooks.md`, written relative to the linking page |
| `docs/CONFIGURATION.md` | `/docs/configuration/` | `docs/configuration.md`, written relative to the linking page |
| `docs/composable-flows-contracts.md` | `/docs/flow-contracts/` | `docs/flow-contracts.md`, written relative to the linking page |
| `docs/workflow-composition-matrix.md` | `/docs/composition-matrix/` | `docs/composition-matrix.md`, written relative to the linking page |
| `docs/evidence-schema.md` | `/docs/evidence-schema/` | `docs/evidence-schema.md`, written relative to the linking page |
| `docs/RUNTIME-COMPATIBILITY.md` | `/docs/runtime-compatibility/` | `docs/runtime-compatibility.md`, written relative to the linking page |
| `docs/CODEX-CLOUD.md` | `/docs/codex-cloud/` | `docs/codex-cloud.md`, written relative to the linking page |
| `docs/PLUGIN-BOUNDARIES.md` | `/docs/plugin-boundaries/` | `docs/plugin-boundaries.md`, written relative to the linking page |
| `docs/KNOWN-LIMITS.md` | `/docs/known-limits/` | `docs/known-limits.md`, written relative to the linking page |
| `docs/SECURITY.md` | `/docs/security/` | `docs/security.md`, written relative to the linking page |
| `docs/FIVE-TOOL-STACK.md` | `/docs/five-tool-stack/` | `docs/five-tool-stack.md`, written relative to the linking page |
| `docs/GRAPHIFY.md` | `/docs/graphify/` | `docs/graphify.md`, written relative to the linking page |
| `docs/AGENTMEMORY.md` | `/docs/agentmemory/` | `docs/agentmemory.md`, written relative to the linking page |
| `docs/RTK.md` | `/docs/rtk/` | `docs/rtk.md`, written relative to the linking page |
| `docs/CONTEXT-MODE.md` | `/docs/context-mode/` | `docs/context-mode.md`, written relative to the linking page |
| `docs/LEANCTX.md` | `/docs/leanctx/` | `docs/leanctx.md`, written relative to the linking page |
| `docs/ALUMNIUM.md` | `/docs/alumnium/` | `docs/alumnium.md`, written relative to the linking page |
| `docs/SEARCH-CLI.md` | `/docs/search-cli/` | `docs/search-cli.md`, written relative to the linking page |
| `docs/TESTING.md` | `/docs/testing/` | `docs/testing.md`, written relative to the linking page |
| `docs/CICD.md` | `/docs/ci-cd/` | `docs/ci-cd.md`, written relative to the linking page |
| `docs/RELEASE.md` | `/docs/release/` | `docs/release.md`, written relative to the linking page |
| `docs/NEW-WORKFLOW.md` | `/docs/new-workflow/` | `docs/new-workflow.md`, written relative to the linking page |

These files have no frontmatter and are not held to the rules above. The title, summary, order, group, keywords and the note (if any) come from the list. The file's first h1 is dropped (a later h1 becomes an h2), an image becomes a link to the file on GitHub, and a relative link is read from the file's place in the repository: to another listed source it becomes the site page, to any other file its address on GitHub. The build still fails on a link to a missing file or heading, or a link that is not `https://`. Do not add a content file at the same path as a listed page.
