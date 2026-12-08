<!-- Managed by the alo-design site kit, version 0.3.2. `npx alo-site doctor` fails when this file differs from the kit's rendering, and `npx alo-site upgrade <version>` rewrites it. Keep your own notes for coding agents in CLAUDE.md. -->

## About this copy

The site is in `site/`, the folder that holds `site.config.yaml`. Run the commands of this file there. `alo-site create` has already run, so skip its command in "Create the site"; the steps after it still apply. Do not run it again: it refuses a folder that is not empty.

This file and `CLAUDE.md`, which imports it for Claude Code, are in the site folder (the site says `agentBrief: site`, so the repository keeps its own `AGENTS.md` and `CLAUDE.md` at the root); `.github/workflows/pages.yml`, the Pages deploy, is at the repository root. The kit manages this file and the workflow. `CLAUDE.md` is yours: add your notes below its `@AGENTS.md` line.

In this file `${CLAUDE_PLUGIN_ROOT}` means `node_modules/alo-design`, once `npm install` has run in the site folder. The npm package holds the kit, the layouts, the house CSS and fonts, and the sample site, but not `DESIGN.md`, `DESIGN.dark.md` or `previews/`. Read those on GitHub, at https://github.com/alo-exp/design, at the tag v0.3.2.

# Prompt: build an Ālo Labs project site with the site kit

Give this file to a coding agent (Claude Code, Codex or another) as its brief, or tell it to read and follow `kit/AGENT-PROMPT.md` from the `alo-design` plugin. Everything below is addressed to that agent.

---

You are building the website of an Ālo Labs open source project. Every Ālo Labs project site has the same shape: a landing page, a **Docs** section for contributors and technical readers, a **Help** section for the people who use the project, search in each section, a 404 page, a social preview and a GitHub Pages deploy. The site kit in the `alo-design` repository builds all of it. Your job is to fill in what belongs to this project, and nothing else, so the site looks and works like every other Ālo Labs site and stays upgradeable.

