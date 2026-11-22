# Test complet de OrvexORM 2.0.0-rc.1

Test final de la préversion `2.0.0-rc.1`, fait le 22 novembre 2026 sur le commit `3d7c299` (`main`), sans aucune modification du code. Tout passe, avec une réserve sur l'environnement de test (section 1.2) et deux écarts d'outillage (section 6).

## Bilan

| # | Zone | Contrôle | Résultat |
|---|---|---|---|
| 1 | Pilote | `bun ci` | PASS |
| 1 | Pilote | `bun run typecheck` | PASS |
| 1 | Pilote | `bun run lint` (Biome) | PASS |
| 1 | Pilote | Tests unitaires avec couverture (1 203 tests, 66 fichiers) | PASS |
| 1 | Pilote | Aides du spike S1 (`tests/fivem/spec`, 12 tests, Biome) | PASS |
| 1 | Pilote | Deux builds, même empreinte SHA-256 | PASS |
| 1 | Pilote | `dist/` identique au build, seul fichier suivi | PASS |
| 1 | Pilote | Bundle sans `mysql2` ni `pg` | PASS |
| 1 | Pilote | Smoke test du bundle sous Node 22.23.1 | PASS |
| 1 | Pilote | Intégration (238 tests, 9 fichiers) | PASS au 2e passage (voir 1.2) |
| 1 | Pilote | Conformance (292 tests, 11 fichiers) | PASS |
| 1 | Pilote | Smoke Node 22 contre les bases | PASS |
| 1 | Pilote | Reprise après redémarrage de MariaDB 11.4 et PostgreSQL 17 | PASS |
| 2 | Lua | 51 suites `tests/test_*.lua` | PASS |
| 2 | Lua | luacheck 1.2.0 (0 avertissement, 0 erreur, 166 fichiers) | PASS |
| 2 | Lua | Rejeu du corpus SQL sur les 3 familles (6 serveurs) | PASS |
| 3 | Docs | `bun ci` | PASS |
| 3 | Docs | `bun run check:i18n` | PASS |
| 3 | Docs | `bun run typecheck` | PASS |
| 3 | Docs | `bun run build` (FR et EN) | PASS |
| 4 | FXServer | MySQL 8.4, local | PASS (15/15, deux fois) |
| 4 | FXServer | MariaDB 10.4, local | PASS (15/15, deux fois) |
| 4 | FXServer | PostgreSQL 17, local | PASS (15/15, deux fois) |
| 4 | FXServer | MySQL 8.4 distant, TLS exigé | PASS (15/15, deux fois, `tls=true`) |
| 4 | FXServer | Refus TLS en distant (`TLS_REQUIRED`, `TLS_CERT_INVALID`, `TLS_UNAVAILABLE`) | PASS |
| 4 | FXServer | 20 `restart orvexorm` par base, connexions revenues à la base de départ | PASS |
| 4 | FXServer | Aucun `SCRIPT ERROR` dans la console | PASS |
| 5 | Git | Arbre propre avant ce commit, 28 commits 2.0 depuis `c0ca7d6` | PASS |

## 1. Pilote (`driver/`)

Serveurs Docker de `driver/tests/docker/compose.yml` :

| Service | Version | Port local |
|---|---|---|
| mysql80 | 8.0.46 | 33080 |
| mysql84 | 8.4.13 | 33084 |
| mariadb104 | 10.4.34 | 33104 |
| mariadb114 (TLS) | 11.4.13 | 33114 |
| mariadb114-notls | 11.4 | 33115 |
| postgres14 | 14.25 | 35414 |
| postgres17 | 17.10 | 35417 |

### 1.1 Contrôles statiques, unitaires et build

Les étapes suivent le job `driver` de `.github/workflows/driver.yml`. Les tests unitaires passent avec le seuil de couverture de `bunfig.toml`.

Les deux builds successifs donnent le même fichier :

