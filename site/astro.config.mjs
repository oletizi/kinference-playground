// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// site is provisional until the Netlify site exists (used for sitemap + canonical URLs).
export default defineConfig({
	site: 'https://kinference-playground.netlify.app',
	integrations: [
		starlight({
			title: 'kinference-playground',
			description: 'Runnable demos for Kinference routing policies on a k3s cluster with simulated model servers.',
			favicon: '/favicon.svg',
			// Long lines wrap inside the code panel, keeping their indent; copy still copies the original.
			expressiveCode: { defaultProps: { wrap: true, preserveIndent: true } },
			customCss: [
				// Self-hosted faces, bundled at build (no runtime font CDN).
				'@fontsource/atkinson-hyperlegible-next/400.css',
				'@fontsource/atkinson-hyperlegible-next/700.css',
				'@fontsource/atkinson-hyperlegible-mono/400.css',
				'@fontsource/atkinson-hyperlegible-mono/700.css',
				// The decision-trace theme (last, so it wins the cascade). See DESIGN.md.
				'./src/styles/theme.css',
			],
			social: [
				{
					icon: 'github',
					label: 'GitHub',
					href: 'https://github.com/oletizi/kinference-playground',
				},
			],
			// One group per demo; a new demo adds a group.
			sidebar: [
				{
					label: 'Routing policy',
					items: [
						'demos/routing-policy/overview',
						'demos/routing-policy/concepts',
						'demos/routing-policy/walkthrough',
						'demos/routing-policy/reference',
						'demos/routing-policy/production-notes',
					],
				},
			],
		}),
	],
});
