/**
 * sync-docs: each demo's docs have one source of truth, the files under
 * demos/<demo>/ and the shared pins in base/pins.env. This regenerates the site
 * pages from them so the site never drifts from what a reader runs. For every
 * demo in DEMOS (demos.mjs):
 *   README.md           -> walkthrough.md
 *   PRODUCTION-NOTES.md -> production-notes.md (only the demos that have one)
 * and for routing-policy, from templates:
 *   base/pins.env       -> the version table in reference.md
 *   policies/example-policy.yaml -> the policy in concepts.md
 * A link from one demo's doc to any demo's README or PRODUCTION-NOTES becomes a
 * link to that page on the site. Each page title starts with the demo's title,
 * and a demo's last page names the next demo's overview as the page after it.
 * Generated pages are git-ignored. Runs as the
 * predev/prebuild npm hooks.
 * SYNC_DEMOS_DIR overrides the demos directory, SYNC_BASE_DIR the base
 * directory and SYNC_OUT_DIR the output directory (used by the tests).
 */
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { transformDoc, parsePins, pinsTable, fillTemplate, fencedYaml } from './sync-lib.mjs';
import { DEMOS } from './demos.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const siteRoot = join(here, '..');
const repoRoot = join(siteRoot, '..');
const demosDir = process.env.SYNC_DEMOS_DIR || join(repoRoot, 'demos');
const baseDir = process.env.SYNC_BASE_DIR || join(repoRoot, 'base');
const outRoot = process.env.SYNC_OUT_DIR || join(siteRoot, 'src', 'content', 'docs', 'demos');
const templateDir = join(siteRoot, 'src', 'templates');
const ghBase = 'https://github.com/oletizi/kinference-playground/blob/main';

function read(path) {
	if (!existsSync(path)) throw new Error(`sync-docs: missing source file ${path}`);
	return readFileSync(path, 'utf8');
}

/** docsFor: the synced pages of one demo, with their sources read and checked against demos.mjs. */
function docsFor(demo) {
	const docs = [
		{
			src: 'README.md',
			dest: 'walkthrough.md',
			page: 'walkthrough',
			title: `${demo.title}: walkthrough`,
			description: `Every step of the ${demo.slug} demo, from setting up the cluster to cleaning up.`,
			source: read(join(demosDir, demo.slug, 'README.md')),
		},
	];
	const notesPath = join(demosDir, demo.slug, 'PRODUCTION-NOTES.md');
	const hasNotes = existsSync(notesPath);
	if (hasNotes && !demo.notes) {
		throw new Error(`sync-docs: ${demo.slug} has a PRODUCTION-NOTES.md but no notes description in demos.mjs`);
	}
	if (!hasNotes && demo.notes) {
		throw new Error(`sync-docs: demos.mjs gives ${demo.slug} production notes, but ${notesPath} is missing`);
	}
	if (hasNotes) {
		docs.push({
			src: 'PRODUCTION-NOTES.md',
			dest: 'production-notes.md',
			page: 'production-notes',
			title: `${demo.title}: production notes`,
			description: demo.notes,
			source: read(notesPath),
		});
	}
	return docs;
}

/** templatesFor: the pages built from src/templates/, for the demo that has them. */
function templatesFor(demo) {
	if (!demo.templates) return [];
	return [
		{
			template: `${demo.slug}-reference.md`,
			dest: 'reference.md',
			marker: '<!-- pins -->',
			content: () => pinsTable(parsePins(read(join(baseDir, 'pins.env')))),
		},
		{
			template: `${demo.slug}-concepts.md`,
			dest: 'concepts.md',
			marker: '<!-- example-policy -->',
			content: () => fencedYaml(read(join(demosDir, demo.slug, 'policies', 'example-policy.yaml'))),
		},
	];
}

function main() {
	const plan = DEMOS.map((demo) => ({ demo, docs: docsFor(demo) }));
	const siteUrlByRepoPath = Object.fromEntries(
		plan.flatMap(({ demo, docs }) =>
			docs.map((d) => [`demos/${demo.slug}/${d.src}`, `/demos/${demo.slug}/${d.page}/`]),
		),
	);
	plan.forEach(({ docs }, i) => {
		// The last page of a demo's group leads to the next demo's overview; say so.
		if (i + 1 < plan.length) docs[docs.length - 1].next = `${plan[i + 1].demo.title}: overview`;
	});
	for (const { demo, docs } of plan) {
		const outDir = join(outRoot, demo.slug);
		mkdirSync(outDir, { recursive: true });
		for (const { source, ...doc } of docs) {
			const page = transformDoc(source, { slug: demo.slug, ...doc, siteUrlByRepoPath, ghBase });
			writeFileSync(join(outDir, doc.dest), page);
			console.log(`[sync-docs] ${demo.slug}/${doc.dest} <- ${doc.src}`);
		}
		for (const t of templatesFor(demo)) {
			const page = fillTemplate(read(join(templateDir, t.template)), t.marker, t.content());
			writeFileSync(join(outDir, t.dest), page);
			console.log(`[sync-docs] ${demo.slug}/${t.dest} <- templates/${t.template}`);
		}
	}
}

try {
	main();
} catch (err) {
	console.error(err instanceof Error ? err.message : String(err));
	process.exit(1);
}