```text
b8205a1ffe6817265963df79bde1420c9435deb6bd748ff076e9d42c66e13e36  dist/orvex-driver.js
```

C'est aussi le fichier commité : `git diff -- dist/` est vide et `dist/` ne suit que `dist/orvex-driver.js`. Le motif de la CI (`require(`, `import(` ou `from` suivi de `mysql2` ou `pg`, sous-chemins compris) ne trouve rien dans le bundle.

### 1.2 Intégration et conformance

Premier passage de `bun run test:integration` : 231 réussis, 6 ignorés, **1 échec**, `migration replay > postgres17: migrate then rollback (postgres)`, avec `PERMISSION_DENIED (SQLSTATE 42501) must be owner of table orvex_migrations`.

Cause : un reste d'une session précédente dans le conteneur `postgres17`. La table `orvex_migrations` y appartenait au rôle `postgres` (superutilisateur), alors que le test tourne avec `orvex_scram` et supprime ses tables avant de commencer. Elle était vide, avec l'ancienne contrainte `UNIQUE (name)`. Des configurations FXServer du J6 (`j6-pg14.cfg`, `j6-pg17.cfg` du bac à sable) se connectaient en `postgres` : c'est l'origine probable. Le conteneur `postgres14` n'avait pas ce reste.

Ce n'est pas un défaut du code : sur une base créée par `up.sh`, cette table n'existe pas. Après `DROP TABLE orvex_migrations` (en `postgres`, sur les données de test seulement), le second passage donne 232 réussis, 6 ignorés, 0 échec. Les 6 tests ignorés sont ceux du corpus, qui attendent `ORVEX_SQL_CORPUS` (rejoués en 2.3). Le test de migration repasse aussi (6/6) après les runs FXServer, quand `orvex_migrations` appartient à `orvex_scram`.

Le test reste fragile face à une table créée par un autre rôle. Une piste serait de nommer la table de suivi du test à part, ou de signaler ce cas avec un message clair. Rien n'a été changé ici.

`bun run test:conformance` : 292 réussis, 0 échec, sur les sept serveurs. `bun run test:node22` (code de connexion bundlé, exécuté dans `node:22.23.1-alpine`) passe sur tous les cas : sha2 en socket Unix, `verify-full` sur une adresse absente du certificat (`TLS_CERT_INVALID`), `verify-ca` sur cette adresse, `TLS_UNAVAILABLE` sur mariadb114-notls, SCRAM, md5, cleartext sur TLS vérifié, `require`, autre CA, mauvais mot de passe, annulation sur TLS et pool au repos sur PostgreSQL 14 et 17.

`bun run test:recovery` : 2 réussis. MariaDB 11.4 et PostgreSQL 17 redémarrent sous charge, le pilote renvoie un `CONNECTION_LOST` borné puis reprend.

## 2. Lua

Lancé dans `nickblah/lua:5.4` (Lua 5.4.8) :

```bash
for f in tests/test_*.lua; do lua "$f" >/dev/null || echo FAIL $f; done
```

Les 51 suites passent, aucune ligne `FAIL`. `luacheck .` (image `orvex-luacheck:local`, luacheck 1.2.0) : 0 avertissement et 0 erreur sur 166 fichiers.

Rejeu du corpus (plan 2.0 §6.3) : `lua tests/tools/sql_corpus.lua` écrit 985 lignes, dont 320 requêtes MySQL et 344 PostgreSQL ; le reste décrit les modèles. `ORVEX_SQL_CORPUS=../tests/.sql_corpus.jsonl bun test tests/integration/corpus.test.ts` : 12 réussis. Chaque serveur passe les cas dorés et le corpus des suites, dans une transaction annulée : mysql80, mysql84, mariadb104, mariadb114 (dialecte `mysql`), postgres14 et postgres17 (dialecte `postgres`).

## 3. Documentation

