import {themes as prismThemes} from 'prism-react-renderer';
import type {Config} from '@docusaurus/types';
import type * as Preset from '@docusaurus/preset-classic';
import {
  currentDocsLabel,
  isPreRelease,
  readLatestStableVersion,
  readManifestVersion,
  readVersionSnapshots,
} from './scripts/orvex-version';

// Docusaurus loads this file once per locale: llms.txt must describe the docs of that locale.
const isEnglishBuild = process.env.DOCUSAURUS_CURRENT_LOCALE === 'en';

const ORVEX_VERSION = readManifestVersion();
const IS_PRE_RELEASE = isPreRelease(ORVEX_VERSION);
const STABLE_VERSION = readLatestStableVersion();
const CURRENT_DOCS_LABEL = currentDocsLabel(ORVEX_VERSION, isEnglishBuild ? 'en' : 'fr');

// While the manifest is a pre-release, the frozen docs of the stable release
// (docs/versions.json) carry no "unmaintained" banner: they are the version to
// run in production. The current docs describe the pre-release (ARGUS A-06).
const SNAPSHOT_VERSIONS = Object.fromEntries(
  readVersionSnapshots().map((version) => [
    version,
    {label: version, banner: IS_PRE_RELEASE ? ('none' as const) : ('unmaintained' as const)},
  ]),
);

const PRE_RELEASE_ANNOUNCEMENT = isEnglishBuild
  ? `OrvexORM ${ORVEX_VERSION} is a pre-release. Running ${STABLE_VERSION} in production? Read the <a href="/orvexOrm/en/docs/${STABLE_VERSION}/introduction/">${STABLE_VERSION} documentation</a>.`
  : `OrvexORM ${ORVEX_VERSION} est une préversion. Ton serveur tourne en ${STABLE_VERSION} ? Lis la <a href="/orvexOrm/docs/${STABLE_VERSION}/introduction/">documentation ${STABLE_VERSION}</a>.`;

const LLMS_TXT_OPTIONS = isEnglishBuild
  ? {
      docsDir: 'i18n/en/docusaurus-plugin-content-docs/current',
      description:
        'Lua 5.4 ORM for FiveM servers with its own MySQL, MariaDB and PostgreSQL driver: models, CRUD, query builder, relations, migrations, caching and transactions.',
    }
  : {
      docsDir: 'docs',
      description:
        'ORM Lua 5.4 pour serveurs FiveM, avec son propre pilote MySQL, MariaDB et PostgreSQL : modèles, CRUD, query builder, relations, migrations, cache et transactions.',
    };

