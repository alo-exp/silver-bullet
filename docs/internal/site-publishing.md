# Site, Help and Docs Publishing (maintainers)

Maintainer rules for work under `site/`: the homepage, the Help and Docs sections and the share image. Moved here from `AGENTS.md`, which links to this page.

## Authoring

- The site is built with the Ālo Labs site kit from [alo-exp/design](https://github.com/alo-exp/design), pinned as `alo-design` in `site/package.json`. `site/AGENTS.md` (imported by `site/CLAUDE.md`) is the kit's brief for this site and `site/content/CONTRACT.md` is the contract every Markdown page follows; read both before editing. The kit owns colours, type, the page chrome and search; `alo-site doctor` fails when one of its managed files is edited.
- `site/landing.html` is the homepage. Help pages live in `site/content/help/`, with one page per workflow in `site/content/help/workflows/`. Docs pages live in `site/content/docs/`, and most of them are files from `docs/` published in place through `externalDocs` in `site/site.config.yaml`, so a fix to such a file is a fix to the site.
- The version comes from `package.json` at build time; never type a release number into a page.
- Website, Help and Docs copy is written and reviewed by delegated subagents rather than by the parent agent alone; the maintainer's host-level subagent model policy lives in their global agent rules, not in this repository.
- To move to a new kit release, run `npx alo-site upgrade <version>` in `site/`, then the checks below.

## Workflow catalog order

Workflow listings on the homepage (`site/landing.html`), in the Help sidebar (the `order` of the pages in `site/content/help/workflows/`) and on the workflows overview follow typical software-delivery lifecycle order, top to bottom: entry/router → discovery/planning → primary delivery → fast/specialized paths → infrastructure → ship/release → reusable post-delivery gates → operations/learning. This is a presentation order, not runtime composition order; `tests/scripts/test-site-content-freshness.sh` checks it, along with each workflow page's composition line against `docs/apo-catalog.json`.

## Checks before pushing

- In `site/` (after `npm ci`): `npm test`, `npm run build`, `npm run doctor` and, with a browser installed, `npm run test:browser`.
- From the repository root: `bash tests/scripts/test-site-content-freshness.sh` and `bash tests/scripts/test-site-doc-freshness.sh`. The full suite is not required for site-only work.
- `bash scripts/site-preview.sh start` serves the built site at `http://127.0.0.1:8765` for a look in the browser; the site-preview hook expects it while site files are edited.

## Publishing

- Content under `site/` can be published as a direct commit to `main` without a patch release, version bump, tag or GitHub release. Do not bump `package.json` or plugin manifests, or run release automation, for a site-only publish unless a release was requested.
- `.github/workflows/pages.yml` (kit-managed) runs on pull requests and on pushes to `main` that touch `site/**`, `docs/**`, `package.json` or the workflow. It tests, builds and checks the rendered pages in a browser; only a run on `main` deploys. CI (`ci.yml`) still runs on every push, but a site-only publish does not wait for it.
- The custom domain is `sb.alolabs.dev`, set by `domain` in `site/site.config.yaml`.
- Latency: `actions/deploy-pages` can wait several minutes in GitHub's queue, and GitHub Pages serves `Cache-Control: max-age=600`, so `https://sb.alolabs.dev/` may show the old page for up to ten minutes after the workflow succeeds. Allow up to about fifteen minutes end to end.

## Announcing a publish

Do not report a change as live until the deployed page shows it. A pushed commit or a successful Pages workflow is not enough: fetch the public URL (for example `https://sb.alolabs.dev/` or the specific Help page), confirm markers from the commit (hero copy, headings, table rows, removed sections), and check the response headers (`Last-Modified`, `ETag`, `Cache-Control`, `Age`). If the content does not match yet, wait for `pages.yml` and fetch again, or report honestly that the deploy is pending, failed or cached.

The report names the commit SHA on `main`, what went live, an explicit **LIVE** or **NOT LIVE** status with the fetched evidence, the GitHub release URL if a release was cut, and whether the site tests passed.