Dans `docs/` : `bun ci`, `bun run check:i18n`, `bun run typecheck` et `bun run build` passent. Le build génère les sites FR et EN (24 documents traités par `docusaurus-plugin-llms`), sans lien cassé ni avertissement.

## 4. FXServer réel

### 4.1 Montage

- FXServer build 38435, Node 22, sur Linux (WSL2), lancé avec la clé de licence du poste.
- `orvexorm` installé depuis `git archive HEAD` (copie, pas de lien symbolique), version `2.0.0-rc.1`. Le bundle installé a l'empreinte du build ci-dessus. Pour le cas TLS, la CA de test est copiée dans `orvexorm/certs/ca.pem` (`sslrootcert` est relatif à la ressource).
- `server.cfg` de test : seulement `ensure orvexorm` puis `ensure orvex-rc1-consumer`. oxmysql n'est pas démarré.
- Ressource consommatrice `orvex-rc1-consumer`, écrite pour ce test et gardée hors du dépôt. Elle charge l'ORM par `server_script '@orvexorm/lib/import.lua'`, sans `dependencies { 'orvexorm' }`, pour survivre aux redémarrages d'`orvexorm`. Commandes console : `orvexrc1` (scénario complet), `orvexrc1 conns`, `orvexrc1 ping`.

Scénario `orvexrc1` (15 contrôles) :

1. `ORM.ready` : dialecte, moteur, version, TLS.
2. Migrations : `ORM.migrate()` applique 2 migrations (joueurs avec `t:binary` et clé unique, posts).
3. CRUD : `create` (id généré), `find`, `update` (1 ligne), `delete` (1 ligne), `count`.
4. Query builder : `where` avec opérateur, `whereIn`, `orderBy`/`orderByDesc`, `limit`, `paginate`, `sum`, `pluck`.
5. Relations : `hasMany` et `belongsTo` chargées par `include` (`find` et `findAll`), puis `whereHas(...):count()`.
6. `upsert` sur une clé unique : une mise à jour et une insertion.
7. Aller-retour `ORM.binary` : 12 octets avec `\0`, `\255`, `\r\n`.
8. Codes d'erreur forcés : doublon → `UNIQUE_VIOLATION`, table absente → `UNDEFINED_TABLE`, lus par `OrvexDriver.errorCode`.
9. `ORM.interactive` : commit (lecture `lockForUpdate`, décision, deux écritures), rollback sur erreur Lua, requête en échec suivie de `TX_ABORTED`.
10. Pool au repos (`busy=0`, `waiting=0`) et aucune session ouverte.
11. `ORM.rollback()` annule les 2 migrations, et la table n'existe plus.

Déroulé de chaque run : scénario complet ; ping de l'API du Studio ; comptage des connexions (base de départ) ; 20 `restart orvexorm` à 3 s d'écart ; `orvexrc1 ping` ; nouveau comptage ; scénario complet une seconde fois ; comptage ; `quit`.

L'API du Studio est testée depuis l'hôte après `set orvex_studio_token <64 hex>` et `orvexstudio` : `GET /orvexorm/api/connection` et `GET /orvexorm/api/tables` avec l'en-tête `X-Studio-Token`, puis `GET /orvexorm/api/connection` sans jeton.

Les connexions sont comptées par l'ORM (`orvexrc1 conns`) et, en parallèle, depuis le conteneur : `information_schema.PROCESSLIST` sur MySQL et MariaDB, `pg_stat_activity` sur PostgreSQL, filtrés sur l'utilisateur de la chaîne de connexion.

### 4.2 Résultats par base