const config: Config = {
  title: 'OrvexORM',
  tagline: 'Un ORM Lua léger pour les serveurs FiveM',
  favicon: 'img/favicon.ico',

  // Icons from the R1 identity kit (branding/GUIDELINES.md §9).
  headTags: [
    {tagName: 'link', attributes: {rel: 'icon', href: '/orvexOrm/img/favicon.svg', type: 'image/svg+xml'}},
    {tagName: 'link', attributes: {rel: 'apple-touch-icon', href: '/orvexOrm/img/apple-touch-icon.png'}},
    {tagName: 'link', attributes: {rel: 'manifest', href: '/orvexOrm/img/site.webmanifest'}},
    {tagName: 'meta', attributes: {name: 'theme-color', content: '#0d1512'}},
  ],

  future: {
    v4: true,
    faster: true,
  },

  url: 'https://slayercode1.github.io',
  baseUrl: '/orvexOrm/',
  // GitHub Pages redirects /page to /page/: canonical, hreflang and sitemap URLs must match.
  trailingSlash: true,

  customFields: {
    orvexVersion: ORVEX_VERSION,
    orvexPreRelease: IS_PRE_RELEASE,
    orvexStableVersion: STABLE_VERSION,
  },

  organizationName: 'slayercode1',
  projectName: 'orvexOrm',

  onBrokenLinks: 'throw',

  i18n: {
    defaultLocale: 'fr',
    locales: ['fr', 'en'],
    localeConfigs: {
      fr: {
        label: 'Français',
      },
      en: {
        label: 'English',
      },
    },
  },

  themes: [
    [
      '@easyops-cn/docusaurus-search-local',
      {
        hashed: true,
        language: ['fr', 'en'],
        highlightSearchTermsOnTargetPage: true,
        explicitSearchResultPath: true,
        docsRouteBasePath: 'docs',
        indexBlog: false,
      },
    ],
  ],

  plugins: [
    [
      'docusaurus-plugin-llms',
      {
        title: 'OrvexORM',
        ...LLMS_TXT_OPTIONS,
        generateLLMsTxt: true,
        generateLLMsFullTxt: true,
        excludeImports: true,
        removeDuplicateHeadings: true,
      },
    ],
  ],

  presets: [
    [
      'classic',
      {
        docs: {
          sidebarPath: './sidebars.ts',
          routeBasePath: 'docs',
          lastVersion: 'current',
          editUrl: 'https://github.com/slayercode1/orvexOrm/edit/main/docs/',
          editLocalizedFiles: true,
          showLastUpdateTime: true,
          showLastUpdateAuthor: true,
          versions: {
            current: {
              label: CURRENT_DOCS_LABEL,
              badge: true,
              banner: 'none',
            },
            ...SNAPSHOT_VERSIONS,
          },
        },
        blog: false,
        sitemap: {
          lastmod: 'date',
          changefreq: null,
          priority: null,
          ignorePatterns: ['**/search', '**/search/**'],
        },
        theme: {
          customCss: './src/css/custom.css',
        },
      } satisfies Preset.Options,
    ],
  ],

  themeConfig: {
    image: 'img/social-card.jpg',
    ...(IS_PRE_RELEASE
      ? {
          announcementBar: {
            id: `pre-release-${ORVEX_VERSION}`,
            content: PRE_RELEASE_ANNOUNCEMENT,
            isCloseable: true,
          },
        }
      : {}),
    colorMode: {
      defaultMode: 'dark',
      respectPrefersColorScheme: true,
    },
    navbar: {
      title: 'OrvexORM',
      logo: {
        alt: 'Logo OrvexORM',
        src: 'img/logo.svg',
        width: 28,
        height: 28,
      },
      items: [
        {
          type: 'docSidebar',
          sidebarId: 'docsSidebar',
          position: 'left',
          label: 'Documentation',
        },
        {
          type: 'docsVersionDropdown',
          position: 'right',
        },
        {
          type: 'localeDropdown',
          position: 'right',
        },
        {
          href: 'https://github.com/slayercode1/orvexOrm',
          label: 'GitHub',
          position: 'right',
        },
      ],
    },
    footer: {
      style: 'dark',
      links: [
        {
          title: 'Pour commencer',
          items: [
            { label: 'Introduction', to: '/docs/introduction' },
            { label: 'Installation', to: '/docs/installation' },
            { label: 'Premiers pas', to: '/docs/getting-started' },
            { label: 'Exemples', to: '/docs/examples' },
          ],
        },
        {
          title: 'Guides',
          items: [
            { label: 'Les Models', to: '/docs/guides/models' },
            { label: 'Query Builder', to: '/docs/guides/query-builder' },
            { label: 'Relations', to: '/docs/guides/relations' },
            { label: 'Migrations', to: '/docs/guides/migrations' },
            { label: 'Studio', to: '/docs/guides/studio' },
          ],
        },
        {
          title: 'Référence API',
          items: [
            { label: 'ORM', to: '/docs/api/orm' },
            { label: 'Model', to: '/docs/api/model' },
            { label: 'Instance', to: '/docs/api/instance' },
            { label: 'Builder', to: '/docs/api/builder' },
          ],
        },
      ],
      copyright: `Copyright © ${new Date().getFullYear()} OrvexORM · ${isEnglishBuild ? 'MIT License' : 'Licence MIT'}`,
    },
    prism: {
      theme: prismThemes.github,
      darkTheme: prismThemes.dracula,
      additionalLanguages: ['lua'],
    },
  } satisfies Preset.ThemeConfig,
};

export default config;
