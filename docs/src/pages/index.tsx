import type {ReactNode} from 'react';
import Link from '@docusaurus/Link';
import Layout from '@theme/Layout';
import Heading from '@theme/Heading';
import CodeBlock from '@theme/CodeBlock';
import Translate, {translate} from '@docusaurus/Translate';
import Head from '@docusaurus/Head';
import useDocusaurusContext from '@docusaurus/useDocusaurusContext';
import useBaseUrl from '@docusaurus/useBaseUrl';

import HomeCapabilities from '../components/HomeCapabilities';

import styles from './index.module.css';

const heroCode = `local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    position   = "json",
}, { primaryKey = "identifier" })

local player = User.find({ identifier = id })
player:update({ money = 1000 })
player:increment("money", 500)`;

const REPOSITORY_URL = 'https://github.com/FXStack-Labs/orvexOrm';

function homepageDescription(): string {
  return translate({
    id: 'homepage.layout.description',
    // Kept under 160 characters: search results cut longer descriptions.
    message: 'Lua 5.4 ORM for FiveM and RedM with its own MySQL, MariaDB and PostgreSQL driver: models, query builder, relations, migrations, transactions and caching.',
  });
}

type OrvexRelease = {
  version: string;
  isPreRelease: boolean;
  stableVersion: string;
};

function useOrvexRelease(): OrvexRelease {
  const {siteConfig} = useDocusaurusContext();
  const fields = siteConfig.customFields ?? {};
  return {
    version: String(fields.orvexVersion ?? ''),
    isPreRelease: fields.orvexPreRelease === true,
    stableVersion: String(fields.orvexStableVersion ?? ''),
  };
}

function HeroFacts() {
  const {version, isPreRelease, stableVersion} = useOrvexRelease();
  return (
    <ul className={styles.heroFacts}>
      <li>
        v{version}
        {isPreRelease && (
          <>
            {' '}
            <Translate id="homepage.facts.preRelease">(pre-release)</Translate>
          </>
        )}
      </li>
      {isPreRelease && (
        <li>
          <Link to={`/docs/${stableVersion}/introduction`}>
            <Translate id="homepage.facts.stableDocs" values={{version: stableVersion}}>
              {'Docs for the stable {version}'}
            </Translate>
          </Link>
        </li>
      )}
      <li>
        <Translate id="homepage.facts.license">MIT License</Translate>
      </li>
      <li>MySQL · MariaDB · PostgreSQL</li>
      <li>
        <Link href={REPOSITORY_URL}>GitHub</Link>
      </li>
    </ul>
  );
}

function StructuredData() {
  const {version} = useOrvexRelease();
  const siteUrl = useBaseUrl('/', {absolute: true});
  const imageUrl = useBaseUrl('/img/social-card.jpg', {absolute: true});
  const description = homepageDescription();
  const data = {
    '@context': 'https://schema.org',
    '@graph': [
      {
        '@type': 'WebSite',
        '@id': `${siteUrl}#website`,
        url: siteUrl,
        name: 'OrvexORM',
        description,
      },
      {
        '@type': 'SoftwareSourceCode',
        '@id': `${siteUrl}#software`,
        name: 'OrvexORM',
        description,
        url: siteUrl,
        image: imageUrl,
        codeRepository: REPOSITORY_URL,
        programmingLanguage: {'@type': 'ComputerLanguage', name: 'Lua', version: '5.4'},
        runtimePlatform: 'FiveM, RedM',
        version,
        license: 'https://opensource.org/licenses/MIT',
        keywords: 'FiveM, RedM, ORM, Lua, MySQL, MariaDB, PostgreSQL, TLS',
      },
    ],
  };
  return (
    <Head>
      <script type="application/ld+json">{JSON.stringify(data)}</script>
    </Head>
  );
}

function About() {
  return (
    <section className={styles.about}>
      <div className="container">
        <div className={styles.aboutInner}>
          <Heading as="h2" className={styles.aboutTitle}>
            <Translate id="homepage.about.title">What is OrvexORM?</Translate>
          </Heading>
          <p className={styles.aboutText}>
            <Translate id="homepage.about.text">
              OrvexORM is an open-source Object-Relational Mapping (ORM) library for FiveM and RedM servers, released under the MIT license. Written in Lua 5.4, it runs server-side and connects by itself to MySQL 8, MariaDB 10.4 or PostgreSQL 14 and newer, with its own driver and no other database resource. A remote database always goes through TLS. You describe a table as a Lua model and OrvexORM generates the SQL: create, read, update and delete, a chainable query builder, relations between models, aggregates, transactions (interactive ones included), versioned migrations and a cache with automatic invalidation. Values go through bound parameters instead of being concatenated into the query. A built-in web studio also lets you browse the database from your browser.
            </Translate>
          </p>
        </div>
      </div>
    </section>
  );
}

