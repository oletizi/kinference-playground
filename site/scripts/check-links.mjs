/**
 * check-links: every link in the built site that stays on the site (absolute,
 * relative, or a same-page #anchor) must land on a file, and an #anchor on it
 * must exist as an id in that page. Runs after `astro build` (the postbuild npm
 * hook) and fails the build on any broken link. External links (any URL
 * scheme, or protocol-relative) are not checked.
 */
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, dirname, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

function htmlFiles(dir) {
	return readdirSync(dir).flatMap((name) => {
		const path = join(dir, name);
		if (statSync(path).isDirectory()) return htmlFiles(path);
		return name.endsWith('.html') ? [path] : [];
	});
}

/** target: the file a site path serves, or null when nothing does. */
function target(dist, path) {
	const decoded = decodeURIComponent(path);
	const candidates = decoded.endsWith('/')
		? [join(dist, decoded, 'index.html')]
		: [join(dist, decoded), join(dist, decoded, 'index.html'), join(dist, `${decoded}.html`)];
	return candidates.find((c) => existsSync(c) && statSync(c).isFile()) ?? null;
}

const idCache = new Map();
function ids(file) {
	if (!idCache.has(file)) {
		const html = readFileSync(file, 'utf8');
		idCache.set(file, new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])));
	}
	return idCache.get(file);
}

/** checkLinks: one line per broken link, as "<page>: <href> (<why>)". */
export function checkLinks(dist) {
	idCache.clear();
	const broken = [];
	for (const page of htmlFiles(dist)) {
		const html = readFileSync(page, 'utf8');
		const where = relative(dist, page);
		// The page's own URL: dist/a/b/index.html serves /a/b/, any other file its path.
		const pageUrl = `/${where.split(sep).join('/')}`.replace(/(^|\/)index\.html$/, '$1');
		for (const [, raw] of html.matchAll(/<a\s[^>]*?href="([^"]+)"/g)) {
			const href = raw.replace(/&amp;/g, '&');
			// External (any scheme, or protocol-relative) links are not checked.
			if (/^([a-z][a-z0-9+.-]*:|\/\/)/i.test(href)) continue;
			const url = new URL(href, `http://site${pageUrl}`);
			const anchor = url.hash.slice(1);
			const file = href.startsWith('#') ? page : target(dist, url.pathname);
			if (!file) {
				broken.push(`${where}: ${href} (no such page)`);
			} else if (anchor && file.endsWith('.html') && !ids(file).has(decodeURIComponent(anchor))) {
				broken.push(`${where}: ${href} (no #${anchor} on that page)`);
			}
		}
	}
	return broken;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
	const dist = join(dirname(fileURLToPath(import.meta.url)), '..', 'dist');
	const broken = checkLinks(dist);
	if (broken.length) {
		console.error(`[check-links] ${broken.length} broken link(s):\n${broken.join('\n')}`);
		process.exit(1);
	}
	console.log('[check-links] every site link resolves');
}