| Base | Chaîne de connexion (sans le mot de passe) | Scénario | Studio avec jeton | Studio sans jeton | Connexions : avant / départ / après 20 restarts / après 2e scénario / après `quit` | `SCRIPT ERROR` |
|---|---|---|---|---|---|---|
| MySQL 8.4.13 | `mysql://orvex_sha2@127.0.0.1:33084/orvex_test` | 15/15 puis 15/15 | 200 `{"dialect":"mysql","connected":true}` | 403 `FORBIDDEN` | 0 / 1 / 1 / 1 / 0 | 0 |
| MariaDB 10.4.34 | `mysql://orvex_native@127.0.0.1:33104/orvex_test` | 15/15 puis 15/15 | 200 `{"dialect":"mysql","connected":true}` | 403 `FORBIDDEN` | 0 / 1 / 1 / 1 / 0 | 0 |
| PostgreSQL 17.10 | `postgres://orvex_scram@127.0.0.1:35417/orvex_test` | 15/15 puis 15/15 | 200 `{"dialect":"postgres","connected":true}` | 403 `FORBIDDEN` | 0 / 1 / 1 / 1 / 0 | 0 |
| MySQL 8.4.13 distant, TLS exigé | `mysql://orvex_tlsonly@10.213.84.84:3306/orvex_test?sslrootcert=certs/ca.pem` | 15/15 puis 15/15, `tls=true` | 200 `{"dialect":"mysql","connected":true}` | 403 `FORBIDDEN` | 0 / 1 / 1 / 1 / 0 | 0 |

Pour chaque base, la console affiche 21 fois `[OrvexORM] v2.0.0-rc.1 loaded — ready to use` (démarrage et 20 redémarrages). `orvexrc1 ping` répond `OK 1` juste après les redémarrages, et `stats()` donne `open=1 busy=0 waiting=0 sessions=0` à la fin de chaque scénario. Le nombre de connexions ne bouge pas après 20 redémarrages, et retombe à 0 quand le serveur s'arrête : aucune fuite.

`GET /api/tables` liste les tables de la base, dont des restes des suites de conformance (`conf_*`, `probe`) et des fixtures du Studio J11. C'est attendu sur ces bases de test partagées.

Les seuls avertissements de la console sont les deux journaux `interactive transaction rolled back` (rollback et `TX_ABORTED` voulus par le scénario), le refus `FORBIDDEN` du ping sans jeton, et une ligne `server thread hitch warning` de 150 à 220 ms au démarrage du serveur, propre à FXServer.

### 4.3 Cas distant TLS

Le conteneur `mysql84` est joint par son adresse sur le bridge Docker (`10.213.84.84`), donc vu comme distant. L'utilisateur `orvex_tlsonly` est créé avec `REQUIRE SSL`. Sans `sslmode`, la politique distante applique `verify-full`, avec la CA de test (le certificat nomme cette IP) : connexion acceptée, `tls=true`.

Trois démarrages courts avec `orvexrc1 ping` vérifient les refus :

| Chaîne | Attendu | Obtenu |
|---|---|---|
| `…@10.213.84.84:3306/orvex_test?sslmode=disable` | `TLS_REQUIRED` au chargement | `TLS_REQUIRED`, avec le conseil `verify-ca` + `sslrootcert` |
| `…@10.213.84.84:3306/orvex_test` (sans CA) | `TLS_CERT_INVALID` | `TLS_CERT_INVALID (SELF_SIGNED_CERT_IN_CHAIN)`, nouvelle tentative différée de 300 s |
| `mysql://orvex_native@10.213.84.115:3306/orvex_test` (MariaDB sans TLS) | `TLS_UNAVAILABLE` | `TLS_UNAVAILABLE`, nouvelle tentative différée de 300 s |

Aucun `SCRIPT ERROR` dans ces trois runs.

Limite : la consigne demandait un nom d'hôte non local. Sans droits `sudo`, impossible d'ajouter un nom dans `/etc/hosts`, et le certificat de test ne nomme que `localhost` et des IP. Le test passe donc par une adresse IP distante. Un vrai nom DNS reste à vérifier avec un certificat qui le porte (checklist manuelle §6.5).

### 4.5 Banc `big(n)` (garde-fou d'A-18, revue G2)

