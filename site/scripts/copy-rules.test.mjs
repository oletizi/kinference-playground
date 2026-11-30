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

// The cheaper-model demo has one scenario, simple-prompts, in the shape of
// Buoyant's "send the simple prompts to less expensive models". Its overview
// and its landing row describe that scenario only: no size rule, no latency
// budget, nothing about caching or tokenizing. The walkthrough is synced from
// the demo README, which test/cheaper_model.bats checks.
test('the cheaper-model pages describe the simple-prompts scenario only', () => {
	const overview = readFileSync(join(docsDir, 'demos', 'cheaper-model', 'overview.md'), 'utf8').replace(/\s+/g, ' ');
	for (const word of [/budget/i, /held back/i, /under 100 input tokens/i, /warm/i, /tokeniz/i, /\byet\b/i]) {
		assert.ok(!word.test(overview), `the overview mentions ${word}`);
	}
	assert.ok(overview.includes('lowest predicted time to first token'), 'the overview does not describe the selection');
	assert.ok(overview.includes('The tenant match stands in for identifying a simple prompt.'), 'the overview does not name the stand-in');
	assert.ok(overview.includes('illustrative labels'), 'the overview does not label cost as illustrative');
	const routes = readFileSync(join(siteRoot, 'src', 'components', 'DemoRoutes.astro'), 'utf8');
	const row = routes.slice(routes.indexOf("title: 'Simple prompts to a less expensive model'"));
	assert.ok(row.length < routes.length, 'the landing has no row for the cheaper-model demo');
	const blurb = row.slice(0, row.indexOf('links:'));
	for (const word of [/budget/i, /held back/i, /fits within/i, /limits/i]) {
		assert.ok(!word.test(blurb), `the landing row for cheaper-model mentions ${word}`);
	}
	assert.ok(/predicted time to first token/i.test(blurb), 'the landing row does not say how the cheaper model is chosen');
});

// Kinference is alpha software: the site's own pages make no claims about what
// a given release can or cannot do. A version appears only as a pin or on a
// recorded report, and those live in the synced walkthroughs, not here.
test('hand-written pages and the landing rows carry no Kinference version', () => {
	const files = [...markdownFiles(docsDir).filter((path) => !/(walkthrough|production-notes|concepts|reference)\.md$/.test(path))];
	files.push(...readdirSync(join(siteRoot, 'src', 'components')).map((name) => join(siteRoot, 'src', 'components', name)));
	for (const path of files) {
		assert.ok(!/alpha\.\d/.test(readFileSync(path, 'utf8')), `${path} names a Kinference version`);
	}
});
