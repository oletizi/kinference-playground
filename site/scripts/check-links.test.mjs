import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { checkLinks } from './check-links.mjs';

// A small built site: a home page linking to a doc page.
function fixture(homeLinks) {
	const dist = mkdtempSync(join(tmpdir(), 'links-'));
	const anchors = homeLinks.map((href) => `<a href="${href}">x</a>`).join('');
	writeFileSync(join(dist, 'index.html'), `<html><body>${anchors}</body></html>`);
	mkdirSync(join(dist, 'docs', 'page'), { recursive: true });
	writeFileSync(join(dist, 'docs', 'page', 'index.html'), '<html><body><h2 id="no-tls">No TLS</h2></body></html>');
	writeFileSync(join(dist, 'favicon.svg'), '<svg/>');
	return dist;
}

test('passes a link to an existing page and anchor', () => {
	const dist = fixture(['/docs/page/', '/docs/page/#no-tls', '/favicon.svg', 'https://example.com/', 'mailto:a@example.com', '#top']);
	writeFileSync(join(dist, 'index.html'), readFileSync(join(dist, 'index.html'), 'utf8').replace('<body>', '<body><h1 id="top">Home</h1>'));
	assert.deepEqual(checkLinks(dist), []);
});

test('fails a link to a missing page', () => {
	const broken = checkLinks(fixture(['/docs/missing/']));
	assert.equal(broken.length, 1);
	assert.match(broken[0], /index\.html.*\/docs\/missing\//);
});

test('fails a relative link that lands on no page', () => {
	const dist = fixture([]);
	writeFileSync(join(dist, 'docs', 'page', 'index.html'), '<html><body><a href="PRODUCTION-NOTES.md">x</a></body></html>');
	const broken = checkLinks(dist);
	assert.equal(broken.length, 1);
	assert.match(broken[0], /PRODUCTION-NOTES\.md/);
});

test('passes a relative link that lands on a page', () => {
	const dist = fixture([]);
	writeFileSync(join(dist, 'index.html'), '<html><body><a href="docs/page/#no-tls">x</a></body></html>');
	assert.deepEqual(checkLinks(dist), []);
});

test('fails a same-page anchor that is not on the page', () => {
	const broken = checkLinks(fixture(['#nowhere']));
	assert.equal(broken.length, 1);
	assert.match(broken[0], /#nowhere/);
});

test('fails a link to a missing anchor', () => {
	const broken = checkLinks(fixture(['/docs/page/#no-such-heading']));
	assert.equal(broken.length, 1);
	assert.match(broken[0], /#no-such-heading/);
});
