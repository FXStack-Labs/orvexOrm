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

## 7. Passage après les corrections ARGUS (23 novembre 2026)

Nouveau passage complet après les corrections du rapport ARGUS (A-01 à A-29, groupes G1 à G5), sur `main` au commit `9e25d03`. Ce commit corrige un défaut de test trouvé pendant ce passage (section 7.3). Rien d'autre n'a changé dans le code.

### 7.1 Bilan

| # | Zone | Contrôle | Résultat |
|---|---|---|---|
| 1 | Pilote | `bun ci`, `bun run typecheck`, `bun run lint` (231 fichiers) | PASS |
| 1 | Pilote | Tests unitaires, 3 passages de suite (1 336 tests, 77 fichiers, 0 échec) | PASS |
| 1 | Pilote | Deux builds, même SHA-256, identique à `dist/` commité | PASS |
| 1 | Pilote | Intégration (244 réussis, 6 ignorés, 0 échec) | PASS (voir 7.3) |
| 1 | Pilote | Conformance (391 tests, 14 fichiers) | PASS |
| 1 | Pilote | Reprise après redémarrage (`test:recovery`, 3 tests) | PASS |
| 1 | Pilote | Smoke du bundle sous Node 22.23.1 (11 cas) | PASS |
| 1 | Pilote | TLS par nom d'hôte sur le bridge Docker (`test:hostname`, 22 tests) | PASS |
| 2 | Lua | 56 suites `tests/test_*.lua`, 3 passages de suite | PASS |
| 2 | Lua | luacheck (0 avertissement, 0 erreur, 178 fichiers) | PASS |
| 2 | Lua | `ORVEX_RELEASE_TAG=v2.0.0-rc.1 lua tests/test_release.lua` (65 contrôles) | PASS |
| 3 | Docs | `bun ci`, `check:i18n` (24 pages), `typecheck`, `build` FR et EN | PASS |
| 4 | FXServer | MySQL 8.4, local | PASS (18/18, deux fois) |
| 4 | FXServer | MariaDB 10.4, local | PASS (18/18, deux fois) |
| 4 | FXServer | PostgreSQL 17, local | PASS (18/18, deux fois), après la correction de 7.3 |
| 4 | FXServer | MySQL 8.4 distant par IP, TLS exigé | PASS (18/18, deux fois, `tls=true`) |
| 4 | FXServer | 20 `restart orvexorm` par base, connexions revenues à la base de départ | PASS |
| 4 | FXServer | `orvexorm status`, API du Studio (200 avec jeton, 403 sans) | PASS |
| 4 | FXServer | Aucun `SCRIPT ERROR` | PASS |
| 5 | Soak | 30 min sur MySQL 8.4, 8 threads | PASS (0 erreur, voir 7.5) |

Versions : Bun 1.4.5 sur le poste (la CI fixe 1.4.4), FXServer build 38435. Empreinte du bundle :

```text
4efc33ed7e1b55985ff20a3cde4472587d27fa40546d0629c2011abb3ce3dacb  dist/orvex-driver.js
```

Les 6 tests ignorés de l'intégration sont ceux du corpus, qui attendent `ORVEX_SQL_CORPUS`.

### 7.2 Scénario FXServer

`orvexorm` est installé par `rsync` de l'arbre de travail (sans `.git`, `node_modules`, `docs/build`, `driver/coverage`), avec la CA de test dans `certs/ca.pem`. La ressource consommatrice `orvex-final-consumer`, gardée hors du dépôt, charge l'ORM par `@orvexorm/lib/import.lua`. Le scénario `orvexfinal` compte 18 contrôles :

