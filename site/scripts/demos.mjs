/**
 * demos: every demo the site has pages for, one entry per directory under
 * demos/ (a test checks the two match, so a demo without a directory cannot
 * leave a broken link). sync-docs.mjs reads this list.
 *
 * Each demo gets a walkthrough from its README.md. A demo with a
 * PRODUCTION-NOTES.md gets a production-notes page too, and `notes` is that
 * page's description; sync-docs fails if the two disagree. Its overview page is
 * hand-written. `templates` marks the demo whose concepts and reference pages
 * are built from src/templates/ (routing-policy only).
 */
export const DEMOS = [
	{
		slug: 'routing-policy',
		templates: true,
		notes: 'Where this teaching demo simplifies, and what a real deployment does instead.',
	},
	{
		slug: 'provider-burst',
		templates: false,
		notes: 'What this demo adds to the shortcuts every demo shares, and what a real deployment does instead.',
	},
	{ slug: 'model-aliases', templates: false, notes: null },
	{ slug: 'batch-headroom', templates: false, notes: null },
	{ slug: 'cheaper-model', templates: false, notes: null },
];
