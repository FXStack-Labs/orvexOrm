import type {ReactNode} from 'react';
import Link from '@docusaurus/Link';
import Layout from '@theme/Layout';
import Heading from '@theme/Heading';
import CodeBlock from '@theme/CodeBlock';
import Translate, {translate} from '@docusaurus/Translate';
import Head from '@docusaurus/Head';
import useDocusaurusContext from '@docusaurus/useDocusaurusContext';
import useBaseUrl from '@docusaurus/useBaseUrl';

import styles from './index.module.css';

const heroCode = `local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    position   = "json",
}, { primaryKey = "identifier" })

local player = User.find({ identifier = id })
player:update({ money = 1000 })
player:increment("money", 500)`;

const REPOSITORY_URL = 'https://github.com/slayercode1/orvexOrm';

function homepageDescription(): string {
  return translate({
    id: 'homepage.layout.description',
    message: 'OrvexORM est un ORM Lua 5.4 open source pour FiveM : modèles, CRUD, query builder, relations, migrations et cache, sur oxmysql ou mysql-async.',
  });
}

function useOrvexVersion(): string {
  const {siteConfig} = useDocusaurusContext();
  return String(siteConfig.customFields?.orvexVersion ?? '');
}

function HeroFacts() {
  const version = useOrvexVersion();
  return (
    <ul className={styles.heroFacts}>
      <li>v{version}</li>
      <li>
        <Translate id="homepage.facts.license">Licence MIT</Translate>
      </li>
      <li>oxmysql · mysql-async</li>
      <li>
        <Link href={REPOSITORY_URL}>GitHub</Link>
      </li>
    </ul>
  );
}