1. `ORM.ready` : dialecte, moteur, version, TLS.
2. `ORM.migrate()` applique 5 migrations, dont une table pivot à clé primaire composée `(player_id, role_id)` et une table `LONGBLOB` / `BYTEA` écrites par `schema:raw` par dialecte.
3. CRUD : `create`, `find`, `update`, `delete`, `count`.
4. Query builder : opérateur, `whereIn`, `ORM.op`, `orderByDesc`, `limit`, `paginate`, `sum`, `pluck`.
5. Relations : `hasMany` et `belongsTo` chargées par `include` (`find`, `all`), puis `whereHas(...):count()`.
6. `attach` et `detach` sur la table pivot composée : deux `attach` sans erreur (A-01), relecture à 2 lignes, un troisième `attach` en double renvoie `UNIQUE_VIOLATION`, un `detach` ramène la relecture et l'`include` à 1 ligne (cache du pivot invalidé).
7. `upsert` sur une clé unique : une mise à jour et une insertion.
8. Aller-retour `ORM.binary` d'1 Mio par un modèle, plus une valeur avec `\0`, `\255` et `\r\n`.
9. `ORM.interactive` : commit (`lockForUpdate` et deux écritures), rollback sur erreur Lua, `TX_ABORTED` après une requête en échec.
10. Codes d'erreur forcés : `UNIQUE_VIOLATION`, `UNDEFINED_TABLE`, `UNDEFINED_COLUMN`, `SYNTAX_ERROR`, `NOT_NULL_VIOLATION`.
11. Pool au repos et aucune session ouverte.
12. `ORM.rollback()` annule les 5 migrations, et la table n'existe plus.

