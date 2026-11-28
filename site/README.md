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

Each demo's long docs have one source of truth: the files under `demos/<demo>/`. `scripts/sync-docs.mjs` runs before `dev` and `build` and generates these pages. They are git-ignored, so edit the source, not the page.

| Page | Generated from |
| --- | --- |
| Walkthrough | `demos/routing-policy/README.md` |
| Production notes | `demos/routing-policy/PRODUCTION-NOTES.md` |
| Concepts | `src/templates/routing-policy-concepts.md`, with the example policy filled in from `demos/routing-policy/policies/example-policy.yaml` |
| Reference | `src/templates/routing-policy-reference.md`, with the version table filled in from `demos/routing-policy/pins.env` |

Relative links in the demo docs become site pages where one exists, and GitHub URLs otherwise. A missing source file fails the build with its path.

The Overview page (`src/content/docs/demos/routing-policy/overview.md`) and the landing page (`src/content/docs/index.mdx`) are written by hand.

After `astro build`, `scripts/check-links.mjs` checks that every site link lands on a page and that every `#anchor` on it exists. A broken link fails the build.

## Design

[`DESIGN.md`](DESIGN.md) holds the design plan (palette, type, layout and principles), its review, and the screenshot critiques. Read it before you change `src/styles/theme.css` or `src/components/`.

## Deploying

Netlify builds the site from `netlify.toml` at the repository root: base `site`, command `npm run build`, publish `dist`. It rebuilds when `site/` or `demos/` changes.
