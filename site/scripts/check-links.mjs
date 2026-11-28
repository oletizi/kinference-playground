/**
 * check-links: every site-absolute link in the built site must land on a file,
 * and an #anchor on it must exist as an id in that page. Runs after
 * `astro build` (the postbuild npm hook) and fails the build on any broken
 * link. External links and same-page #anchors are not checked.
 */
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, dirname, relative } from 'node:path';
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
		for (const [, raw] of html.matchAll(/<a\s[^>]*?href="([^"]+)"/g)) {
			const href = raw.replace(/&amp;/g, '&');
			if (!href.startsWith('/') || href.startsWith('//')) continue;
			const [pathAndQuery, anchor] = href.split('#');
			const path = pathAndQuery.split('?')[0];
			const file = target(dist, path);
			const where = relative(dist, page);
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
