# Docs site design: "decision trace"

How the kinference-playground docs site looks, and why. Read this before you change `src/styles/theme.css`, `src/components/`, or a page's structure.

## Brief

- **Subject:** Kinference deciding where an inference request goes under a routing policy. The demo runs two simulated model copies and a provider stand-in, and the example policy's rule works in stages: `consider` the local copies, `exclude` the busy ones (`avoid-busy-replicas`), `select` by `PredictedTTFT`, and `Reject` when nothing is left.
- **Audience:** platform engineers evaluating Kinference. They read long technical pages and type the commands.
- **Primary job:** get the reader into the walkthrough with a correct picture of what the policy does.
- **Since Pass 5, five demos.** Each is one use case on the same cluster (routing policy, burst to a provider, model aliases, batch work where there is room, simple prompts to a less expensive model). The landing page lets a reader pick the one closest to their need; the trace stays the routing-policy signature.

## Token plan

### Color

Light is the default reading surface. Dark is its own palette, not an inversion.

| Name | Light | Dark | Role |
| --- | --- | --- | --- |
| paper | `#F3F5F8` | `#0F1A2B` | page background: cool grey-blue paper; a deep navy at night |
| ink | `#152238` | `#E3E8F0` | body text, headings and diagram strokes |
| ink-quiet | `#56627A` | `#9AA6BB` | secondary text, captions, dropped candidates |
| rule | `#D3D9E3` | `#24324A` | hairlines, table borders and code panel edges |
| route | `#9A5B00` | `#F2B33D` | the chosen path only: the one route a request takes. Used nowhere else |
| link | `#2E3FB8` | `#A3AEFF` | links and the focus ring |

Amber is the decision. It marks the path a request took, and nothing decorative. Navy and grey carry the structure. A dropped candidate is drawn in ink-quiet with a struck line; it is never red, because being dropped is the policy working, not an error.

### Type

- **Atkinson Hyperlegible Next** for everything a person reads: body and headings. It was designed for legibility, which suits pages people copy commands from. Headings at 700, tight leading, with no other display face.
- **Atkinson Hyperlegible Mono** for code, commands, YAML, and the trace diagram's labels. The diagram's labels are policy field names, so they are code.
- Scale, on a 1.25 ratio: 1rem body (17px base), headings 1.25 / 1.563 / 1.953 / 2.441rem, and the landing headline at 3.052rem (2.441rem on phones). Body line-height 1.6, headings 1.15. Measure capped at 72ch.

### Layout

The landing page is left-aligned, one column, at the same measure as the docs.

```
+-------------------------------------------------------------+
| kinference-playground                      [search] [GitHub] |
+-------------------------------------------------------------+
| Run Kinference on one cluster and watch where each request  |
| goes. One plain lede: one cluster, one pattern per demo.    |
| [Choose a demo]  [Routing policy concepts]                  |
|                                                             |
|  request   tenant: research                                 |
|     |                                                       |
|  consider  copy-a   copy-b        provider: not considered  |
|     |                                                       |
|  exclude   copy-a  --x  more than 2 queued prompts          |
|     |                                                       |
|  select    copy-b  ====> served (HTTP 200)                  |
|  caption: busy-copies step 2, from the walkthrough          |
|                                                             |
|  Demos                                                      |
|  One line: each demo is one use case on the same cluster.   |
|  Routing policy                                             |
|  one hook line                                              |
|  Overview  Walkthrough                                      |
|  ---------------------------------------------------------  |
|  Burst to a provider ... (one row per directory in demos/)  |
+-------------------------------------------------------------+
```

Doc pages use Starlight's layout, with theme tokens applied: a sidebar group per demo and a table of contents on the right. Tables and code panels scroll horizontally inside their own box.

```
+------------+------------------------------------+---------+
| Routing    | Title                              | On this |
| policy     | prose at 72ch                      | page    |
|  Overview  | [code panel, scrolls inside]       |         |
|  Concepts  | [table, scrolls inside]            |         |
|  ...       |                                    |         |
+------------+------------------------------------+---------+
```

### Principles

1. **The signature is the policy's own decision trace.** The landing drawing is a real step from the routing-policy walkthrough (busy-copies step 2), captioned as that demo's, drawn in the policy's own stage names. It shows what Kinference does, not a picture of infrastructure.
2. **Amber means the path taken.** It is spent once per diagram, and on nothing decorative.
3. **Code is content.** Monospace appears only where the text is code: commands, YAML and field names.
4. **Quiet chrome.** No eyebrow labels, no cards, no gradients and no shadows. Structure comes from rules and spacing.
5. **One motion.** On load, the trace's stages appear in order, once. With reduced motion, the trace is static.

