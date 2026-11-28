import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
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
	const dist = fixture(['/docs/page/', '/docs/page/#no-tls', '/favicon.svg', 'https://example.com/', '#local']);
	assert.deepEqual(checkLinks(dist), []);
});

test('fails a link to a missing page', () => {
	const broken = checkLinks(fixture(['/docs/missing/']));
	assert.equal(broken.length, 1);
	assert.match(broken[0], /index\.html.*\/docs\/missing\//);
});

test('fails a link to a missing anchor', () => {
	const broken = checkLinks(fixture(['/docs/page/#no-such-heading']));
	assert.equal(broken.length, 1);
	assert.match(broken[0], /#no-such-heading/);
});
