# OrvexORM 2.0 : plan final

Synthèse des trois plans candidats (« pilote d'abord », « couche Dialect d'abord », « livraison, risques en premier ») et des trois critiques (sécurité, runtime FiveM, faisabilité). Les 13 décisions de cadrage restent telles quelles (le document de travail qui les listait n'est pas versionné ; celles qui comptent sont reprises en §8 et dans les ADR de `docs/adr/`). Rien n'a été modifié dans le dépôt.

Légende :
- **[VÉRIFIÉ]** : constaté dans le dépôt ou dans les sources d'oxmysql du scratchpad ;
- **[HYP]** : hypothèse à lever, avec le jalon qui la lève ;
- **[PROPOSÉ]** : arbitrage de ce plan, hors des 13 décisions, à confirmer (voir §10).

---

## Questions ouvertes avant 2.0.0

Registre unique des points ouverts ou tranchés depuis J4 (revue ARGUS A-12). Il remplace la lecture des listes « Écarts à valider » de chaque jalon pour savoir si la 2.0.0 peut sortir. À relire à chaque RC : aucun point **bloquant** ne doit rester ouvert au tag `v2.0.0`. « Bloquant » est une proposition tant que la colonne « Décision » ne dit pas le contraire.

| # | Point | Jalon | Bloquant pour 2.0.0 | Décision | Date |
|---|---|---|---|---|---|
| 1 | Commit que désigne `2.0.0-rc.1` : la recette rc.1 a tourné sur `3d7c299`, les correctifs ARGUS sont venus après, sous `[Non publié]` (A-11) | J14 | Oui | Tranché : la rc.1, ni taguée ni publiée, prend tout le contenu de `[Non publié]` (CHANGELOG fusionné, `[Non publié]` vide) et se tague sur le commit de fin des corrections ARGUS, après `ORVEX_RELEASE_TAG=v2.0.0-rc.1 lua tests/test_release.lua` vert sur ce commit. Ne jamais taguer `3d7c299` ni `ed85a74`. La recette FXServer est à rejouer sur ce commit (`tests/fivem/CHECKLIST.md`, section 13). Exécuté le 2026-12-01 : tag annoté `v2.0.0-rc.1` sur `9d697e5`, préversion GitHub publiée le même jour. La recette passée sur `9e25d03` (même code d'exécution que `9d697e5`) n'a pas suivi la section 13 à la lettre (`tests/fivem/RESULTS-2.0.0-rc.1.md`, 7.7) | 2026-11-22, tag 2026-12-01 |
| 2 | Docs publiées pendant la bêta : la 2.0 sous l'étiquette « 1.3.0 » (A-06) | J14 | Oui | Tranché : docs versionnées. La doc courante est « 2.0 (préversion) », la 1.3.0 est figée sous `/docs/1.3.0/` (FR et EN), un bandeau y renvoie, et `docs-check` refuse oxmysql et mysql-async hors du guide de migration et de la 1.3.0. Revue G5 : la 1.3.0 garde le bandeau « non maintenue » (elle ne reçoit plus de correctifs de sécurité) et sort des moteurs de recherche (`noindex`) ; politique complète, y compris après la 2.0.0, dans l'[ADR 0012](adr/0012-versions-de-la-doc.md) | 2026-11-22 |
| 3 | `ORM.getAdapter()` ou `ORM.dialectInfo()` en lecture seule | J11 | Oui (API publique) | Tranché : `ORM.getAdapter()` reste, pas de `dialectInfo` ([ADR 0011](adr/0011-api-getadapter.md)) | 2026-11-22 |
| 4 | Critère « lag de l'event loop p99 < 5 ms, max < 50 ms » : mesuré à 59 à 62 ms, il mesure le tick du serveur et les threads Lua (§3.7, J4, J9, section 12.3 de la checklist) | J4 | Oui | Tranché : le mainteneur a demandé la publication de la 2.0.0 sans attendre ce point ; critère non redéfini, lag non mesuré à nouveau. Historique : ouvert : redéfinir le critère (lag ajouté par rapport au repos ?) ou mesurer hors tick | 2027-01-01 |
| 5 | Banc comparé à oxmysql avec 20 ms de latence simulée (`tc netem`) | J4, J9 | Non | Ouvert : à rejouer pendant la bêta | — |
| 6 | Soak de 24 h (50 requêtes/s, lecture, écriture, sessions) | J14 | Oui | Tranché : le mainteneur a demandé la publication de la 2.0.0 sans attendre ce point ; le soak de 24 h n'a pas été fait ; il reste à faire après la 2.0.0. Historique : ouvert : prévu pendant la bêta. Un soak de 30 min sur MySQL 8.4 est passé sans erreur (`tests/fivem/RESULTS-2.0.0-rc.1.md`, 7.5) ; il ne remplace pas celui de 24 h | 2027-01-01 |
| 7 | Checklist §6.5 sous Windows (txAdmin, CA système, fuseau) et avec MariaDB de XAMPP | J14 | Oui | Tranché : le mainteneur a demandé la publication de la 2.0.0 sans attendre ce point ; les essais sous Windows, avec txAdmin et avec MariaDB de XAMPP n'ont pas été faits ; ils restent à faire après la 2.0.0. Historique : ouvert : prévu pendant la bêta | 2027-01-01 |
| 8 | TLS distant avec un vrai nom DNS porté par le certificat (la recette rc.1 n'a pu passer que par une IP) | J14 | Oui | Tranché : le mainteneur a demandé la publication de la 2.0.0 sans attendre ce point ; le cas par nom DNS n'a pas été joué sous FXServer ; il reste à faire après la 2.0.0. Historique : ouvert : à couvrir avec le point 7. Au niveau du pilote seulement, `bun run test:hostname` vérifie verify-full par nom DNS, en local et dans la CI (`driver.yml`, étape « Remote host name ») ; sous FXServer, seul le cas par IP est couvert | 2027-01-01 |
| 9 | Durée de la bêta et nombre de testeurs (au moins un serveur par base) | J14 | Oui | Tranché : le mainteneur a demandé la publication de la 2.0.0 sans attendre ce point ; aucune bêta n'a été menée avec des testeurs. Historique : ouvert | 2027-01-01 |
| 10 | CI jamais exécutée sur GitHub et dépôt 2.0 sans copie distante (A-10) | J14 | Oui | Tranché : le dépôt est poussé et le tag `v2.0.0` n'est posé qu'après des runs verts de Test, Driver et Deploy Docs sur le commit de la release. Historique : ouvert : décision du mainteneur (push, runs verts de Test, Driver, Docs check et driver-nightly avant tout tag). État au 2026-12-08 : le dépôt est poussé sur `FXStack-Labs/orvexOrm` ; sur `9d697e5`, Test, Driver (jambe Windows du smoke comprise) et Driver nightly (lancé à la main) sont verts le 2026-12-01 avant le tag, puis Release au push du tag. Docs check ne tourne pas sur un push de `main` ; Deploy Docs, qui construit la doc, est vert sur ce commit. Reste au mainteneur à clore le point | 2027-01-01 |
| 11 | Performance Lua à ×2 à ×3 de la 1.3.0 sur les opérations unitaires (environ 0,01 ms par requête), prise comme référence 2.0 | J12 | Non | Ouvert : accord du mainteneur attendu. Mesure du 2026-12-19 (`sh scripts/lua-tests.sh tests/benchmark_profiler_off.lua`, Lua 5.4 de l'image Docker, temps CPU, meilleur de 20 passes alternées, machine chargée) : coût des scopes du profiler (`utils/profiler.lua`) quand il n'enregistre pas. Un appel enveloppé coûte de 0,10 à 0,35 µs de plus qu'un appel direct (appel en plus et lecture d'`os.time()`, elle-même à 0,03-0,1 µs). Sur `_buildSQL` (7 à 22 µs) et `Cache.makeKey` (5 à 17 µs), l'écart reste dans le bruit (entre -3 et +2 µs d'une passe à l'autre). Un `Model.find` fait 5 appels enveloppés quand il manque le cache (une ligne) et 3 quand il le trouve, soit de 0,3 à 1,7 µs par requête (0,3 à 0,5 µs sur les passes les moins chargées), de 3 à 17 % des quelque 0,01 ms par requête. En absolu, 1 000 requêtes par seconde coûtent de 0,3 à 1,7 ms de CPU par seconde. Pas de convar pour couper les scopes tant que le mainteneur n'en décide pas autrement | — |
| 12 | Listes « Écarts à valider par le mainteneur » de J5 à J13 (critères J5 révisés, `execute`/`scalar`, `NULLS FIRST/LAST`, reprise des réservations de migration, sessions, Studio, seuil de couverture à 60 %…) : comportements livrés, testés et décrits au CHANGELOG | J5–J13 | Non | Ouvert : relecture par le mainteneur ; un écart refusé devient une correction de la bêta | — |
| 13 | Non faits : PREPARE + EXECUTE de MariaDB, option `require_auth` de libpq, option UTC pour les modèles (`Serializer.decode`) | J12, J13 | Non | Reportés après 2.0.0 | 2026-11-22 |
| 14 | Section Stack du `CLAUDE.md` local réécrite en J13 sans accord noté | J13 | Non | Tranché : le mainteneur a demandé sa mise à jour (revue ARGUS A-22) ; le fichier reste local, ignoré par git, et ses faits sont repris dans `CONTRIBUTING.md` | 2026-11-22 |
| 15 | `POST_CFX.md` (ignoré par git) cite encore oxmysql et mysql-async | J13 | Non | Ouvert : à réécrire ou retirer avec la release. État au 2026-12-08 : réécrit pour la 2.0 le 2026-12-03 ; il ne cite plus oxmysql et mysql-async que pour dire que la 2.0 s'en passe et que la 1.3.0 en dépend. Reste au mainteneur à clore le point | — |
| 16 | Essai tracé du retour 2.0 → 1.3.0 sur MySQL 8.4 (garde-fou d'A-21 ; la procédure est dans le guide de migration, section 12) | J14 | Non | Tranché : essai fait sur MySQL 8.4 avec oxmysql 2.14.3 (`tests/fivem/RESULTS-2.0.0-rc.1.md`, 4.6, ressource `tests/fivem/rollback-1.3.0/`) : historique repris, données relues, `rollback` et `migrate` corrects, `batch <= 0` bien bloquant ; guide corrigé (dates relues en millisecondes). MariaDB et mysql-async non essayés | 2026-11-22 |
| 17 | Dates relues fausses par les modèles entre le 31 octobre 1966 et le 3 mars 1973 : `Serializer.decode` lit une valeur de moins de 1e11 en valeur absolue comme des secondes, alors que le pilote intégré renvoie des millisecondes (audit du 2026-12-08, lua-utils-1) | Après rc.1 | À trancher | Ouvert : le seuil est devenu symétrique (`utils/serializer.lua`, `math.abs`), ce qui corrige les dates d'avant 1966 ; la fenêtre reste, documentée dans la référence (`api/orm`, types de champs). Options : connaître l'unité en interne quand l'adaptateur est le pilote intégré, sans option publique, ou garder la limite documentée | — |
| 18 | Un `?` non encodé dans le mot de passe d'une URL de connexion le tronque, et le fragment entre `@` et `?` peut devenir l'hôte (audit du 2026-12-08, pilote-config-tls-1) | Après rc.1 | À trancher | Ouvert : documenté (`%3F`, guide Connexion et en-tête de `driver/src/config/url-format.ts`). Refuser ce cas dans le code rejetterait des URL acceptées aujourd'hui (`?sslrootcert=certs/a@b.pem`) : garde plus étroite ou statu quo à choisir. État au 2026-12-18 : garde étroite livrée sans refus, la piste `%3F` termine un refus `CONFIG_INVALID` quand un `@` suit le premier `?`, et une option inconnue qui contient un `@` déclenche un avertissement (page Dépannage). Reste au mainteneur à clore le point | — |
| 19 | `sslrootcert=system` vérifie avec la liste d'autorités embarquée dans Node (plus `NODE_EXTRA_CA_CERTS`), pas avec le magasin du système : une autorité d'entreprise installée seulement dans l'OS est refusée (audit du 2026-12-08, pilote-config-tls-2) | Après rc.1 | À trancher | Ouvert : doc et commentaires corrigés. Passer au magasin du système (`tls.getCACertificates('system')`) changerait la confiance TLS : à trancher avec le point 7 | — |
| 20 | Préversion de même majeure (`2.0.1-dev`, `2.1.0-rc.1`) : l'ADR 0012 ne demande pas de copie figée de la doc, mais `tests/test_release.lua` l'exige pour toute préversion et l'accueil (`docs/src/pages/index.tsx`) lie sa page `introduction`, avec le bandeau de préversion (audit du 2026-12-08, docs-site-2) | Après rc.1 | À trancher | Ouvert : note datée dans l'ADR 0012. Aligner l'ADR, `CONTRIBUTING.md` et `stableVersionsToKeep` sur `test_release.lua`, ou ne lier la doc stable que si elle figure dans `versions.json` puis assouplir `test_release.lua`. À décider avant la prochaine préversion | — |
| 21 | Recette FXServer de la section 13 non rejouée pour `2.0.0-rc.2` : seules les vérifications automatiques ont tourné (suites Lua, luacheck, tests du pilote, `test_release.lua` avec le tag) | rc.2 | Non | Tranché : rc.2 publiée le 2026-12-18 sans recette, à la demande du mainteneur ; la recette reste à faire avant la 2.0.0. Faite le 2026-12-29 sur le commit de la 2.0.0, sur six bases (`tests/fivem/RESULTS-2.0.0.md`) | 2026-12-18 |

---

## 1. En bref

### Objectif

OrvexORM 2.0 se connecte lui-même à la base, sans oxmysql ni mysql-async. Un petit pilote écrit en TypeScript, livré déjà construit dans le dépôt, parle directement les protocoles MySQL, MariaDB et PostgreSQL. Côté Lua, une couche « Dialect » produit le bon SQL pour chaque base. Le reste de l'ORM (modèles, builder, relations, migrations, Studio) fonctionne de la même façon sur les trois bases.

### Ce qui change pour les utilisateurs

- **Installation** : `ensure orvexorm` suffit. Plus besoin d'oxmysql pour OrvexORM (les autres ressources peuvent le garder). Il faut FXServer ≥ 12913 et Node 22. Les serveurs plus anciens restent sur la 1.x.
- **Réglage** : une convar `orvex_connection_string` (repli sur `mysql_connection_string`). Le début de l'URL choisit la base : `mysql://`, `mariadb://`, `postgres://`.
- **Sécurité** : une base sur une autre machine doit accepter TLS, sinon la connexion est refusée avec un message clair. Le certificat est vérifié par défaut ; un réglage permet d'accepter un certificat auto-signé.
- **Nouveautés** : PostgreSQL, transactions interactives (lire, décider, écrire sur une même connexion), erreurs typées avec un code stable, durée de chaque requête, upsert avec cible de conflit.
- **Ce qui ne change pas** : dates en millisecondes, `TINYINT(1)` relu en booléen, `ORM.transaction` et son retour `(success, partiallyCommitted, cause)`, `@orvexorm/lib/import.lua`.
- **Ce qui casse** (détail au §8) : `update`/`delete` comptent les lignes trouvées, les erreurs sont levées au lieu de renvoyer `nil`, les paramètres nommés `@name` et les requêtes multiples sont refusés, BLOB relu en chaîne, toutes les ruptures déjà notées dans `## [Non publié]` du CHANGELOG.

### Effort

**95 à 135 jours de travail**, pour une personne. À plein temps, environ 5 à 7 mois ; à mi-temps, 9 à 13 mois. S'y ajoutent 2 à 3 semaines calendaires de bêta. Le plan « livraison » annonçait 60 à 88 jours : la CI multi-serveurs avec TLS, les deux décodeurs MySQL, le DDL et la réécriture des assertions de tests y étaient sous-estimés.

---

## 2. Architecture

### 2.1 Schéma

```
 Ressource consommatrice (état Lua propre, chargé par lib/import.lua)
 ┌──────────────────────────────────────────────────────────────────┐
 │ Model / Builder / Relations / Migration / Transaction / Studio  │
 │        │  SQL canonique en « ? », identifiants via le dialecte  │
 │        ▼                                                         │
 │ Dialect (database/dialects/mysql.lua | postgres.lua)             │
 │   quoteId, limitOffset, upsert, likeClause, DDL, introspection   │
 │        ▼                                                         │
 │ Adapter:run(sql, params)  ── Logger.query, durée, cache          │
 │        ▼                                                         │
 │ database/driver.lua (OrvexDriver)                                │
 │   ensureBindableParams (entiers > 2^53 → chaîne), n explicite,   │
 │   chien de garde Lua (watchAwait), enveloppe → erreur typée      │
 └────────┬─────────────────────────────────────────────────────────┘
          │ exports.orvexorm:query(sql, params, n, opts)   [msgpack]
          ▼
 Ressource orvexorm, runtime Node 22 (dist/orvex-driver.js, CJS)
 ┌──────────────────────────────────────────────────────────────────┐
 │ fivem/bridge : ScheduleResourceTick + setImmediate, owner =      │
 │   GetInvokingResource() lu à l'entrée, promesse jamais rejetée   │
 │ driver : query / batch / begin / sessionQuery / commit /         │
 │   rollback / info / stats / ping                                 │
 │ protocol/placeholders : « ? » → « $n » (PostgreSQL uniquement)   │
 │ pool (file bornée, maxWaiting, quotas) + sessions (épinglées)    │
 │   ├── mysql/ (MySQL 8+, MariaDB 10.4+)                           │
 │   └── postgres/ (PostgreSQL 14+)                                 │
 │ transport : net / tls (politique TLS, contrôle remoteAddress)    │
 └────────┬─────────────────────────────────────────────────────────┘
          ▼
   MySQL / MariaDB / PostgreSQL
```

### 2.2 Partage des rôles (arbitrages)

| Question | Choix | Raison |
|---|---|---|
| Où réécrire `?` → `$n` ? | **Dans le pilote, et seulement là** [PROPOSÉ, ADR 0009] | Couvre le SQL du cœur, `ORM.raw`, Studio et les appels directs d'autres ressources. Un seul cache dans `orvexorm` au lieu d'un par ressource. Le lexer Lua reste, mais sert seulement à `writtenTables` et `sqlVerb`. |
| Qui choisit le dialecte ? | Le Lua lit le schéma de l'URL dans la convar (synchrone), puis **vérifie** `info().dialect` du pilote à `ORM.ready()` | Le SQL se génère sans attendre la base, et une divergence (convar changée sans redémarrage) donne une erreur claire. |
| MySQL ou MariaDB ? | Même dialecte DML ; la variante (`flavor`) vient du handshake et ne sert qu'au DDL | Un `mysql://` qui pointe sur MariaDB (XAMPP) fonctionne sans réglage. |
| `affectedRows` | **Lignes trouvées** sur les 3 bases (`CLIENT_FOUND_ROWS`), `changedRows` exposé à part [PROPOSÉ] | Même comportement partout. `claimRecord` de la migration reste juste (il teste `> 0`) [VÉRIFIÉ]. La sonde du Studio disparaît. |
| Booléens | `TINYINT(1)` et `BIT(1)` → booléen (comme oxmysql) [VÉRIFIÉ] | En Lua `0` est vrai : renvoyer un nombre casserait `if row.flag` en silence. |
| Erreurs | Enveloppe `{ok, value \| error}`, jamais de rejet ; côté Lua, erreur table avec `__tostring` (ADR 0010) | Le sort d'une promesse rejetée à travers le pont n'est pas garanti ; le code d'erreur doit survivre. |
| PostgreSQL : requêtes nommées ? | **Non en 2.0** : instruction sans nom envoyée d'un bloc (Parse/Bind/Describe/Execute/Sync) | Un seul aller-retour, et pas d'erreur `0A000 cached plan must not change result type` après une migration. |
| MySQL : protocole | Requêtes préparées côté serveur pour toute requête avec paramètres (LRU ≤ 64 par connexion) ; texte (`COM_QUERY`) seulement sans paramètre | Jamais d'interpolation (règle CLAUDE.md). Décodage avec les métadonnées renvoyées par `EXECUTE`. Sur erreur 1615, nouvelle préparation, une fois, hors session. |

### 2.3 Arborescence

```
driver/                          # TypeScript, outillé avec Bun uniquement
  package.json                   # packageManager bun@1.4.4 ; devDeps : typescript, @types/node@22, @biomejs/biome
  tsconfig.json, biome.json      # strict ; pas de top-level await (sortie CJS)
  build.ts                       # Bun.build → ../dist/orvex-driver.js (CJS, non minifié, bannière garde Node 22 + version)
  src/
    index.ts                     # enregistre les exports de façon SYNCHRONE au chargement
    fivem/  natives.d.ts bridge.ts params.ts (paramAt : tableau ou map indexée à 1) log.ts convars.ts
    config/ connection-string.ts tls-policy.ts options.ts
    transport/ socket.ts packet-reader.ts packet-writer.ts framing.ts
    protocol/ types.ts errors.ts placeholders.ts lru.ts
    mysql/  constants.ts handshake.ts auth/{native-password,caching-sha2,rsa,index}.ts
            connection.ts binary-protocol.ts text-protocol.ts decode.ts ok-packet.ts
    postgres/ constants.ts startup.ts auth/{scram-sha-256,md5}.ts connection.ts decode.ts command-tag.ts
    pool/   pool.ts health.ts breaker.ts
    session/ sessions.ts
    driver.ts observe.ts
  tests/ unit/ fixtures/ conformance/ integration/ support/fivem-shim.ts docker/
dist/orvex-driver.js             # commité (ADR 0005), linguist-generated

database/driver.lua              # OrvexDriver : pont Lua → exports, remplace database/mysql.lua
database/result.lua              # forme de résultat normalisée (fromLegacy, transitoire, retiré en J9)
database/dialect.lua             # registre, choix par URL, Dialect.validate
database/dialects/mysql.lua      # MySQL 8+ et MariaDB 10.4+
database/dialects/postgres.lua   # PostgreSQL 14+
database/adapter.lua             # porte adapter.dialect, Adapter:run
utils/sql_lexer.lua              # lexer paramétré par dialecte (writtenTables, sqlVerb, quoteColumnList)
```

Ordre dans `fxmanifest.lua` : `dist/orvex-driver.js` d'abord, puis `utils/helpers.lua`, `utils/sql_lexer.lua`, … `database/result.lua`, `database/dialects/*.lua`, `database/dialect.lua`, `database/driver.lua`, `database/adapter.lua`, puis `core/`. Nouvelles globales dans `.luacheckrc` : `OrvexSqlLexer`, `OrvexResult`, `OrvexDialect`, `OrvexDialectMySQL`, `OrvexDialectPostgres`, `OrvexDriver` ; retrait de `MySQL` et `OrvexMySQLDriver`.

### 2.4 Contrat du pont (exports de `orvexorm`)

| Export | Arguments | Valeur si `ok` |
|---|---|---|
| `query` | `sql, params, n, opts?` (`columns`, `insertIdColumn`, `timeoutMs`) | `QueryResult` |
| `batch` | `queries[{sql, params, n, insertIdColumn?}], opts?` | `{ results }`, atomique ; `error.index` en cas d'échec |
| `begin` | `opts?` (`isolation`, `readOnly`, `timeoutMs`) | `{ sessionId }` (`crypto.randomUUID()`) |
| `sessionQuery` | `sessionId, sql, params, n, opts?` | `QueryResult` |
| `commit` | `sessionId` | `{}` |
| `rollback` | `sessionId` | `{ alreadyClosed }` (idempotent) |
| `info` | — | `{ version, dialect, flavor, serverVersion, ready, tls }` (sans hôte ni identifiants) |
| `stats` | — | pool, sessions (par ressource), compteurs, erreurs par code (sans SQL ni params) |
| `ping` | — | `{ latencyMs }` |

```ts
type QueryResult = {
  rows: Row[];                 // NULL = clé absente côté Lua
  columns?: string[];          // si opts.columns (Studio)
  affectedRows: number;        // lignes trouvées, 3 bases
  changedRows: number | null;  // MySQL/MariaDB ; null sur PG
  insertId: number | string | null; // MySQL si > 0 ; PG via rows[0][insertIdColumn]
  warnings: number;
  durationMs: number; waitMs: number;
};
type Envelope<T> = { ok: true; value: T } | { ok: false; error: WireError };
type WireError = { code: ErrorCode; message: string; dbMessage?: string; retryable: boolean;
                   sqlState?: string; dbCode?: number; constraint?: string; index?: number };
```

- `message` ne contient jamais de valeur (« duplicate value on constraint users_email_key ») ; le texte brut du serveur va dans `dbMessage`, jamais journalisé hors mode debug et jamais renvoyé au navigateur par le Studio (état au 2026-12-08 : jamais journalisé, mode debug compris, `utils/logger.lua` retire la clé ; voir `CONTEXT.md`). Le champ `D` (detail) de PG n'est pas transmis.
- `owner = GetInvokingResource() || GetCurrentResourceName()`, lu de façon synchrone à l'entrée de l'export, jamais après un `await`.
- Paramètres : `readParams(raw, n)` est la seule entrée ; il vérifie toute la table contre `n` (au plus 65535, la limite de placeholders de MySQL) puis lit chaque valeur avec `paramAt(raw, i)`, interne au module. Il accepte un tableau ou une map indexée à partir de 1 ; clé hors de `1..n`, `n` invalide ou table imbriquée → `PARAMS_INVALID`. À revoir avec le tableau de S1 (NaN, Infinity, entiers ≥ 2^53). `BindValue = string | number | bigint | boolean | null | Buffer`.
- La partie synchrone de chaque export est dans un `try` : aucun `throw` ne traverse le pont.

Codes d'erreur stables : `CONFIG_MISSING`, `CONFIG_INVALID`, `CONNECT_FAILED`, `CONNECT_TIMEOUT`, `TLS_REQUIRED`, `TLS_UNAVAILABLE`, `TLS_CERT_INVALID`, `AUTH_FAILED`, `AUTH_UNSUPPORTED`, `RUNTIME_UNSUPPORTED`, `POOL_TIMEOUT`, `POOL_BUSY`, `POOL_CLOSED`, `CONNECTION_LOST`, `QUERY_TIMEOUT`, `RESULT_TOO_LARGE`, `PROTOCOL_ERROR`, `PARAMS_INVALID`, `STATEMENT_UNSUPPORTED`, `SESSION_NOT_FOUND`, `SESSION_EXPIRED`, `SESSION_BUSY`, `SESSION_FOREIGN`, `TX_ABORTED`, `COMMIT_UNKNOWN`, et les codes SQL `UNIQUE_VIOLATION`, `FOREIGN_KEY_VIOLATION`, `NOT_NULL_VIOLATION`, `CHECK_VIOLATION`, `DATA_TOO_LONG`, `OUT_OF_RANGE`, `INVALID_VALUE`, `DEADLOCK`, `SERIALIZATION_FAILURE`, `LOCK_TIMEOUT`, `SYNTAX_ERROR`, `UNDEFINED_TABLE`, `UNDEFINED_COLUMN`, `DUPLICATE_OBJECT`, `PERMISSION_DENIED`, `DB_ERROR` (erreur de base sans correspondance plus précise ; table de correspondance errno/SQLSTATE reprise du plan « pilote d'abord » §7.4 ; errnos MariaDB 4025 et MySQL 3572 vérifiés en J3 [VÉRIFIÉ] : CHECK = 3819 sur MySQL et 4025 (SQLSTATE 23000) sur MariaDB ; `NOWAIT` = 3572 sur MySQL et 1205 sur MariaDB), et `INTERNAL_ERROR` : erreur inattendue dans le pilote lui-même (un bug, pas une erreur de base), avec un message générique qui ne reprend jamais le texte de l'exception. Côté Lua seulement : `DRIVER_UNRESPONSIVE`, `DRIVER_NOT_LOADED`, `THREAD_REQUIRED`.

### 2.5 Côté Lua : `database/driver.lua`

- Garde le contrat `OrvexDriver` (`execute`, `scalar`, `transaction`) pour que `Adapter` change peu, et ajoute `run` (résultat complet) et les fonctions de session.
- `transaction(queries)` passe par `batch` : toujours atomique, donc `partiallyCommitted = false` ; `cause = "query N failed: CODE: message"`.
- Chaque appel passe par `runYielding` (message `THREAD_REQUIRED` conservé ; le commentaire est corrigé : un export JS cède **toujours** la main). État au 2026-12-08 : c'est inexact ; un export dont la réponse est déjà là (`info`, `stats`) ne cède pas, et `runYielding` le laisse passer hors thread. `query` et `batch` cèdent bien.
- **Chien de garde conservé** : on reprend `pendingAwaits` / `watchAwait` de `database/mysql.lua:154-216` [VÉRIFIÉ]. Échéance : `queryTimeout + acquireTimeout + 5 s` (ou `transactionTimeout + 5 s` en session) → `DRIVER_UNRESPONSIVE`.
- « No such export » intercepté → `DRIVER_NOT_LOADED` avec la marche à suivre (Node 22, artefact ≥ 12913, console).
- `exports.orvexorm` relu à chaque appel, jamais mis en cache dans une locale (FiveM l'invalide au redémarrage).
- `ensureBindableParams` convertit en chaîne tout entier Lua hors de ±2^53 (identifiants Discord, Steam64).
- Erreur levée : table `{ code, message, dbMessage?, sqlState?, constraint?, retryable }` avec `__tostring` → `"[OrvexORM] CODE: message"`. `OrvexDriver.isQueryTimeout(err)` et `OrvexDriver.errorCode(err)` restent disponibles ; le texte de timeout reste `"query timed out after N ms: <80 caractères>"` (`core/migration.lua:176,204` en dépend [VÉRIFIÉ]).
- `COMMIT_UNKNOWN` est levé, pas renvoyé en `false` ; `Transaction:commit` invalide le cache avant de relever.
- Nouveau : `ORM.ready(timeoutMs)` (attend `info().ready`, vérifie le dialecte, met en cache `serverInfo` pour les migrations) et `ORM.dialect()`.

### 2.6 Couche Dialect (côté Lua)

Un dialecte est une table de fonctions pures. API reprise du plan « Dialect d'abord » §4, avec ces corrections :

- `quoteId`, `quoteColumnList` ; `quoteLiteral` PG en `E'…'` (échappe `\` et `'`, indépendant de `standard_conforming_strings`).
- `limitOffset`, `orderNulls` (PG : `NULLS FIRST` en ASC, `NULLS LAST` en DESC pour reproduire MySQL).
- `returningClause(pk)`, `readInsertId(result, pk)` ; `insertId = 0` traité comme `nil` sur les deux moteurs [PROPOSÉ].
- `upsert(t, keys, valuesSql, updateKeys, conflictKeys)` (ADR 0008).
- `likeClause` (PG : `ILIKE … ESCAPE '!'`), `stringEquals` (PG : `LOWER(col) = LOWER(?)` sur les colonnes déclarées `string` avec une valeur chaîne ; ADR 0007).
- `normalizeBoolParam` : `0/1` → booléen avant le bind (PG refuse `boolean = integer`).
- `castParam(type)` : PG émet `CAST(? AS <type>)` quand le type déclaré est connu et que le serveur ne peut pas l'inférer (`? IS NULL`, `SELECT ?`, `COALESCE(?, …)`), pour éviter `42P18`.
- `ddl` : rend des **descriptions de colonnes** (`OrvexColumnSpec`) en SQL ; `createTable` renvoie `string[]` (index séparés sur PG). Correspondances du plan « Dialect » §4.8 : `IDENTITY BY DEFAULT`, `BOOLEAN`, `JSONB`, `ENUM` → `VARCHAR + CHECK`, noms d'index `<table>_<cols>_idx` sur PG, colonne `string` `unique` → `CREATE UNIQUE INDEX … (LOWER(col))` sur PG.
- MariaDB < 10.5.2 : pas d'instruction différée. La migration (déjà dans un thread) lit `information_schema.COLUMNS`, puis passe la définition au dialecte, qui produit `CHANGE COLUMN`.
- `introspect` : forme normalisée `OrvexColumnInfo` (`name`, `rawType`, `type`, `nullable`, `default`, `primary`, `autoIncrement`, `enumValues`) par `information_schema` avec nom de table **lié** (fin de ``DESCRIBE `t` `` construit par concaténation).
- `tracking` : table de suivi des migrations par dialecte.
- `capabilities` : `returning`, `updateDeleteLimit`, `transactionalDDL`, `statementErrorAbortsTransaction`, `upsertConflictTarget`.

`Query.writtenTables` et `utils/cache.lua` : motif d'identifiant élargi à `` [%w_$`"%.]+ ``, `bareTableName` retire `` ` `` et `"`. Test d'invalidation par dialecte obligatoire (sinon le cache sert des données périmées en silence sur PG).

Paramètres nommés `@name` : refusés avec une erreur qui renvoie au guide [PROPOSÉ].

---

## 3. Pilote : choix techniques

### 3.1 Connexion et TLS (ADR 0003, 0004)

- Formats : URL (`mysql`, `mariadb`, `postgres`, `postgresql`, identifiants en encodage pourcent, IPv6 entre crochets, socket via `?socketPath=` ou `host=/…`) et forme clé=valeur d'oxmysql avec ses alias. Options inconnues (`multipleStatements`, `charset`, `namedPlaceholders`) ignorées avec un avertissement.
- Messages d'erreur de configuration : position et clé, jamais la valeur. Mot de passe gardé dans une closure, jamais attaché à une erreur ni à un objet journalisable.
- `Logger.sanitize` (`utils/logger.lua:18` ne masque que `mysql://` [VÉRIFIÉ]) étendu à tout `scheme://user:pass@`, `pwd=`, `pass=` ; la chaîne brute ne passe jamais par un journal.
- Local = `localhost`, `127.0.0.1`, `::1` ou socket, après normalisation (minuscules, littéraux IP canoniques via `net.isIP` ; le point final est gardé). `localhost.`, `0.0.0.0`, `127.1`, `::ffff:127.0.0.1` sont distants. Pour `localhost`, `lookup` personnalisé limité à la boucle locale ; après `connect`, `socket.remoteAddress` doit être une adresse de boucle locale **avant tout envoi d'identifiants**, sinon `TLS_REQUIRED`.
- Table `sslmode` (noms PG et alias MySQL) reprise du plan « pilote d'abord » §3.3 : distant + absent → `verify-full` ; `require` → chiffré sans vérification (auto-signé) ; `disable/allow/prefer` en distant → `TLS_REQUIRED`. `sslrootcert` relatif à la ressource, `..` refusé. On recommande `sslrootcert` + `verify-ca` plutôt que `require` pour l'auto-signé. `minVersion: 'TLSv1.2'` ; pas de `servername` quand l'hôte est une IP.
- Après la réponse au SSLRequest (PG `S`, MySQL après l'envoi), tout octet déjà présent dans le tampon en clair → `PROTOCOL_ERROR` et destruction.
- Avertissement journalisé (une fois) pour une connexion en `no-verify`.

### 3.2 MySQL et MariaDB

- Capabilities annoncées : `PROTOCOL_41`, `SECURE_CONNECTION`, `PLUGIN_AUTH`, `PLUGIN_AUTH_LENENC_DATA`, `CONNECT_WITH_DB`, `TRANSACTIONS`, `DEPRECATE_EOF` (exigé), `FOUND_ROWS`, `SSL` selon la politique. **Jamais** : `MULTI_STATEMENTS`, `MULTI_RESULTS`, `LOCAL_FILES`, `COMPRESS`, `ZSTD`, `SESSION_TRACK`, `QUERY_ATTRIBUTES`, `OPTIONAL_RESULTSET_METADATA`, extensions MariaDB. Un test vérifie le masque envoyé.
- Une demande `0xFB LOCAL INFILE` du serveur → paquet vide puis `PROTOCOL_ERROR`, sans ouvrir de fichier.
- Collation utf8mb4 (255 sur MySQL 8, 45 sur MariaDB). Isolation `READ COMMITTED` appliquée à l'initialisation de chaque connexion du pool, réglable par `orvex_transaction_isolation_level` (repli `mysql_transaction_isolation_level`, lue par oxmysql [VÉRIFIÉ]).
- Auth 2.0 : `mysql_native_password`, `caching_sha2_password` (fast ; full en clair sur TLS vérifié ou socket ; full RSA OAEP en local TCP seulement), `AuthSwitchRequest`. Reportés : `sha256_password`, `mysql_clear_password`, `client_ed25519`, `parsec` → `AUTH_UNSUPPORTED` avec l'astuce `ALTER USER` adaptée au serveur (MySQL : `IDENTIFIED WITH caching_sha2_password`, car `mysql_native_password` est désactivé par défaut en 8.4 et retiré en 9.0 ; MariaDB : `IDENTIFIED VIA mysql_native_password`). Serveurs plus anciens que MySQL 8.0 ou MariaDB 10.4 refusés juste après le greeting (`CONNECT_FAILED`), avant tout identifiant.
- Paquets ≥ 16 Mo découpés et réassemblés dans les deux sens ; `maxPacketBytes` 64 Mo ; jamais d'allocation d'après une longueur annoncée avant réception.
- Commandes : `COM_QUERY`, `COM_STMT_PREPARE/EXECUTE/CLOSE`, `COM_PING`, `COM_QUIT` ; `COM_RESET_CONNECTION` seulement après une session avortée, puis vidage du cache de requêtes préparées (écart J10 n° 1 en attente de validation : l'implémentation envoie `ROLLBACK` et rend ou détruit la connexion, voir J10).
- Binds : entier sûr → `LONGLONG`, `bigint` → `LONGLONG` exact, non entier → `DOUBLE`, booléen → `TINY`, chaîne → `VAR_STRING`, Buffer → `BLOB`, `NaN`/`Infinity` → `PARAMS_INVALID`. Avec paramètres et non préparable → `STATEMENT_UNSUPPORTED` (jamais d'échappement côté client).
- Option d'optimisation en J12 si le banc l'exige : envoi enchaîné PREPARE + EXECUTE (id `0xFFFFFFFF`) sur MariaDB [HYP].

### 3.3 PostgreSQL

- StartupMessage : `user`, `database`, `client_encoding=UTF8`, `DateStyle=ISO`, `TimeZone`, `application_name=orvexorm`, `extra_float_digits=3`, `standard_conforming_strings=on`, et via `options=-c` : `statement_timeout`, `idle_in_transaction_session_timeout`, `lock_timeout`. Si un `ParameterStatus` contredit `standard_conforming_strings`, l'encodage ou `DateStyle` (qui doit commencer par `ISO`), ou change `TimeZone` après l'ouverture, la connexion est refusée ou fermée (revue J5 : une fonction peut changer ces réglages dans son corps, hors de portée du garde d'instructions). Seuls les paramètres lus par le pilote sont gardés, valeurs coupées à 256 caractères.
- Auth : SCRAM-SHA-256 avec `crypto.pbkdf2` **asynchrone**, itérations bornées (4 096 à 1 000 000), nonce serveur préfixé par le nonce client, signature comparée par `timingSafeEqual`, `SaltedPassword` mis en cache, une seule dérivation à la fois par pilote (un serveur hostile ne peut pas occuper tout le pool de threads libuv) ; md5 et `trust` acceptés (en `sslmode=require`, un serveur intercalé peut donc rétrograder l'authentification : l'avertissement de `require` le dit ; une option du type `require_auth` de libpq reste possible en J12) ; cleartext refusé sauf `allowCleartextPassword=true` sur TLS vérifié (`verify-ca` ou `verify-full`, contrôlé au chargement). Pas de `-PLUS`, GSS, SSPI.
- Requêtes : instruction sans nom, paramètres en texte (OID 0) sauf `bytea` en binaire, résultats en texte ; jusqu'à 65 535 paramètres (comptes non signés dans Parse et Bind), `PARAMS_INVALID` au-delà. Une erreur levée au milieu d'une réponse (valeur indécodable, message inattendu) ferme la connexion : le reste de la réponse ne doit jamais être lu par la commande suivante. Un `NUL` dans le SQL est refusé (`PARAMS_INVALID`), comme les caractères de contrôle dans l'utilisateur et la base de la chaîne de connexion. `NoticeResponse`, `ParameterStatus`, `NotificationResponse` absorbés dans tout état. `CopyIn/OutResponse` inattendu → `CopyFail` puis erreur. Pas de protocole simple avec du SQL utilisateur.
- `affectedRows` depuis le CommandTag ; `insertId` via `RETURNING` ajouté par le dialecte et `opts.insertIdColumn`.
- `txStatus` lu à chaque `ReadyForQuery` ; annulation par `CancelRequest` (avec SSLRequest si TLS).
- Constats de J5 [VÉRIFIÉ sur PostgreSQL 14 et 17] : un paramètre de démarrage l'emporte sur un `ALTER ROLE … SET standard_conforming_strings = off` (la connexion reste en `on`) ; le refus ne joue donc que si le serveur annonce autre chose, au démarrage ou après un `set_config` (connexion fermée). `SELECT ?` sans type ne donne pas `42P18` : le paramètre est lu comme du texte (un nombre revient en chaîne) ; `? IS NULL` donne bien `42P18`, et `COALESCE(?, col)` prend le type de la colonne. `statement_timeout` et `lock_timeout` valent `orvex_query_timeout` + 5 s (0 si désactivé), `idle_in_transaction_session_timeout` vaut `orvex_transaction_timeout` + 5 s ; le niveau d'isolation passe par `-c default_transaction_isolation`. En copy-in, le `Sync` envoyé avec la requête est ignoré par le serveur : `CopyFail` est suivi d'un second `Sync`.

### 3.4 Types renvoyés

> **Résultats du spike S1 (2026-11-21, FXServer 38435) : voir `tests/fivem/S1-RESULTS.md`.** Ils s'imposent à ce tableau :
> le binaire ne traverse pas le pont en chaîne brute (octets non UTF-8 corrompus dans le sens Lua → JS, `Buffer` reçu en table indexée à 0 dans le sens JS → Lua).
> Les BLOB et `ORM.binary(s)` passent donc en **base64 marqué** (`{ __orvex_b64 = "…" }`), encodé et décodé en Lua pur par `database/driver.lua` ;
> l'utilisateur garde une chaîne Lua binaire. Ne jamais renvoyer `BigInt`, `Date`, `Map` ni `Buffer` brut ; remplacer les surrogates isolés ;
> l'arrêt du pilote est synchrone (un `onResourceStop` async n'aboutit pas).


| MySQL / MariaDB | PostgreSQL | Valeur Lua |
|---|---|---|
| TINY/SHORT/INT24/LONG/YEAR | int2/int4 | nombre |
| LONGLONG | int8 | nombre si ≤ 2^53, sinon chaîne |
| TINYINT(1), BIT(1) | bool | booléen |
| FLOAT/DOUBLE | float4/float8 | nombre |
| DECIMAL | numeric | chaîne [VÉRIFIÉ J3 : mysql2 renvoie aussi une chaîne par défaut] |
| DATETIME/TIMESTAMP/DATE | timestamp/timestamptz/date | ms (ADR 0007), fuseau `timezone` (défaut `local`) ; sur PG, `±infinity` et les dates au-delà de l'an 275760 (hors de portée d'une `Date` JavaScript) restent la chaîne du serveur |
| TIME | time | chaîne |
| JSON / LONGTEXT | json/jsonb | chaîne (le Lua décode) |
| texte, ENUM, SET | text/varchar/uuid | chaîne |
| BLOB binaire | bytea | chaîne Lua [PROPOSÉ ; oxmysql renvoyait un tableau d'octets] |
| NULL | NULL | absent |

Décodage directement en valeurs transportables (pas de passe `toWire` sur le chemin chaud ; `toWire` sert d'assertion en test et en debug). Écriture binaire depuis Lua : `ORM.binary(s)` envoie un marqueur que le pilote décode en Buffer [PROPOSÉ, dépend du spike S1 qui confirme que les octets non UTF-8 sont abîmés].

### 3.5 Pool, démarrage, arrêt

- Pool : `poolSize` 10 par défaut [PROPOSÉ], création à la demande et une par une, file FIFO bornée (`maxWaiting`, au-delà `POOL_BUSY`), `acquireTimeoutMs`, ping après 30 s d'inactivité, éviction des inactives, `setNoDelay(true)`, `setKeepAlive(true, 30000)`. Pas de renvoi automatique après `CONNECTION_LOST`.
- **Démarrage** : enregistrement des exports synchrone ; une connexion de préchauffage ; tant que la première connexion n'a pas réussi, les requêtes attendent jusqu'à `orvex_boot_wait_ms` (60 s). Ensuite, **disjoncteur** : après N échecs consécutifs, échec immédiat `CONNECT_FAILED` jusqu'à la tentative suivante. Recul avec jitter ; sur `AUTH_FAILED` ou `TLS_*`, recul long (≥ 5 min) pour ne pas déclencher `max_connect_errors`. Un seul journal par changement d'état.
- **Arrêt** (`onResourceStop` de `orvexorm`) : **synchrone**. `clearTimeout`/`clearInterval` de tous les timers, COM_QUIT/Terminate sans attente, `socket.destroy()` partout. Le serveur annule lui-même les transactions des connexions fermées. Arrêt d'une ressource **consommatrice** : ROLLBACK de ses sessions.
- Erreurs : `socket.on('error')` posé avant `connect` sur toutes les sockets (principale, TLS, annexes) ; chaque handler `data` dans un `try` qui détruit la connexion ; jamais de `process.on('uncaughtException')`.
- Natives appelées depuis un callback socket ou un timer : toujours via `setImmediate`.

### 3.6 Timeouts et annulation

- `orvex_query_timeout` (60 000 ms, 0 = désactivé, convar seulement). `opts.timeoutMs` plafonné, `0` interdit via `opts`.
- À l'échéance : `QUERY_TIMEOUT` immédiat ; annulation par `KILL QUERY` sur **une seule** connexion annexe réutilisée (file bornée, au-delà : destruction de la connexion d'origine) ou `CancelRequest` ; état `cancelling` qui interdit le retour au pool et compte la connexion comme occupée ; attente de la fin au plus 5 s, sinon destruction.

### 3.7 Limites mémoire et event loop

- `maxRows` (10 000 par défaut depuis la revue G2 d'ARGUS A-18, 50 000 avant ; `RESULT_TOO_LARGE` au-delà) et `maxResultBytes`, avertissement au-delà de 10 000 lignes. Dès J4.
- Cible : lag de l'event loop p99 < 5 ms et max < 50 ms sous charge, mesuré aussi **pendant la résolution** (encodage msgpack) des gros résultats.

---

## 4. Jalons

Effort en jours de travail concentrés, une personne. Deux pistes : **A** (pilote) et **B** (cœur Lua). B0 à B2 avancent sans pilote ni serveur ; la bascule J9 réunit les deux.

| # | Jalon | Piste | Effort | Dépend de |
|---|---|---|---|---|
| J0 | Outillage, garde-fous de chargement, spike du pont S1 | A | 4–6 j | — |
| J1 | Configuration et politique TLS | A | 3–5 j | J0 |
| J2 | MySQL/MariaDB : transport, handshake, auth (spike S2) | A | 7–10 j | J1 |
| J3 | MySQL/MariaDB : requêtes, types, erreurs, timeouts | A | 9–13 j | J2 |
| J4 | Pool, exports, `database/driver.lua`, démarrage et arrêt | A | 7–10 j | J3 |
| J5 | PostgreSQL complet (spike S3) | A | 9–13 j | J2 (pool de J4 pour la fin) |
| J6 | Filet Lua, lexer, Dialect, Result (B0) | B | 5–8 j | — |
| J7 | Dialectes dans le cœur : requêtes, builder, écritures, upsert, casse (B1) | B | 12–14 j | J6 |
| J8 | DDL, migrations, introspection (B2) | B | 8–11 j | J7 |
| J9 | Bascule : suppression d'oxmysql/mysql-async | A+B | 3–5 j | J4, J7 |
| J10 | Transactions interactives (spike S5) | A+B | 6–8 j | J9 |
| J11 | Studio multi-dialecte et durcissement Studio | B | 3–5 j | J8, J9 |
| J12 | Durcissement, observabilité, CI complète, bancs | A | 6–8 j | J5, J10 |
| J13 | Docs FR/EN, guide de migration, types LuaLS, CHANGELOG | — | 7–10 j | J11 |
| J14 | RC, bêta, release 2.0.0 | — | 3–4 j + 2–3 semaines de bêta | J12, J13 |
| — | Infrastructure CI Docker/TLS (répartie sur J2, J5, J12) | A | 3–5 j | — |
| | **Total** | | **95–135 j** | |

Chemin critique : J0 → J1 → J2 → J3 → J4 → J9 → J10 → J12 → J14. J5 (PostgreSQL) doit être fini avant la fin de J8, sinon les goldens PG ne peuvent pas être rejoués contre un vrai serveur (décision 3 : pas de report de PG).

### J0 : outillage, garde-fous, spike du pont (4–6 j)

- `driver/` avec Bun, tsconfig strict, Biome, `build.ts` → `dist/orvex-driver.js` (CJS, `target node22`, non minifié, version lue dans `fxmanifest.lua:6`). Bannière ES5 : si `process.versions.node < 22`, enregistrement d'exports qui répondent `RUNTIME_UNSUPPORTED`.
- `fxmanifest.lua` : `node_version '22'`, `dependencies { '/server:12913' }` (syntaxe vérifiée dans le manifeste d'oxmysql), `dist/orvex-driver.js` en tête, version `2.0.0-dev`, description sans oxmysql.
- **`lib/import.lua` : `isLibraryScript` n'accepte que les `.lua`** (aujourd'hui tout chemin hors `lib/` est exécuté par `load()`, `.js` compris [VÉRIFIÉ]). Test dans `tests/test_core_import.lua`.
- `release.yml` : copie de `dist/`, motif `(lua|html|json|sql|js)`, `test -f dist/orvex-driver.js`, appel de `driver.yml` en `workflow_call`.
- `driver.yml` : `bun ci`, `tsc --noEmit`, Biome, `bun test tests/unit`, `bun run build && git diff --exit-code dist/`, contrôle que le bundle ne contient ni `require("mysql2")` ni `require("pg")`.
- **Spike S1** (FXServer local, ≥ 12913) : ressource JS `echo/delayed/fail/big` et sonde Lua. Matrice : `{}` vide, table à trous (tableau ou map ?), `math.maxinteger` et 2^53+1 (bigint ou nombre arrondi ?), `-0.0`, `NaN`, `inf`, chaîne non UTF-8 et `\0`, `ORM.NULL`, `Date`, `BigInt`, `Buffer`, `undefined`, 50 000 lignes ; promesse rejetée ; `GetInvokingResource()` depuis une autre ressource et depuis `orvexorm` ; `restart orvexorm` pendant un `Citizen.Await` (les dépendantes s'arrêtent-elles ?) ; handler `onResourceStop` qui `await` ; `console.log` depuis un callback socket ; latence comparée à un export `echo` équivalent dans les mêmes conditions.
- ✅ Critères :
  - `ensure orvexorm` affiche la version ; un consommateur via `import.lua` appelle `exports.orvexorm:ping()` dans un thread et reçoit `{ok=true}` ;
  - CI Lua et pilote vertes, bundle reproductible (deux builds identiques) ;
  - tableau « envoyé / reçu » de S1 rempli, `params.ts` et les conversions écrits à partir des cas observés ;
  - latence du pont au plus égale à un export `echo` équivalent (critère relatif, pas de seuil absolu).

### J1 : configuration et TLS (3–5 j)

- `connection-string.ts`, `tls-policy.ts`, `options.ts`, `convars.ts` ; extension de `Logger.sanitize`.
- ✅ Critères : ≥ 40 cas en table (4 schémas, clé=valeur et alias, IPv6, pourcent, sockets, options inconnues) ; toutes les lignes de la table `sslmode` ; formes ambiguës de l'hôte (`localhost.`, `127.1`, `0.0.0.0`, `::ffff:127.0.0.1`) classées distantes ; test sentinelle : le mot de passe n'apparaît dans aucun message ni journal ; couverture ≥ 90 % sur `config/`.

### J2 : MySQL/MariaDB, connexion et auth (7–10 j)

- Framing, lecteur/écrivain de paquets, mise à niveau TLS, rejet des octets en clair après SSLRequest, `native_password`, `caching_sha2` (fast, full TLS, full RSA local), AuthSwitch, refus des plugins reportés, contrôle `remoteAddress`.
- Faux serveur (`tests/unit/fake-server.ts`) : trame tronquée, séquence fausse, plugin inconnu, serveur muet, coupure TLS, `0xFB LOCAL INFILE`.
- ✅ Critères : connexion sur mysql:8.0, mysql:8.4, mariadb:10.4, mariadb:11.4, en local en clair et en distant TLS (IP du conteneur sur le bridge) ; serveur sans TLS vu comme distant → `TLS_UNAVAILABLE` ; auto-signé en `verify-full` → `TLS_CERT_INVALID`, accepté en `require` et en `verify-ca` + `sslrootcert` ; mauvais mot de passe → `AUTH_FAILED` ; `localhost` résolu ailleurs (via un `lookup` de test) → `TLS_REQUIRED` avant tout envoi ; découpage des fixtures à chaque octet ; masque de capabilities vérifié.

### J3 : MySQL/MariaDB, requêtes (9–13 j)

- Requêtes préparées et LRU ≤ 64, ré-préparation sur 1615, décodage avec les métadonnées d'`EXECUTE`, repli texte sans paramètre, binds, décodeurs binaire et texte, paquet OK (`affectedRows`, `changedRows`, `insertId` 64 bits), mapping d'erreurs, `KILL QUERY`, `maxRows`/`maxResultBytes`.
- ✅ Critères : suite `tests/conformance/` verte sur les 4 serveurs MySQL/MariaDB, avec comparaison **sémantique par type** (pas octet pour octet) : valeurs limites (2^53±1, NULL, emoji 4 octets, dates au changement d'heure, BLOB 0x00–0xFF), `TINYINT(1)` = booléen et `if row.flag` faux pour 0, chaque code d'erreur provoqué ; `SELECT SLEEP(5)` avec délai 500 ms annulé côté serveur (`SHOW PROCESSLIST` vide) et connexion réutilisable ; `SELECT 1; SELECT 2` refusé ; `ALTER TABLE` puis `SELECT *` en cache renvoie les nouvelles colonnes ; `time_zone` serveur `+00:00` avec Node en `Europe/Paris` testé.

### J4 : pool, exports et contrat Lua (7–10 j)

- `pool/` (dont `breaker.ts`), `driver.ts`, `fivem/bridge.ts`, exports `query`, `batch`, `info`, `stats`, `ping` ; démarrage (attente de boot, disjoncteur) et arrêt synchrone.
- `database/driver.lua` (§2.5), chien de garde, `ORM.ready()`, conversion des entiers > 2^53.
- Reprises de la revue J2 : `AUTH_UNSUPPORTED` intermittent de `caching_sha2_password` en `require` (ADR 0003) traité au démarrage et dans le disjoncteur ; `dbMessage` est du texte serveur (nom d'utilisateur, hôte client) : jamais recopié dans `message`, tronqué ou masqué dans les journaux par défaut, gardé derrière la frontière des exports ; délai par commande repris dans le chemin des requêtes (`queryTimeoutMs`), comme pour `ping`.
- Reprises de J3 : le message `QUERY_TIMEOUT` du pilote est `query timed out after N ms`, sans SQL (règle « jamais de valeur dans `message` ») : `database/driver.lua` y ajoute l'extrait de 80 caractères attendu par `core/migration.lua` ; l'avertissement au-delà de 10 000 lignes (§3.7) se fait au niveau du pool, qui a le journal ; le pool fournit toujours un `KillSwitch` (une connexion fermée sans `KILL QUERY` laisse la requête tourner sur le serveur, constaté en J3) ; `query()` sans `timeoutMs` (cas de `orvex_query_timeout=0`) n'a aujourd'hui aucune limite : face à un serveur muet ou une connexion TCP à moitié ouverte, la connexion reste `busy` pour toujours. Le pool doit borner ce cas sans couper les longues requêtes légitimes (keepalive TCP sur le socket et test d'un serveur muet qui attend `CONNECTION_LOST`), un délai fixe par commande étant incompatible avec `0`.
- Nouveau mock `tests/support/driver_mock.lua` (simule `exports.orvexorm` avec enveloppes ; `Mock.log`, `Mock.results[n]`, `Mock.txLog` gardent leur forme ; `Mock.serverInfo` réglable).
- ✅ Critères :
  - sur un vrai FXServer : 10 threads × 1 000 requêtes, `stats().pool` revient au repos, lag p99 < 5 ms, max < 50 ms ;
  - `tests/benchmark.lua` au plus 10 % plus lent qu'oxmysql, en local **et** avec 20 ms de latence simulée (`tc netem`) ;
  - `batch` : erreur à la 3e requête → `error.index = 3`, rien écrit ;
  - 20 `restart orvexorm` d'affilée : `SHOW PROCESSLIST` revient au niveau de départ ;
  - `orvexorm` arrêté pendant un Await : le thread consommateur reçoit `DRIVER_UNRESPONSIVE` au lieu de rester bloqué ;
  - base démarrée 30 s après `orvexorm` : les migrations du consommateur passent grâce à l'attente de boot.

### J5 : PostgreSQL (9–13 j)

- `startup.ts`, SCRAM (vecteurs RFC 7677), md5, protocole étendu sans nom, `placeholders.ts`, décodage par OID, CommandTag, `CancelRequest`, mapping SQLSTATE, paramètres de session de sécurité.
- Lexer `?` → `$n` : ignore `'…'`, `E'…'`, `"…"`, `$tag$…$tag$`, `--` (jusqu'à `\r` ou `\n`), `/* */` imbriqués ; `??` → `?` littéral, partout ; SQL déjà en `$n` sans `?` → inchangé (hormis `??`) ; mélange → `PARAMS_INVALID` ; nombre de `?` ≠ `n` → `PARAMS_INVALID`.
- ✅ Critères : conformance verte sur postgres:14 et :17, local et TLS ; ≥ 30 cas de lexer plus fuzz à graine fixe ; signature SCRAM falsifiée → `AUTH_FAILED` ; `i = 2^31` → `AUTH_FAILED` sans bloquer la loop ; octets injectés après `S` → `PROTOCOL_ERROR` ; `42P18` couvert (`? IS NULL` → `42P18` ; `COALESCE(?, col)` prend le type de la colonne ; `SELECT ?` ne donne pas `42P18` mais lit le paramètre en texte, cas repris par `castParam` en J7) ; `standard_conforming_strings=off` annoncé par le serveur (au démarrage ou par `set_config`) → connexion refusée ou fermée, un `ALTER ROLE … SET standard_conforming_strings = off` étant sans effet face au paramètre de démarrage (constat de §3.3). *Critères révisés après la revue J5 (deux réinterprétations ci-dessus) : à valider par le mainteneur.*

### J6 : filet Lua, lexer, Dialect, Result (5–8 j)

- Installer Lua 5.4 et luacheck 1.2.0 ; `tests/tools/capture_sql.lua` et référence `sql_baseline.txt` (SQL MySQL émis par toutes les suites).
- `utils/sql_lexer.lua` (règles MySQL : `\'`, `#`, `/*! */` compté comme du code) ; `Helpers.sqlVerb`, `quoteColumnList`, `isReadStatement` lui délèguent.
- `database/dialect.lua`, `dialects/mysql.lua` (reproduit l'existant) et `dialects/postgres.lua` (tests écrits d'abord) ; `Dialect.validate`.
- `database/result.lua`, `Adapter:run`, `adapter.dialect` ; `execute`/`scalar` enveloppent `run` via `Result.fromLegacy` (l'AutoDriver actuel continue de servir).
- ✅ Critères : toutes les suites et `luacheck .` vertes ; diff de capture MySQL vide (sauf le cas `\'`, corrigé et testé).
- Écart à valider par le mainteneur : `execute`/`scalar` n'enveloppent pas encore `run`. Le faire changerait les formes de retour de l'AutoDriver que le cœur lit (tableau de lignes, réponse d'écriture brute, valeur de `scalar`). Ce point passe en J9, avec la bascule. `tests/test_driver_adapter.lua` épingle les formes actuelles pour vérifier ce recâblage.
- Reprises de la revue J6 : la cible d'upsert ne passe en `LOWER` que pour une colonne `string` hors clé primaire (`upsert(…, columnTypes, primaryKey)`, `alterTable` avec `ops.primaryKey`) ; les noms d'index et de contrainte générés trop longs (63 octets sur PG, 64 sur MySQL) sont raccourcis avec un hachage, un nom explicite trop long est refusé, `Postgres:quoteId` refuse plus de 63 octets ; les actions de clé étrangère sont validées par le dialecte ; `unsigned` est réservé aux entiers ; `castParam("float")` vaut `DOUBLE PRECISION` ; le renommage différé de MariaDB < 10.5.2 garde jeu de caractères, collation, commentaire, précision de `ON UPDATE` et `INVISIBLE`, et refuse une colonne générée ; le SQL relu par introspection passe par une grammaire (`database/dialects/raw_sql.lua`). Le rejeu des goldens sur les 6 serveurs est dans `driver/tests/conformance/dialect-golden.test.ts`.
- Tests de conformance instables (constaté sur 10 passes : 3 en échec) : `pg-timeouts` mesurait les durées avec `Date.now()`, or l'horloge murale de WSL2 recule d'environ 0,9 s toutes les 32 s. La première assertion échouait, la connexion restait occupée et les tests suivants tombaient en `INTERNAL_ERROR`. Corrigé avec `performance.now()` et une attente de la connexion libre après chaque test.

### J7 : dialectes dans le cœur (12–14 j)

Ordre : `quoteId` partout (Query via `Query.with(d)`, Builder via `self._dialect`, Model via `ctx.Q`, Transaction, Relations) ; `writtenTables` et cache par dialecte ; `limitOffset`, `orderNulls` ; booléens ; `RETURNING`/`insertId` ; upsert et `conflict` ; `ILIKE` et égalité insensible à la casse ; `castParam` ; `Logger.query` déplacé dans `Adapter:run` (SQL canonique, params via `sanitize`, durée).

Reprises de la revue J5 : `castParam` doit aussi couvrir `SELECT ?` (sans type, PG lit le paramètre en texte : un nombre revient en chaîne) ; un booléen Lua lié à une colonne entière (style `TINYINT(1)` de MySQL) part en `'true'`/`'false'` et échoue en `INVALID_VALUE` sur PG : le dialecte convertit selon le type déclaré (pendant de `normalizeBoolParam`). Les nombres très grands ou très petits partent en notation exponentielle (`1e+21`, `1e-7`), acceptée par `float8` et `numeric` (cas épinglés dans `driver/tests/conformance/pg-review.test.ts`).

- ✅ Critères : diff de capture MySQL vide à chaque commit (sauf changement voulu, noté dans le commit) ; goldens JSON `tests/golden/*.json` `{mysql, postgres, params}` pour `test_query`, `test_builder_sql`, `test_dialect` sous les deux dialectes ; test d'invalidation du cache avec `"ident"` et `schema.table` ; `tx:upsert` sans modèle sur PG sans `conflict` → erreur claire.
- Réalisé (2026-11-22) : `Query.with(dialect, { types, primaryKey })` (`core/query/statements.lua`, `core/query/typed.lua`) ; le builder lit `adapter.dialect` (`self._dialect`) ; modèles et instances passent par `ctx.query`, relations, `createWith` et transactions aussi. Goldens `tests/golden/query.json` et `builder.json` (suites `test_query_dialects.lua`, `test_builder_dialects.lua`), comportement PG dans `test_model_postgres.lua`, invalidation `"ident"` et `"schema"."table"` dans `test_cache.lua`. Rejeu (§6.3) : `driver/tests/integration/corpus.test.ts` exécute les goldens sur un schéma de tables temporaires et le corpus des suites (`tests/tools/sql_corpus.lua`, deuxième passe avec les adaptateurs forcés en PostgreSQL) sur les six serveurs, chaque requête dans une transaction annulée. FXServer 38435 : `tests/fivem/j7-consumer` (`orvexj7`, 13 contrôles de l'ORM complet, 16 après la revue J7) vert sur PostgreSQL 14 et 17, MySQL 8.4 et MariaDB 10.4, avant et après la revue.
- Écarts à valider par le mainteneur :
  - `Logger.query` reste chez les appelants : le déplacer dans `Adapter:run` va avec le recâblage d'`execute`/`scalar` sur `run`, reporté en J9 (voir J6).
  - `castParam` n'est pas appelé par le cœur : il n'émet ni `? IS NULL` ni `SELECT ?`. Il reste disponible pour le SQL brut et le Studio (J11).
  - `NULLS FIRST/LAST` seulement sur les tris demandés par l'appelant. Les tris par clé (curseurs `after`/`before`, `chunkById`, départage par la clé primaire en pagination) n'en ont pas : la colonne y est filtrée par `>`/`<` ou ne contient pas de `NULL`, et sur PG un `ASC NULLS FIRST` empêcherait l'index d'ordonner le parcours.
  - Goldens dans deux nouvelles suites plutôt que dans `test_query.lua` et `test_builder_sql.lua` (déjà longues, assertions MySQL inchangées).
  - L'upsert retire les colonnes de la cible des colonnes mises à jour sur les deux dialectes (ADR 0008) : sur MySQL, `id = VALUES(id)` disparaît (changement voulu du filet de capture). `insertId = 0` vaut `nil` aussi sur MySQL.
  - Les requêtes du builder d'une relation (`whereHas`, chargement) connaissent les champs du modèle lié : `LOWER()` sur PG, et les valeurs y sont vérifiées contre le type déclaré.
  - `Helpers.ensureBindableParams` refuse les paramètres `@name` quel que soit le pilote (avant J9, l'AutoDriver les acceptait).
  - Une écriture de modèle passe par `adapter:run` avec le pilote intégré : sans cela, un `upsert` (pas d'id d'insertion sans `RETURNING`) levait « the driver returned no result » sur PG, constaté dans FXServer.
  - Le DDL (`Model.sync`, migrations, `ORM.introspect`) et le Studio émettent encore du SQL MySQL : J8 (fait) et J11. Le corpus ne garde que le SQL produit par le cœur : le SQL écrit à la main dans les suites (`ORM.raw`, `tx:addRaw`, requêtes factices envoyées aux doubles) n'est pas rejoué.
  - À noter pour le guide de migration : sur PG, un id explicite ne fait pas avancer l'identité (MySQL avance `AUTO_INCREMENT`).
- Reprises de la revue J7 :
  - Rejeu du corpus (§6.3) : le corpus des suites tournait sur une connexion sans table et comptait `UNDEFINED_TABLE`/`UNDEFINED_COLUMN` comme un succès. Or PostgreSQL résout la table avant de typer les paramètres : seul l'analyseur syntaxique était vérifié. Désormais `tests/support/sql_corpus.lua` enregistre aussi les modèles de chaque suite, et `driver/tests/integration/corpus-fixture.ts` crée leurs tables (types déclarés, index uniques des cibles `ON CONFLICT`) avant de rejouer les requêtes de la suite. Ne passent que le succès et les erreurs de données ; une erreur de nom n'est tolérée que pour une table ou une colonne qu'aucun modèle de la suite ne déclare (tables pivot), au plus un dixième du corpus. Les fragments SQL écrits à la main dans les suites (`whereRaw`, `whereInSub`, `whereExists`, `having`) ne sont plus enregistrés. Un essai avec `"money" ILIKE ?` et `LOWER("money")` injectés échoue bien.
  - `ORM.binary()` : les marqueurs sont enregistrés dans un ensemble à clés faibles (`utils/bound_values.lua`), comme ceux de `ORM.op`. Une table de même forme venue d'un client n'est plus acceptée par la validation `string`, les écritures ni les paramètres bruts ; seul le décodage du fil lit la forme seule. Pas de métatable sur le marqueur : il traverse le pont msgpack.
  - `conflict` : un tableau non vide est exigé partout (`Statements.checkConflict`) ; avec une cible sans la clé primaire, des données qui la contiennent sont refusées sur les deux dialectes. Les colonnes uniques autres que la clé ne sont pas connues des modèles : l'écart MySQL est documenté (`crud.md`, `transactions.md`).
  - `LIKE` sur PG : `ILIKE` sur une colonne `string`, `LIKE` sur une `exact_string`, `CAST(col AS TEXT) ILIKE` sinon (colonne non déclarée comprise).
  - Opt-out de la casse : type de champ `exact_string` (pas de `LOWER()` ni `ILIKE`, cible d'upsert sans `LOWER`) et `caseSensitive = true` dans `OrvexColumnSpec` (`utf8mb4_bin` sur MySQL, index sans `LOWER` sur PG). Le branchement de `caseSensitive` dans `TableBuilder` et `Model.sync` via le dialecte se fait en J8.
  - Les modèles lisent `adapter.dialect` à chaque usage (`Query.following`) : un modèle déclaré avant `ORM.ready()` écrit avec la variante du serveur.
  - Écart conservé, à valider : les callbacks de relation vérifient les valeurs contre les types du modèle lié (entrée du CHANGELOG ajoutée).
  - Fichiers au-delà de 400 lignes, écart connu : `core/model/crud.lua` (586), `core/model/instance.lua` (438) et `database/mysql.lua` (427, supprimé en J9). `utils/helpers.lua` repasse à 384 lignes (valeurs liées et marqueurs binaires dans `utils/bound_values.lua`).

### J8 : DDL, migrations, introspection (8–11 j)

- Écarts connus entre `Model.sync` et le dialecte MySQL (`tests/test_dialect_parity.lua`) : `JSON NULL` et `TEXT NULL` côté dialecte, `NULL DEFAULT NULL` côté `Model.sync`. À trancher ici.
- Variante du serveur : jusqu'en J9, seul l'adaptateur par défaut branché sur le pilote intégré la reçoit, et seulement après `ORM.ready()`. Le lanceur de migrations doit la demander lui-même (lecture paresseuse de `info()` pour un adaptateur `OrvexDriver`), sinon MariaDB 10.4 reçoit `RENAME COLUMN`.
- `TableBuilder`/`Columns` produisent des `OrvexColumnSpec` ; `generateCreateSQL` → `string[]` ; `Model.sync` exécute chaque élément ; `CHANGE COLUMN` MariaDB < 10.5.2 ; index d'expression `LOWER` sur PG ; suivi des migrations ; `ORM.introspect` normalisé (`information_schema` lié ; clé composite signalée) ; `schema:raw({ mysql = …, postgres = … })`.
- ✅ Critères : goldens `ddl`, `introspect`, `tracking` ; migration complète `up` puis `down` sur MariaDB 10.4, MySQL 8.4 et PG 14 via le rejeu du corpus (§6.3).
- Réalisé (2026-11-22) : `TableBuilder` et `core/migration/columns.lua` produisent des `OrvexColumnSpec`, `SchemaBuilder.new(dialect, { columnInfo })` les rend par le dialecte ; `generateCreateSQL` → `string[]`, `Model.sync` exécute chaque élément. Le lanceur (`core/migration/step.lua`) demande la variante du serveur (`driver.serverInfo` ou un appel `info()`) avant le DDL, lit les colonnes existantes d'une table modifiée pour les index `LOWER` sur PG (capacité `loweredStringIndexes`), et envoie sur PG toutes les requêtes d'une étape dans un seul `batch` (DDL transactionnel). Suivi des migrations par `adapter.dialect.tracking`, écritures par `adapter:run` avec le pilote intégré (l'`INSERT` de réservation n'a pas d'id sur PG). `ORM.introspect` (`core/introspect.lua`) par `columnsQuery` du dialecte, troisième valeur `OrvexIntrospection` (colonnes, clé composite signalée, et sur PG `plainUniqueColumnsQuery` : colonnes texte sous un index unique sans `LOWER`, journalisées). `schema:raw({ mysql = …, postgres = … })`. Écart de `test_dialect_parity.lua` tranché : forme du dialecte (`JSON NULL`, `TEXT NULL`). Goldens `tests/golden/ddl.json` et `migration.json` (`tests/test_migration_golden.lua`, scénario `tests/support/migration_scenario.lua`) ; `migration.json` est rejoué par `driver/tests/integration/migration.test.ts` sur les six serveurs (MariaDB 10.4 avec son propre déroulé `CHANGE COLUMN`). (Précision du 2026-12-08 : `ddl.json` n'est comparé qu'en Lua, le DDL propre à `Model.sync` n'est pas rejoué sur un serveur ; il passe par le même `dialect:createTable` que `SchemaBuilder:create`, lui rejoué. Ajouter ce rejeu reste une décision du mainteneur.) FXServer 38435 : `tests/fivem/j8-consumer` (`orvexj8`, 7 contrôles : migrate, introspection, unicité sans casse, étape en échec, rollback, `Model.sync` répété, relecture) vert sur PostgreSQL 14 et 17, MySQL 8.4, MariaDB 10.4 et 11.4.
- Écarts à valider par le mainteneur :
  - Le rejeu se fait par un golden dédié (`migration.json`, rejoué dans l'ordre et hors transaction) plutôt que par le corpus des suites : le corpus rejoue chaque requête dans une transaction annulée, ce que le DDL de MySQL (validé implicitement) ne permet pas. Les goldens `introspect` et `tracking` existaient déjà dans `dialect.json` (J6) ; l'introspection par le cœur est couverte par `test_introspect.lua`.
  - Constat dans FXServer : sur MariaDB, une colonne `JSON` est un `LONGTEXT` avec un `CHECK (json_valid(col))` ; la 1.x la relisait en `string`. Sur la variante `mariadb`, `columnsQuery` lit `information_schema.CHECK_CONSTRAINTS` et la colonne revient en `json`. `ORM.introspect` demande donc aussi la variante du serveur.
  - `QUERY_TIMEOUT`, `COMMIT_UNKNOWN` et `DRIVER_UNRESPONSIVE` gardent la réservation d'une migration (avant : seul le délai dépassé) : sur PG, un `COMMIT` perdu peut avoir appliqué l'étape.
  - `ORM.fromTable` refuse une clé primaire composite sans `opts.primaryKey` (la 1.x prenait la dernière colonne de la clé).
  - Pas de `t:dropIndex` ni de modification de colonne (`change`) dans le builder : hors du périmètre du plan, à passer par `schema:raw({ … })`.
  - `TableBuilder:string(name, length, { caseSensitive = true })` et `opts.caseSensitive` sur `index`/`unique` branchent l'opt-out de la casse prévu en J7 ; `Model.sync` le prend du type `exact_string`.
  - Hors de la liste J8 : `t:binary(name)` (`BLOB` / `BYTEA`) et la relecture en `json` d'une colonne JSON de MariaDB (`CHECK_CONSTRAINTS`). Tous deux ont leurs tests et leur entrée au CHANGELOG.
  - Deux noms d'index pour la même intention sur MySQL : `t:unique("col")` crée `uq_col` (clause `UNIQUE KEY`), `Model.sync` garde un `UNIQUE` dans la colonne, que MySQL nomme `col`. Documenté dans le guide des migrations, non aligné.
  - Ajouts de la revue J8 : `transaction = false` sur une migration (requêtes une par une sur PG, pour `CREATE INDEX CONCURRENTLY`) ; sur PG, une colonne texte sous un index unique simple est relue en `exact_string` (au lieu d'un avertissement) ; `details.primaryKey` suit l'ordre des colonnes de la table, documenté plutôt que trié par position dans la clé (le golden `introspect` de `dialect.json` aurait dû changer pour un message d'erreur seulement).
- Revue J8 appliquée (2026-11-22) : la variante du serveur est lue après la première requête (`ensureTrackingTable`), et `ORM.introspect` fait un `ping` quand `info()` n'a pas encore de `flavor` ; une variante sans `flavor` n'est plus installée. Le `SchemaBuilder` rejoue les appels `create()`/`table()` précédents de l'étape sur les colonnes lues, pour les index `LOWER` sur PG. `CHANGE COLUMN` réécrit le `CHECK (json_valid(col))` d'une colonne JSON MariaDB (golden `migration.json` : renommage `meta` → `profile`, rejoué sur les six serveurs avec contrôle du JSON invalide). Un `CREATE ... IF NOT EXISTS` (table de suivi, `Model.sync`) qui échoue est renvoyé une fois, sauf délai dépassé ou résultat inconnu. `tinyint(1) unsigned` relu en `boolean`. Tests : `tests/test_migration_runtime.lua` (variante à froid, colonnes de la même étape, `COMMIT_UNKNOWN` / `DRIVER_UNRESPONSIVE` qui gardent la réservation et erreur indexée qui la libère, course sur `CREATE`, `transaction = false`, JSON MariaDB). FXServer 38435 : `orvex-j8-consumer` lancé au démarrage, avant tout `ORM.ready()`, fait un contrôle « à froid » (`flavor` nul au départ ; l'ancien lanceur échoue en `RENAME COLUMN` sur MariaDB 10.4), puis `orvexj8` vérifie `token = exact_string` et `caseSensitiveUnique` sur chaque base ; vert sur MariaDB 10.4 et 11.4, MySQL 8.4, PostgreSQL 14 et 17.

### J9 : bascule (3–5 j)

- Suppression de `database/mysql.lua`, de la globale `MySQL`, des suites `test_driver_oxmysql*.lua` et `test_driver_mysql_async.lua`, de `Result.fromLegacy`, `Helpers.quoteId`, `Helpers.placeholders` et du filet de capture (remplacé par les goldens). `core/orm.lua` : `Adapter.new(OrvexDriver.new())`. `fivem_mock` branché sur `driver_mock`.
- ✅ Critères : suites vertes **sans changer une assertion SQL MySQL** hors changements documentés ; critères runtime de J4 rejoués avec l'ORM complet ; CI Lua à deux dialectes.
- Réalisé (2026-11-22) : `database/mysql.lua`, les globales `MySQL` et `OrvexMySQLDriver`, les suites `test_driver_oxmysql*.lua` et `test_driver_mysql_async.lua`, `Result.fromLegacy`, `Helpers.quoteId`, `Helpers.quoteColumnList`, `Helpers.quoteLiteral` et `Helpers.placeholders` (passés dans `dialects/mysql.lua` et `core/query/typed.lua`) et le filet de capture (`tests/tools/capture_sql.lua`, `capture_hook.lua`, `sql_baseline.txt`) sont supprimés. `core/orm.lua` : l'adapter par défaut est `Adapter.new(OrvexDriver.new())`, le même pilote que celui d'`ORM.ready()`. `fivem_mock` n'installe plus de `MySQL` ; `driver_mock` garde la forme 1.x de `Mock.txLog` (`query`, `values`) et accepte une réponse d'écriture `{ affectedRows, insertId }`. Nouvelle suite `tests/test_driver_switch.lua`. Aucune assertion SQL MySQL n'a changé. FXServer 38435 sans oxmysql : `tests/fivem/j9-consumer` (`orvexj9`, 14 contrôles via l'adapter par défaut) vert sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17, et après `restart orvexorm`.
- Écarts à valider par le mainteneur :
  - `Adapter:execute`/`scalar` délèguent toujours au pilote (OrvexDriver les dérive de `run`) : les envelopper dans `Adapter:run` casserait un pilote personnalisé sans `run`. Un pilote sans `run` est refusé par `Adapter:run` avec un message clair. `Logger.query` est en revanche dans l'adapter depuis la revue J9 (voir plus bas) ; la durée et le journal des requêtes lentes restent en J12.
  - Constat : le suivi des migrations transformait l'erreur typée en chaîne (`raiseWriteFailure`) ; une réservation en `QUERY_TIMEOUT` n'était donc reconnue que par le texte de l'AutoDriver. Le code et les champs de l'erreur sont maintenant gardés.
  - README, `POST_CFX.md` et le site de docs parlent encore d'oxmysql et de mysql-async : réécriture prévue en J13 (§7). Le `CLAUDE.md` du dépôt décrit aussi l'ancien AutoDriver : sa section Stack est à réécrire (`database/driver.lua`, `OrvexDriver`, `orvex_connection_string`) avec l'accord du mainteneur, puisque c'est un fichier d'instructions versionné.
- Revue J9 appliquée (2026-11-22) :
  - SQL brut sur PostgreSQL : `OrvexDriver:execute` renvoie les lignes de toute requête qui en produit (lecture ou `RETURNING`). Il demande les noms de colonnes au pilote : PostgreSQL renvoie `[]` sans jeu de résultats, MySQL aucune liste pour un paquet OK. Sans ces noms (double de test), le verbe est lu avec les règles du lexer du dialecte de la chaîne de connexion, et non plus toujours celles de MySQL. `scalar` d'un `INSERT` renvoie `insertId`, sinon la première colonne de la ligne `RETURNING`. Sur PG, `ORM.rawExec` d'un `INSERT` sans `RETURNING` renvoie `nil` (noté au CHANGELOG). Tests : `test_driver_bridge.lua`, `test_driver_switch.lua` avec une chaîne `postgres://`, et une ligne de plus dans `orvexj9`.
  - CI Lua : la seconde passe `ORVEX_DIALECT=postgres` ne testait rien de plus (aucune suite ne lisait la variable). Elle est retirée, avec `Dialects.current()`. Les suites de génération SQL comparent les deux dialectes aux goldens dans la même passe (`Dialects.each`), et `test_model_postgres.lua` couvre le comportement sur PG (§6.1). Le critère « CI Lua à deux dialectes » est tenu de cette façon.
  - `Logger.query` est appelé par `Adapter:run`, `execute`, `scalar` et `transaction` (une ligne par requête), et plus par les appelants (`orm.lua`, `write.lua`, `tracking.lua`, `step.lua`, `fetch.lua`, `instance.lua`, `relations.lua`, `introspect.lua`, `mysql_schema.lua`, `transaction.lua`). Un pilote personnalisé n'est pas concerné : le journal est dans l'adapter, pas dans le pilote.
  - Caches bornés : `Helpers.boundedCache(limit)` et `Helpers.cacheStore` servent aux identifiants de `Helpers`, et à `quoteId` dans les deux dialectes, qui avaient chacun leur copie. Les listes `?, ?, …` de `core/query/typed.lua` ne sont gardées que jusqu'à 64 valeurs : avant, chaque longueur reçue d'un client restait en mémoire.
  - Studio : sur une chaîne autre que MySQL, `orvexstudio` refuse de démarrer et le dit dans la console. Le Studio émet encore `SHOW TABLES`, `DESCRIBE` et des backticks, et chaque route échouait sur PG. Le refus disparaît avec J11, qui garde la liste blanche `^[%w_]+$` devant le `quoteId` du dialecte.
  - Contrat d'un pilote personnalisé (`lib/types/orvexorm.d.lua`) : une requête qui a pu s'appliquer malgré l'erreur doit lever `OrvexDriver.newError("QUERY_TIMEOUT" | "COMMIT_UNKNOWN", …)`, sinon une migration en échec libère sa réservation. Le conservatisme par défaut (garder la réservation sur toute erreur non typée) n'est pas retenu : il bloquerait les migrations sur une simple erreur de syntaxe d'un pilote qui lève des chaînes.
  - Critères runtime de J4 rejoués avec l'ORM complet et l'adapter par défaut (`orvexj9 load|hang|conns`, `set orvex_j9_boot 1`, `tests/fivem/j9-consumer/runtime.lua`), FXServer 38435 :
    - 10 threads × 1 000 lectures de modèle, pool revenu au repos : 4,9 s sur MySQL 8.4, 5,0 s sur PostgreSQL 17 ;
    - lag : au repos p99 49,9 ms et max 50,1 ms (tick du serveur) ; sous charge p99 59,1 ms et max 72,8 ms sur MySQL 8.4 (+9 et +23 ms), p99 62,3 ms et max 109,6 ms sur PostgreSQL 17 (+12 et +60 ms, un seul retard au-delà de 100 ms). Même lecture qu'en J4 : le critère « p99 < 5 ms, max < 50 ms » mesure ici le tick et les dix threads Lua, il reste à trancher par le mainteneur ;
    - 20 `restart orvexorm` d'affilée : 10 connexions avant, 1 après (connexion de démarrage), 2 après `stop orvexorm` puis `ensure orvexorm` ; MySQL 8.4 et PostgreSQL 17 ;
    - `stop orvexorm` pendant un `ORM.raw` qui dort 30 s : `DRIVER_UNRESPONSIVE` aussitôt (4,0 s après le début, au moment de l'arrêt), MySQL 8.4 et PostgreSQL 17 ;
    - base démarrée 30 s après le serveur (conteneur arrêté puis relancé) : `ORM.ready()` aboutit après 31,2 s sur PostgreSQL 17 et 44,3 s sur MySQL 8.4 (démarrage de MySQL compris), migration appliquée puis annulée ;
    - banc comparé à oxmysql (`orvexbench 6`, MySQL 8.4, en local) : rapport 1,098, à la limite comme en J4 (1,094 et 1,106), avec des tours bruités (10 s pour les deux pilotes au deuxième tour). Le banc avec 20 ms de latence (`tc netem`) n'a pas été rejoué.
    - `orvexj9` : 15/15 sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17.
  - Restent ouverts, comme en J4 : le sens du critère de lag, et le banc avec latence simulée, à rejouer avant la RC (J14).

### J10 : transactions interactives (6–8 j)

- Avant les sessions (revue J5) : extraire le cycle de vie d'une commande commun à `mysql/connection.ts` et `postgres/connection.ts` (`claim`, `release`, `withDeadline`, délai de requête et délai de grâce d'annulation) dans un petit module partagé, pour ne pas corriger deux copies.
- Pilote : `sessions.ts` (ADR 0006) ; Lua : API `ORM.interactive(fn, opts)` [PROPOSÉ, nom à valider] et `tx:query`, `tx:model(M)`, invalidation du cache après commit (`recordWrite`/`invalidateTouched`).
- Spike S5 dans un vrai FXServer.
- ✅ Critères (3 bases) : lire-décider-écrire puis commit visible ; rollback n'écrit rien ; expiration à 30 s → ROLLBACK serveur, `commit` → `SESSION_EXPIRED`, `rollback` → `alreadyClosed=true` ; autre ressource → `SESSION_FOREIGN` ; appel concurrent → `SESSION_BUSY` ; erreur → `TX_ABORTED` identique sur MySQL et PG ; `stop` d'une ressource consommatrice qui tient un verrou → verrou libéré en < 1 s ; quota par ressource atteint → `POOL_TIMEOUT` avec un message qui liste les sessions ouvertes de la ressource appelante (revue J10 : plus celles des autres ressources, visibles dans `stats().sessions.byResource`) ; 10 000 scénarios aléatoires (commit, rollback, expiration, erreur, arrêt) → `pinned == 0`, `active == 0` ; deux sessions `SELECT … FOR UPDATE` se sérialisent.
- Réalisé (2026-11-22) :
  - Cycle de vie commun : `driver/src/protocol/command-cycle.ts` (`claim`, `release`, `withDeadline`, requête bornée, délai de grâce d'annulation) remplace les deux copies de `mysql/connection.ts` et `postgres/connection.ts`, et ajoute `interrupt(error)`, qui termine tout de suite l'attente de la requête en cours puis l'annule comme un timeout (`KILL QUERY` ou `CancelRequest`). Début, commit et abandon d'une transaction sont dans `transaction-steps.ts`, partagé par `batch` et les sessions.
  - Pilote : `session/sessions.ts` (registre), `session/slots.ts` (quotas, file FIFO), `session/tombstones.ts` (4 096 traces, 10 min), `session/begin-options.ts`. Exports `begin`, `sessionQuery`, `commit`, `rollback` ; `stats().sessions` (`open`, `pinned`, `waiting`, `byResource`) ; `info().limits.transactionTimeoutMs`. `onResourceStop` d'une autre ressource → `releaseOwner` (synchrone au départ : interruption de la requête en cours, puis ROLLBACK). `orvex_transaction_timeout` plafonné à 300 s (ADR 0006). Toute requête d'une session reçoit au plus le temps qui reste à la session.
  - Lua : `database/driver_session.lua` (`Driver:begin/sessionQuery/commit/rollback`, `Driver:session(id)` pour l'adapter lié), `core/interactive.lua` (`ORM.interactive(fn, opts)` → `(ok, valueOrCause)`, `tx:query`, `tx:model`, `tx:isOpen`), `Model.bind`, `Builder:lockForUpdate()` (refusé hors transaction interactive et avec `distinct`/`groupBy`/`having`). Le cache des modèles liés ne lit rien et note les tables écrites, invalidées après le commit (et après `COMMIT_UNKNOWN`).
  - Tests : `bun test tests/unit` (sessions sur faux pool : 24 cas dont 10 000 scénarios aléatoires → `open == 0`, `pinned == 0` ; exports ; pont), `tests/integration/sessions.test.ts` sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17 (66 cas : critères ci-dessus, isolation `REPEATABLE READ`, `readOnly`), `tests/test_interactive.lua` (57 contrôles) et des cas de chien de garde dans `test_driver_bridge.lua`.
  - Spike S5, FXServer 38435 : `tests/fivem/j10-consumer` (`orvexj10`, 10 contrôles) et `tests/fivem/j10-observer` (`orvexj10watch`) verts sur les six serveurs. Verrou libéré après `stop` du consommateur : 8 à 15 ms quand la session attend, 12 à 115 ms quand elle exécute un `SLEEP(30)` / `pg_sleep(30)`.
- Écarts à valider par le mainteneur :
  - Après une session avortée, le pilote envoie `ROLLBACK` et rend la connexion au pool, sans `COM_RESET_CONNECTION` (ADR 0006). Une instruction qui modifie la session (`SET`, table temporaire, `GET_LOCK`…) fait détruire la connexion à la fin de la session, comme dans le pool ; une connexion en cours d'annulation est attendue (délai de grâce) puis détruite si elle ne revient pas. Le cache de requêtes préparées n'a donc pas à être vidé.
  - Toute erreur d'une requête de session avorte la session, y compris une erreur détectée avant l'envoi (`PARAMS_INVALID`, `STATEMENT_UNSUPPORTED` pour `COMMIT`, `SAVEPOINT`, `LOCK TABLES`…), pour une règle unique sur les trois bases.
  - Un `begin` au-delà du quota attend une place (FIFO, jusqu'à `acquireTimeout`) avant `POOL_TIMEOUT`, au lieu d'échouer tout de suite. Avec `poolSize` < 3, aucune session n'est possible : `POOL_BUSY` immédiat.
  - `rollback` pendant une requête de la même session interrompt cette requête (elle reçoit `TX_ABORTED`) au lieu de répondre `SESSION_BUSY`. `commit` et `sessionQuery` concurrents répondent bien `SESSION_BUSY`.
  - `ORM.interactive` lève (au lieu de renvoyer `false`) les erreurs de programmation : `fn` absente, options invalides, appel imbriqué dans le même thread, `THREAD_REQUIRED`. Un `COMMIT` sans réponse du pilote (`DRIVER_UNRESPONSIVE`) est levé en `COMMIT_UNKNOWN`.
  - ~~Les relations chargées par `include` dans un modèle lié lisent hors transaction.~~ Levé à la revue J10 : `tx:model` lie aussi les modèles des relations, et leurs `include` lisent dans la transaction.
  - Le pont ne répond plus à une ressource en cours d'arrêt ou arrêtée (`stopping`, `stopped`) pendant son appel (promesse jamais résolue) : FXServer journalisait sinon `Error in nested ref call` (constaté en S5). Ces réponses sont comptées dans `stats().bridge.droppedAnswers` ; un autre état (`uninitialized`, `missing`) reçoit sa réponse.
- Revue J10 appliquée (2026-11-22) :
  - Quotas : un `begin` qui attend sur le quota de sa propre ressource ne bloque plus les autres ressources (blocage en tête de file, ADR 0006) ; au plus `maxWaiting` `begin` en attente par ressource, au-delà `POOL_BUSY` ; `POOL_TIMEOUT` ne décrit que les sessions de la ressource appelante et les totaux.
  - Sessions : `closing` est un état final (une requête interrompue par un `rollback` ne le réécrit plus) ; un second `rollback`, l'expiration ou l'arrêt du propriétaire attendent le `ROLLBACK` en cours au lieu d'en lancer un autre ; `COMMIT` et `ROLLBACK` reçoivent au plus le temps restant de la session plus 5 s ; `stats().sessions.pinned` compte les connexions pas encore rendues au pool (une session expirée l'est jusqu'à la fin de son `ROLLBACK`).
  - Tests : les 10 000 scénarios aléatoires (`tests/unit/session/random.test.ts`) se chevauchent (requête retenue pendant un `rollback`, un `commit`, l'expiration ou l'arrêt ; `ROLLBACK` retenu pendant un second `rollback` ou un `commit`) et vérifient qu'aucune connexion n'est détruite ni annulée deux fois et que tous les quotas sont libres à la fin ; cas explicites de l'écart 4 dans `tests/unit/session/races.test.ts`.
  - `onResourceStop` n'agit que sur l'événement que FXServer déclenche lui-même, sans ressource appelante (`GetInvokingResource()` nul) : côté pilote (`src/fivem/resource-stop.ts`) et côté Lua (`database/driver_await.lua`, qui libérait les appels en attente). Un `TriggerEvent('onResourceStop', …)` d'une autre ressource ne peut plus annuler les sessions d'une ressource, arrêter le pilote ni faire échouer les appels en cours. `GetResourceState` ne convient pas : il répond encore `started` pendant le vrai événement (FXServer 38435, vérifié).
  - Lua : `Model.bind` copie les registres vivants (hooks, scopes, relations, y compris ceux ajoutés après `ORM.model`, et `opts.relations` encore en attente) ; `lockForUpdate()` est refusé avec `count`/`sum`/`avg`/`min`/`max` et avec une jointure externe, sur les trois bases (`tests/test_interactive_models.lua`).
  - FXServer 38435 (MySQL 8.4, MariaDB 11.4, PostgreSQL 17) : `orvexj10` 10/10 ; `tests/fivem/j10-spoof` (`orvexj10spoof`, pendant `orvexj10 holdsleep`) : session et pilote intacts ; verrou libéré 10 à 107 ms après `stop` du consommateur, aucun `Error in nested ref call`.

### J11 : Studio (3–5 j)

- Retirer le refus de démarrer hors MySQL (`lib/studio/command.lua`, revue J9) une fois le Studio multi-dialecte ; la liste blanche `^[%w_]+$` reste devant `d:quoteId`.
- `lib/studio/api.lua` : `d:quoteId`, `SHOW TABLES`/`DESCRIBE` remplacés par l'introspection normalisée, `studio.html` adapté (sites `Field`/`Key`/`Extra`/`Null`), valeurs d'ENUM lues par le lexer.
- **Clé primaire vérifiée côté serveur** : les colonnes de `body.pk` doivent correspondre exactement à la clé primaire introspectée, sinon `VALIDATION` (aujourd'hui `primaryKeyMatch`, `api.lua:197-212`, ne vérifie que la forme [VÉRIFIÉ]). Sur PG (pas de `LIMIT` dans `UPDATE`) : écriture dans une transaction, ROLLBACK si `affectedRows > 1`.
- Erreurs renvoyées au navigateur : `code` et message générique seulement.
- ✅ Critères : `test_studio.lua` sous les deux dialectes ; `pk` partiel refusé ; aucun `dbMessage` dans une réponse HTTP.
- Réalisé (2026-11-22) :
  - `lib/studio/command.lua` ne refuse plus PostgreSQL. `lib/studio/api.lua` (routes) s'appuie sur trois nouveaux modules : `lib/studio/db.lua` (adaptateur par défaut via le nouveau `ORM.getAdapter()`, variante du serveur demandée avant l'introspection, écritures, correspondance des erreurs), `lib/studio/schema.lua` (colonnes par `d:columnsQuery`, forme envoyée au navigateur, contrôle de la clé primaire, présentation des dates et du binaire) et `lib/studio/statements.lua` (SQL des routes). Tables par `d:listTablesQuery`, identifiants par la liste blanche `^[%w_]+$` puis `d:quoteId`, colonnes contrôlées contre l'introspection. Recherche `LIKE` par `d:textContains` (`CAST(col AS TEXT) ILIKE` sur PG), égalité texte par `d:stringEquals`, tri avec `d:orderNulls`, booléens par `d:normalizeParam`, id d'ajout par `RETURNING` sur PG. Valeurs d'ENUM : `enumValues` de l'introspection (lexer, J8).
  - Clé primaire : `pk` doit nommer exactement les colonnes `primary` de l'introspection (`422` sinon, table sans clé comprise). MySQL : `LIMIT 1`. PG : `UPDATE`/`DELETE` dans `ORM.interactive`, `409 CONFLICT` et ROLLBACK si `affectedRows > 1`. La sonde `SELECT 1` après un `UPDATE` sans effet est retirée (lignes trouvées, §2.2).
  - Erreurs : `Errors.toResponse` ajoute `error.reason` (code stable du pilote) ; le code Studio vient d'une table (`UNIQUE_VIOLATION` → `CONFLICT` 409, `INVALID_VALUE` → `VALIDATION_ERROR` 422, `QUERY_TIMEOUT` → `TIMEOUT` 504, connexion/authentification → `SERVICE_UNAVAILABLE` 503). Le message technique journalisé est `CODE: message` du pilote, jamais `dbMessage`.
  - `studio.html` lit la forme normalisée (`name`, `rawType`, `type`, `nullable`, `primary`, `autoIncrement`, `generated`, `enumValues`, `primaryKey`), choisit le champ par type logique, affiche le message de `reason`, le dialecte dans l'en-tête, et rend les colonnes binaires et générées en lecture seule.
  - Correction trouvée dans FXServer : `req.setDataHandler` y est une référence de fonction (table appelable) ; `readRequestBody` testait `type(...) == "function"` et toute écriture recevait `422 Missing JSON body`. Le double de `test_studio.lua` passe désormais une table appelable.
  - Tests : `tests/test_studio_dialects.lua` (141 contrôles, MySQL et PG avec le vrai ORM, `fivem_mock` et les routes) ; `tests/test_studio.lua` adapté (double d'introspection, clé partielle, table appelable). FXServer 38435 : `tests/fivem/j11-studio` (`orvexj11` crée les tables, `studio-check.js` interroge l'API HTTP, 29 contrôles) vert sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17 ; aucun texte de la base dans les réponses ni dans le journal.
- Revue J11 (2026-11-22) :
  - PG : `columnsQuery` lit `table_schema`, `is_generated` et `generation_expression` (goldens `dialect.json` et `migration.json` mis à jour) ; une colonne `GENERATED ALWAYS AS … STORED` a son `generationExpression`, et le Studio qualifie la table par le schéma lu (`"public"."users"`).
  - `lib/studio/statements.lua` : `=`/`!=` sans casse sur les types `string` et `text`, sauf un `uuid` (pas de `lower(uuid)` : l'égalité répondait `500`) ; tri et comparaisons refusés (`422`) sur JSON et binaire, `LIKE` refusé sur binaire (oracle de contenu). `lib/studio/schema.lua` : colonne générée refusée en écriture, clé primaire binaire refusée en modification et suppression. `GET /count` passe par l'introspection (une vue ou `pg_stat_activity` → `404`).
  - `lib/studio/db.lua` : `COMMIT_UNKNOWN` → `409` non rejouable, `TX_ABORTED`/`SESSION_BUSY`/`SESSION_NOT_FOUND` → `503`, `SESSION_EXPIRED` → `504` ; une seule session d'écriture PG à la fois (`503`, `reason = STUDIO_WRITE_BUSY`), requête bornée à 5 s et session à 10 s par les options `timeoutMs` (sans `SET LOCAL`, que le pilote compte comme modification de session).
  - `studio.html` : case `NULL` désactivée sur une colonne en lecture seule, millisecondes gardées (`step="0.001"`), modification et suppression désactivées sur une clé binaire, tri désactivé et filtres limités sur JSON et binaire, messages pour `COMMIT_UNKNOWN`, `STUDIO_WRITE_BUSY`, `POOL_BUSY`, `SESSION_EXPIRED`.
  - Tests : `tests/support/studio_api.lua` (fixtures et appels partagés), `tests/test_studio_dialect_types.lua` (uuid, text, JSON, binaire, générées, clé binaire, ajout à clé composite sur PG, mise à jour sans changement, `POOL_BUSY`, `COMMIT_UNKNOWN`, `TX_ABORTED`, `SESSION_EXPIRED`, écritures concurrentes) ; FXServer 38435 : `tests/fivem/j11-studio` passe à 42 contrôles, verts sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17. Passage navigateur (Chromium sans interface, Playwright) sur PostgreSQL 17 et MySQL 8.4 : édition, ajout, colonne générée, binaire, clé binaire, millisecondes.
- Écarts à valider par le mainteneur :
  - Le SQL du Studio n'entre pas dans le rejeu du corpus (§6.3) : le corpus n'enregistre que le SQL produit par le cœur, et le Studio passe par `ORM.raw`. Il est vérifié par `tests/fivem/j11-studio` sur les six serveurs.
  - Nouvelle API publique `ORM.getAdapter()` (le Studio lit le dialecte de l'adaptateur, ADR 0002). Toujours à trancher après la revue J11 : le Studio ne dépend plus de `core/migration` (`Adapter.ensureServerVariant` vit dans `database/adapter.lua`, `Step.ensureServerVariant` le reprend), mais il lit encore l'adaptateur mutable par `ORM.getAdapter()`. L'alternative proposée par la revue, `ORM.dialectInfo()` en lecture seule, n'est pas faite : `ORM.dialect()` existe déjà et renvoie le nom tiré de la chaîne de connexion. **Tranché le 2026-11-22 : `ORM.getAdapter()` reste ([ADR 0011](adr/0011-api-getadapter.md)).**
  - Revue J11 : JSON (`json`, `jsonb`, JSON de MariaDB) ni trié ni comparé sur les trois bases, alors que MySQL et `jsonb` le permettent, pour une seule règle ; `xml` et les types géométriques de PG ne sont pas refusés d'avance et répondent `500` (`SYNTAX_ERROR`, gardé en erreur interne car un SQL du Studio refusé par la base est un défaut du Studio). `COMMIT_UNKNOWN` passe en `409 CONFLICT` non rejouable (pas de nouveau code Studio).
  - PG : une écriture du Studio prend une session interactive, donc `poolSize` ≥ 3 (sinon `503`, `reason = POOL_BUSY`).
  - Dates affichées et écrites en heure locale du serveur (`os.date`), comme le fuseau `local` par défaut du pilote ; avec `timezone=utc` ou un décalage, l'affichage du Studio ne suit pas.
  - Hors de la liste J11 : colonnes binaires en lecture seule, égalité texte sans casse, `reason` dans les erreurs, routes qui refusent une colonne inconnue, liste des tables limitée aux tables de base du schéma courant (les vues n'y sont plus). Une colonne `ENUM` créée par une migration sur PG (`VARCHAR` + `CHECK`) s'édite en texte : le `CHECK` n'est pas relu.

### J12 : durcissement (6–8 j)

- Journal des requêtes lentes (`orvex_slow_query_ms`, extrait de 80 caractères, sans params), dans l'adapter qui journalise déjà chaque requête (revue J9). Un journal d'erreur ne contient jamais `dbMessage` par défaut (seulement `code`, `sqlState`, `constraint`) ; `__tostring` d'une `OrvexDbError` garde le `message` du pilote. Depuis J9, `raiseWriteFailure` du suivi des migrations recopie `dbMessage` dans l'erreur que reçoit l'appelant d'`ORM.migrate()`. `stats()` complet, fuzz du parseur (jamais d'exception non capturée), reprise après redémarrage du conteneur, `pbkdf2` en cache, matrice CI finale, job `node22-smoke` Linux **et Windows**.
- ✅ Critères : redémarrage de la base sous charge → `CONNECTION_LOST` bornés puis reprise sans redémarrer la ressource ; 50 000 entrées de fuzz en CI, 1 million en nocturne ; recherche de sentinelle (mot de passe, params) négative dans tous les journaux ; couverture `bun test --coverage` ≥ 80 % sur `src/`.
- Réalisé (2026-11-22) :
  - Requêtes lentes : `Adapter:run`, `execute`, `scalar` et `transaction` mesurent la durée (`GetGameTimer`) quand `orvex_slow_query_ms` > 0 (0 par défaut : désactivé) et appellent `Logger.slowQuery` (avertissement : `Logger.excerpt` du SQL, 80 caractères, espaces regroupés ; `durationMs`, `thresholdMs`, `failed`, `queries` d'une transaction ; jamais de params). `database/driver.lua` reprend `Logger.excerpt` pour le SQL d'un `QUERY_TIMEOUT`. `Logger` retire toute clé `dbMessage` des contextes qu'il écrit, à toute profondeur. Revue J12 : la convar est lue au plus une fois par seconde (`os.time()`, sans appel natif par requête ; un changement s'applique dans la seconde) ; le refus d'une transaction non atomique est levé avant la mesure, donc le même message quel que soit le seuil ; `Logger.excerpt` masque les littéraux d'identifiants avant de couper (`IDENTIFIED [WITH <plugin>] BY '…'`, `PASSWORD('…')`, `PASSWORD '…'` de PostgreSQL et MariaDB, masqués aussi dans toute ligne du journal) et coupe sur une frontière de caractère UTF-8.
  - `stats()` : `latency` par type d'appel (`queries`, sessions interactives comprises, `batches`, `pings`, `sessions` pour le `begin` qui attend un bail ; chacun `count`, `totalMs`, `maxMs` depuis le démarrage, attente du pool comprise ; `commit` et `rollback` ne sont pas mesurés, revue J12) et `statements` (`hits`, `misses` du cache des requêtes préparées ; `StatementCounters` partagé par le pilote avec chaque connexion MySQL, `null` sur PostgreSQL). `pbkdf2` était déjà en cache (J5) : rien à faire.
  - Fuzz : `driver/tests/unit/fuzz/parsers.test.ts` (graines fixes, mutations et octets aléatoires ; trames MySQL et PG, greeting, OK/EOF/ERR, définitions de colonnes, lignes texte et binaires, RowDescription/DataRow, notices, `decodeValue`, chaînes de connexion). Invariant : aucune exception autre que `DriverError`. `ORVEX_FUZZ_RUNS` (50 000 par défaut, 1 million dans `driver-nightly.yml`) ; aucune fuite trouvée à 1 million.
  - Reprise : `driver/tests/recovery/restart.test.ts` (`bun run test:recovery`) redémarre MariaDB 11.4 et PostgreSQL 17 sous charge (8 boucles, pool de 4) : la coupure est vue (au moins un échec pendant le redémarrage, et une requête en cours, `SLEEP`/`pg_sleep` de 30 s, finit en `CONNECTION_LOST` ; revue J12), `CONNECTION_LOST` ≤ taille du pool, autres erreurs limitées à `CONNECT_FAILED`/`CONNECT_TIMEOUT`/`POOL_TIMEOUT`, reprise sans redémarrer le pilote, pool au repos, ni mot de passe ni param dans le journal.
  - Sentinelles : `driver/tests/integration/sentinel.test.ts` (mot de passe refusé, `UNIQUE_VIOLATION`, `QUERY_TIMEOUT`, `UNDEFINED_TABLE`, `RESULT_TOO_LARGE` au-delà de `maxRows`, sur MySQL 8.4, MariaDB 11.4 et PostgreSQL 17 ; MariaDB et le résultat trop gros ajoutés par la revue J12) ; `tests/test_slow_query.lua` côté Lua ; `tests/smoke/bundle-smoke.ts` dans le bundle.
  - Couverture : `driver/bunfig.toml`, `bun run test:coverage` ; Bun applique le seuil fichier par fichier (80 % des lignes, 60 % des fonctions). Total : 97,9 % des fonctions et 99,3 % des lignes de `src/`. Tests ajoutés pour les fichiers sous le seuil (`postgres/params.ts`, connecteurs de pool, `fivem/log.ts`, refus et fermeture pendant le `SSLRequest`).
  - CI (`driver.yml`) : le job `driver` lance la couverture (rapport `lcov` en artefact) ; nouveau job `node22-smoke` en matrice `ubuntu-latest` et `windows-latest` (`actions/setup-node` épinglé par SHA, Node 22.23.1 comme runtime seul, `bun run test:smoke` : bundle commité chargé avec des globales FiveM simulées, toutes les exports, enveloppes sans base, CA absente, arrêt sans handle restant) ; le job d'intégration ajoute le rejeu du corpus Lua (§6.3) et la reprise après redémarrage ; le workflow se déclenche aussi sur `core/`, `database/`, `utils/`, `lib/` et `tests/`. `driver-nightly.yml` : fuzz à 1 million. Images Docker épinglées par empreinte dans `compose.yml` et dans les scripts Node. **À vérifier en CI** : rien n'a encore été poussé, donc `node22-smoke` (surtout la jambe Windows), l'envoi de la couverture, le rejeu du corpus et `driver-nightly.yml` n'ont jamais tourné sur GitHub ; le critère « `node22-smoke` Linux et Windows » reste ouvert jusqu'au premier passage vert. Vérifié en local : les SHA épinglés de `actions/checkout` (v7.0.1), `actions/setup-node` (v7.1.0) et `actions/upload-artifact` (v7.0.2) sont ceux des tags (`git ls-remote`), et les entrées utilisées existent dans leur `action.yml`. `bundle-smoke.sh` construit dans `driver/.smoke/` (chemins relatifs, pas de `mktemp`) et lit la version de Node par `node --version`, pour que Git Bash ne convertisse aucun chemin vers `bun.exe` et `node.exe`.
  - FXServer 38435 : `tests/fivem/j12-consumer` (`orvexj12`, 6 contrôles) vert sur MySQL 8.4, MariaDB 11.4 et PostgreSQL 17 ; critères runtime de J4 rejoués sur MySQL 8.4 et PostgreSQL 17 (section 12 de `tests/fivem/CHECKLIST.md`).
  - Banc Lua : `tests/benchmark.lua` comparé au tag `v1.3.0` (section 12.5 de la checklist). Deux corrections : `takeMethodColumns` parcourt les colonnes de la ligne et non toutes les méthodes, `decodeRow` ne teste comme binaires que les tables. `findAll` de 1 000 lignes revient à ×1,02 de la 1.3.0 ; les opérations unitaires restent à ×2–3 (environ 0,01 ms de plus par requête).
- Écarts à valider par le mainteneur :
  - Pas de « service containers » GitHub ni de matrice d'intégration par serveur : les serveurs ont besoin de la CA générée dans le job et d'options TLS en ligne de commande (impossibles dans `services:`), et la suite de conformance compare les serveurs entre eux. Les sept conteneurs tournent sur un seul runner via `compose.yml`, comme depuis J2.
  - Le job `bundle-fresh` n'est pas séparé : ses étapes restent dans le job `driver` (nom inchangé), pour ne pas casser un contrôle obligatoire déjà déclaré dans la protection de branche ni `dependabot-auto-merge.yml`.
  - Images épinglées directement dans `compose.yml` (`image: mysql:8.4@sha256:…`) et non dans un `images.env` : même effet, un fichier de moins, et Dependabot sait lire un fichier compose.
  - `orvex_slow_query_ms` vaut 0 par défaut (désactivé) ; `mysql_slow_query_warning` d'oxmysql (200 ms par défaut) n'est pas repris.
  - Seuil de couverture des fonctions à 60 % par fichier : Bun compte dans `postgres/auth/one-at-a-time.ts` un rappel qu'il ne voit jamais exécuté (3 fonctions, 66,7 %).
  - Performance côté Lua (R9, section 12.5 de la checklist) : les opérations unitaires d'un modèle sont à ×2–3 de la 1.3.0 (`find` ×2,31, `update` ×3,00, `upsert` ×3,28) et une transaction de 2 opérations à ×4,23, pour environ 0,01 ms de plus par requête (enveloppe du pont, contrôle des paramètres, lexer des tables écrites, dialecte). Ces chiffres deviennent la référence 2.0 : régression acceptée sous réserve de l'accord du mainteneur.
  - `core/model/instance.lua` (436 lignes) reste au-delà de la limite de 400 lignes après J12 : découpage prévu en J13 (voir ses points).
  - Non faits : l'enchaînement PREPARE + EXECUTE de MariaDB (le banc FXServer de J9 est à 1,098, sous la limite de 1,10 ; décidé sur ce seul rapport, alors que le banc Lua ci-dessus montre le surcoût côté Lua, que cet enchaînement ne réduirait pas) et l'option du type `require_auth` de libpq (§3.3) ; le critère « lag p99 < 5 ms » de J4 reste ouvert (section 12.3 de la checklist).

### J13 : documentation (7–10 j)

Voir §7. ✅ Critères : `bun run check:i18n`, `typecheck`, `build` verts dans `docs/` ; `lib/types/orvexorm.d.lua` à jour (dialecte, `conflict`, sessions, `OrvexDbError`).

Points relevés en J12 : documenter `orvex_slow_query_ms` (guide de connexion ; dire qu'un littéral écrit dans du SQL brut apparaît dans l'extrait, sauf les mots de passe des formes `IDENTIFIED BY`, `PASSWORD(…)` et `PASSWORD '…'`), les champs `latency` (par type d'appel, `maxMs` depuis le démarrage, `commit`/`rollback` non mesurés) et `statements` de `stats()`, et revoir le tableau « Performance » du README, qui donne encore les temps de la 1.x (voir la section 12.5 de `tests/fivem/CHECKLIST.md`). Découper `core/model/instance.lua` (436 lignes) : les aides de colonnes de classe et de méthode dans `core/model/instance_columns.lua`.

Points relevés par la revue J9 : `docs/docs/api/orm.md:232` et sa copie EN citent encore `OrvexMySQLDriver` ; le guide de migration explique que `ORM.rawExec` d'un `INSERT` sur PostgreSQL demande `RETURNING`, et qu'un pilote personnalisé lève `OrvexDriver.newError("QUERY_TIMEOUT" | "COMMIT_UNKNOWN", …)` quand sa requête a pu s'appliquer.

- Réalisé (2026-11-22) :
  - Nouvelles pages FR puis EN (même structure `##`/`###`, `bun run check:i18n` vert) : `guides/connection.md` (« Connexion et TLS » : formats URL et clé=valeur, options, politique TLS et modes, `verify-ca` + `sslrootcert`, `caching_sha2_password` et `require` (ADR 0003), activer TLS sur les trois serveurs, Docker, authentification, pool et démarrage, convars, `set` jamais `setr`/`sets`, délais et annulation, `orvex_slow_query_ms` et ses limites, `info()`/`stats()` avec `latency` et `statements`, frontière de confiance, XAMPP), `guides/databases.md` (versions, types renvoyés, écarts : accents, casse des identifiants et des clés primaires en PG, `ON DUPLICATE KEY`, SQL brut, `??`, refus, DDL, passage MySQL → PostgreSQL), `guides/errors.md` (forme d'`OrvexDbError`, `pcall` et `OrvexDriver.errorCode`, tous les codes du §2.4 et les codes Lua), `migration-2.0.md` (les 11 points du §7.2 et les ruptures de `## [Non publié]`).
  - Pages revues : installation (sans oxmysql), introduction, premiers pas (`ORM.ready`, erreurs), transactions (pilote atomique, erreurs levées, transfert par transaction interactive pour PG), migrations, CRUD, query builder et builder (`??`, `lockForUpdate`), référence `orm.md` (`ORM.interactive`, `ready`, `dialect`, `serverInfo`, `binary`, contrat `run`, `OrvexMySQLDriver` retiré, paramètres nommés refusés, `RETURNING`). `docusaurus.config.ts` : description sans oxmysql. Barre latérale : les quatre nouvelles pages.
  - README (installation 2.0, compatibilité, types par base, tableau « Performance » aux temps 1.3.0 / 2.0 de la section 12.5 de la checklist, « Nouveautés 2.0 »), CONTRIBUTING (pilote), CHANGELOG (en-tête 2.0 et lien vers le guide, entrée « Documentation 2.0 », entrées qui citaient mysql-async comme pilote réécrites), CLAUDE.md (faits du projet ; fichier ignoré par git, donc local).
  - `core/model/instance.lua` découpé (436 → 273 lignes) : état privé des lignes, colonnes nommées comme une méthode, `toTable`/`getAttribute`, `decodeRow`, `newClass`, `wrap` dans `core/model/instance_columns.lua` (`OrvexModelInstanceColumns`, manifeste et `.luacheckrc`). Test d'abord : `tests/test_fivem_globals.lua` exige la nouvelle globale.
  - `lib/types/orvexorm.d.lua` était déjà à jour (dialecte, `conflict`, sessions, `OrvexDbError`). `getAttribute` et `toTable` étaient déclarés sur `OrvexInstance` dans `core/model/instance.lua` seulement, pas dans `d.lua` : corrigé par la revue J13 ci-dessous.
- Écarts à valider par le mainteneur :
  - Noms de fichiers anglais (`guides/connection.md`, `guides/databases.md`, `guides/errors.md`), comme les autres pages, au lieu de `guides/connexion.md` ; `migration-2.0.md` à la racine des docs, dans « Pour commencer ».
  - `docs/src/pages/index.tsx` et ses traductions `docs/i18n/en/code.json` citent encore oxmysql et mysql-async (page d'accueil, hors du périmètre autorisé) : à revoir avec la page d'accueil.
  - `## [Non publié]` n'est pas renommé en `## [2.0.0]` (J14, à la release) ; les entrées historiques qui parlent d'oxmysql comme source de compatibilité (forme clé=valeur, isolation) restent.

- Revue J13 appliquée (2026-11-22) :
  - Guide de migration (§5) : le conseil `timezone=utc` est retiré. Le pilote ne règle aucun `time_zone` de session sur MySQL et MariaDB ; l'option change seulement la conversion d'une date sans fuseau en millisecondes (et le `TimeZone` de session sur PostgreSQL), et `Serializer.decode` reformate ces millisecondes en heure locale. Avec `utc` sur une machine hors UTC, un modèle relirait chaque date décalée et la réécrirait décalée. Le guide et la ligne `timezone` de « Connexion et TLS » demandent `local` avec les modèles. Une option UTC pour les modèles demanderait `os.date("!…")` dans `Serializer.decode`, avec un test d'abord : non fait.
  - Transactions : `OrvexORM.transaction` renvoie `false, false, "query N failed: QUERY_TIMEOUT: …"` (ou `CONNECTION_LOST`) quand le délai ou la connexion lâche pendant une requête du lot (l'erreur porte `index`) ; la mise en garde ne liste plus comme levés que `CONNECT_FAILED` (disjoncteur compris), `POOL_TIMEOUT`/`POOL_BUSY` avant le lot, `COMMIT_UNKNOWN` et `DRIVER_UNRESPONSIVE`, comme `errors.md`.
  - `errors.md` : `message` ne contient jamais de paramètre lié, mais un `QUERY_TIMEOUT` cite les 80 premiers caractères du SQL ; ne jamais envoyer `err.message` ni `tostring(err)` à un client. Même correction sur `OrvexDbError.message` dans `d.lua`.
  - `connection.md` : sur un socket local, le `sslmode` est ignoré avec un avertissement. `orm.md` : l'exemple de pilote qui journalise passe par `OrvexLogger.excerpt(sql)` (extrait masqué) au lieu du SQL brut.
  - `instance_columns.lua` : `newClass` et `wrap` lèvent `[OrvexORM] instance_columns: install() must run before newClass/wrap` tant que `install` n'a pas tourné (sinon les colonnes nommées comme une méthode masqueraient la méthode sans bruit). Test d'abord dans `tests/test_core_model_instance.lua` (copie neuve du module : refus avant `install`, colonne `update` lue par `getAttribute` après).
  - `lib/types/orvexorm.d.lua` déclare `OrvexInstance` (méthodes publiques, `getAttribute`, `toTable`) ; `core/model/instance.lua` ne garde que les champs privés. CHANGELOG : message de migration cité avec « on the database server ».
  - À trancher par le mainteneur : la section Stack du `CLAUDE.md` du dépôt a été réécrite en J13 sans accord noté (fichier ignoré par git, donc local) : à confirmer ou annuler. `POST_CFX.md` (ignoré par git aussi) cite encore oxmysql et mysql-async six fois : laissé hors de J13, à mettre à jour ou à retirer avec la release.

### J14 : RC et release (3–4 j + bêta)

- `2.0.0-rc.N` (`release.yml` gère déjà les préversions ; `build.ts` accepte la forme `-rc.N`). Soak de 24 h (50 requêtes/s, mélange lecture/écriture/sessions). Checklist manuelle (§6.5) sur MariaDB/XAMPP, MySQL 8 distant TLS, PostgreSQL, Linux et Windows. Testeurs : au moins un serveur par base.
- Release selon CLAUDE.md : `version '2.0.0'`, rebuild de `dist/`, `## [2.0.0]`, commit `chore(release): 2.0.0` sur `main`, tag `v2.0.0`. Aucun push sans demande explicite.
- RC préparée (2026-11-22), sans tag ni push :
  - `fxmanifest.lua:6` : `version '2.0.0-rc.1'` ; `dist/orvex-driver.js` reconstruit (en-tête et garde Node en `2.0.0-rc.1`, deux builds identiques).
  - CHANGELOG : `## [Non publié]` devient `## [2.0.0-rc.1] - 2026-11-22` (date à ajuster au jour du tag), précédé d'une section `## [Non publié]` vide, comme le prévoit CONTRIBUTING.md. Le préfixe « Travaux 2.0 en cours » des entrées est retiré ; la phrase « la version du manifeste passe à `2.0.0-dev` » aussi.
  - Docs : le libellé de version reste `1.3.0`, la dernière section `## [X.Y.Z]` stable du CHANGELOG (`orvex-version.ts` ignore les préversions) ; il passera à `2.0.0` avec la release. Remplacé par la revue ARGUS A-06 : la doc courante s'appelle « 2.0 (préversion) » et la 1.3.0 est une version figée de la doc.
  - `tests/test_release.lua` : ligne 6 du manifeste, règle de tag de `release.yml`, section datée du CHANGELOG juste après `[Non publié]` (sauf version `-dev`), libellé des docs (même règle `RELEASED_SECTION` que `orvex-version.ts`, vérifiée dans le script, et section datée), bundle reconstruit pour la version du manifeste, chemins du manifeste tous dans le paquet et aucun sous `driver/`.
  - `[Non publié]` vide n'est exigé que sur le commit tagué : `test.yml` passe `ORVEX_RELEASE_TAG` (nom du tag, vide hors tag) à la suite, qui vérifie alors que le tag vaut `v` + la version du manifeste et que `[Non publié]` n'a aucune ligne non vide (titre `###` ou puce). Revue J14 : la première version exigeait `[Non publié]` vide à chaque push dès que le manifeste quittait `-dev`, ce qui aurait cassé la CI à la première correction de la bêta (CONTRIBUTING.md demande justement d'y ajouter les entrées). Pendant la bêta, le manifeste reste en `2.0.0-rc.N` et les corrections vont dans `[Non publié]` ; la `rc.N+1` les y prend.
  - Release finale (décision J14) : `## [2.0.0]` reprend tout le contenu de `## [2.0.0-rc.N]` et de `[Non publié]`, fusionné sous les mêmes titres (Changements cassants, Ajouts, Corrections), et les sections `-rc.N` sont retirées du CHANGELOG ; les notes des préversions restent sur leurs pages GitHub. Le guide de migration et le README renvoient au CHANGELOG pour le détail de la 2.0 : ils doivent tomber sur une section stable qui se lit seule. Règle reportée dans CONTRIBUTING.md (« Publier une version », étape 3).
  - `release.yml` rejoué à blanc sur une copie de l'arbre : contrôles du tag `v2.0.0-rc.1` (version, section du CHANGELOG), paquet `orvexorm-2.0.0-rc.1.zip` avec `dist/orvex-driver.js` et sans `driver/` ; ce paquet, installé tel quel dans FXServer 38435, passe `orvexj7`, `orvexj8` et `orvexj12` sur MySQL 8.4, MariaDB 11.4 et PostgreSQL 17.
- Reste au mainteneur (voir le registre « Questions ouvertes avant 2.0.0 » en tête de ce plan) : poser le tag `v2.0.0-rc.1` et le pousser (`release.yml` publie alors une préversion GitHub), fixer la durée de la bêta, le soak de 24 h, la checklist §6.5 sous Windows et XAMPP, le banc avec latence simulée (J4, J9) et les points « à trancher » de J13.
- **Tranché le 2026-11-22 (registre, point 2, revue ARGUS A-06)** : docs versionnées, la 1.3.0 figée sous `/docs/1.3.0/`. Constat d'origine, gardé pour l'historique : `deploy-docs.yml` se déclenche sur un push de `main` qui touche `docs/**` ou `fxmanifest.lua`, ce que fait ce commit (et le site se redéploie à chaque push de ce type pendant la bêta). Pousser publie donc sur GitHub Pages la documentation 2.0 (pilote intégré, FXServer ≥ 12913, plus d'oxmysql) avec le libellé de version `1.3.0`, puisque `orvex-version.ts` ignore les préversions, alors que la 1.3.0 reste la seule version stable : un utilisateur de la 1.3.0 lirait une doc qui ne correspond pas à sa version sous un libellé qui dit le contraire. Trois options : retenir le déploiement des docs jusqu'à la 2.0.0 (désactiver `deploy-docs.yml` dans GitHub avant de pousser) ; afficher la préversion (`2.0.0-rc.1`) dans le libellé pendant la bêta ; ajouter un bandeau « bêta 2.0 » qui renvoie à la doc de la 1.3.0. Aucune n'est appliquée ici (`docs/src/pages` et `docs/static` ne sont pas touchés).
- Pendant la bêta, la page Installation et le README (« Télécharge la dernière release ») pointent vers `https://github.com/slayercode1/orvexOrm/releases`, la liste complète, pas `/releases/latest`. Cette liste affiche la `rc.1` en tête, mais GitHub marque la 1.3.0 comme « Latest » (le badge et la redirection `/releases/latest` ignorent les préversions) : « la dernière release » est ambigu tant que la bêta dure.

---

## 5. Risques et parades

| # | Risque | Prob. | Impact | Parade | Jalon |
|---|---|---|---|---|---|
| R1 | `lib/import.lua` exécute le `.js` dans chaque consommateur | Certaine sans action | Critique | Filtre `.lua` + test | J0 |
| R2 | Pont : types perdus (trous, int64, binaire), rejet de promesse illisible | Moyenne | Critique | Spike S1, enveloppe, `paramAt`, entiers > 2^53 en chaîne, `ORM.binary` | J0, J4 |
| R3 | Fuites au redémarrage ou thread Lua bloqué à vie | Moyenne | Élevé | Arrêt synchrone, chien de garde Lua, test des 20 redémarrages | J4 |
| R4 | `caching_sha2` full auth sans TLS en local (MySQL 8 juste redémarré) | Moyenne | Critique | Chemin RSA OAEP obligatoire, testé en J2 | J2 |
| R5 | Event loop partagée bloquée (gros résultats, pbkdf2, handshakes en rafale) | Moyenne | Élevé | `maxRows`/`maxResultBytes`, pbkdf2 async, connexions une par une, mesure loop | J3–J4 |
| R6 | Dates décalées (fuseau DATETIME différent d'oxmysql ; écriture UTC `helpers.lua:51` vs lecture locale) | Élevée | Élevé | `timezone=local` par défaut, tests `time_zone` serveur ≠ Node, option `utc` documentée | J3 |
| R7 | Cache mal invalidé sur PG (`writtenTables` et `"ident"`) | Élevée si oublié | Élevé | Motif élargi, tests par dialecte en tête de J7 | J7 |
| R8 | « Local » contourné (DNS, formes d'adresse) → mot de passe hors TLS | Faible | Critique | Normalisation, `lookup` limité, contrôle `remoteAddress` | J1–J2 |
| R9 | Débit inférieur à oxmysql (préparation = 2 allers-retours, LRU qui rate sur les `IN`) | Moyenne | Moyen | PG sans nom (1 aller-retour), mesure du taux de succès, paliers d'`IN`, enchaînement MariaDB | J4, J12 |
| R10 | PG en retard alors que la 2.0 l'exige | Moyenne | Élevé | J5 démarre dès J2, en parallèle de J3/J4 | J5 |
| R11 | Confusion de comptes sur PG (`LOWER` en lecture, unicité sensible à la casse) | Moyenne | Élevé | `UNIQUE (LOWER(col))` généré, introspection qui signale les unicités sans `LOWER`, doc | J8 |
| R12 | Studio : mise à jour de masse sur PG sans `LIMIT` | Moyenne | Élevé | PK vérifiée côté serveur, contrôle `affectedRows ≤ 1` | J11 |
| R13 | Contamination LGPL (code oxmysql recopié) | Faible | Élevé | Écrire depuis la doc officielle des protocoles, ne pas ouvrir oxmysql pendant l'écriture des modules équivalents | tous |
| R14 | Pas de FXServer en CI | Certaine | Moyen | Shim FiveM sous Node, checklist manuelle, nocturne optionnel protégé | J12 |
| R15 | Estimation dépassée | Moyenne | Moyen | Surface de protocole réduite (§3), fuzz lourd en nocturne, pas de critère « octet pour octet » | tous |

---

## 6. Tests et CI

### 6.1 Lua (harness, mocks)

- Les nouvelles suites utilisent `require("tests.support.harness")` et `T.finish()`. Ajout de `T.sql(actual, expected)` où `expected` est une chaîne ou `{ mysql = …, postgres = … }`.
- `tests/support/dialects.lua` (`each(fn)`, `golden(zone)`), `tests/support/driver_mock.lua`.
- Suites de génération SQL pure (`test_query`, `test_builder_sql`, `test_migration_schema`, `test_dialect`) : sous les deux dialectes, comparaison exacte aux goldens. Suites de comportement : MySQL, plus des suites PG ciblées (`test_dialect_postgres.lua`, `test_dialect_mariadb.lua`). On évite de doubler la maintenance de 30 suites.
- Nouvelles suites : `test_sql_lexer.lua` (corpus piégeux + fuzz à graine fixe), `test_driver_bridge.lua` (enveloppes, chien de garde, `DRIVER_NOT_LOADED`, entiers > 2^53).
- Commande CI : une seule passe, `for f in tests/test_*.lua; do lua "$f" || echo "FAIL $f"; done`. Les suites de génération SQL comparent les deux dialectes dans la même passe ; la passe `ORVEX_DIALECT=postgres` prévue ici a été retirée à la revue J9, aucune suite ne lisant la variable.

### 6.2 Pilote (bun test)

- Unitaires : parseurs, framing (découpage à chaque octet), SCRAM (RFC 7677), scramble native et caching_sha2, `isLocalHost`, `paramAt`, placeholders, décodeurs, sessions avec horloge simulée.
- Faux serveur pour les trames hostiles.
- Conformance : mêmes scénarios sur les 6 serveurs, égalité sémantique par type.
- Intégration lancée sous **Node 22** contre `dist/orvex-driver.js` avec le shim FiveM (`node` sert de runtime, aucun npm).

### 6.3 Rejeu du corpus SQL Lua sur de vrais serveurs

`tests/support/sql_corpus.lua` (activé par `ORVEX_SQL_CORPUS=path`) écrit chaque entrée de `Mock.log` en JSON ligne. `driver/tests/integration/corpus.test.ts` l'exécute dans une transaction annulée sur un schéma de fixtures, pour chaque dialecte, y compris le SQL du Studio. Le schéma d'une suite vient des modèles qu'elle déclare (types déclarés), pour que PG aille jusqu'au typage des paramètres. Seul moyen de détecter une erreur de syntaxe ou de typage PG produite par le cœur Lua.

### 6.4 Workflows

- `test.yml` : inchangé sur le fond (une passe, voir §6.1).
- `driver.yml` (nouveau, `permissions: contents: read`, Actions épinglées par SHA complet avec version en commentaire) : `unit`, `bundle-fresh`, `node22-smoke` (ubuntu et windows), `integration` en matrice (mysql 8.0, 8.4, mariadb 10.4, 11.4, postgres 14, 17 ; images épinglées par digest dans `driver/tests/docker/images.env`). Les conteneurs sont lancés par `docker run` après génération d'une CA dans `$RUNNER_TEMP` ; les tests « distants » visent l'IP du conteneur sur le bridge. `timeout-minutes: 15`, `fail-fast: false`. `bundle-fresh` est un check obligatoire (l'auto-merge Dependabot en dépend).
- `dependabot.yml` : écosystème `bun` sur `/driver` (cooldown 7, regroupement comme `/docs`).
- Nocturne optionnel FXServer avec `CFX_LICENSE_KEY` : uniquement `schedule`/`workflow_dispatch` sur `main`, dans un environment protégé, jamais sur une PR de fork ni `pull_request_target`.

### 6.5 Checklist manuelle FXServer (`tests/fivem/CHECKLIST.md`, à chaque RC)

1. `ensure orvexorm` : version, dialecte, TLS ou non.
2. Ressource exemple via `import.lua` : CRUD, relations, migrations, sessions.
3. Base démarrée après `orvexorm`.
4. Arrêt d'une ressource consommatrice en pleine session ; `restart orvexorm` pendant des Await.
5. Studio : lecture et édition sur MariaDB et PG.
6. Distant TLS : auto-signé refusé, accepté avec le réglage.
7. Windows (txAdmin) : CA système, fuseau.

---

## 7. Documentation et migration 1.x → 2.0

### 7.1 Pages (FR d'abord, puis EN avec la même structure `##`/`###`)

- À réécrire : `installation.md`, `getting-started.md`.
- Nouvelle : `guides/connexion.md` (URL des trois bases, TLS local/distant, auto-signé avec `verify-ca` + `sslrootcert`, pool, timeouts, socket, XAMPP, `set` uniquement : jamais `setr` ni `sets` pour les convars sensibles, `orvex_studio_token` compris).
- À compléter : `guides/transactions.md` (interactive, 30 s, rollback à l'arrêt), `guides/migrations.md` (ENUM, RENAME COLUMN MariaDB 10.4, index globaux PG), `guides/query-builder.md` (casse, `conflict`, `??`), `guides/studio.md` (PG), page « Bases de données » (écarts : accents, identifiants sensibles à la casse en SQL brut PG, `ON DUPLICATE KEY` réagit à toute clé unique).
- Page des codes d'erreur.
- Frontière de confiance : toute ressource serveur peut appeler `exports.orvexorm:query` (même posture qu'oxmysql, commit cc8a03c) ; isolation garantie entre ressources pour les sessions et les quotas.
- README revu avec `redaction-humaine-aaa-pro`.

### 7.2 Guide `migration-2.0.md`

Tableau avant / après :
1. **Prérequis** : FXServer ≥ 12913, Node 22. Sinon rester en 1.x.
2. **Pilotes** : retirer `ensure oxmysql` si plus rien ne l'utilise. S'il reste (ESX, QBCore, Qbox), deux pools coexistent : vérifier `max_connections`. Une transaction ne peut pas mêler oxmysql et OrvexORM.
3. **Convars** : `orvex_connection_string` (repli `mysql_connection_string`), `orvex_transaction_isolation_level` (repli `mysql_transaction_isolation_level`). Ignorées : `mysql_slow_query_warning`, `mysql_debug`, `mysql_ui`, `mysql_log_size`, options d'URL `multipleStatements`, `charset`, `namedPlaceholders`.
4. **TLS** : base dans un autre conteneur, sur le LAN ou en IP privée sans TLS → refusée ; comment activer TLS sur MariaDB/MySQL/PG.
5. **Types** : booléens inchangés ; BLOB en chaîne (au lieu d'un tableau d'octets) ; BIGINT > 2^53 en chaîne ; DECIMAL en chaîne ; dates en ms, fuseau local.
6. **Résultats** : `update`/`delete` comptent les lignes trouvées ; `insertId = 0` → `nil` ; erreurs levées (table avec `code`) au lieu de `nil` ; comparer `err.code`, pas le texte.
7. **SQL brut** : `@name` refusés ; requêtes multiples refusées ; binds typés (ex. `LIMIT ?` avec un flottant refusé) ; sur PG, `?` réécrit en `$n`, `??` pour un `?` littéral, fonctions MySQL non traduites ; entiers > 2^53 convertis en chaîne.
8. **API** : `Adapter.new(driver)` personnalisé et `allowNonAtomicTransactions` changent ; `ORM.introspect` et le Studio renvoient la forme normalisée ; `orvex_query_timeout` s'applique partout ; tout appel à la base exige un thread.
9. **Ruptures déjà dans `## [Non publié]`** (préfixe `[OrvexORM]`, `where` vide refusé, dates relues en chaîne…), reprises ici.
10. **Casse et relations** : sur PG, une colonne `string` se compare sans casse (`LOWER()`, `ILIKE`) ; les jetons, clés API, hachages et licences doivent être déclarés `exact_string`. Les callbacks de `whereHas`, `include` et `countByRelation` contrôlent les valeurs contre les types du modèle lié (`q:where("user_id", "5")` sur un champ `number` est refusé). `conflict` d'un upsert : tableau obligatoire, et sur MySQL la cible n'est pas imposée (ne pas passer de clé venue d'un client). Une instance créée sans id (table sans `AUTO_INCREMENT`) ne peut pas être mise à jour sans clé explicite.
11. **Passer de MySQL à PostgreSQL** : ce que l'ORM couvre, ce que le SQL brut doit adapter, `UNIQUE (LOWER(col))` ; un `enum` devient `VARCHAR` + `CHECK (col IN (…))` sur PG et respecte la casse, alors que l'`ENUM` de MySQL accepte toute casse ; une clé primaire texte reste sensible à la casse sur PG.

### 7.3 CHANGELOG

`## [Non publié]` devient `## [2.0.0] - AAAA-MM-JJ`, avec en tête « Pilote intégré » et les changements cassants ; réécriture des entrées qui citent oxmysql ou mysql-async comme pilotes ; lien vers le guide.

---

## 8. Décisions prises sur les questions ouvertes (2026-11-21)

Validées par le mainteneur :

1. **BLOB** : relu en chaîne Lua (rupture documentée) ; `ORM.binary(s)` pour écrire du binaire.
2. **Fuseau par défaut** : `local`, comme oxmysql ; option `utc` documentée.
3. **`affectedRows`** : lignes trouvées sur les 3 bases ; `changedRows` exposé à part ; changement de sens de `M.update` expliqué dans le guide de migration.
4. **Oracle de test** : `mysql2` et `pg` en devDependencies uniquement, jamais dans le bundle (contrôle CI).
5. **Node 22 en CI** : accepté comme runtime du smoke test, sans npm ; Bun reste l'outil pour tout le reste.
6. **Pas de branche `1.x`** : tout se fait sur `main`. Le tag `v1.3.0` reste la référence des anciens serveurs.
7. **Paramètres nommés `@name`** : supprimés, erreur claire qui renvoie au guide.

Retenues par défaut (proposition du plan, modifiables avant le jalon indiqué) :

8. **API interactive** : `ORM.interactive(fn, opts)`, retour `(ok, valueOrCause)` (avant J10).
9. **Égalité insensible à la casse sur PG** : colonnes déclarées `string` uniquement, avec index `LOWER` généré (avant J7).
10. **Valeurs par défaut** : `poolSize` 10, `maxRows` 10 000 (50 000 avant la revue G2 d'A-18), 2 sessions interactives par ressource, `orvex_boot_wait_ms` 60 s (avant J4).
11. **FXServer en CI** : pas de clé de licence en secret ; checklist manuelle `tests/fivem/CHECKLIST.md` à chaque RC (avant J12).

Hypothèses techniques levées par les spikes (pas des décisions) : forme msgpack des tables à trous et des int64 (S1) ; `GetInvokingResource()` depuis `orvexorm` (S1) ; arrêt des dépendantes au `stop orvexorm` (S1) ; DECIMAL en chaîne chez mysql2 (J3) ; errnos MariaDB 4025 et MySQL 3572 (J3) ; `VALUES()` toujours accepté par MySQL 8.4/9.x dans `ON DUPLICATE KEY UPDATE` (J7) ; enchaînement PREPARE/EXECUTE MariaDB (J12) ; reproductibilité de `bun build` (J0).

---

## 9. ADR et glossaire

- `adr/0001-pilote-typescript-maison.md`
- `adr/0002-trois-dialectes-couche-dialect.md`
- `adr/0003-politique-tls.md`
- `adr/0004-convar-chaine-de-connexion.md`
- `adr/0005-bundle-pilote-commite.md`
- `adr/0006-transactions-interactives.md`
- `adr/0007-dates-ms-et-recherche-insensible-casse.md`
- `adr/0008-upsert-cible-de-conflit.md`
- `adr/0009-reecriture-placeholders-dans-le-pilote.md` (arbitrage de ce plan)
- `adr/0010-enveloppe-du-pont-et-erreurs-typees.md` (arbitrage de ce plan)
- `adr/0011-api-getadapter.md` (registre des questions ouvertes, point 3)
- `adr/0012-versions-de-la-doc.md` (registre des questions ouvertes, point 2 ; revue G5)
- `CONTEXT.md` : glossaire.

Ces fichiers sont dans `docs/adr/` et `CONTEXT.md` à la racine du dépôt.
