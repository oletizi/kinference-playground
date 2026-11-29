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
			// Page titles start with the demo's title, so the items carry short labels.
			sidebar: [
				{
					label: 'Routing policy',
					items: [
						{ label: 'Overview', slug: 'demos/routing-policy/overview' },
						{ label: 'Concepts', slug: 'demos/routing-policy/concepts' },
						{ label: 'Walkthrough', slug: 'demos/routing-policy/walkthrough' },
						{ label: 'Reference', slug: 'demos/routing-policy/reference' },
						{ label: 'Production notes', slug: 'demos/routing-policy/production-notes' },
					],
				},
				{
					label: 'Burst to a provider',
					items: [
						{ label: 'Overview', slug: 'demos/provider-burst/overview' },
						{ label: 'Walkthrough', slug: 'demos/provider-burst/walkthrough' },
						{ label: 'Production notes', slug: 'demos/provider-burst/production-notes' },
					],
				},
				{
					label: 'Model aliases',
					items: [
						{ label: 'Overview', slug: 'demos/model-aliases/overview' },
						{ label: 'Walkthrough', slug: 'demos/model-aliases/walkthrough' },
					],
				},
				{
					label: 'Batch work where there is room',
					items: [
						{ label: 'Overview', slug: 'demos/batch-headroom/overview' },
						{ label: 'Walkthrough', slug: 'demos/batch-headroom/walkthrough' },
					],
				},
				{
					label: 'A smaller model for small requests',
					items: [
						{ label: 'Overview', slug: 'demos/cheaper-model/overview' },
						{ label: 'Walkthrough', slug: 'demos/cheaper-model/walkthrough' },
					],
				},
			],
		}),
	],
});