FXServer 38435, MySQL 8.4 local (`127.0.0.1:33084`), ressource `tests/fivem/big-bench` (`orvexbig 1000 5000 10000 10001`) : lecture de `n` lignes étroites (`id`, chaîne de 10 caractères, entier) par `ORM.raw`, avec un thread `Wait(0)` qui mesure le tick le plus long pendant l'appel. Serveur sans joueur : un tick à vide dure environ 52 ms.

| `n` | `maxRows` | Durée de l'appel | Tick le plus long | Mémoire Lua |
|---|---|---|---|---|
| 1 000 | 10 000 (défaut) | 29 ms | 54 ms | +0,4 Mo |
| 5 000 | 10 000 (défaut) | 45 ms | 52 ms | +1,8 Mo |
| 10 000 | 10 000 (défaut) | 46 à 81 ms | 53 à 80 ms | +3,4 Mo |
| 10 001 | 10 000 (défaut) | `RESULT_TOO_LARGE` | 52 ms | 0 |
| 20 000 | 50 000 | 69 ms | 74 ms | +7,0 Mo |
| 50 000 | 50 000 | 147 ms | 146 ms | +16,8 Mo |

Avec le nouveau défaut, la pire lecture acceptée reste sous un tick et demi. L'ancien défaut laissait passer une lecture qui gelait le serveur près de trois ticks. L'avertissement de 20 000 lignes est bien écrit, avec le nom de la ressource.

### 4.6 Retour 2.0 → 1.3.0 (garde-fou d'A-21, revue G5)

Essai de la procédure « Revenir à la 1.3.0 » du guide de migration (section 12), le 2026-11-22, sur le conteneur `mysql84` (MySQL 8.4.13, base vide `orvex_rbtrial`, utilisateur `orvex_native`, `127.0.0.1:33084`), avec FXServer 38435. Ressource d'essai : `tests/fivem/rollback-1.3.0/` (seules les API communes à la 1.3.0 et à la 2.0).

