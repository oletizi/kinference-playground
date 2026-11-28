// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// Provisional until the Netlify site exists (used for sitemap + canonical URLs).
export default defineConfig({
	site: 'https://kinference-playground.netlify.app',
	integrations: [
		starlight({
			title: 'kinference-playground',
			social: [
				{
					icon: 'github',
					label: 'GitHub',
					href: 'https://github.com/oletizi/kinference-playground',
				},
			],
		}),
	],
});