function HomepageHeader() {
  return (
    <header className={styles.heroBanner}>
      <div className="container">
        <div className={styles.heroInner}>
          <div>
            <span className={styles.heroEyebrow}>
              <Translate id="homepage.eyebrow">Open source · FiveM · RedM · Lua 5.4</Translate>
            </span>
            <Heading as="h1" className={styles.heroTitle}>
              <Translate id="homepage.headline">The ORM that makes SQL disappear.</Translate>
            </Heading>
            <p className={styles.heroSubtitle}>
              <Translate id="homepage.subtitle">
                A lightweight ORM for FiveM and RedM. Transform your SQL queries into readable Lua code.
              </Translate>
            </p>
            <div className={styles.buttons}>
              <Link className={styles.heroButtonPrimary} to="/docs/getting-started">
                <Translate id="homepage.getStarted">Get Started</Translate>
              </Link>
              <Link className={styles.heroButtonSecondary} to="/docs/examples">
                <Translate id="homepage.examples">Examples</Translate>
              </Link>
            </div>
            <HeroFacts />
          </div>
          <div className={styles.heroCode}>
            <CodeBlock language="lua" title="server.lua">{heroCode}</CodeBlock>
          </div>
        </div>
      </div>
    </header>
  );
}

function QuickStart() {
  const paths = [
    {
      num: '1',
      title: translate({id: 'homepage.path.install.title', message: 'Installation'}),
      desc: translate({id: 'homepage.path.install.desc', message: 'Set up OrvexORM in your FiveM or RedM server.'}),
      link: '/docs/installation',
    },
    {
      num: '2',
      title: translate({id: 'homepage.path.start.title', message: 'Getting Started'}),
      desc: translate({id: 'homepage.path.start.desc', message: 'The basics: models, CRUD, first player.'}),
      link: '/docs/getting-started',
    },
    {
      num: '3',
      title: translate({id: 'homepage.path.guides.title', message: 'Guides'}),
      desc: translate({id: 'homepage.path.guides.desc', message: 'Query builder, relations, migrations, cache.'}),
      link: '/docs/guides/models',
    },
    {
      num: '4',
      title: translate({id: 'homepage.path.api.title', message: 'API'}),
      desc: translate({id: 'homepage.path.api.desc', message: 'Complete reference for every method.'}),
      link: '/docs/api/orm',
    },
  ];

  return (
    <section className={styles.quickStart}>
      <div className="container">
        <header className={styles.quickStartHeader}>
          <Heading as="h2" className={styles.sectionTitle}>
            <Translate id="homepage.quickstart.title">Documentation</Translate>
          </Heading>
          <p className={styles.sectionSubtitle}>
            <Translate id="homepage.quickstart.subtitle">Choose your starting point.</Translate>
          </p>
        </header>
        <ol className={styles.pathList}>
          {paths.map((p) => (
            <li key={p.link}>
              <Link to={p.link} className={styles.pathRow}>
                <span className={styles.pathNumber} aria-hidden="true">{'0' + p.num}</span>
                <span className={styles.pathText}>
                  <span className={styles.pathTitle}>{p.title}</span>
                  <span className={styles.pathDesc}>{p.desc}</span>
                </span>
                <span className={styles.pathArrow} aria-hidden="true">&rarr;</span>
              </Link>
            </li>
          ))}
        </ol>
      </div>
    </section>
  );
}

export default function Home(): ReactNode {
  return (
    <Layout
      title={translate({id: 'homepage.layout.title', message: 'Lua ORM for FiveM and RedM (MySQL, MariaDB, PostgreSQL)'})}
      description={homepageDescription()}>
      <StructuredData />
      <main>
        <HomepageHeader />
        <About />
        <HomeCapabilities />
        <QuickStart />
      </main>
    </Layout>
  );
}
