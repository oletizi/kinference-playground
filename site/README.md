# kinference-playground docs site

The docs site for the playground's demos, built with [Astro](https://astro.build/) and [Starlight](https://starlight.astro.build/).

## Run it locally

From the repository root:

```bash
just site-dev     # serve the site with live reload
just site-build   # build into site/dist from a clean cache, then check every site link
just site-test    # run the site's script tests
```

Astro 7.4 needs Node 22.23.4 or newer (`engines` in `package.json`). The `just` recipes run under Node 22.23.5 through `npx`, so they work with an older local Node.

## Where the pages come from

Each demo's long docs have one source of truth: the files under `demos/<demo>/`. `scripts/sync-docs.mjs` runs before `dev` and `build` and generates these pages for every demo listed in `scripts/demos.mjs` (a test checks that list matches the directories under `demos/`). They are git-ignored, so edit the source, not the page.

| Page | Generated from |
| --- | --- |
| Walkthrough (every demo) | `demos/<demo>/README.md` |
| Production notes (demos that have them) | `demos/<demo>/PRODUCTION-NOTES.md` |
| Concepts (routing policy) | `src/templates/routing-policy-concepts.md`, with the example policy filled in from `demos/routing-policy/policies/example-policy.yaml` |
| Reference (routing policy) | `src/templates/routing-policy-reference.md`, with the version table filled in from `base/pins.env` |

Relative links in the demo docs become site pages where one exists (including another demo's walkthrough or production notes), and GitHub URLs otherwise. A missing source file fails the build with its path.

Each demo's Overview page (`src/content/docs/demos/<demo>/overview.md`) and the landing page (`src/content/docs/index.mdx`, with its demo rows in `src/components/DemoRoutes.astro`) are written by hand. A new demo needs an entry in `scripts/demos.mjs`, a sidebar group in `astro.config.mjs`, an overview and a landing row; the tests fail until all four exist.

After `astro build`, `scripts/check-links.mjs` checks that every site link lands on a page and that every `#anchor` on it exists. A broken link fails the build.

## Design

[`DESIGN.md`](DESIGN.md) holds the design plan (palette, type, layout and principles), its review, and the screenshot critiques. Read it before you change `src/styles/theme.css` or `src/components/`.

## Deploying

Netlify builds the site from `netlify.toml` at the repository root: base `site`, command `npm run build`, publish `dist`. It rebuilds when `site/` or `demos/` changes.
