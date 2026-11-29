import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, existsSync, statSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

// The site's own copy follows the project's messaging rules, and every
// hand-written page exists with real content.

const here = dirname(fileURLToPath(import.meta.url));
const siteRoot = join(here, '..');
const docsDir = join(siteRoot, 'src', 'content', 'docs');
const templateDir = join(siteRoot, 'src', 'templates');
const FORBIDDEN = [/ai gateway/i, /production[- ]ready/i];

function markdownFiles(dir) {
	return readdirSync(dir).flatMap((name) => {
		const path = join(dir, name);
		if (statSync(path).isDirectory()) return markdownFiles(path);
		return /\.mdx?$/.test(name) ? [path] : [];
	});
}

/** body: a page's text without frontmatter or sync markers. */
function body(path) {
	return readFileSync(path, 'utf8')
		.replace(/^---\n[\s\S]*?\n---\n/, '')
		.replace(/<!-- (pins|example-policy) -->/g, '')
		.trim();
}

test('no forbidden phrases', () => {
	for (const path of [...markdownFiles(docsDir), ...markdownFiles(templateDir)]) {
		const text = readFileSync(path, 'utf8');
		for (const phrase of FORBIDDEN) {
			assert.ok(!phrase.test(text), `${path} contains ${phrase}`);
		}
	}
});

// k3s is only what the lima and libvirt VMs run; `existing` takes any cluster.
test('site copy does not say the demo needs a k3s cluster', () => {
	const config = readFileSync(join(siteRoot, 'astro.config.mjs'), 'utf8');
	for (const [where, text] of [
		['astro.config.mjs', config],
		['index.mdx', readFileSync(join(docsDir, 'index.mdx'), 'utf8')],
	]) {
		assert.ok(!/k3s cluster/i.test(text), `${where} says "k3s cluster"`);
	}
});

test('every hand-written page exists', () => {
	const pages = [
		...['routing-policy', 'provider-burst', 'model-aliases', 'batch-headroom', 'cheaper-model'].map((demo) =>
			join(docsDir, 'demos', demo, 'overview.md'),
		),
		join(templateDir, 'routing-policy-concepts.md'),
		join(templateDir, 'routing-policy-reference.md'),
	];
	for (const path of pages) {
		assert.ok(existsSync(path), `${path} is missing`);
		assert.ok(body(path).length > 200, `${path} has no content beyond frontmatter and markers`);
	}
});

// "The lab" is the private research setup; public pages say "a recorded run on these pins".
// The demo docs are the sources of the synced walkthroughs and production notes.
test('no public page or demo doc mentions the lab', () => {
	const demosDir = join(siteRoot, '..', 'demos');
	const demoDocs = readdirSync(demosDir).flatMap((demo) =>
		['README.md', 'PRODUCTION-NOTES.md'].map((name) => join(demosDir, demo, name)).filter((path) => existsSync(path)),
	);
	const components = join(siteRoot, 'src', 'components');
	const files = [...demoDocs, ...markdownFiles(docsDir), ...markdownFiles(templateDir)];
	files.push(...readdirSync(components).map((name) => join(components, name)));
	for (const path of files) {
		assert.ok(!/\bthe lab\b/i.test(readFileSync(path, 'utf8')), `${path} mentions "the lab"`);
	}
});

// The cheaper-model budget scenario is held back (its refusal step usually ends
// inconclusive on the pinned stack, because the model servers' logs rotate).
// The overview and the landing row say so, with the reason; the walkthrough is
// synced from the demo README, which test/cheaper_model.bats checks.
test('the cheaper-model pages mark the budget scenario as held back', () => {
	const overview = readFileSync(join(docsDir, 'demos', 'cheaper-model', 'overview.md'), 'utf8').replace(/\s+/g, ' ');
	assert.ok(overview.includes('The budget scenario is held back'), 'the overview does not say the budget scenario is held back');
	assert.ok(overview.includes('logs rotate'), 'the overview does not give the reason (logs rotate)');
	const routes = readFileSync(join(siteRoot, 'src', 'components', 'DemoRoutes.astro'), 'utf8');
	const row = routes.slice(routes.indexOf("title: 'A smaller model for small requests'"));
	const blurb = row.slice(0, row.indexOf('links:'));
	assert.ok(/held back/i.test(blurb), 'the landing row for cheaper-model does not say the budget scenario is held back');
});
