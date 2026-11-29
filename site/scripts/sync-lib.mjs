/**
 * sync-lib: the pure transforms behind sync-docs.mjs. No file I/O here, so each
 * transform is unit-tested on strings.
 */
import { posix } from 'node:path';
import { fromMarkdown } from 'mdast-util-from-markdown';

/** yamlScalar: a frontmatter value, quoted only when plain YAML would misread it. */
function yamlScalar(value) {
	return /^[A-Za-z0-9][A-Za-z0-9 ,.()'-]*$/.test(value) ? value : JSON.stringify(value);
}

function frontmatter(title, description, next) {
	const lines = ['---', `title: ${yamlScalar(title)}`];
	if (description) lines.push(`description: ${yamlScalar(description)}`);
	if (next) lines.push(`next: ${yamlScalar(next)}`);
	lines.push('---', '', '');
	return lines.join('\n');
}

/** isRelative: a link target that names a file next to the doc (not a URL, site path or anchor). */
function isRelative(url) {
	return url !== '' && !/^([a-z][a-z0-9+.-]*:|#|\/)/i.test(url);
}

/** rewriteTarget: one relative link target, rewritten for the site; see transformDoc. */
function rewriteTarget(target, slug, siteUrlByRepoPath, ghBase) {
	const hashAt = target.indexOf('#');
	const path = hashAt === -1 ? target : target.slice(0, hashAt);
	const anchor = hashAt === -1 ? '' : target.slice(hashAt);
	const resolved = posix.normalize(posix.join(`demos/${slug}`, path));
	if (resolved.startsWith('..')) {
		throw new Error(`sync-docs: link ${target} points outside the repository`);
	}
	if (Object.hasOwn(siteUrlByRepoPath, resolved)) return `${siteUrlByRepoPath[resolved]}${anchor}`;
	return `${ghBase}/${resolved}${anchor}`;
}

function walk(node, visit) {
	visit(node);
	for (const child of node.children ?? []) walk(child, visit);
}

/**
 * destinationSpan: where a link's or definition's target sits in the source, as
 * [start, end) offsets. The parser gives the node's span and its decoded URL;
 * the raw target is found inside the span and must match that URL, or the
 * transform stops rather than guess.
 */
function destinationSpan(src, node) {
	const { offset: start } = node.position.start;
	const slice = src.slice(start, node.position.end.offset);
	const pattern = node.type === 'definition' ? /^\[[^\]]*\]:\s*<?/ : /\]\(\s*<?/g;
	let at = -1;
	if (node.type === 'definition') {
		const m = slice.match(pattern);
		if (m) at = m[0].length;
	} else {
		for (const m of slice.matchAll(pattern)) at = m.index + m[0].length;
	}
	const raw = at === -1 ? '' : slice.slice(at).match(/^[^\s>)]*/)[0];
	if (at === -1 || (raw !== node.url && encodeURI(raw) !== node.url)) {
		throw new Error(`sync-docs: cannot locate the target ${node.url} in: ${slice}`);
	}
	return [start + at, start + at + raw.length];
}

/**
 * transformDoc: a demo doc as a Starlight page. It works on the parsed Markdown,
 * so code (fenced, indented or inline) is never touched:
 * - drops the H1 (Starlight renders the title from frontmatter); a doc with no H1 fails;
 * - prepends frontmatter (with `next`, the label of the page after it, when given);
 * - rewrites relative link targets, inline or reference-style: a repo doc that
 *   has a site page (any demo's, keyed by repo path in siteUrlByRepoPath)
 *   becomes that page (anchor kept), any other repo path a GitHub URL. External, site-absolute and anchor-only links are left alone;
 * - fails on a relative image, or a relative href/src in raw HTML, which it
 *   cannot rewrite.
 * Line endings are normalized to \n. Everything else stays exactly as written.
 */
export function transformDoc(markdown, { slug, title, description, next, siteUrlByRepoPath, ghBase }) {
	const src = markdown.replace(/\r\n?/g, '\n');
	const edits = [];
	let h1 = null;
	walk(fromMarkdown(src), (node) => {
		if (node.type === 'heading' && node.depth === 1 && !h1) h1 = node;
		if (node.type === 'image' && isRelative(node.url)) {
			throw new Error(`sync-docs: relative image ${node.url} is not supported on the site`);
		}
		if (node.type === 'html') {
			for (const m of node.value.matchAll(/\b(?:href|src)\s*=\s*["']([^"']*)["']/gi)) {
				if (isRelative(m[1])) throw new Error(`sync-docs: relative link ${m[1]} in raw HTML is not supported`);
			}
		}
		if ((node.type === 'link' || node.type === 'definition') && isRelative(node.url)) {
			const [start, end] = destinationSpan(src, node);
			edits.push({ start, end, text: rewriteTarget(node.url, slug, siteUrlByRepoPath, ghBase) });
		}
	});
	if (!h1) throw new Error('sync-docs: the doc has no H1 (# title) to take the page title from');
	const h1Start = h1.position.start.offset;
	const h1End = src.indexOf('\n', h1.position.end.offset) + 1 || src.length;
	const kept = edits.filter((e) => e.end <= h1Start || e.start >= h1End);
	kept.push({ start: h1Start, end: h1End, text: '' });
	kept.sort((a, b) => b.start - a.start);
	let body = src;
	for (const e of kept) body = body.slice(0, e.start) + e.text + body.slice(e.end);
	return frontmatter(title, description, next) + body.replace(/^\n+/, '');
}

/**
 * parsePins: KEY=VALUE lines of a shell pins file, each with the comment lines
 * directly above it joined into one string. Quotes around a value are removed.
 * Any line that is not a comment, blank, or an assignment is an error.
 */
export function parsePins(text) {
	const pins = [];
	let comment = [];
	text.split('\n').forEach((raw, i) => {
		const line = raw.trim();
		if (line === '') {
			comment = [];
		} else if (line.startsWith('#')) {
			comment.push(line.replace(/^#\s?/, ''));
		} else {
			const m = line.match(/^([A-Z][A-Z0-9_]*)=(.*)$/);
			if (!m) throw new Error(`sync-docs: pins line ${i + 1} is not KEY=VALUE: ${raw}`);
			const value = m[2].replace(/^'(.*)'$/, '$1').replace(/^"(.*)"$/, '$1');
			pins.push({ key: m[1], value, comment: comment.join(' ') });
			comment = [];
		}
	});
	return pins;
}

/** pinsTable: the pins as a Markdown table, without sha256 checksums. */
export function pinsTable(pins) {
	const cell = (s) => s.replace(/\|/g, '\\|');
	const rows = pins
		.filter((p) => !p.key.includes('SHA256'))
		.map((p) => `| \`${p.key}\` | \`${cell(p.value)}\` | ${cell(p.comment)} |`);
	return ['| Setting | Value | What it is |', '| --- | --- | --- |', ...rows].join('\n');
}

/** fencedYaml: a YAML file as a fenced block, closed on its own line even without a final newline. */
export function fencedYaml(text) {
	return '```yaml\n' + (text.endsWith('\n') ? text : `${text}\n`) + '```';
}

/** fillTemplate: replace the template's one marker with content. */
export function fillTemplate(template, marker, content) {
	const at = template.indexOf(marker);
	if (at === -1) throw new Error(`sync-docs: template has no ${marker} marker`);
	if (template.indexOf(marker, at + marker.length) !== -1) {
		throw new Error(`sync-docs: template has more than one ${marker} marker`);
	}
	return template.slice(0, at) + content + template.slice(at + marker.length);
}
