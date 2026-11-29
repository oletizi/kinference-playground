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

// The private research setup is never named in this public repository: public
// pages say "a recorded run on these pins". The demo docs are the sources of the
// synced walkthroughs and production notes; the test suite, these scripts and
// the design notes are public too. The pattern is written so that this file
// does not match it.
const PRIVATE_SETUP = /\bthe\s+lab\b/i;
test('no public page, demo doc, test or design note names the private research setup', () => {
	const repoRoot = join(siteRoot, '..');
	const demosDir = join(repoRoot, 'demos');
	const demoDocs = readdirSync(demosDir).flatMap((demo) =>
		['README.md', 'PRODUCTION-NOTES.md'].map((name) => join(demosDir, demo, name)).filter((path) => existsSync(path)),
	);
	const inDir = (dir, re) => readdirSync(dir).filter((name) => re.test(name)).map((name) => join(dir, name));
	const components = join(siteRoot, 'src', 'components');
	const files = [...demoDocs, ...markdownFiles(docsDir), ...markdownFiles(templateDir)];
	files.push(...readdirSync(components).map((name) => join(components, name)));
	files.push(...inDir(join(repoRoot, 'test'), /\.(bats|bash)$/));
	files.push(...inDir(join(siteRoot, 'scripts'), /\.mjs$/));
	files.push(join(siteRoot, 'DESIGN.md'));
	for (const path of files) {
		assert.ok(!PRIVATE_SETUP.test(readFileSync(path, 'utf8')), `${path} names the private research setup`);
	}
});

// The cheaper-model budget scenario is held back (in 4 of 7 recorded runs on a
// kind cluster its refusal step was inconclusive, because a model server's log
// rotated during the step). The overview and the landing row say so, with the
// reason; the walkthrough is synced from the demo README, which
// test/cheaper_model.bats checks. The overview states the observed count word
// for word as the README does (HELD_SEEN there), never a frequency.
test('the cheaper-model pages mark the budget scenario as held back', () => {
	const overview = readFileSync(join(docsDir, 'demos', 'cheaper-model', 'overview.md'), 'utf8').replace(/\s+/g, ' ');
	assert.ok(overview.includes('The budget scenario is held back'), 'the overview does not say the budget scenario is held back');
	assert.ok(overview.includes('logs rotate'), 'the overview does not give the reason (logs rotate)');
	const seen = "4 of 7 recorded runs on a kind cluster, step 2 was inconclusive because a worker's log rotated inside the step";
	assert.ok(overview.includes(seen), `the overview does not state the observed count: ${seen}`);
	assert.ok(!/\b(usually|often|typically|frequently|mostly|rarely)\b/i.test(overview), 'the overview states a frequency, not the observed count');
	const routes = readFileSync(join(siteRoot, 'src', 'components', 'DemoRoutes.astro'), 'utf8');
	const row = routes.slice(routes.indexOf("title: 'A smaller model for small requests'"));
	const blurb = row.slice(0, row.indexOf('links:'));
	assert.ok(/held back/i.test(blurb), 'the landing row for cheaper-model does not say the budget scenario is held back');
});
