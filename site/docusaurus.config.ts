import {existsSync} from 'node:fs';
import path from 'node:path';
import {themes as prismThemes} from 'prism-react-renderer';
import type {Config} from '@docusaurus/types';
import type * as Preset from '@docusaurus/preset-classic';
import exampleViewerPlugin from './plugins/example-viewer/index.mjs';

const repoUrl = 'https://github.com/Capati/odin-gpu';
const baseUrl = '/odin-gpu/';
const tutorialEnabled = existsSync(path.resolve(process.cwd(), 'tutorial'));

const sitePlugins: NonNullable<Config['plugins']> = [exampleViewerPlugin];
if (tutorialEnabled) {
  sitePlugins.push([
    '@docusaurus/plugin-content-docs',
    {
      id: 'tutorial',
      path: 'tutorial',
      routeBasePath: 'tutorial',
      sidebarPath: './sidebarsTutorial.ts',
      editUrl: `${repoUrl}/edit/main/site/`,
    },
  ]);
}

const config: Config = {
  title: 'odin-gpu',
  tagline: 'A modern graphics API for Odin',
  favicon: 'img/favicon.ico',

  future: {
    v4: true,
  },

  url: 'https://capati.github.io',
  baseUrl,
  organizationName: 'Capati',
  projectName: 'odin-gpu',
  trailingSlash: true,

  onBrokenLinks: 'throw',

  i18n: {
    defaultLocale: 'en',
    locales: ['en'],
  },

  customFields: {
    tutorialEnabled,
  },

  headTags: [
    {
      tagName: 'link',
      attributes: {
        rel: 'manifest',
        href: `${baseUrl}img/site.webmanifest`,
      },
    },
    {
      tagName: 'link',
      attributes: {
        rel: 'apple-touch-icon',
        href: `${baseUrl}img/apple-touch-icon.png`,
      },
    },
    {
      tagName: 'meta',
      attributes: {
        name: 'theme-color',
        content: '#0b0e14',
      },
    },
  ],

  plugins: sitePlugins,

  presets: [
    [
      'classic',
      {
        docs: {
          sidebarPath: './sidebars.ts',
          routeBasePath: '/docs',
          editUrl: `${repoUrl}/edit/main/site/`,
        },
        blog: false,
        theme: {
          customCss: './src/css/custom.css',
        },
      } satisfies Preset.Options,
    ],
  ],

  themeConfig: {
    image: 'img/android-chrome-512x512.png',
    colorMode: {
      defaultMode: 'dark',
      disableSwitch: false,
      respectPrefersColorScheme: false,
    },
    navbar: {
      hideOnScroll: false,
      title: 'odin-gpu',
      logo: {
        alt: 'odin-gpu',
        src: 'img/logo.svg',
      },
      items: [
        {to: '/getting-started/', label: 'Get started', position: 'left'},
        ...(tutorialEnabled
          ? [{to: '/tutorial/', label: 'Tutorial', position: 'left' as const}]
          : []),
        {to: '/examples/', label: 'Examples', position: 'left'},
        {href: repoUrl, label: 'GitHub', position: 'right'},
      ],
    },
    footer: {
      style: 'dark',
      links: [
        {
          title: 'Docs',
          items: [
            {label: 'Get started', to: '/getting-started/'},
            ...(tutorialEnabled ? [{label: 'Tutorial', to: '/tutorial/'}] : []),
            {label: 'Examples', to: '/examples/'},
          ],
        },
        {
          title: 'Project',
          items: [
            {label: 'GitHub', href: repoUrl},
            {label: 'Odin', href: 'https://odin-lang.org/'},
          ],
        },
      ],
      copyright: `MIT licensed · Built with Odin and Docusaurus.`,
    },
    prism: {
      theme: prismThemes.github,
      darkTheme: prismThemes.dracula,
      additionalLanguages: ['odin', 'wgsl', 'bash', 'hlsl'],
      magicComments: [
        {
          className: 'theme-code-block-highlighted-line',
          line: 'highlight-next-line',
          block: {start: 'highlight-start', end: 'highlight-end'},
        },
        {
          className: 'code-block-diff-remove-line',
          line: 'diff-remove',
          block: {start: 'diff-remove-start', end: 'diff-remove-end'},
        },
        {
          className: 'code-block-diff-add-line',
          line: 'diff-add',
          block: {start: 'diff-add-start', end: 'diff-add-end'},
        },
      ],
    },
  } satisfies Preset.ThemeConfig,
};

export default config;