## Review against the brief

Each part of the first draft that read as a generic default, and what changed:

- **Dark-first with one bright accent.** This is close to linkerd-playground's teal-on-slate, and to the stock "dark with acid accent" default. Changed: light paper is the default, dark is a navy palette of its own, and the accent is amber with a single meaning.
- **Demo cards on a grid.** This is the SaaS-card kit, and there is one demo. Changed: demos are a plain list of rows, each with its own links, and a new demo is one more row.
- **A hub-and-spoke "request routed to demo cards" drawing.** That was the plan's first idea. It pictures the site, not the subject, and with one demo it would have one spoke. Changed: the drawing is the decision trace of an actual request, which is what Kinference does.
- **IBM Plex with a grotesque display face.** That is linkerd-playground's pairing. Changed: Atkinson Hyperlegible Next and Mono, one family, chosen for legibility.
- **A "lowest PredictedTTFT" label on the select stage.** In busy-copies step 2 copy-b was the only copy left, so that label would claim a comparison that did not happen. Changed: the trace says copy-b was the only copy left, as the walkthrough does.

## Critique log

Screenshot reviews at 360px and 1280px, in light and dark, with what was fixed.

### Pass 1: landing page and the generated pages

Screenshots of the landing page, Concepts, Walkthrough, Reference and Production notes at 360px and 1280px, in light and dark. No page scrolls sideways at 360px.

- **Trace spine broken into dashes.** Each segment only spanned a stage's bottom padding. Fixed: a node on every stage and one continuous spine from node to node. The segment into `select` and the final node are amber.
- **Exclude stage read wrong.** The kept `copy-b` trailed after a long note on the same line. Fixed: one candidate per line, each with its own note.
- **A rule split the splash title from its lede.** That was Starlight's divider between the title and content panels. Fixed: removed on the splash page only.
- **Reference table squeezed on desktop.** The description column was crushed, making rows tall. Fixed: prose cells keep a 16rem minimum, and code values don't wrap.
- **Tables on phones hid most of each row.** Fixed: below 40rem, rows stack. The first cell is bold, the header row is hidden, and long values wrap anywhere.
- **Inline-code padding applied inside the trace.** This put notes about 5px left of their code on phones. Fixed: the inline-code rule skips trace candidates.
- **On phones, "provider" read as a stage name.** Fixed: candidates indent under their stage below 40rem.
- **The dark splash page was wider than the light one.** Starlight's splash width beat a bare `:root`, but only in dark mode. Fixed: `--sl-content-width` set on `:root[data-theme]`, so both themes measure 782px at 1280px.
- **Light amber failed contrast.** `#B86E00` on paper was 3.65:1, below 4.5:1 for the chosen copy's text. Fixed: `#9A5B00` (4.97:1). The other text pairs measure 5.6:1 or better in both themes.
- **Amber was spent on the sidebar's current-page marker.** That breaks "amber means the path taken". Fixed: the marker is ink.
### Pass 2: the hand-written pages

Full-page screenshots of Overview, Concepts and Reference at 360px and 1280px, in light and dark. A check on every page: no page scrolls sideways at 360px, and no code block scrolls.

- **Bold inline code read as "matches :".** The code's padding sat between the term and its colon. Fixed: list items that lead with a policy field use plain code, and only prose terms are bold.
- **Long lines in the example policy and the walkthrough's commands ran off the code panel.** This happened even on desktop: 11 blocks on the walkthrough. Fixed: code blocks wrap and keep their indent, and the copy button still copies the original lines. On phones, one wrapped comment line sits a couple of pixels past the panel's edge, which isn't visible.
- **A stale build hid the wrap setting.** Astro kept the old rendered Markdown in `.astro/`. Fixed: `just site-build` clears `.astro/` and `dist/` first.
- **Copy check:**
  - Every claim on Overview, Concepts and Reference traces to the demo README, PRODUCTION-NOTES, the example policy, the demo Justfile or `config.example.env`.
  - The `listing` command is described as printing the policy's routing rules, its `spec.rules`.
### Pass 3: final-review copy fix