function StructuredData() {
  const version = useOrvexVersion();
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
        keywords: 'FiveM, ORM, Lua, oxmysql, mysql-async, MySQL',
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
        <Heading as="h2" className={styles.sectionTitle}>
          <Translate id="homepage.about.title">Qu'est-ce qu'OrvexORM ?</Translate>
        </Heading>
        <p className={styles.aboutText}>
          <Translate id="homepage.about.text">
            OrvexORM est un ORM (Object-Relational Mapping) open source, sous licence MIT, pour les serveurs FiveM. Écrit en Lua 5.4, il tourne côté serveur et s'appuie sur oxmysql ou mysql-async, détectés automatiquement. Tu décris une table sous forme de modèle Lua et OrvexORM génère le SQL : création, lecture, mise à jour et suppression, query builder chaînable, relations entre modèles, agrégations, transactions, migrations versionnées et cache avec invalidation automatique. Les valeurs passent par des paramètres liés au lieu d'être concaténées dans la requête. Un studio web intégré permet aussi d'explorer la base depuis le navigateur.
          </Translate>
        </p>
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

function Features() {
  const features = [
    {
      title: translate({id: 'homepage.feature.crud.title', message: 'CRUD'}),
      desc: translate({id: 'homepage.feature.crud.desc', message: 'create, find, update, delete : OrvexORM écrit le SQL à ta place.'}),
    },
    {
      title: translate({id: 'homepage.feature.relations.title', message: 'Relations'}),
      desc: translate({id: 'homepage.feature.relations.desc', message: 'hasOne, hasMany, belongsTo, belongsToMany avec attach/detach.'}),
    },
    {
      title: translate({id: 'homepage.feature.queryBuilder.title', message: 'Query Builder'}),
      desc: translate({id: 'homepage.feature.queryBuilder.desc', message: 'Chaînable. WHERE, LIKE, IN, BETWEEN, JOIN, GROUP BY, ORDER BY.'}),
    },
    {
      title: translate({id: 'homepage.feature.migrations.title', message: 'Migrations'}),
      desc: translate({id: 'homepage.feature.migrations.desc', message: 'Crée tes tables avec sync() ou des migrations versionnées.'}),
    },
    {
      title: translate({id: 'homepage.feature.cache.title', message: 'Cache'}),
      desc: translate({id: 'homepage.feature.cache.desc', message: 'Cache TTL intégré avec invalidation automatique sur les écritures.'}),
    },
    {
      title: translate({id: 'homepage.feature.json.title', message: 'JSON'}),
      desc: translate({id: 'homepage.feature.json.desc', message: 'Types json et auto : tes tables Lua sont encodées à l\'écriture et décodées à la lecture.'}),
    },
  ];

  return (
    <section className={styles.features}>
      <div className="container">
        <Heading as="h2" className={styles.sectionTitle}>
          <Translate id="homepage.features.title">Fonctionnalités</Translate>
        </Heading>
        <p className={styles.sectionSubtitle}>
          <Translate id="homepage.features.subtitle">
            Ce qu'OrvexORM prend en charge entre ton code Lua et MySQL.
          </Translate>
        </p>
        <div className="row">
          {features.map((f, i) => (
            <div key={i} className="col col--4 margin-bottom--md">
              <div className={styles.featureCard}>
                <Heading as="h3" className={styles.featureTitle}>{f.title}</Heading>
                <p className={styles.featureDesc}>{f.desc}</p>
              </div>
            </div>
          ))}
        </div>
      </div>
    </section>
  );
}

const codeLeft = `local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
    position   = "json",
}, { primaryKey = "identifier" })

User.sync()

local player = User.create({
    identifier = "license:abc",
    money      = 500,
    job        = "unemployed",
    position   = { x = 0, y = 0, z = 0 },
})`;

const codeRight = `local richCops = User.query()
    :where({ job = "police" })
    :where("money", ">", 1000)
    :orderBy("money", "DESC")
    :limit(10)
    :get()

local avgMoney = User.avg("money")
local totalCops = User.count({ job = "police" })

User.hasMany("vehicles", Vehicle, {
    foreignKey = "owner"
})

local cars = player:get("vehicles")`;

function CodeShowcase() {
  return (
    <section className={styles.codeShowcase}>
      <div className="container">
        <div className="row">
          <div className="col col--6">
            <span className={styles.codeTag}>
              <Translate id="homepage.code.models.tag">MODÈLES</Translate>
            </span>
            <Heading as="h3" className={styles.codeShowcaseTitle}>
              <Translate id="homepage.code.models.title">Définis, crée, utilise</Translate>
            </Heading>
            <p className={styles.codeShowcaseSubtitle}>
              <Translate id="homepage.code.models.subtitle">
                Un modèle par table, et le SQL est généré pour toi.
              </Translate>
            </p>
            <CodeBlock language="lua">{codeLeft}</CodeBlock>
          </div>
          <div className="col col--6">
            <span className={styles.codeTag}>
              <Translate id="homepage.code.queries.tag">REQUÊTES</Translate>
            </span>
            <Heading as="h3" className={styles.codeShowcaseTitle}>
              <Translate id="homepage.code.queries.title">Query builder chaînable</Translate>
            </Heading>
            <p className={styles.codeShowcaseSubtitle}>
              <Translate id="homepage.code.queries.subtitle">
                Filtres, tri, pagination, jointures, agrégations, relations.
              </Translate>
            </p>
            <CodeBlock language="lua">{codeRight}</CodeBlock>
          </div>
        </div>
      </div>
    </section>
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
        <Heading as="h2" className={styles.sectionTitle}>
          <Translate id="homepage.quickstart.title">Documentation</Translate>
        </Heading>
        <p className={styles.sectionSubtitle}>
          <Translate id="homepage.quickstart.subtitle">Choisis ton point de départ.</Translate>
        </p>
        <div className="row">
          {paths.map((p, i) => (
            <div key={i} className="col col--3 margin-bottom--md">
              <Link to={p.link} className={styles.pathCard}>
                <span className={styles.pathNumber} aria-hidden="true">{'0' + p.num}</span>
                <div className={styles.pathTitle}>{p.title}</div>
                <p className={styles.pathDesc}>{p.desc}</p>
                <span className={styles.pathArrow} aria-hidden="true">&rarr;</span>
              </Link>
            </div>
          ))}
        </div>
      </div>
    </section>
  );
}

export default function Home(): ReactNode {
  return (
    <Layout
      title={translate({id: 'homepage.layout.title', message: 'ORM Lua pour FiveM (oxmysql, mysql-async)'})}
      description={homepageDescription()}>
      <StructuredData />
      <main>
        <HomepageHeader />
        <About />
        <Features />
        <CodeShowcase />
        <QuickStart />
      </main>
    </Layout>
  );
}