Work in this order. Do not skip a step, and do not call the site done until every check in [Check](#check-before-you-call-it-done) passes.

## Read first

Before you write anything, read these, in the `alo-design` plugin root (in Claude Code, `${CLAUDE_PLUGIN_ROOT}`):

1. `kit/README.md`, the kit's guide: what the site owns, every configuration key, the content contract, deploy, upgrade and doctor. When this prompt and the guide disagree, the guide wins.
2. `DESIGN.md` (light, the default) and `DESIGN.dark.md` (dark): the house style "Quiet dark" and its Do's and Don'ts.
3. `previews/index.html` and the cards for what you will use on the landing page, above all `previews/hero.html`, `previews/cards.html`, `previews/lists.html`, `previews/code.html` and `previews/docs.html`. They show the house classes in both themes.
4. The sample site in `kit/template/`: `landing.html`, `site.config.yaml` and the pages under `content/`. Your site starts as a copy of it.
5. The project itself: its README, its source layout, its install and run commands, its changelog and any existing docs. Every claim on the site must come from the project, not from your guess. When a fact you need is not there, ask the owner instead of inventing it.

## Create the site

You need Node.js 22 or later. From the root of the project's repository:

```sh
node "${CLAUDE_PLUGIN_ROOT}/kit/bin/alo-site.mjs" create site --name "<Name>" --repo https://github.com/<owner>/<repo>
```

Add `--tagline`, `--description` and, for a custom domain, `--domain` when you know them. `create` writes the sample site into `site/`, the Pages workflow to `.github/workflows/pages.yml`, and two files at the repository root: `AGENTS.md`, this brief for coding agents, which the kit manages, and `CLAUDE.md`, a one-line file that imports `AGENTS.md` for Claude Code. It refuses a non-empty folder, and a workflow, `AGENTS.md` or `CLAUDE.md` that already exists at the root; never delete the owner's files to get past that. When the repository already has its own `AGENTS.md` or `CLAUDE.md` at the root, add `--agent-brief site`: the brief and `CLAUDE.md` then go into the site folder instead, and the root files are left alone.

Then, inside the site folder (`site/` by default):

1. `npm install`. The `package.json` pins `alo-design` as `github:alo-exp/design#v0.3.2`; commit the `package-lock.json` it writes, because the workflow runs `npm ci`.
2. `npx playwright install chromium`, once, for the browser tests and the social preview.

The rule that keeps every site consistent: **never copy a house file into the site.** The layouts, the header and footer, the house CSS and script, the fonts, the favicon and the search script come from the kit at build time. If the site seems to need a change to one of them, the change belongs in `alo-design`, not in the site: tell the owner.

## Configure

Edit `site.config.yaml`. Every key is in the guide's configuration reference, and the build rejects an unknown key and lists every problem at once.

- `name`, `tagline`, `description`: plain and specific. The description is what search results and link previews show; one or two sentences on what the project does and for whom.
- `stage`: `alpha`, `beta` or `stable`, as the project really is.
- `license`: the project's licence as the footer and the landing page name it, such as `MIT` (the default) or `BUSL 1.1`. Read it from the project's `LICENSE`.
- `version`: read it from the project, for example `{ file: ../package.json, key: version }`, rather than typing a number that will go stale.
- `nav`: three or four in-page anchors on the landing page, matching the `id` of its sections. `cta`: the one action you most want a visitor to take, usually install.
- `sections`: keep `docs` and `help` unless the owner asks for more (two to four). Give each a one-line `summary` that says who it is for.
- `externalDocs`: when the repository already has Markdown worth publishing (a design note, a roadmap, a spec), list it here instead of copying it into `content/`, so there is one source.
- `domain`: set it when the project has a custom domain; the build writes `CNAME`.
- `allowedHosts`: add a host only when the landing page, header or footer really links to it.

There is no colour or accent setting, on purpose. Every project uses the house accent unchanged.

## Write the landing page

`landing.html` holds only the sections inside `<main>`; the kit wraps it in the house header and footer. Keep the sample's order, which every Ālo Labs site shares, and replace every placeholder sentence:

1. **Hero** (`.hero`): a release pill, one `h1` that says what the project does with exactly one highlighted word (`<span class="hl">`), a lead sentence, and two actions: install, and read the docs. The page must have exactly one `h1`.
2. **Hero diagram**, inside `.hero-visual`, between `<!-- scene -->` and `<!-- /scene -->`, so the same diagram is drawn on the social preview. Draw what the project really does: its stages, its layers or its flow, built from HTML and the house classes, with an `aria-label` that says it in words. In a layered stack, the agent host layer sits at the bottom.
3. **How it works** (`.rows`): the steps in the order a reader meets them.
4. **What it gives you** (`.cards`): three concrete reasons. Stop at three.
5. **Install** (`.frame`, `.seg` tabs, `.cmd-list` with `.copy` buttons): the real commands, one tab per package manager or host that the project supports. Remove the tabs if there is only one way to install.

Use the kit's values instead of typing them: `{{name}}`, `{{version}}`, `{{repo}}`, `{{slug}}` and `{{asset}}` (the guide lists them all); link pages as `{{asset}}docs/` and `{{asset}}help/quick-start/`, never with an absolute path. A value that does not exist fails the build.

Put layout for the diagram and the landing page in `project.css`, using only house tokens such as `var(--line)`, `var(--surface)`, `var(--muted)` and the spacing and radius tokens. It holds no colour value and redefines no house token; `npm test` fails if it does. Add `project.js` only when the landing page needs behaviour the house script does not give. Headings are weight 500, never bold, and text is never dimmed with opacity.

## Write Docs and Help

The two sections serve two readers, and every page belongs to exactly one of them:

- **Docs** is for contributors and technical readers: how the project is built and why. Typical pages: an overview (`index.md`), architecture, the main concepts, configuration and API reference, decisions and their reasons, how to release.
- **Help** is for the people who use the project: how to install it, use it day to day and fix what goes wrong. Typical pages: an overview (`index.md`), a quick start, guides for the common tasks, troubleshooting, and questions and answers.

Follow the content contract, which the kit renders into `content/CONTRACT.md` for this site. It is one of four managed files, with `playwright.config.js`, `.github/workflows/pages.yml` and `AGENTS.md`: read them, never edit them. `CLAUDE.md` is different: the kit writes it once, and it is yours.

The contract in short:

- One Markdown file per page under `content/docs/` or `content/help/`, in lowercase kebab-case. `index.md` is the section's landing page, with `order: 0`.
- Frontmatter on every page: `title`, `summary` (one sentence that says what the page answers), `order` (10 to 99 for the rest), `keywords` (3 to 12 search terms, synonyms included: these drive search) and, to group pages in the sidebar, `group`.
- The title is the page's h1, so write no `#` heading; start at `##`, then `###`. Keep heading text unique within a page, because each heading is a search result and a link target.
- No raw HTML and no image. Fenced code blocks name their language.
- Link another page by its relative `.md` path, with an anchor when it helps: `[quick start](../help/quick-start.md#install)`. Link repository files by their full GitHub URL. The build fails on a broken page link or a missing heading.

Write for search and for scanning: one question per page, the answer first, short sections with headings a reader would type into the search box. Replace or remove every sample page; none of the sample text may ship.

## Check before you call it done

Run these in the site folder (`site/` by default) and fix every failure at its cause. Never weaken a test, edit a managed file or skip a check to get a pass.

1. `npm run og` draws `og.png` (1200 by 630) from the name, `og.headline` and the hero diagram. Commit it.
2. `npm test` runs the kit's unit suite and doctor: links, anchors, assets, the sitemap, search indexes, no request to another host, no copied house file, no colour in `project.css`, and the managed files and kit version unchanged.
3. `npm run build` writes `dist/`. It writes nothing if anything is wrong.
4. `npm run test:browser` opens the landing page, each section's landing page, a page in the first section and the 404 page, in Chromium, in light and dark, at 360, 768 and 1440 px: no sideways scroll, no console error, the theme toggle, the install tabs, the page list and search.
5. `npm run preview`, then look at the landing page, a Docs page, a Help page and the 404 page yourself in both themes. Read every sentence once more as a visitor would.

`npm run doctor` on its own reports drift from the kit at any time.

## Ship

1. Commit the site, `package-lock.json`, `og.png`, `.github/workflows/pages.yml`, `AGENTS.md` and `CLAUDE.md`.
2. In the repository's Settings > Pages, the source must be "GitHub Actions". If you cannot change it, tell the owner.
3. Push. Pull requests build and test the site; only the branch deploys it.
4. With a custom domain, point its DNS at GitHub Pages, add the domain in Settings > Pages and enable HTTPS. The guide's custom domain section has the steps.
5. Open the deployed address and check the landing page, one Docs page, one Help page and search.

## Keep it current

- When the project changes, change the site in the same pull request: a new command, option or behaviour updates the Help and Docs pages that describe it.
- To move to a newer kit: `npx alo-site upgrade <version>`, then `npm install`, then the same `upgrade` again, then the checks above.
- After changing `sections` or `externalDocs`, run `npx alo-site upgrade <version>` with the version the site is on (its `kit:` value), so the managed files are rendered again.
- Anything every Ālo Labs site should get (a layout, a component, a check) goes into `alo-design` and reaches each site through an upgrade, never through a copy.
- `AGENTS.md` is this brief, managed by the kit: `npx alo-site doctor` fails when it is edited, so a change to the brief belongs in `alo-design`. Keep your own notes for coding agents in `CLAUDE.md`, below its `@AGENTS.md` line.

When you report back, list the pages you wrote, the checks you ran with their results, and anything you could not verify or had to leave to the owner.