- **The landing lede and site description said "A k3s cluster".** That is wrong for the `existing` provider, which takes any cluster. Fixed: "A Kubernetes cluster, on a VM on your machine or one you already have". A test in `copy-rules.test.mjs` now fails on "k3s cluster" in the site copy. Re-checked at 360px and 1280px, in light and dark, with no overflow.
### Pass 4: the example policy's name

- **The blog post's listing label is not the playground's.** Outside the post it means nothing. The site, the README, the scenario output and the file now say "the example policy", in `policies/example-policy.yaml`. `test/no_blog_label.bats` fails if the label comes back. Re-checked every page at 360px and 1280px, in light and dark: no overflow, and no page shows the blog post's listing label.
- **Not fixed here: the Walkthrough is the README's own wording.** It says "PRODUCTION-NOTES.md lists…". The README is the source of truth for the walkthrough, so changing that wording is a README change for a separate decision, not a site change.
### Pass 5: one page group per demo

Four new demos joined routing policy: burst to a provider, model aliases, batch work where there is room, and a smaller model for small requests. Each has a sidebar group, a hand-written overview, a walkthrough synced from its README, production notes where the demo has them, and a landing row.

The plan, reviewed against this record before building:

- **Rows, not cards.** Each new demo is one more row in the existing list: its name, one hook line, then Overview and Walkthrough. No icons, tags, numbering or status badges. The demos are not a sequence, so they are not numbered.
- **Hooks name the use case, not the mechanism.** A newcomer should be able to pick a row from its first line. Each hook says what happens to a request in plain words, and says no more than the demo shows. The smaller-model hook says the lower cost is only assumed.
- **Amber stays the trace's alone.** Nothing on the new rows or pages uses it.
- **Overviews follow routing policy's.** The same caution and note, then what you'll see, what you need and where to go next. The smaller-model overview adds "What it does not show", from the README's limits. Overviews for demos without their own production notes point to the shared ones.

Screenshots of the landing page and each new demo's overview, walkthrough and (for burst to a provider) production notes, plus routing policy's overview and concepts, at 360px and 1280px, in light and dark. No page scrolls sideways at 360px.

- **Every page was called Overview or Walkthrough.** With five demos that gave five identical browser tabs and search results, and on phones, where the sidebar is hidden, a heading that did not say which demo it was. Fixed: each page title starts with its demo's name ("Burst to a provider: walkthrough"). The sidebar items keep their short labels.
- **Previous and next crossed demos with no warning.** The smaller model's overview said "Previous: Walkthrough", meaning the batch demo's. Fixed: a demo's last page names the next demo's overview, and each overview names the page before it with its demo, for example "Previous: Batch work where there is room: walkthrough". A test keeps the labels in step with the demo order.
- **The hero led only to routing policy.** Both actions went to routing-policy pages, and the demo list sits below the trace, under the fold on phones. Fixed: the primary action is "Choose a demo", which jumps to the list; the heading clears the fixed header.
- **"such as chat" read as a typo.** The hook is plain text, so the alias had no code styling. Fixed: it is quoted.
- **A walkthrough's links to the routing-policy README went to GitHub.** Fixed: a link to any demo's README or PRODUCTION-NOTES now lands on that demo's page on the site, anchor kept. The link check passes on every one.
- **Not fixed here: long group names wrap in the sidebar.** "Batch work where there is room" and "A smaller model for small requests" take two lines at 1280px. They read clearly, and shortening them would make them less plain.

Fix round, after review:

- **The hero described one demo.** The headline ("Run a Kinference routing policy and watch it decide"), the lede (two copies, an example policy) and the secondary action all spoke for routing policy alone. Re-planned against this record: keep the trace as the one signature, but let the words cover the set. Fixed: the headline is "Run Kinference on one cluster and watch where each request goes"; the lede says Kinference is an inference control plane for Kubernetes and each demo is one pattern a platform team might want; the trace's caption says it comes from the routing-policy demo; the secondary action is "Routing policy concepts". Page type, measure and actions are unchanged.
- **A public page named the private research setup.** The model-aliases README, synced into its walkthrough, said who had observed a behavior instead of where. Fixed in the README: "in a recorded run on these pins". A test in `copy-rules.test.mjs` fails on that name in any demo README or production notes, docs page, template, component, test file, site script or this file.
- **The burst overview left out the header caveat.** Fixed: it says the provider stand-in sets `x-inference-pod` itself, that a real provider would not, and links to the production notes on it.
- Re-checked the landing at 360px and 1280px, light and dark, and the two changed pages: no overflow.
