/**
 * sync-lib: the pure transforms behind sync-docs.mjs. No file I/O here, so each
 * transform is unit-tested on strings.
 */
import { posix } from 'node:path';

const FENCE = /^\s{0,3}(`{3,}|~{3,})/;
const INLINE_CODE = /(`+)[\s\S]*?\1/g;
const LINK = /(!?\[[^\]]*\])\(([^)\s]+)((?:\s+"[^"]*")?)\)/g;

/** yamlScalar: a frontmatter value, quoted only when plain YAML would misread it. */
function yamlScalar(value) {
	return /^[A-Za-z0-9][A-Za-z0-9 ,.()'-]*$/.test(value) ? value : JSON.stringify(value);
}

function frontmatter(title, description) {
	const lines = ['---', `title: ${yamlScalar(title)}`];
	if (description) lines.push(`description: ${yamlScalar(description)}`);
	lines.push('---', '', '');
	return lines.join('\n');
}

/** rewriteTarget: one link target, rewritten for the site; see transformDoc. */
function rewriteTarget(target, slug, sitePageBySrc, ghBase) {
	if (/^(https?:|mailto:|#|\/)/.test(target)) return target;
	const hashAt = target.indexOf('#');
	const path = hashAt === -1 ? target : target.slice(0, hashAt);
	const anchor = hashAt === -1 ? '' : target.slice(hashAt);
	const resolved = posix.normalize(posix.join(`demos/${slug}`, path));
	if (resolved.startsWith('..')) {
		throw new Error(`sync-docs: link ${target} points outside the repository`);
	}
	for (const [src, page] of Object.entries(sitePageBySrc)) {
		if (resolved === `demos/${slug}/${src}`) return `/demos/${slug}/${page}/${anchor}`;
	}
	return `${ghBase}/${resolved}${anchor}`;
}

/**
 * rewriteOutsideInlineCode: rewrite the links in a line, except a link that
 * starts inside a code span. A link whose label is itself code
 * ([`pins.env`](pins.env)) starts outside any span, so it is rewritten.
 */
function rewriteOutsideInlineCode(line, rewrite) {
	const spans = [...line.matchAll(INLINE_CODE)].map((m) => [m.index, m.index + m[0].length]);
	const inSpan = (at) => spans.some(([start, end]) => at > start && at < end);
	return line.replace(LINK, (whole, label, target, title, at) =>
		inSpan(at) ? whole : `${label}(${rewrite(target)}${title})`,
	);
}

/**
 * transformDoc: a demo doc as a Starlight page. Drops the first H1 (Starlight
 * renders the title from frontmatter), prepends frontmatter, and rewrites
 * relative links: a sibling doc that has a site page becomes that page (anchor
 * kept); any other repo path becomes a GitHub URL. External, absolute and
 * anchor-only links, and everything inside code, are left unchanged.
 */
export function transformDoc(markdown, { slug, title, description, sitePageBySrc, ghBase }) {
	const rewrite = (t) => rewriteTarget(t, slug, sitePageBySrc, ghBase);
	const body = markdown.replace(/^#\s.*\r?\n/m, '');
	let fence = null;
	const lines = body.split('\n').map((line) => {
		const f = line.match(FENCE);
		if (fence) {
			if (f && f[1][0] === fence[0] && f[1].length >= fence.length) fence = null;
			return line;
		}
		if (f) {
			fence = f[1];
			return line;
		}
		return rewriteOutsideInlineCode(line, rewrite);
	});
	return frontmatter(title, description) + lines.join('\n').replace(/^\n+/, '');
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

/** fillTemplate: replace the template's one marker with content. */
export function fillTemplate(template, marker, content) {
	const at = template.indexOf(marker);
	if (at === -1) throw new Error(`sync-docs: template has no ${marker} marker`);
	if (template.indexOf(marker, at + marker.length) !== -1) {
		throw new Error(`sync-docs: template has more than one ${marker} marker`);
	}
	return template.slice(0, at) + content + template.slice(at + marker.length);
}
