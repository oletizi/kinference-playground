// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// site is provisional until the Netlify site exists (used for sitemap + canonical URLs).
export default defineConfig({
	site: 'https://kinference-playground.netlify.app',
	integrations: [
		starlight({
			title: 'kinference-playground',
			description: 'Runnable demos for Kinference routing policies on Kubernetes, with simulated model servers.',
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
			// One group per demo, in the landing page's order; a new demo adds a group
			// (test/site_config.bats checks every directory under demos/ has one).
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
				{
					label: 'Burst to a provider',
					items: [
						'demos/provider-burst/overview',
						'demos/provider-burst/walkthrough',
						'demos/provider-burst/production-notes',
					],
				},
				{
					label: 'Model aliases',
					items: ['demos/model-aliases/overview', 'demos/model-aliases/walkthrough'],
				},
				{
					label: 'Batch work where there is room',
					items: ['demos/batch-headroom/overview', 'demos/batch-headroom/walkthrough'],
				},
				{
					label: 'A smaller model for small requests',
					items: ['demos/cheaper-model/overview', 'demos/cheaper-model/walkthrough'],
				},
			],
		}),
	],
});
