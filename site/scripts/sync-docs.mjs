/**
 * sync-docs: the routing-policy demo's docs have one source of truth, the files
 * under demos/routing-policy/ and the shared pins in base/pins.env. This
 * regenerates the site pages from them so the site never drifts from what a
 * reader runs:
 *   README.md           -> walkthrough.md
 *   PRODUCTION-NOTES.md -> production-notes.md
 *   base/pins.env       -> the version table in reference.md (from a template)
 *   policies/example-policy.yaml -> the policy in concepts.md (from a template)
 * Generated pages are git-ignored. Runs as the predev/prebuild npm hooks.
 * SYNC_DEMO_DIR overrides the demo directory and SYNC_BASE_DIR the base
 * directory (used by the tests).
 */
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { transformDoc, parsePins, pinsTable, fillTemplate, fencedYaml } from './sync-lib.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const siteRoot = join(here, '..');
const repoRoot = join(siteRoot, '..');
const slug = 'routing-policy';
const demoDir = process.env.SYNC_DEMO_DIR || join(repoRoot, 'demos', slug);
const baseDir = process.env.SYNC_BASE_DIR || join(repoRoot, 'base');
const outDir = join(siteRoot, 'src', 'content', 'docs', 'demos', slug);
const templateDir = join(siteRoot, 'src', 'templates');
const ghBase = 'https://github.com/oletizi/kinference-playground/blob/main';

const DOCS = [
	{
		src: 'README.md',
		dest: 'walkthrough.md',
		page: 'walkthrough',
		title: 'Walkthrough',
		description: 'Every step of the routing-policy demo, from creating the cluster to cleaning up.',
	},
	{
		src: 'PRODUCTION-NOTES.md',
		dest: 'production-notes.md',
		page: 'production-notes',
		title: 'Production notes',
		description: 'Where this teaching demo simplifies, and what a real deployment does instead.',
	},
];

const TEMPLATES = [
	{
		template: 'routing-policy-reference.md',
		dest: 'reference.md',
		marker: '<!-- pins -->',
		content: () => pinsTable(parsePins(read(join(baseDir, 'pins.env')))),
	},
	{
		template: 'routing-policy-concepts.md',
		dest: 'concepts.md',
		marker: '<!-- example-policy -->',
		content: () => fencedYaml(read(join(demoDir, 'policies', 'example-policy.yaml'))),
	},
];

function read(path) {
	if (!existsSync(path)) throw new Error(`sync-docs: missing source file ${path}`);
	return readFileSync(path, 'utf8');
}

function main() {
	const sitePageBySrc = Object.fromEntries(DOCS.map((d) => [d.src, d.page]));
	mkdirSync(outDir, { recursive: true });
	for (const doc of DOCS) {
		const page = transformDoc(read(join(demoDir, doc.src)), { slug, ...doc, sitePageBySrc, ghBase });
		writeFileSync(join(outDir, doc.dest), page);
		console.log(`[sync-docs] ${slug}/${doc.dest} <- ${doc.src}`);
	}
	for (const t of TEMPLATES) {
		const page = fillTemplate(read(join(templateDir, t.template)), t.marker, t.content());
		writeFileSync(join(outDir, t.dest), page);
		console.log(`[sync-docs] ${slug}/${t.dest} <- templates/${t.template}`);
	}
}

try {
	main();
} catch (err) {
	console.error(err instanceof Error ? err.message : String(err));
	process.exit(1);
}
