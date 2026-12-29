import {themes as prismThemes, type PrismTheme} from 'prism-react-renderer';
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
// English is the default locale (served at the root), French the translation under /fr/.
const isFrenchBuild = process.env.DOCUSAURUS_CURRENT_LOCALE === 'fr';

/** `theme` with other colours for some token types: the last matching style wins. */
function withColors(theme: PrismTheme, colors: Record<string, string>): PrismTheme {
  const styles = Object.entries(colors).map(([types, color]) => ({types: types.split(' '), style: {color}}));
  return {...theme, styles: [...theme.styles, ...styles]};
}

// The stock themes are under the 4.5:1 contrast of WCAG AA on these tokens.
const LIGHT_CODE_THEME = withColors(prismThemes.github, {
  comment: '#57606a',
  'number boolean variable constant property symbol': '#0f6e6c',
  function: '#b92b3a',
  string: '#b80f56',
});
const DARK_CODE_THEME = withColors(prismThemes.dracula, {comment: '#9aa5ce'});

const ORVEX_VERSION = readManifestVersion();
const IS_PRE_RELEASE = isPreRelease(ORVEX_VERSION);
const STABLE_VERSION = readLatestStableVersion();
const CURRENT_DOCS_LABEL = currentDocsLabel(ORVEX_VERSION, isFrenchBuild ? 'fr' : 'en');

const BASE_URL = '/orvexOrm/';

// Frozen docs of earlier releases (docs/versions.json, ADR 0012). They always carry the
// "unmaintained" banner, pre-release or not: 1.3.0 gets no security fix (ARGUS G5). They are
// kept out of search engines (noindex, so out of the sitemap too): the current docs reuse most
// of their slugs and are the pages to index.
const SNAPSHOT_VERSIONS = Object.fromEntries(
  readVersionSnapshots().map((version) => [
    version,
    {label: version, banner: 'unmaintained' as const, noIndex: true},
  ]),
);

const STABLE_DOCS_URL = `${BASE_URL}${isFrenchBuild ? 'fr/' : ''}docs/${STABLE_VERSION}/introduction/`;
const PRE_RELEASE_ANNOUNCEMENT = isFrenchBuild
  ? `OrvexORM ${ORVEX_VERSION} est une préversion. Dernière version stable : ${STABLE_VERSION} (<a href="${STABLE_DOCS_URL}">documentation</a>).`
  : `OrvexORM ${ORVEX_VERSION} is a pre-release. Latest stable version: ${STABLE_VERSION} (<a href="${STABLE_DOCS_URL}">documentation</a>).`;

// Social card shared by every page (static/img/social-card.jpg, 1200x630 JPEG).
const SOCIAL_CARD = {path: 'img/social-card.jpg', width: 1200, height: 630} as const;
const SOCIAL_CARD_ALT = isFrenchBuild
  ? 'OrvexORM, ORM Lua pour FiveM : modèles, relations, migrations et query builder, avec son propre pilote MySQL, MariaDB et PostgreSQL.'
  : 'OrvexORM, Lua ORM for FiveM: models, relations, migrations and query builder, with its own MySQL, MariaDB and PostgreSQL driver.';

const LLMS_TXT_OPTIONS = isFrenchBuild
  ? {
      docsDir: 'i18n/fr/docusaurus-plugin-content-docs/current',
      description:
        'ORM Lua 5.4 pour serveurs FiveM et RedM, avec son propre pilote MySQL, MariaDB et PostgreSQL : modèles, CRUD, query builder, relations, migrations, cache et transactions.',
    }
  : {
      docsDir: 'docs',
      description:
        'Lua 5.4 ORM for FiveM and RedM servers with its own MySQL, MariaDB and PostgreSQL driver: models, CRUD, query builder, relations, migrations, caching and transactions.',
    };