Déroulé de chaque run : scénario, `orvexorm status`, Studio (`set orvex_studio_token`, `orvexstudio`, puis `curl` depuis l'hôte), comptage, 20 `restart orvexorm` à 3 s d'écart, ping, comptage, scénario une seconde fois, `orvexorm status`, comptage, `quit`. Les connexions sont aussi comptées depuis le conteneur (`information_schema.PROCESSLIST` ou `pg_stat_activity`, filtrés sur l'utilisateur).

| Base | Utilisateur | Scénario | 1 Mio écriture / lecture | Studio avec jeton / sans | Connexions : avant / départ / après 20 restarts / après ping / après 2e scénario / après `quit` |
|---|---|---|---|---|---|
| MySQL 8.4.13 | `orvex_sha2`, `127.0.0.1:33084` | 18/18 puis 18/18 | 299 / 103 ms | 200 / 403 | 0 / 1 / 1 / 1 / 1 / 0 |
| MariaDB 10.4.34 | `orvex_native`, `127.0.0.1:33104` | 18/18 puis 18/18 | 263 / 106 ms | 200 / 403 | 0 / 1 / 1 / 1 / 1 / 0 |
| PostgreSQL 17.10 | `orvex_scram`, `127.0.0.1:35417` | 18/18 puis 18/18 | 248 / 121 ms | 200 / 403 | 0 / 1 / 1 / 1 / 1 / 0 |
| MySQL 8.4.13 distant | `orvex_tlsonly`, `10.213.84.84:3306`, `sslrootcert=certs/ca.pem` | 18/18 puis 18/18, `tls=true` | 311 / 114 ms | 200 / 403 | 0 / 1 / 1 / 1 / 1 / 0 |

Chaque run affiche 21 fois `[OrvexORM] v2.0.0-rc.1 loaded — ready to use`. `orvexorm status` donne un pool `open=1, busy=0, waiting=0`, un disjoncteur fermé et, comme attendu, les seules erreurs forcées par le scénario. Les avertissements de la console sont ceux du scénario (rollbacks voulus, refus `FORBIDDEN` sans jeton) et la ligne connue `server thread hitch warning` au démarrage. FXServer finit toujours par son erreur de segmentation au `quit`, après l'arrêt des ressources (section 4.4).

Le premier essai écrivait le Mio dans une colonne `t:binary` : MySQL a répondu `DATA_TOO_LONG`. C'est le comportement documenté (`t:binary` crée un `BLOB` MySQL, limité à 64 Kio), pas un défaut ; le scénario passe donc par une colonne `LONGBLOB`. La doc des migrations ne cite pas cette limite de 64 Kio : à préciser.

Cas distant par nom d'hôte : depuis l'hôte, les noms `*.orvex-it.test` ne se résolvent pas (pas de modification de `/etc/hosts` possible), donc FXServer passe par l'IP du bridge, comme en 4.3. Le cas par nom réel est couvert au niveau du pilote par `bun run test:hostname`, qui tourne dans un conteneur sur le bridge où le DNS de Docker résout ces noms : 22 tests réussis (verify-full par nom, nom absent du certificat refusé, verify-ca accepté, `TLS_REQUIRED`, `TLS_UNAVAILABLE`).

### 7.3 Défaut de test trouvé et corrigé

Le premier run PostgreSQL 17 a échoué dès `ORM.migrate()` : `PERMISSION_DENIED: cannot add the resource column to orvex_migrations`. La table `public.orvex_migrations` appartenait au rôle `postgres`, et `orvex_scram` n'y avait aucun droit : la colonne `resource` ne lui était donc pas visible dans `information_schema.columns`, et l'`ALTER TABLE` était refusé.

Cause : le garde-fou ajouté au commit `00dd712` dans `driver/tests/integration/migration.test.ts` crée cette table en `postgres` dans `beforeAll` pour reproduire l'ancien échec, et ne la supprimait jamais. Après chaque `bun run test:integration`, elle restait dans les bases de test partagées et cassait tout `migrate()` lancé ensuite en `orvex_scram` (FXServer, checklist manuelle). Sur `postgres14`, on trouvait bien la table `(id int)` plantée par le test ; sur `postgres17`, une table plus ancienne du même propriétaire.

Correction (commit `9e25d03`) : le test ne crée la table que si elle n'existe pas, la marque d'un commentaire, et la supprime dans `afterAll` si elle porte encore cette marque. Une table créée par quelqu'un d'autre n'est pas touchée. Les deux restes ont été supprimés des bases de test, puis le test et toute l'intégration ont été relancés : 244 réussis, 0 échec, et plus aucune table `postgres` dans `public` ensuite. Le risque signalé en section 1.2 est ainsi traité des deux côtés : la relecture tourne dans son propre schéma, et le test ne laisse plus rien derrière lui.

### 7.4 Ce qui n'a pas pu être fait ici

- Le nom d'hôte distant dans FXServer : testé par IP, et par nom seulement au niveau du pilote (section 7.2).
- La jambe Windows, le soak de 24 h et la checklist manuelle §6.5 sur XAMPP restent pour la bêta.

### 7.5 Soak de 30 minutes

FXServer sur MySQL 8.4 (`orvex_sha2`, local), commande `orvexsoak 30 8` de la même ressource : 8 threads en boucle, avec une pause de 5 à 25 ms entre deux opérations. Chaque opération est tirée au hasard : 50 % de lectures (`find`, `where >= … limit 20`), 30 % d'écritures (`create`, `update`, `delete`), 10 % de transactions interactives (`lockForUpdate` puis `update`, dont 1 sur 10 annulée exprès), 10 % de `paginate`. La table part de 1 000 lignes. `stats()` est lu chaque minute, et la mémoire du processus FXServer (`VmRSS`) ainsi que les connexions côté MySQL sont relevées chaque minute depuis l'hôte.

| Instant | RSS FXServer | Lua de la ressource | Pool (open / busy / waiting) | Sessions | p50 / p95 / p99 / max (ms) | Requêtes cumulées | Erreurs |
|---|---|---|---|---|---|---|---|
| départ | 148 Mo | — | — / — / — | — | — | 0 | 0 |
| 1 min | 228 Mo | 13,2 Mo | 8 / 0 / 0 | 0 | 4 / 8 / 20 / 48 | 11 765 | 0 |
| 5 min | 229 Mo | 10,2 Mo | 8 / 0 / 0 | 0 | 4 / 8 / 14 / 50 | 60 048 | 0 |
| 10 min | 235 Mo | 9,8 Mo | 8 / 0 / 0 | 0 | 4 / 10 / 18 / 38 | 121 177 | 0 |
| 15 min | 227 Mo | 12,8 Mo | 8 / 0 / 0 | 0 | 4 / 8 / 17 / 34 | 182 398 | 0 |
| 20 min | 230 Mo | 14,2 Mo | 8 / 0 / 0 | 0 | 4 / 8 / 16 / 34 | 243 766 | 0 |
| 25 min | 227 Mo | 12,3 Mo | 8 / 0 / 0 | 0 | 4 / 8 / 14 / 30 | 305 101 | 0 |
| 30 min | 238 Mo | 15,3 Mo | 8 / 0 / 0 | 0 | 4 / 9 / 16 / 36 | 366 450 | 0 |

Les percentiles sont ceux de `stats().latency.queries.recent`, limités aux 4 096 derniers appels (environ 20 s à ce débit). Bilan sur 30 minutes :

- 366 452 requêtes et 28 755 transactions interactives, soit environ 204 requêtes par seconde.
- 0 erreur côté pilote (`errors: none`, `failures=0`) et 0 erreur Lua.
- Latence : maximum de 66 ms pour une requête et de 58 ms pour l'ouverture d'une session interactive.
- Pool stable à 8 connexions ouvertes, jamais d'attente, disjoncteur toujours fermé, aucune session restée ouverte.
- RSS du processus entre 224 et 238 Mo après la première minute, sans tendance à la hausse. La mémoire Lua de la ressource oscille entre 7 et 17 Mo.
- 8 connexions côté MySQL pendant la charge, 0 après `quit`.
- Aucun `SCRIPT ERROR`.

Ce soak de 30 minutes ne remplace pas celui de 24 h prévu pour la bêta.

### 7.6 Arrêt des bases

Après ce passage, `bash driver/tests/docker/down.sh` arrête seulement le projet compose `orvex-driver-it` (`docker compose -f driver/tests/docker/compose.yml down -v --remove-orphans`). Les conteneurs des autres projets ne sont pas touchés.

### 7.7 Commit tagué et écart avec la recette §13 (note du 2026-12-08)

Le tag `v2.0.0-rc.1` pointe sur `9d697e5` (2026-12-01), pas sur `9e25d03`. Entre les deux commits, `dist/`, `core/`, `database/`, `utils/`, `lib/`, `fxmanifest.lua` et `studio.html` sont identiques (`git diff 9e25d03 9d697e5` est vide sur ces chemins) : le code chargé par FXServer au tag est celui testé dans cette section.

Ce passage n'a pas suivi à la lettre la recette §13 de `CHECKLIST.md`, écrite juste avant. Il a joué le scénario `orvexfinal` (ressource hors dépôt, section 7.2), et non les commandes `orvexj7` à `orvexj12`, `orvexj10spoof` et `orvexj10watch` de §13.3. Seul `orvexbig` figure ici (section 4.5), joué à la revue G2, avant ce passage. Les contrôles propres à §13 (session usurpée, verrou libéré à l'arrêt d'une ressource, 42 contrôles du Studio) n'ont donc pas été rejoués sous FXServer sur ce code. Pour la RC suivante : rejouer §13, ou décider que `orvexfinal` la remplace et versionner alors sa ressource.

## 8. Recette §13 rejouée après l'audit de consolidation (8 décembre 2026)

Premier passage qui suit la recette §13 de `CHECKLIST.md` à la lettre (l'écart noté en 7.7), sur le code d'après l'audit de consolidation : commit `50a3662` sur `main`, toujours en version `2.0.0-rc.1` (rien n'est tagué ni publié depuis `v2.0.0-rc.1`). Passage joué par l'auteur des corrections, avec un script qui écrit les commandes dans la console du serveur : la relecture par une autre personne reste à faire.

### 8.1 Montage

- FXServer build 38435, Linux (WSL2), clé de licence du poste, `sv_master1 ""`.
- `orvexorm` installé par `git archive HEAD`, CA de test copiée dans `orvexorm/certs/ca.pem`. Bundle installé : sha256 `e8fd51a3f4cedb6c0f3ba8dac9dd78a558a31cf1d5dd2773a6898aa24eacbc74`, celui du build.
- Ressources de §13.1, plus `orvex-audit-consumer` (`tests/fivem/audit-consumer/`, ajoutée pour ce passage).
- `server.cfg` de §13.2. Deux réglages manquaient à la recette et y sont ajoutés : `set orvex_slow_query_ms 200`, sans lequel `orvexj12` donne 4/6, et `set orvex_studio_token` (un jeton trop faible est refusé à l'activation du Studio).
- Bases de `driver/tests/docker/up.sh` : MySQL 8.4.13, MariaDB 10.4.34, PostgreSQL 17.12.

Déroulé de chaque run : démarrage, `orvexj7`, `orvexj8`, `orvexj9`, `orvexj9 conns`, `orvexj10`, `orvexj10 hold` puis `orvexj10spoof`, `orvexj10watch` puis `stop orvex-j10-consumer`, `orvexj11`, `orvexstudio`, `studio-check.js` depuis l'hôte, `orvexj12`, `orvexbig 1000 5000 10000 10001`, `orvexorm status`, deux `GET /orvexorm/api/connection` (avec et sans jeton), 20 `restart orvexorm` à 3 s d'écart, `orvexj9 conns`, `orvexj7` une seconde fois, `orvexorm status`, `quit`, puis comptage des connexions depuis le conteneur.

### 8.2 Résultats par base

| Contrôle | MySQL 8.4 local (`orvex_sha2`, 33084) | MariaDB 10.4 local (`orvex_native`, 33104) | PostgreSQL 17 local (`orvex_scram`, 35417) | MySQL 8.4 distant (`orvex_tlsonly`, `10.213.84.84`, `sslrootcert=certs/ca.pem`) |
|---|---|---|---|---|
| Chargements `ready to use` (démarrage et 20 redémarrages) | 21 | 21 | 21 | 21 |
| `SCRIPT ERROR` | 0 | 0 | 0 | 0 |
| J8 à froid | OK | OK | OK | OK |
| `orvexj7` | 16/16, puis 16/16 après les redémarrages | 16/16, 16/16 | 16/16, 16/16 | 16/16, 16/16 |
| `orvexj8` | 7/7 | 7/7 | 7/7 | 7/7 |
| `orvexj9` | 15/15 | 15/15 | 15/15 | 15/15 |
| `orvexj10` | 10/10 | 10/10 | 10/10 | 10/10 |
| `orvexj10spoof` (session tenue) | avant 1, après 1 : OK | OK | OK | OK |
| `orvexj10watch` à l'arrêt du consommateur | verrou libéré en 7 ms | 11 ms | 14 ms | 7 ms |
| `studio-check.js` | 42 OK, `ALL OK` | 42 OK | 42 OK | 42 OK |
| Studio avec jeton / sans | 200 / 403 | 200 / 403 | 200 / 403 | 200 / 403 |
| `orvexj12` | 6/6 | 6/6 | 6/6 | 6/6 |
| `orvexbig` | trois lectures, `RESULT_TOO_LARGE` à 10 001 | idem | idem | idem |
| `orvexorm status` | `tls false`, pool au repos, disjoncteur fermé | idem | idem | `tls true`, idem |
| Connexions : après la charge J9 / après 20 redémarrages / après `quit` | 10 / 1 / 0 | 10 / 1 / 0 | 10 / 1 / 0 | 10 / 1 / 0 |

Les erreurs comptées par `orvexorm status` sont celles que les scénarios forcent. FXServer finit par son erreur de segmentation connue au `quit`, après l'arrêt des ressources (4.4).

### 8.3 Corrections de l'audit vues d'un consommateur (`orvexaudit`)

| Contrôle | MySQL 8.4 | MariaDB 10.4 | PostgreSQL 17 |
|---|---|---|---|
| Hors thread (dans le comparateur de `table.sort`) : `THREAD_REQUIRED`, aucune ligne écrite | OK | OK | OK |
| `tx:commit()` dans le rappel d'`ORM.transaction` : une seule ligne | OK | OK | OK |
| DDL en échec après une écriture, dans un lot | `COMMIT_UNKNOWN`, écriture gardée | `COMMIT_UNKNOWN`, écriture gardée | tout est annulé |
| DDL en échec après une écriture, en session | `COMMIT_UNKNOWN`, écriture gardée | `COMMIT_UNKNOWN`, écriture gardée | `DUPLICATE_OBJECT`, tout est annulé |
| `scope("query")` | refusé | refusé | refusé |
| `increment` sur une valeur locale non numérique | refusé, base inchangée | idem | idem |
| `createMany` avec un trou `nil` | refusé | refusé | refusé |
| Pool au repos, aucune session | OK | OK | OK |

Le script principal d'une ressource est bien un thread sous FXServer (`coroutine.isyieldable()` vrai) : un appel à la base y passe, comme avant.

### 8.4 Distant et TLS (§13.4)

| Chaîne | Résultat |
|---|---|
| `mysql://orvex_tlsonly@10.213.84.84:3306/orvex_test?sslrootcert=certs/ca.pem` | connexion, `tls true`, recette complète (8.2) |
| `…?sslmode=disable` | `TLS_REQUIRED` |
| sans CA | `TLS_CERT_INVALID` |
| `mysql://orvex_native@10.213.84.115:3306/…` (`mariadb114-notls`) | `TLS_UNAVAILABLE` |

### 8.5 Non couvert

- Un vrai nom DNS porté par le certificat (seulement par IP ici ; par nom au niveau du pilote, `bun run test:hostname`).
- Windows avec txAdmin, MariaDB de XAMPP, MySQL 8.0, MariaDB 11.4 et PostgreSQL 14 sous FXServer.
- Un joueur connecté : la recette ne passe que par la console.
- Le Studio dans un navigateur servi par FXServer (vérifié à part, hors FXServer, sur une API simulée).

