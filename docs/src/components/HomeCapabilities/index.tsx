import {useId, useRef, useState, type KeyboardEvent, type ReactNode} from 'react';
import clsx from 'clsx';
import Heading from '@theme/Heading';
import CodeBlock from '@theme/CodeBlock';
import Translate, {translate} from '@docusaurus/Translate';

import styles from './styles.module.css';

type Capability = {
  key: string;
  title: string;
  desc: string;
  file: string;
  code: string;
};

const MODELS_CODE = `local User = OrvexORM.model("users", {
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

const QUERIES_CODE = `local richCops = User.query()
    :where({ job = "police" })
    :where("money", ">", 1000)
    :orderBy("money", "DESC")
    :limit(10)
    :get()

local avgMoney  = User.avg("money")
local totalCops = User.count({ job = "police" })`;

const RELATIONS_CODE = `User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })

local cops = User.findAll({ job = "police" }, {
    include = { "vehicles" }
})

for _, cop in ipairs(cops) do
    print(#cop.vehicles)
end`;

const MIGRATIONS_CODE = `OrvexORM.migrations({
    {
        name = "myresource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:json("position")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
})

local count = OrvexORM.migrate()`;

const CACHE_CODE = `OrvexORM.enableCache({ ttl = 60 })

local success = OrvexORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:abc", money = 500 })
    tx:update("vehicles", { owner = "license:abc" }, { plate = "ABC123" })
end)`;

function getCapabilities(): Capability[] {
  return [
    {
      key: 'models',
      title: translate({id: 'homepage.capability.models.title', message: 'Models'}),
      desc: translate({
        id: 'homepage.capability.models.desc',
        message: 'One model per table. create, find, update, delete: the SQL is generated for you, and JSON columns are encoded and decoded automatically.',
      }),
      file: 'models.lua',
      code: MODELS_CODE,
    },
    {
      key: 'queries',
      title: translate({id: 'homepage.capability.queries.title', message: 'Query builder'}),
      desc: translate({
        id: 'homepage.capability.queries.desc',
        message: 'Chainable: WHERE, LIKE, IN, BETWEEN, JOIN, GROUP BY, ORDER BY, pagination and aggregates.',
      }),
      file: 'queries.lua',
      code: QUERIES_CODE,
    },
    {
      key: 'relations',
      title: translate({id: 'homepage.capability.relations.title', message: 'Relations'}),
      desc: translate({
        id: 'homepage.capability.relations.desc',
        message: 'hasOne, hasMany, belongsTo, belongsToMany with attach/detach, and batched eager loading without N+1 queries.',
      }),
      file: 'relations.lua',
      code: RELATIONS_CODE,
    },
    {
      key: 'migrations',
      title: translate({id: 'homepage.capability.migrations.title', message: 'Migrations'}),
      desc: translate({
        id: 'homepage.capability.migrations.desc',
        message: 'Create your tables with sync() or versioned migrations.',
      }),
      file: 'migrations.lua',
      code: MIGRATIONS_CODE,
    },
    {
      key: 'cache',
      title: translate({id: 'homepage.capability.cache.title', message: 'Cache and transactions'}),
      desc: translate({
        id: 'homepage.capability.cache.desc',
        message: 'A TTL cache invalidated on every write, and transactions that commit automatically.',
      }),
      file: 'server.lua',
      code: CACHE_CODE,
    },
  ];
}

const NEXT_KEYS: Record<string, number> = {ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1};

/** Heading shows its id in the address of its "#" link: a useId() value would be unreadable there. */
const TITLE_ID = 'capabilities';

export default function HomeCapabilities(): ReactNode {
  const capabilities = getCapabilities();
  const [activeIndex, setActiveIndex] = useState(0);
  const tabRefs = useRef<Array<HTMLButtonElement | null>>([]);
  const baseId = useId();

  const selectTab = (index: number) => {
    setActiveIndex(index);
    tabRefs.current[index]?.focus();
  };

  const handleKeyDown = (event: KeyboardEvent<HTMLButtonElement>, index: number) => {
    const last = capabilities.length - 1;
    const step = NEXT_KEYS[event.key];
    let next: number | undefined;
    if (step !== undefined) {
      next = (index + step + capabilities.length) % capabilities.length;
    } else if (event.key === 'Home') {
      next = 0;
    } else if (event.key === 'End') {
      next = last;
    }
    if (next === undefined) {
      return;
    }
    event.preventDefault();
    selectTab(next);
  };

  return (
    <section className={styles.section} aria-labelledby={TITLE_ID}>
      <div className="container">
        <header className={styles.header}>
          <Heading as="h2" id={TITLE_ID} className={styles.title}>
            <Translate id="homepage.capabilities.title">Between your Lua code and your database</Translate>
          </Heading>
          <p className={styles.subtitle}>
            <Translate id="homepage.capabilities.subtitle">
              What OrvexORM handles, in a few lines.
            </Translate>
          </p>
        </header>

        <div className={styles.layout}>
          <div
            role="tablist"
            aria-labelledby={TITLE_ID}
            className={styles.tabList}>
            {capabilities.map((capability, index) => {
              const isActive = index === activeIndex;
              return (
                <button
                  key={capability.key}
                  ref={(node) => {
                    tabRefs.current[index] = node;
                  }}
                  type="button"
                  role="tab"
                  id={`${baseId}-tab-${capability.key}`}
                  aria-selected={isActive}
                  aria-controls={`${baseId}-panel-${capability.key}`}
                  tabIndex={isActive ? 0 : -1}
                  className={clsx(styles.tab, isActive && styles.tabActive)}
                  onClick={() => setActiveIndex(index)}
                  onKeyDown={(event) => handleKeyDown(event, index)}>
                  <span className={styles.tabTitle}>{capability.title}</span>
                  <span className={styles.tabDesc}>{capability.desc}</span>
                </button>
              );
            })}
          </div>

          <div className={styles.stage}>
            <p className={styles.activeDesc}>{capabilities[activeIndex]?.desc}</p>
            {capabilities.map((capability, index) => (
              <div
                key={capability.key}
                role="tabpanel"
                id={`${baseId}-panel-${capability.key}`}
                aria-labelledby={`${baseId}-tab-${capability.key}`}
                hidden={index !== activeIndex}
                className={styles.panel}>
                <CodeBlock language="lua" title={capability.file}>
                  {capability.code}
                </CodeBlock>
              </div>
            ))}
          </div>
        </div>
      </div>
    </section>
  );
}
