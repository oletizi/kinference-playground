import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, readdirSync, existsSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { transformDoc, parsePins, pinsTable, fillTemplate, fencedYaml } from './sync-lib.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = join(here, '..', '..');
const demoDir = join(repoRoot, 'demos', 'routing-policy');
const baseDir = join(repoRoot, 'base');
const GH = 'https://github.com/oletizi/kinference-playground/blob/main';

const opts = {
	slug: 'routing-policy',
	title: 'Walkthrough',
	description: 'Every step of the demo.',
	siteUrlByRepoPath: {
		'demos/routing-policy/README.md': '/demos/routing-policy/walkthrough/',
		'demos/routing-policy/PRODUCTION-NOTES.md': '/demos/routing-policy/production-notes/',
	},
	ghBase: GH,
};

/** demoDirs: every directory under demos/, the playground's demos. */
function demoDirs() {
	return readdirSync(join(repoRoot, 'demos'))
		.filter((name) => statSync(join(repoRoot, 'demos', name)).isDirectory())
		.sort();
}

test('strips the first H1 and prepends frontmatter', () => {
	const out = transformDoc('# Routing policy with Kinference\n\nBody text.\n', opts);
	assert.ok(out.startsWith('---\ntitle: Walkthrough\n'), out);
	assert.ok(!/^# /m.test(out), out);
	assert.ok(out.includes('Body text.'));
});

test('rewrites a sibling-doc link with its anchor', () => {
	const out = transformDoc('# T\n\nSee [x](PRODUCTION-NOTES.md#no-tls).\n', opts);
	assert.ok(out.includes('[x](/demos/routing-policy/production-notes/#no-tls)'), out);
});

test('rewrites a repo file link to GitHub', () => {
	const out = transformDoc('# T\n\n[l](policies/example-policy.yaml)\n', opts);
	assert.ok(out.includes(`[l](${GH}/demos/routing-policy/policies/example-policy.yaml)`), out);
});

test('resolves a parent-relative link', () => {
	const out = transformDoc('# T\n\n[r](../../README.md)\n', opts);
	assert.ok(out.includes(`[r](${GH}/README.md)`), out);
});

test('leaves external and anchor links alone', () => {
	const src = '# T\n\n[a](https://lima-vm.io/) and [b](#troubleshooting)\n';
	const out = transformDoc(src, opts);
	assert.ok(out.includes('[a](https://lima-vm.io/)'), out);
	assert.ok(out.includes('[b](#troubleshooting)'), out);
});

test('leaves links inside code untouched', () => {
	const src = '# T\n\nInline `[a](b.md)` here.\n\n```\n[a](b.md)\n```\n';
	const out = transformDoc(src, opts);
	assert.ok(out.includes('`[a](b.md)`'), out);
	assert.ok(out.includes('```\n[a](b.md)\n```'), out);
});

test('rewrites a link whose label is code', () => {
	const out = transformDoc('# T\n\nPinned in [`pins.env`](pins.env).\n', opts);
	assert.ok(out.includes(`[\`pins.env\`](${GH}/demos/routing-policy/pins.env)`), out);
});

test('rewrites a link whose label wraps onto the next line', () => {
	const out = transformDoc('# T\n\nSee [the production\nnotes](PRODUCTION-NOTES.md) first.\n', opts);
	assert.ok(out.includes('[the production\nnotes](/demos/routing-policy/production-notes/)'), out);
});

test('rewrites a reference-style link definition', () => {
	const out = transformDoc('# T\n\nSee [notes][pn].\n\n[pn]: PRODUCTION-NOTES.md#no-tls\n', opts);
	assert.ok(out.includes('[pn]: /demos/routing-policy/production-notes/#no-tls'), out);
});

test('rewrites an angle-bracket link target', () => {
	const out = transformDoc('# T\n\n[x](<PRODUCTION-NOTES.md>)\n', opts);
	assert.ok(out.includes('[x](</demos/routing-policy/production-notes/>)'), out);
});

test("rewrites a link to another demo's doc to that demo's page", () => {
	const out = transformDoc('# T\n\nSee [pins](../routing-policy/README.md#pinned-versions).\n', {
		...opts,
		slug: 'provider-burst',
	});
	assert.ok(out.includes('[pins](/demos/routing-policy/walkthrough/#pinned-versions)'), out);
});

test('adds a next label to the frontmatter when given', () => {
	const out = transformDoc('# T\n\nBody.\n', { ...opts, next: 'Model aliases: overview' });
	assert.ok(out.includes('\nnext: "Model aliases: overview"\n---\n'), out);
});

test('a relative link in raw HTML fails naming it', () => {
	assert.throws(() => transformDoc('# T\n\n<a href="PRODUCTION-NOTES.md">notes</a>\n', opts), /PRODUCTION-NOTES\.md/);
});

test('a relative image fails naming it', () => {
	assert.throws(() => transformDoc('# T\n\n![diagram](images/flow.png)\n', opts), /images\/flow\.png/);
});

test('leaves links in a fence indented inside a list untouched', () => {
	const src = '# T\n\n1. Step:\n\n    ```\n    [a](b.md)\n    ```\n';
	const out = transformDoc(src, opts);
	assert.ok(out.includes('    [a](b.md)'), out);
});

test('drops the H1, not a shell comment in a fence above it', () => {
	const src = '```bash\n# keep this comment\necho hi\n```\n\n# Title\n\nBody.\n';
	const out = transformDoc(src, opts);
	assert.ok(out.includes('# keep this comment'), out);
	assert.ok(!out.includes('# Title'), out);
});

test('a doc without an H1 fails', () => {
	assert.throws(() => transformDoc('No title here.\n', opts), /H1/);
});

test('normalizes CRLF line endings', () => {
	const out = transformDoc('# T\r\n\r\nBody [x](PRODUCTION-NOTES.md).\r\n', opts);
	assert.ok(!out.includes('\r'), JSON.stringify(out));
	assert.ok(out.startsWith('---\ntitle: Walkthrough\ndescription: Every step of the demo.\n---\n\nBody'), JSON.stringify(out));
});

test('strips quotes from pin values', () => {
	const pins = parsePins("# Image.\nSIM_IMAGE='x@sha256:y'\n");
	assert.equal(pins.length, 1);
	assert.equal(pins[0].value, 'x@sha256:y');
});

test('keeps the comment above a pin', () => {
	const pins = parsePins(readFileSync(join(baseDir, 'pins.env'), 'utf8'));
	const gw = pins.find((p) => p.key === 'GATEWAY_CHART_VERSION');
	assert.ok(gw, 'GATEWAY_CHART_VERSION parsed');
	assert.ok(!gw.comment.includes('\n'), gw.comment);
	assert.ok(gw.comment.startsWith('Version of the gateway and gateway-crds charts'), gw.comment);
	assert.ok(gw.comment.endsWith('the playground pins this version).'), gw.comment);
});

test('omits sha256 pins', () => {
	const table = pinsTable(parsePins(readFileSync(join(baseDir, 'pins.env'), 'utf8')));
	assert.ok(!table.includes('GWAPI_STANDARD_INSTALL_SHA256'), table);
	assert.match(table, /\| `KINFERENCE_VERSION` \| `0\.1\.0-alpha\.8` \|/);
});

test('fillTemplate throws without the marker', () => {
	assert.throws(() => fillTemplate('no marker here', '<!-- pins -->', 'x'), /<!-- pins -->/);
});

test('fills the example-policy marker verbatim', () => {
	const listing = readFileSync(join(demoDir, 'policies', 'example-policy.yaml'), 'utf8');
	const out = fillTemplate('before\n\n<!-- example-policy -->\n\nafter\n', '<!-- example-policy -->', '```yaml\n' + listing + '```');
	assert.ok(out.includes(listing), out);
	assert.ok(!out.includes('<!-- example-policy -->'));
});

test('fencedYaml closes the fence when the file has no trailing newline', () => {
	assert.equal(fencedYaml('a: 1'), '```yaml\na: 1\n```');
	assert.equal(fencedYaml('a: 1\n'), '```yaml\na: 1\n```');
});

test('missing source doc throws naming the path', () => {
	const empty = mkdtempSync(join(tmpdir(), 'sync-empty-'));
	const r = spawnSync(process.execPath, [join(here, 'sync-docs.mjs')], {
		env: { ...process.env, SYNC_DEMOS_DIR: empty, SYNC_OUT_DIR: mkdtempSync(join(tmpdir(), 'sync-out-')) },
		encoding: 'utf8',
	});
	assert.notEqual(r.status, 0);
	assert.match(r.stderr, /README\.md/);
});

test('DEMOS matches the demo directories', async () => {
	const { DEMOS } = await import('./demos.mjs');
	assert.deepEqual(DEMOS.map((d) => d.slug).sort(), demoDirs());
});

test('sync generates a walkthrough per demo', () => {
	const out = mkdtempSync(join(tmpdir(), 'sync-out-'));
	const r = spawnSync(process.execPath, [join(here, 'sync-docs.mjs')], {
		env: { ...process.env, SYNC_OUT_DIR: out },
		encoding: 'utf8',
	});
	assert.equal(r.status, 0, r.stderr);
	for (const slug of demoDirs()) {
		const walkthrough = join(out, slug, 'walkthrough.md');
		assert.ok(existsSync(walkthrough), `no walkthrough for ${slug}`);
		assert.match(readFileSync(walkthrough, 'utf8'), /^---\ntitle: "[^"]+: walkthrough"\n/, walkthrough);
		const notes = existsSync(join(repoRoot, 'demos', slug, 'PRODUCTION-NOTES.md'));
		assert.equal(existsSync(join(out, slug, 'production-notes.md')), notes, `${slug} production notes`);
	}
});

test("each demo's title names its sidebar group, landing row and pages", async () => {
	const { DEMOS } = await import('./demos.mjs');
	const config = readFileSync(join(here, '..', 'astro.config.mjs'), 'utf8');
	const routes = readFileSync(join(here, '..', 'src', 'components', 'DemoRoutes.astro'), 'utf8');
	DEMOS.forEach((demo, i) => {
		assert.ok(config.includes(`label: '${demo.title}'`), `no sidebar group "${demo.title}"`);
		assert.ok(routes.includes(`title: '${demo.title}'`), `no landing row "${demo.title}"`);
		const overview = readFileSync(join(here, '..', 'src', 'content', 'docs', 'demos', demo.slug, 'overview.md'), 'utf8');
		assert.ok(overview.includes(`\ntitle: '${demo.title}: overview'\n`), `${demo.slug} overview title`);
		if (i > 0) {
			const before = DEMOS[i - 1];
			const last = before.notes ? 'production notes' : 'walkthrough';
			assert.ok(overview.includes(`\nprev: '${before.title}: ${last}'\n`), `${demo.slug} overview prev label`);
		}
	});
});
