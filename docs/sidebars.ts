import type {SidebarsConfig} from '@docusaurus/plugin-content-docs';

const sidebars: SidebarsConfig = {
  docsSidebar: [
    {
      type: 'category',
      label: 'Getting Started',
      collapsed: false,
      items: [
        'introduction',
        'installation',
        'getting-started',
        'migration-2.0',
        'auto-completion',
      ],
    },
    {
      type: 'category',
      label: 'Guides',
      collapsed: false,
      items: [
        'guides/connection',
        'guides/databases',
        'guides/models',
        'guides/crud',
        'guides/query-builder',
        'guides/relations',
        'guides/aggregates',
        'guides/validation',
        'guides/net-events',
        'guides/transactions',
        'guides/errors',
        'guides/cache',
        'guides/json-columns',
        'guides/migrations',
        'guides/studio',
        'guides/troubleshooting',
      ],
    },
    {
      type: 'category',
      label: 'API Reference',
      collapsed: false,
      items: [
        'api/orm',
        'api/model',
        'api/instance',
        'api/builder',
      ],
    },
    'examples',
  ],
};

export default sidebars;
