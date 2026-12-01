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
    message: 'OrvexORM est un ORM Lua 5.4 open source pour FiveM, avec son propre pilote MySQL, MariaDB et PostgreSQL : modèles, CRUD, query builder, relations, migrations, transactions et cache.',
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
            <Translate id="homepage.facts.preRelease">(préversion)</Translate>
          </>
        )}
      </li>
      {isPreRelease && (
        <li>
          <Link to={`/docs/${stableVersion}/introduction`}>
            <Translate id="homepage.facts.stableDocs" values={{version: stableVersion}}>
              {'Doc de la {version} stable'}
            </Translate>
          </Link>
        </li>
      )}
      <li>
        <Translate id="homepage.facts.license">Licence MIT</Translate>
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
        runtimePlatform: 'FiveM',
        version,
        license: 'https://opensource.org/licenses/MIT',
        keywords: 'FiveM, ORM, Lua, MySQL, MariaDB, PostgreSQL, TLS',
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
            <Translate id="homepage.about.title">Qu'est-ce qu'OrvexORM ?</Translate>
          </Heading>
          <p className={styles.aboutText}>
            <Translate id="homepage.about.text">
              OrvexORM est un ORM (Object-Relational Mapping) open source, sous licence MIT, pour les serveurs FiveM. Écrit en Lua 5.4, il tourne côté serveur et se connecte lui-même à MySQL 8, MariaDB 10.4 ou PostgreSQL 14 et plus récents, avec son propre pilote, sans autre ressource de base de données. Une base distante passe obligatoirement par TLS. Tu décris une table sous forme de modèle Lua et OrvexORM génère le SQL : création, lecture, mise à jour et suppression, query builder chaînable, relations entre modèles, agrégations, transactions (y compris interactives), migrations versionnées et cache avec invalidation automatique. Les valeurs passent par des paramètres liés au lieu d'être concaténées dans la requête. Un studio web intégré permet aussi d'explorer la base depuis le navigateur.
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
              <Translate id="homepage.eyebrow">Open source · FiveM · Lua 5.4</Translate>
            </span>
            <Heading as="h1" className={styles.heroTitle}>
              <Translate id="homepage.headline">L'ORM qui fait disparaître le SQL.</Translate>
            </Heading>
            <p className={styles.heroSubtitle}>
              <Translate id="homepage.subtitle">
                Un ORM léger pour FiveM. Transforme tes requêtes SQL en code Lua lisible.
              </Translate>
            </p>
            <div className={styles.buttons}>
              <Link className={styles.heroButtonPrimary} to="/docs/getting-started">
                <Translate id="homepage.getStarted">Commencer</Translate>
              </Link>
              <Link className={styles.heroButtonSecondary} to="/docs/examples">
                <Translate id="homepage.examples">Exemples</Translate>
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
      desc: translate({id: 'homepage.path.install.desc', message: 'Configure OrvexORM dans ton serveur FiveM.'}),
      link: '/docs/installation',
    },
    {
      num: '2',
      title: translate({id: 'homepage.path.start.title', message: 'Premiers pas'}),
      desc: translate({id: 'homepage.path.start.desc', message: 'Les bases : modèles, CRUD, premier joueur.'}),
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
      desc: translate({id: 'homepage.path.api.desc', message: 'Référence complète de chaque méthode.'}),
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
            <Translate id="homepage.quickstart.subtitle">Choisis ton point de départ.</Translate>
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
      title={translate({id: 'homepage.layout.title', message: 'ORM Lua pour FiveM (MySQL, MariaDB, PostgreSQL)'})}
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