1. **2.0** (arbre de travail, `set orvex_connection_string`) : `rbt_setup` applique `rbt_001_items` (lot 1), écrit deux lignes (`épée`, `bouclier`, avec un booléen et `timestamps`), puis `rbt_002_tags` (lot 2) et une ligne dans `rbt_tags`.
2. **Bascule** : `orvexorm` remplacé par `git archive v1.3.0`, oxmysql 2.14.3 (release GitHub, sha256 de l'archive `f6db8f61…f7872`) ajouté, `set mysql_connection_string`, `ensure oxmysql` puis `ensure orvexorm`.
3. **1.3.0** :

| Commande | Résultat |
|---|---|
| `rbt_migrate` | 0 migration appliquée : l'historique de la 2.0 est repris sans conversion |
| `rbt_check` | 2 migrations (lots 1 et 2), aucune ligne `batch <= 0`, les 2 lignes relues (booléens en `boolean`, dates en millisecondes) et la ligne de `rbt_tags` |
| `rbt_write13` | création et mise à jour en 1.3.0 sur les données de la 2.0 |
| `rbt_rollback` | 1 migration annulée (`rbt_002_tags`, le dernier lot) ; `rbt_items` et ses 3 lignes restent |
| `rbt_migrate` | 1 migration réappliquée (`rbt_002_tags`, lot 2) |

4. **Ligne `batch <= 0`** (cas du guide) : avec `rbt_002_tags` passée à `batch = -2`, la 1.3.0 la compte comme appliquée (`rbt_migrate` : 0) et ne l'annule jamais (deux `rbt_rollback` : 1 puis 0, la ligne reste). Le contrôle `SELECT … WHERE batch <= 0` avant de redescendre est donc nécessaire.

Écart trouvé et corrigé dans le guide : les dates d'un modèle reviennent en millisecondes en 1.3.0, en chaîne en 2.0. Non essayé : MariaDB, mysql-async, une migration écrite avec une API 2.0 (`t:binary`, `schema:raw` par dialecte). Point 16 du registre fermé.

### 4.4 Arrêt

Comme dans les runs précédents, FXServer finit par une erreur de segmentation au `quit`. C'est le défaut connu de l'artefact : il survient après l'arrêt des ressources, et les comptages pris après `quit` montrent toutes les connexions fermées.

## 5. Git

`git status` est propre avant ce commit. Aucun tag `v2*` n'est posé. `HEAD` = `3d7c29919407f27b8705564a75f97ec2f97913e8`.

Les 28 commits 2.0 depuis `c0ca7d6` (du plus récent au plus ancien) :

```text
3d7c299 fix(release): apply the J14 review (2.0 J14)
7003cec chore(release): prepare 2.0.0-rc.1 (2.0 J14)
ba43536 fix(docs): apply the J13 review (2.0 J13)
f9702ec docs: document OrvexORM 2.0 and add the migration guide (2.0 J13)
88b93ee fix(driver): apply the J12 review (2.0 J12)
74842c1 feat(driver): harden logs, stats and CI (2.0 J12)
b5bafb8 fix(studio): apply the J11 review (2.0 J11)
72393dd feat(studio): speak MySQL, MariaDB and PostgreSQL in the Studio (2.0 J11)
bc8503d fix(driver): apply the J10 review (2.0 J10)
530ae4c feat(driver): add interactive transactions with ORM.interactive (2.0 J10)
27ee6c8 fix(driver): apply the J9 review (2.0 J9)
9ae0fe2 feat(driver): switch the ORM to its own driver and drop oxmysql/mysql-async (2.0 J9)
6444fc7 test(driver): tolerate early timers in the timeout conformance tests (2.0 J8)
1a43a54 fix(migration): apply the J8 review (2.0 J8)
8ca68c4 feat(migration): write DDL, migrations and introspection through the dialect (2.0 J8)
3d03040 docs(plan): record the J7 gate on FXServer after the review (2.0 J7)
cd79a4a fix(dialect): apply the J7 review (2.0 J7)
5435166 feat(dialect): route models, builder, relations and transactions through the dialect (2.0 J7)
236edd2 fix(dialect): apply the J6 review before wiring the core (2.0 J6)
0aebb78 feat(dialect): add the Dialect layer, golden SQL and adapter.dialect (2.0 J6)
25b7e25 feat(lexer): add the dialect-aware SQL lexer and the MySQL capture net (2.0 J6)
6f7ae4d test(driver): poll instead of fixed sleeps in PostgreSQL idle-message tests (2.0 J5)
c9b073a fix(driver): close PostgreSQL connections on mid-answer errors and apply the J5 review
e08b157 feat(driver): add the PostgreSQL driver (2.0 J5)
2c769da feat(driver): add connection pool, exports and Lua driver contract (2.0 J4)
21c9666 feat(driver): add MySQL/MariaDB queries, types, errors and timeouts (2.0 J3)
7ea7e74 feat(driver): add MySQL/MariaDB transport, handshake and authentication (2.0 J2)
3f3a8fa feat(driver): add connection configuration and TLS policy (2.0 J1)
```

## 6. Écarts et points ouverts

- **Version de Bun** : `driver/package.json` déclare `bun@1.4.4` (comme la CI), mais le poste a Bun 1.3.4. Tout passe en 1.3.4, et l'empreinte du bundle est identique à celle de `dist/` commité. La CI en 1.4.4 reste la référence.
- **Reste dans `postgres17`** : la table `orvex_migrations` du rôle `postgres` faisait échouer un test d'intégration (section 1.2). Elle a été supprimée de la base de test. Aucun défaut du code.
- **Nom d'hôte distant** : testé par IP, faute de nom DNS dans le certificat de test (section 4.3).
- **Non couvert ici** : les jobs GitHub encore jamais lancés (jambe Windows de `node22-smoke`, `driver-nightly.yml`), le soak de 24 h, et la checklist manuelle §6.5 sur XAMPP et Windows.