const config: Config = {
  title: 'OrvexORM',
  tagline: isFrenchBuild ? 'Un ORM Lua léger pour les serveurs FiveM et RedM' : 'A lightweight Lua ORM for FiveM and RedM servers',
  favicon: 'img/favicon.ico',

  // Icons from the R1 identity kit (branding/GUIDELINES.md §9).
  headTags: [
    {tagName: 'link', attributes: {rel: 'icon', href: `${BASE_URL}img/favicon.svg`, type: 'image/svg+xml'}},
    {tagName: 'link', attributes: {rel: 'apple-touch-icon', href: `${BASE_URL}img/apple-touch-icon.png`}},
    {tagName: 'link', attributes: {rel: 'manifest', href: `${BASE_URL}img/site.webmanifest`}},
    {tagName: 'meta', attributes: {name: 'theme-color', content: '#0d1512'}},
  ],

  future: {
    v4: true,
    faster: true,
  },

  url: 'https://fxstack-labs.github.io',
  baseUrl: BASE_URL,
  // GitHub Pages redirects /page to /page/: canonical, hreflang and sitemap URLs must match.
  trailingSlash: true,

  customFields: {
    orvexVersion: ORVEX_VERSION,
    orvexPreRelease: IS_PRE_RELEASE,
    orvexStableVersion: STABLE_VERSION,
  },

  organizationName: 'FXStack-Labs',
  projectName: 'orvexOrm',

  onBrokenLinks: 'throw',
  // Anchors come from the translated headings: a heading reworded in one language must not
  // break a link silently.
  onBrokenAnchors: 'throw',

  i18n: {
    defaultLocale: 'en',
    locales: ['en', 'fr'],
    localeConfigs: {
      en: {
        label: 'English',
      },
      fr: {
        label: 'Français',
      },
    },
  },

  themes: [
    [
      '@easyops-cn/docusaurus-search-local',
      {
        hashed: true,
        language: ['en', 'fr'],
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
          editUrl: 'https://github.com/FXStack-Labs/orvexOrm/edit/main/docs/',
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
    image: SOCIAL_CARD.path,
    // Docusaurus emits og:image, og:url, og:locale and twitter:card itself, but neither og:type
    // nor og:site_name, which link previews read, nor the card size and alt text.
    metadata: [
      {property: 'og:type', content: 'website'},
      {property: 'og:site_name', content: 'OrvexORM'},
      {property: 'og:image:type', content: 'image/jpeg'},
      {property: 'og:image:width', content: String(SOCIAL_CARD.width)},
      {property: 'og:image:height', content: String(SOCIAL_CARD.height)},
      {property: 'og:image:alt', content: SOCIAL_CARD_ALT},
      {name: 'twitter:image:alt', content: SOCIAL_CARD_ALT},
    ],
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
        alt: 'OrvexORM logo',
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
          href: 'https://github.com/FXStack-Labs/orvexOrm',
          label: 'GitHub',
          position: 'right',
        },
      ],
    },
    footer: {
      style: 'dark',
      links: [
        {
          title: 'Getting Started',
          items: [
            { label: 'Introduction', to: '/docs/introduction' },
            { label: 'Installation', to: '/docs/installation' },
            { label: 'First Steps', to: '/docs/getting-started' },
            { label: 'Examples', to: '/docs/examples' },
          ],
        },
        {
          title: 'Guides',
          items: [
            { label: 'Models', to: '/docs/guides/models' },
            { label: 'Query Builder', to: '/docs/guides/query-builder' },
            { label: 'Relations', to: '/docs/guides/relations' },
            { label: 'Migrations', to: '/docs/guides/migrations' },
            { label: 'Studio', to: '/docs/guides/studio' },
          ],
        },
        {
          title: 'API Reference',
          items: [
            { label: 'ORM', to: '/docs/api/orm' },
            { label: 'Model', to: '/docs/api/model' },
            { label: 'Instance', to: '/docs/api/instance' },
            { label: 'Builder', to: '/docs/api/builder' },
          ],
        },
      ],
      copyright: `Copyright © ${new Date().getFullYear()} OrvexORM · ${isFrenchBuild ? 'Licence MIT' : 'MIT License'}`,
    },
    prism: {
      theme: LIGHT_CODE_THEME,
      darkTheme: DARK_CODE_THEME,
      additionalLanguages: ['lua'],
    },
  } satisfies Preset.ThemeConfig,
};

export default config;
