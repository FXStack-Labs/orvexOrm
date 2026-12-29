# Changelog

Toutes les évolutions notables d'OrvexORM. Le format suit [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/)
et le projet respecte le [versionnage sémantique](https://semver.org/lang/fr/) : à partir de la
prochaine version, une section qui contient des **Changements cassants** est publiée en version
**majeure** (voir [CONTRIBUTING.md](CONTRIBUTING.md#publier-une-version)). La 1.3.0, publiée en
version mineure avec des changements cassants, fait exception.

## [Non publié]

## [2.0.0] - 2026-12-29

OrvexORM 2.0 se connecte lui-même à MySQL, MariaDB et PostgreSQL, sans oxmysql ni mysql-async.
Avant de mettre à jour, lis le guide [Migrer vers la 2.0](https://fxstack-labs.github.io/orvexOrm/fr/docs/migration-2.0) :
il reprend chacun des changements cassants ci-dessous.

### Ajouts

- **Documentation 2.0.** Nouvelles pages, en français et en anglais : « Connexion et TLS » (formats
  de la chaîne de connexion, politique TLS, certificat auto-signé avec `verify-ca`, pool, délais,
  socket, XAMPP, Docker, convars, `set` et jamais `setr` ni `sets`, journal des requêtes lentes,
  `stats()`), « Bases de données » (versions, types renvoyés, écarts entre MySQL, MariaDB et
  PostgreSQL, passage à PostgreSQL), « Codes d'erreur » et le guide « Migrer vers la 2.0 ».
  Installation, introduction, premiers pas, transactions, query builder, migrations et référence de
  l'API (`ORM.ready`, `ORM.dialect`, `ORM.serverInfo`, `ORM.interactive`, `ORM.binary`,
  `lockForUpdate`) décrivent le pilote intégré. Le README donne les temps du banc Lua de la 2.0.
  Les types LuaLS (`lib/types/orvexorm.d.lua`) déclarent enfin la classe `OrvexInstance` et ses
  méthodes (`update`, `delete`, `get`, `refresh`, `getAttribute`, `toTable`...), que les
  annotations citaient sans la définir.
- **Journal des requêtes lentes.** La convar `orvex_slow_query_ms` (désactivée par défaut, `0`)
  fait journaliser en avertissement toute requête qui dure au moins ce nombre de millisecondes :
  les 80 premiers caractères du SQL, espaces regroupés, la durée et le seuil, jamais les
  paramètres. Une requête en échec est journalisée aussi (`failed`), une transaction avec sa
  première requête et leur nombre. Le contrôle se fait dans l'adaptateur, donc il couvre les
  modèles, le SQL brut, les transactions et les sessions interactives. La convar est relue au
  plus une fois par seconde. Les mots de passe écrits en clair dans du SQL brut
  (`IDENTIFIED BY '…'`, `PASSWORD('…')`, `PASSWORD '…'`) sont masqués dans l'extrait, comme dans
  le message d'un `QUERY_TIMEOUT` ; les autres littéraux du SQL brut y apparaissent.
- **`stats()` du pilote complet.** En plus du pool, des sessions, des compteurs et des erreurs
  par code, `exports.orvexorm:stats()` donne `latency` par type d'appel (`queries`, `batches`,
  `pings`, `sessions` : nombre d'appels, durée totale et maximale depuis le démarrage, attente du
  pool comprise ; `commit` et `rollback` ne sont pas mesurés) et, sur MySQL et MariaDB,
  `statements` (succès et échecs du cache des requêtes préparées, tous pools confondus ; `nil`
  sur PostgreSQL, qui n'en garde pas).
- **CI du pilote complète.** Couverture des tests unitaires (80 % des lignes de chaque fichier de
  `driver/src`, rapport `lcov` en artefact), fuzz des parseurs (trames, paquets et lignes MySQL,
  messages et lignes PostgreSQL, chaînes de connexion : 50 000 entrées par parseur à chaque
  passage, 1 million chaque nuit dans `driver-nightly.yml`), test du bundle sous Node 22 sur
  Linux et Windows sans base, rejeu du SQL des suites Lua sur chaque serveur de son dialecte
  (MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17), redémarrage d'une base MariaDB
  puis PostgreSQL sous charge, recherche du mot de passe et des paramètres dans tous les
  journaux de MySQL, MariaDB et PostgreSQL. Les images Docker des bases de test sont épinglées
  par empreinte.
- **Studio sur MySQL, MariaDB et PostgreSQL.** `orvexstudio` démarre sur les trois bases (il
  refusait PostgreSQL depuis la bascule). Tables et colonnes sont lues par l'introspection du
  dialecte (nom de table lié), les identifiants passent par la liste blanche `^[%w_]+$` puis par
  `quoteId` du dialecte (une table `"Players"` garde sa casse sur PostgreSQL). La recherche `LIKE`
  ignore la casse (`CAST(col AS TEXT) ILIKE` sur PostgreSQL) et l'égalité sur une colonne
  `VARCHAR`, `CHAR` ou `TEXT` aussi (`LOWER(col) = LOWER(?)`), comme les collations de MySQL (ADR
  0007) ; une colonne `uuid` se compare telle quelle. Sur PostgreSQL, qui n'a pas de `LIMIT` dans
  `UPDATE`/`DELETE`, chaque modification passe par une transaction interactive annulée si plus
  d'une ligne est touchée (`409 CONFLICT`) ; il faut donc `poolSize` ≥ 3. Le Studio n'ouvre
  qu'une de ces transactions à la fois (`503`, `reason = STUDIO_WRITE_BUSY` pour une deuxième
  écriture simultanée), bornée à 5 secondes d'attente de verrou et 10 secondes au total, pour ne
  pas prendre au serveur de jeu les connexions de son pool. Un `COMMIT` dont l'issue est inconnue
  répond `409` avec `reason = COMMIT_UNKNOWN`, sans inviter à réessayer. La table est qualifiée
  par le schéma que l'introspection a lu (`"public"."users"`), pour que `search_path` ne la
  résolve pas vers `pg_catalog` ou une table temporaire. L'ajout renvoie l'id généré par
  `RETURNING`. `GET /api/connection` indique le dialecte.
- **`ORM.getAdapter()`** renvoie l'adaptateur par défaut (celui que `ORM.setAdapter` remplace) et,
  par lui, `adapter.dialect`.

- **Couche Dialect côté Lua.** `database/dialect.lua` choisit le dialecte
  (`mysql` pour MySQL et MariaDB, `postgres` pour PostgreSQL) à partir de la chaîne de
  connexion ou du pilote, puis `ORM.ready()` lui ajoute le moteur et sa version. Chaque
  dialecte produit son SQL : identifiants cités (`` `a` `` ou `"a"`), littéraux, pagination,
  ordre des `NULL` identique à MySQL, upsert (`ON DUPLICATE KEY UPDATE` ou `ON CONFLICT … DO
  UPDATE`), recherches insensibles à la casse (`ILIKE`, `LOWER()` sur PostgreSQL), casts de
  paramètres, DDL à partir de descriptions de colonnes, introspection par `information_schema`
  avec le nom de table lié, et table de suivi des migrations. Sur PostgreSQL, une colonne texte
  unique ou indexée (hors clé primaire, qui reste sensible à la casse) reçoit un index sur
  `LOWER(col)`, et l'upsert la vise par cet index. Les noms d'index générés trop longs sont
  raccourcis avec un hachage plutôt que tronqués en silence par PostgreSQL. Sur
  MariaDB avant 10.5.2, renommer une colonne relit sa définition complète (collation,
  commentaire, `ON UPDATE`) puis passe par `CHANGE COLUMN` ; une colonne générée est refusée. Chaque adapter porte son dialecte (`adapter.dialect`).

- **Modèles, builder, relations et transactions sur PostgreSQL.** Le
  SQL des modèles, du query builder, des relations et de `ORM.transaction` est écrit dans le
  dialecte de l'adapter (`Query.with(dialect)`). Sur PostgreSQL : identifiants entre `"…"`,
  `INSERT … RETURNING` pour lire l'id généré, `DEFAULT VALUES` pour une ligne vide, `ILIKE`
  pour `LIKE`, et `LOWER(col) = LOWER(?)` pour une égalité (`=`, `!=`, `IN`) sur une colonne
  déclarée `string` hors clé primaire. Un `0` ou un `1` comparé à une colonne `boolean` part en
  booléen. Les tris demandés gardent l'ordre des `NULL` de MySQL (`NULLS FIRST` en `ASC`,
  `NULLS LAST` en `DESC`) ; les tris de pagination par clé n'en ont pas besoin et gardent leur
  index. Le cache reconnaît les tables écrites `"table"` et `"schema"."table"`. Une valeur
  `ORM.binary()` s'écrit dans un champ `string`. Le SQL produit par les suites de tests est
  rejoué sur MySQL 8.0 et 8.4, MariaDB 10.4 et 11.4, PostgreSQL 14 et 17.

- **Migrations, `Model.sync` et introspection sur les trois bases.** Le
  Schema Builder et `Model.sync()` décrivent leurs colonnes, et le dialecte de l'adapter écrit le
  DDL : `INTEGER GENERATED BY DEFAULT AS IDENTITY`, `BOOLEAN`, `JSONB`, `TIMESTAMPTZ`, `BYTEA` et
  `ENUM` en `VARCHAR` + `CHECK` sur PostgreSQL. Sur PostgreSQL, un index ou une unicité sur une
  colonne `string` est créé sur `LOWER(col)`, y compris pour une colonne créée par une migration
  précédente (la migration lit son type) ou par un appel précédent de la même étape
  (`schema:create()` puis `schema:table()`, ou deux `schema:table()`) : `License:A` et
  `license:a` sont un doublon, comme sur MySQL. `{ caseSensitive = true }` sur `t:string()`, `t:index()` et `t:unique()` garde l'index sur
  la colonne. Nouvelle colonne `t:binary(name)` (`BLOB` / `BYTEA`). Sur PostgreSQL, toutes les
  requêtes d'un `up` ou d'un `down` partent dans une seule transaction : une erreur n'en applique
  aucune. Une migration déclarée `transaction = false` envoie ses requêtes une par une, pour
  `CREATE INDEX CONCURRENTLY` ou `VACUUM` que PostgreSQL refuse dans une transaction. Sur
  MariaDB avant 10.5.2, le lanceur de migrations demande lui-même la version du serveur, une fois
  la première connexion ouverte (sans `ORM.ready()`, au démarrage de la ressource), puis renomme
  une colonne par `CHANGE COLUMN` en reprenant sa définition ; une colonne JSON garde son
  contrôle `json_valid()`. La table `orvex_migrations` est créée avec le DDL de chaque base ; sur
  PostgreSQL, deux ressources qui la créent au même instant ne se bloquent plus (la requête
  perdante est renvoyée une fois), de même pour les index de `Model.sync()`. `schema:raw()` accepte une table
  `{ mysql = "…", postgres = "…" }` (la clé `mariadb` passe avant `mysql`). `ORM.introspect()`
  lit `information_schema` avec le nom de table lié, sur les trois bases, et renvoie en troisième
  valeur le détail des colonnes (`primaryKey` suit l'ordre des colonnes de la table, pas celui de
  la clé). Sur PostgreSQL, une colonne texte couverte par un index unique simple (sans `LOWER`)
  revient en `exact_string`, comme une colonne `utf8mb4_bin` sur MySQL : le modèle compare alors
  avec la casse, comme l'index. Elle est listée dans `caseSensitiveUnique`, sans avertissement. Une même migration complète (création, ajout, suppression,
  renommage, index, clé étrangère, puis rollback) est rejouée sur MySQL 8.0 et 8.4, MariaDB 10.4 et
  11.4, PostgreSQL 14 et 17.

- **Type de champ `exact_string`.** Une colonne texte comparée avec sa casse : sur PostgreSQL,
  l'égalité, `IN`, `LIKE` et la cible d'un upsert n'y passent pas par `LOWER()` ni `ILIKE`.
  À utiliser pour les jetons, clés API, hachages, licences et identifiants sensibles à la casse,
  qu'une colonne `string` comparerait sans casse. `Model.sync()` la crée en `utf8mb4_bin` sur
  MySQL et MariaDB. Côté DDL du dialecte, une description de colonne `string` accepte
  `caseSensitive = true` : `utf8mb4_bin` sur MySQL, `UNIQUE` et index simples (sans `LOWER`) sur
  PostgreSQL.

- **`LIKE` identique sur les trois bases.** Sur PostgreSQL, `LIKE` sur une colonne qui n'est pas
  déclarée `string` (nombre, date, colonne non déclarée) compare son texte
  (`CAST(col AS TEXT) ILIKE ?`), comme MySQL : `where("money", "LIKE", "1%")` n'échoue plus avec
  `operator does not exist`. Sur une colonne `exact_string`, il reste `LIKE`.

- **`Model.upsert(data, { conflict = { "colonne" } })` et `tx:upsert(table, data, { conflict = … })`.**
  La cible du conflit est la clé primaire par défaut ; `conflict` en nomme une autre (une clé
  unique). Sur PostgreSQL, `tx:upsert` sans modèle exige `conflict`, et l'upsert d'un modèle
  sans la clé primaire dans les données aussi : l'appel est refusé avec un message clair.

- **Pilote PostgreSQL.** Une chaîne `postgres://` (ou `postgresql://`)
  passe désormais par le même pool et les mêmes exports (`query`, `batch`, `ping`, `info`,
  `stats`) que MySQL. Testé sur PostgreSQL 14 et 17 ; les versions antérieures à la 14 sont
  refusées à la connexion. L'authentification gère SCRAM-SHA-256 et md5. Le mot de passe en
  clair n'est envoyé qu'avec `allowCleartextPassword=true` sur une connexion TLS vérifiée ;
  Kerberos, GSS, SSPI et SCRAM-PLUS donnent `AUTH_UNSUPPORTED`. La politique TLS est la même que
  pour MySQL. La connexion impose `standard_conforming_strings=on`, l'encodage UTF8 et `DateStyle=ISO`,
  garde le `TimeZone` choisi à l'ouverture, et se ferme si une requête ou le corps d'une
  fonction les change. `statement_timeout` et `lock_timeout` suivent
  `orvex_query_timeout` (avec 5 s de marge : le pilote annule d'abord, le serveur ne fait que
  borner une requête dont le client a disparu), `idle_in_transaction_session_timeout` suit
  `orvex_transaction_timeout`, et `TimeZone` suit l'option `timezone`. Le pilote numérote
  lui-même les `?` en `$1…$n`, sans toucher à ceux des chaînes, des identifiants entre
  guillemets, des blocs `$tag$…$tag$` ni des commentaires. `??` donne un `?` littéral, utile pour
  les opérateurs `jsonb` (`??`, `??|`, `??&`). Le SQL déjà écrit en `$n` passe tel quel, à part
  `??` qui y donne aussi `?` ; mêler les deux formes, ou donner un nombre de paramètres
  différent de `n`, donne `PARAMS_INVALID`. Une requête accepte jusqu'à 65 535 paramètres.
  Les valeurs reviennent sous la même forme qu'avec MySQL : dates en millisecondes (une date au-delà de l'an 275760, hors de portée de
  JavaScript, revient en chaîne, comme `infinity`), `int8` en
  chaîne au-delà de 2^53, `numeric`, `json` et `jsonb` en chaîne, `bool` en booléen, `bytea` en
  chaîne Lua binaire. `affectedRows` compte les lignes trouvées, `changedRows` vaut `nil`, et
  `insertId` se lit avec l'option `insertIdColumn` sur une requête `RETURNING`. Les SQLSTATE
  prennent les mêmes codes stables que MySQL, `25P02` devient `TX_ABORTED`. Une requête trop
  longue est annulée côté serveur par une CancelRequest, en TLS si la connexion l'est. `COPY` et
  plusieurs instructions dans une requête sont refusés. Une réponse que le pilote ne sait pas
  lire (valeur mal formée, message inattendu) ferme la connexion : la requête suivante ne peut
  plus recevoir la fin de la réponse précédente. Sur le pool, `END` et `ABORT` sont
  refusés comme `COMMIT` et `ROLLBACK`. Après un `RESET`, un `LISTEN`, un `DISCARD`, une table
  `TEMP` (y compris par `SELECT … INTO TEMP`), un bloc `DO`, un `CALL`, un `pg_advisory_lock` ou un
  `set_config`, la connexion est fermée au lieu de revenir au pool. Le contrôle lit les
  commentaires de tête comme MySQL (commentaires exécutables `/*! … */` compris) et comme
  PostgreSQL (commentaires imbriqués) : `/* /* */ */ BEGIN` est refusé. Le SQL ne peut pas
  contenir de caractère NUL, ni l'utilisateur et la base de la chaîne de connexion de caractère
  de contrôle.

- **Pool de connexions et exports du pilote.** La ressource `orvexorm`
  expose `query`, `batch`, `info`, `stats` et `ping`. Chaque export répond par une enveloppe
  `{ ok, value }` ou `{ ok = false, error }`, jamais par une erreur levée. Le pool garde jusqu'à
  10 connexions (`poolSize`), les ouvre une par une et à la demande, vérifie par un ping celles
  restées inactives plus de 30 s et ferme celles inutilisées depuis 10 min. Au-delà de
  `acquireTimeoutMs`, une requête échoue en `POOL_TIMEOUT` ; au-delà de `maxWaiting` requêtes en
  attente, en `POOL_BUSY`. Tant que la base n'a jamais répondu, les requêtes attendent jusqu'à
  `orvex_boot_wait_ms` (60 s). Ensuite, après trois échecs de connexion d'affilée, le pool n'ouvre
  plus de connexion jusqu'à la tentative suivante : les requêtes continuent d'utiliser les
  connexions déjà ouvertes et n'échouent tout de suite (`CONNECT_FAILED`) que s'il n'en reste
  aucune. Un mot de passe refusé ou un problème TLS espace les tentatives de 5 min, n'est
  journalisé qu'une fois et garde son code (`AUTH_FAILED`, `TLS_…`). `batch` est atomique : en cas
  d'échec, rien n'est écrit et `error.index` donne la requête fautive. Ses requêtes se partagent
  deux fois `orvex_query_timeout`, et `maxRows` et `maxResultBytes` s'appliquent à l'ensemble de
  ses résultats. Une requête qui valide la transaction d'elle-même (DDL, par exemple) arrête le
  lot avec `COMMIT_UNKNOWN`. `opts.timeoutMs` peut seulement abaisser `orvex_query_timeout`.
  Les connexions sont partagées entre ressources : `query` refuse `START TRANSACTION`, `BEGIN`,
  `COMMIT`, `ROLLBACK`, `SAVEPOINT` et `LOCK TABLES` (`STATEMENT_UNSUPPORTED`, passez par
  `batch`). Après un `SET`, un `USE`, une table temporaire ou un `GET_LOCK`, la connexion est
  fermée au lieu de revenir au pool. Avec `orvex_query_timeout` à 0, une connexion à moitié
  ouverte (serveur disparu) est détectée par le keepalive TCP en 40 s environ
  (`CONNECTION_LOST`). À l'arrêt d'`orvexorm`, toutes les connexions sont fermées sur-le-champ,
  y compris celle en cours d'ouverture.
- **Côté Lua : `OrvexDriver`, `ORM.ready()` et `ORM.dialect()`.** `database/driver.lua` appelle ces
  exports et lève des erreurs typées : `tostring(err)` donne `[OrvexORM] CODE: message`, et
  `err.code` reste lisible. Les entiers au-delà de 2^53 (identifiants Steam ou Discord) partent en
  chaîne, les BLOB reviennent en chaîne Lua binaire et `ORM.binary(s)` sert à en écrire. Un thread
  dont l'appel n'aboutit pas est libéré par `DRIVER_UNRESPONSIVE`, tout de suite si `orvexorm`
  s'arrête. `ORM.ready(timeoutMs)` attend que la base réponde et vérifie le dialecte ;
  `ORM.dialect()` le lit dans la chaîne de connexion. Depuis la bascule, c'est le pilote de
  l'adapter par défaut (voir les changements cassants).
- **Transactions interactives (`OrvexORM.interactive`).**
  `OrvexORM.interactive(function(tx) … end, opts)` ouvre une transaction sur une connexion
  réservée : on lit, on décide, puis on écrit, et le `COMMIT` part à la fin de la fonction.
  Retour : `true` et la valeur renvoyée par la fonction, ou `false` et la cause quand rien n'est
  écrit (erreur Lua, requête en échec, quota atteint, `COMMIT` refusé par la base). Une connexion
  perdue pendant le `COMMIT` lève `COMMIT_UNKNOWN`. `tx:query(sql, params)` exécute une requête,
  `tx:model(Model)` donne le modèle lié à la transaction (sans lecture du cache), avec les hooks,
  scopes et relations du modèle d'origine, y compris ceux ajoutés après `ORM.model` ; ses
  `include` lisent aussi dans la transaction. `query():lockForUpdate()` verrouille les lignes
  lues (`FOR UPDATE`), seulement dans une transaction interactive ; il est refusé avec
  `distinct`, `groupBy`, `having`, une jointure externe et les agrégats (`count`, `sum`…). Options : `isolation`, `readOnly`, `timeoutMs`. Après une erreur, la
  transaction est avortée sur les trois bases (`TX_ABORTED`). Limites : `orvex_transaction_timeout`
  (30 s par défaut, 300 s au plus), au-delà de quoi le pilote interrompt la requête en cours et
  annule (`SESSION_EXPIRED`) ; 2 transactions ouvertes par ressource et `poolSize - 2` en tout
  (sinon `POOL_TIMEOUT`, avec les sessions ouvertes par la ressource appelante) ; une ressource
  qui attend sur son propre quota ne bloque pas les autres, et elle a au plus `maxWaiting`
  transactions en attente (au-delà, `POOL_BUSY`) ; une requête à la fois
  (`SESSION_BUSY`) ; une ressource ne peut pas toucher la transaction d'une autre
  (`SESSION_FOREIGN`). À l'arrêt d'une ressource, ses transactions sont annulées et leurs
  verrous libérés tout de suite ; un `onResourceStop` déclenché par une autre ressource avec
  `TriggerEvent` est ignoré, par le pilote comme par la bibliothèque Lua. Le cache est invalidé pour les tables écrites après le commit.
  Côté pilote, nouveaux exports `begin`, `sessionQuery`, `commit` et `rollback` (idempotent) ;
  `stats()` compte les sessions par ressource et `info().limits` donne
  `transactionTimeoutMs`. La réponse d'un export à une ressource en cours d'arrêt ou arrêtée
  entre-temps n'est plus envoyée (FXServer journalisait une promesse rejetée) ;
  `stats().bridge.droppedAnswers` compte ces réponses.
- **Configuration du pilote.** Le pilote lit sa chaîne de connexion dans
  la convar `orvex_connection_string`, ou à défaut dans `mysql_connection_string`. Il accepte les
  URL `mysql://`, `mariadb://`, `postgres://` et `postgresql://` (identifiants en encodage pourcent,
  IPv6 entre crochets, socket par `?socketPath=` ou `?host=/…`) ainsi que la forme clé=valeur
  d'oxmysql et ses alias (`server`, `ip`, `hostname`, `uid`, `pwd`, `db`…). Le schéma choisit la
  base, visible dans `exports.orvexorm:info().dialect`. Les options d'oxmysql sans effet
  (`multipleStatements`, `charset`…) sont ignorées avec un avertissement. Une chaîne absente ou
  invalide donne `CONFIG_MISSING` ou `CONFIG_INVALID`, avec la position et le nom de la clé, jamais
  sa valeur. Pas encore de connexion à la base à ce stade.
- **Migration depuis oxmysql : points d'attention.**
  - Dans une URL, le mot de passe est désormais décodé (encodage pourcent) : un `%` littéral
    s'écrit `%25`. Un mot de passe qui contient à la fois `@` et `/` est refusé comme ambigu :
    écrivez-les `%40` et `%2F`.
  - Dans la forme clé=valeur, le mot de passe est pris tel quel, espaces compris, comme le fait
    oxmysql. Les autres valeurs sont débarrassées de leurs espaces.
  - Si un hôte distant et un `socketPath` sont donnés ensemble, le socket l'emporte et un
    avertissement le signale.
  - `mysql_transaction_isolation_level` se comporte comme dans oxmysql : une valeur hors de 1 à 4
    retombe sur `READ COMMITTED`, avec un avertissement. `orvex_transaction_isolation_level`
    reste strict.
  - `orvex_query_timeout` à 0 ou moins coupe la limite de durée des requêtes, ce qui est signalé
    par un avertissement au démarrage.
  - Mémoire : `maxResultBytes` (128 Mo par défaut, 1 Go au plus) vaut par résultat. Dans le pire
    cas, le pilote garde en mémoire `poolSize × maxResultBytes`. Baissez l'une des deux valeurs
    sur une machine juste en mémoire.
- **Politique TLS du pilote.** Pas de chiffrement par défaut pour `localhost`, `127.0.0.1` et `::1`.
  Toute autre adresse (`localhost.`, `127.1`, `0.0.0.0`, IP privée, nom de service Docker) exige TLS,
  avec vérification complète du certificat par défaut. `sslmode=disable`, `allow` ou `prefer` vers
  un hôte distant donne `TLS_REQUIRED`. `sslmode=verify-ca` avec `sslrootcert` (chemin relatif à la
  ressource) accepte un certificat auto-signé ; `sslmode=require` chiffre sans vérifier, avec un
  avertissement. Comme avec libpq, `verify-ca` sans fichier `sslrootcert` est refusé, et
  `sslrootcert=system` n'est accepté qu'avec `verify-full`. `allowCleartextPassword=true` exige un
  TLS vérifié (`verify-ca` ou `verify-full`). Les noms MySQL (`ssl-mode=REQUIRED`,
  `VERIFY_IDENTITY`…) et l'alias `ssl` sont acceptés.
- **Code d'erreur `INTERNAL_ERROR`** pour une erreur inattendue du pilote lui-même. Il remplace
  `DB_ERROR`, qui reste réservé aux erreurs de base sans code plus précis. Le message est générique
  et ne reprend jamais le texte de l'exception.
- **Journaux : chaînes de connexion masquées.** `Logger.sanitize` masque désormais le mot de passe
  de toute URL `schéma://utilisateur:motdepasse@` (plus seulement `mysql://`, utilisateur vide
  compris), ainsi que `password=`, `pwd=` et `pass=` quelle que soit leur casse. Le masque couvre
  toute la valeur, jusqu'au `;`, au `&` ou à la fin de la ligne, guillemets et espaces compris.

- **Type de champ `"float"`** pour les nombres décimaux : colonne `DOUBLE` avec `sync()`. Un champ
  `"number"` reste une colonne `INT`, où MySQL arrondit les décimales.
  `ORM.introspect()` et `ORM.fromTable()` déclarent les colonnes `float`, `double` et `decimal` en
  `"float"`.
- **`OrvexORM.NULL`** pour écrire un `NULL` SQL : `User.update({ job = OrvexORM.NULL }, where)`.
  Accepté dans `create`, `createMany`, `update`, `updateWhere`, `upsert`, `instance:update()` et
  `tx:insert` / `tx:update` / `tx:upsert`, pour tous les types de champ (`json` compris). Il produit
  un `NULL` littéral, sans paramètre lié ; sur l'instance, la clé devient `nil`. Refusé dans un
  `where` (utiliser `whereNull()`) et dans les paramètres bruts, avec le message `ORM.NULL is only a
  write value; use whereNull() in a where, or write NULL in raw SQL`, ainsi que sur `deleted_at`. La valeur est en
  lecture seule (`[OrvexORM] ORM.NULL is read-only`). Aussi exposé en `OrvexHelpers.NULL`, avec
  `OrvexHelpers.isNull(value)`.
- **`OrvexORM.escapeLike(text)`** échappe `!`, `%` et `_` (en les préfixant de `!`) pour chercher un texte saisi par un
  joueur tel quel : `whereLike("name", "%" .. OrvexORM.escapeLike(search) .. "%")`. Un argument
  qui n'est pas une chaîne lève `[OrvexORM] escapeLike(): expected a string, got <type>`.
- **`tx:commit()` et `OrvexORM.transaction(fn)` retournent trois valeurs** : `success`,
  `partiallyCommitted` (un commit non atomique en échec a appliqué une partie des requêtes) et
  `cause` (par exemple `query 2 failed: <erreur>`). La première valeur ne change pas. Un échec dont
  la cause est connue est journalisé en avertissement (`[OrvexORM] transaction commit failed`).
- **Convar `orvex_query_timeout`** : délai maximal d'une requête en millisecondes, 60000 par
  défaut, `0` ou moins pour le désactiver. Au-delà, l'appel lève `QUERY_TIMEOUT`
  (`query timed out after N ms: <début de la requête>`) et le pilote annule la requête sur le
  serveur. S'applique à toutes les requêtes, transactions comprises.
- **Guide de contribution** (`CONTRIBUTING.md`) : prérequis, tests, lint, conventions, documentation
  et procédure de release.
- **`stats().largeResults`** : nombre de résultats (ou de lots) de plus de 10 000 lignes, par
  ressource, et leur total dans `counters.largeResults`. Le guide de connexion donne le coût
  mesuré d'un gros résultat sur FXServer et conseille la pagination.
- **Latence récente dans `stats()`** : chaque type d'appel de `latency` ajoute `peakMs` (l'appel
  le plus lent depuis le démarrage ou la dernière remise à zéro) et `recent` (`p50Ms`, `p95Ms`,
  `p99Ms`, `maxMs` et `count` sur la dernière minute). `count`, `totalMs` et `maxMs` ne changent
  pas.
- **Commande console `orvexorm`** : `orvexorm status` affiche `info()` et `stats()` sans hôte,
  identifiants, SQL ni paramètre ; `orvexorm reset` remet à zéro les pics et la fenêtre récente.
  Commande restreinte, réservée à la console du serveur. Une autre ressource peut la lancer par
  `ExecuteCommand` sans que le pilote la distingue de la console : `orvexorm reset` écrit donc le
  nom de la ressource qui l'a lancée. Le guide de connexion ajoute une
  procédure d'incident (symptôme, lecture de `orvexorm status`, action).
- **Budget mémoire du cache** : chaque cache est aussi borné en taille, 64 Mio par défaut
  (option `maxBytes` d'`OrvexCache.new`), estimés à partir des lignes. Au-delà, les entrées les
  moins récemment lues partent ; un résultat plus gros que ce budget n'est pas mis en cache.
  `cacheStats()` ajoute `bytes` et `maxBytes`.
- **Grands entiers sur MySQL et MariaDB** : un test de conformance vérifie qu'un identifiant
  64 bits passé en chaîne (`WHERE id = ?`, en lecture, mise à jour et suppression, avec et sans
  index) désigne la seule ligne voulue sur MySQL 8.0 et 8.4 et MariaDB 10.4 et 11.4. L'écart
  craint (comparaison en virgule flottante) ne se produit pas : aucun changement du pont.
- Nouveau guide **Events réseau et base de données** (EN et FR) : copier `source` avant la première requête, identifier le joueur par sa licence plutôt que par son ID serveur, vérifier le type et les bornes de chaque argument, passer par une liste fixe côté serveur pour toute colonne, opérateur ou tri choisi par le client (le builder ne refuse pas une colonne non déclarée), ne jamais mettre d'entrée client dans `whereRaw`, `whereInSub`, `whereNotInSub`, `whereExists`, `orderByRaw`, `having`, `select`, `groupBy` ni le SQL brut, choisir soi-même les champs écrits, ne jamais renvoyer l'erreur de la base au joueur et limiter la fréquence des appels.
- Installation par recette txAdmin documentée (EN et FR) : tâches `download_file` et `unzip` pour récupérer la release, ligne `set orvex_connection_string "{{dbConnectionString}}"` dans le `server.cfg`, et les mots de passe que la chaîne de txAdmin, non encodée, ne laisse pas passer (`?`, `%`, `@` avec `/`). `charset=utf8mb4`, que txAdmin ajoute à cette chaîne, est désormais accepté sans avertissement au démarrage, puisque le pilote parle toujours en utf8mb4. Une autre valeur de `charset` reste ignorée, avec un avertissement qui le dit.
- Les principales convars apparaissent dans la page **Project Settings** de FxDK, sous **OrvexORM** (directive `convar_category` du `fxmanifest.lua`) : chaîne de connexion masquée et jamais pré-remplie, `orvex_query_timeout`, `orvex_transaction_timeout`, `orvex_boot_wait_ms`, `orvex_slow_query_ms`, `orvex_large_result_rows` et `orvex_error_events`, avec leurs valeurs par défaut et leurs bornes. Ce sont toujours des convars `set`, ni envoyées aux joueurs ni publiées dans la liste des serveurs. Un test vérifie que ces valeurs restent celles du pilote.
- Option `retries` de `ORM.interactive` : `ORM.interactive(fn, { retries = 3 })` relance `fn` en entier, dans une nouvelle session, quand la session de la transaction (une de ses requêtes ou le `COMMIT`) a échoué sur `DEADLOCK` ou `SERIALIZATION_FAILURE`. Sur ces deux erreurs, la base a déjà tout annulé : rien de ce que la tentative ratée a écrit par `tx` n'est gardé. Un `DEADLOCK` levé par une requête du pool lancée depuis `fn` n'est pas relancé, même quand `fn` a rattrapé avant lui un `DEADLOCK` de la session. Pause aléatoire entre deux tentatives, entre la moitié d'un plafond et ce plafond : 25 ms avant la première relance, doublé à chaque relance, 1 s au plus. De 0 à 10, 0 par défaut : sans l'option, rien ne change. Jamais de relance après `LOCK_TIMEOUT`, une erreur Lua de `fn`, un rollback non confirmé ou `COMMIT_UNKNOWN`. Chaque relance est signalée dans le log avec le code et le numéro de tentative, sans SQL ni paramètre. Attention : ce que `fn` fait hors de `tx` est refait à chaque tentative, qu'il s'agisse d'un `TriggerClientEvent` ou d'une écriture par un modèle non lié, `ORM.raw` ou `ORM.transaction`, qui n'est pas annulée.
- Convar `orvex_debug` pour piloter le mode debug depuis le serveur, sans toucher au code : `true` l'active dans toutes les ressources, `false` le coupe partout, et une liste (`set orvex_debug "esx_core,my_shop"`) ne l'active que dans les ressources nommées. Renseignée, elle passe avant `ORM.debug()` ; vide, chaque ressource garde son choix. L'ORM la relit au plus une fois par seconde. La commande console `orvexorm debug` affiche sa valeur, et `orvexorm debug add|remove <ressource>` ou `orvexorm debug clear` la modifient en nommant la ressource à l'origine du changement. Les lignes de debug ne contiennent toujours aucune valeur de paramètre.
- Compatibilité RedM documentée : OrvexORM déclare `game 'common'` et se charge sur un serveur RedM sans aucun changement (même installation, mêmes convars, mêmes prérequis). La recette de la 2.0.0-rc.2 a été rejouée sur un FXServer en mode RedM (`gamename rdr3`) avec MySQL 8.4, MariaDB 10.4 et PostgreSQL 17 : tout passe ([résultats](tests/fivem/RESULTS-redm-2.0.0-rc.2.md)).
- Le journal des requêtes lentes (`orvex_slow_query_ms`) nomme la ressource qui a envoyé la requête (`resource`) et découpe sa durée : `dbMs` (temps sur la connexion, mesuré par le pilote), `poolWaitMs` (attente d'une connexion libre) et `bridgeMs` (le reste : exports et ticks du serveur). Le seuil porte toujours sur la durée totale. Les transactions interactives et les pilotes perso sans ces mesures n'ont que `resource` et `durationMs`. Jamais de paramètre dans la ligne.
- Événement serveur local `orvexorm:error` : chaque requête qui échoue sur une erreur typée le déclenche avec quatre champs seulement, `code`, `resource`, `durationMs` et `retryable`. Ni SQL, ni paramètre, ni message, ni `dbMessage`. Il couvre les modèles, le SQL brut, les lots de `ORM.transaction` (y compris ceux d'un pilote perso lancés requête par requête avec `allowNonAtomicTransactions`, qui renvoient alors aussi l'erreur typée en quatrième valeur) et les requêtes, `BEGIN` et `COMMIT` de `ORM.interactive`. `set orvex_error_events false` le coupe.
- Convar `orvex_large_result_rows` : le seuil de l'avertissement de gros résultat, jusqu'ici fixé à 10 000 lignes, se règle depuis le `server.cfg` (0 à 10 000 000, 10 000 par défaut). Avec `set orvex_large_result_rows 1000`, la console signale les ressources qui lisent trop bien avant la limite `maxRows`. `0` coupe l'avertissement et le comptage dans `stats().largeResults`. La ligne donne toujours la ressource et le nombre de lignes, jamais le SQL, au plus une fois par minute et par ressource, et indique maintenant le seuil en vigueur (`orvex_large_result_rows: N`). Une valeur invalide empêche le démarrage (`CONFIG_INVALID`). Le pilote la lit au démarrage de `orvexorm`.
- `OrvexLogger.setSink(fn)` est documenté : il reçoit la ligne JSON et la table de ses champs, déjà masqués, pour la seule ressource qui l'appelle.
- Les échecs de connexion donnent une piste en clair après le code système : `ENOTFOUND` (nom d'hôte introuvable), `EAI_AGAIN` (DNS), `ECONNREFUSED` (rien n'écoute sur ce port), `ETIMEDOUT` (hôte muet, pare-feu ?), `EHOSTUNREACH` et `ENETUNREACH` (pas de route), `ENOENT` (pas de fichier socket). Le message ne cite toujours ni l'hôte, ni le port, ni le chemin.
- Un `?` non encodé dans le mot de passe d'une URL est signalé, sans changer ce qui est accepté : quand un `@` suit le premier `?`, le refus `CONFIG_INVALID` se termine par « écris-le %3F », et une chaîne qui passe quand même avertit si une option inconnue contient un `@`. Aucune valeur n'est citée.
- Temps passé sur la base par ressource : `stats().resourceLatency` donne, pour chaque ressource, son nombre d'appels, leur durée totale, le plus lent et le p95 de la dernière minute (requêtes, lots et ouverture des transactions interactives, attente du pool comprise). `orvexorm status` affiche les 10 ressources qui occupent le plus la base, et `orvexorm reset` remet ces mesures à zéro avec les pics. L'entrée d'une ressource disparaît à son arrêt, et ses appels encore en cours à ce moment ne comptent pas pour l'instance qui redémarre ; 256 ressources au plus sont mesurées à la fois. Jamais de SQL ni de paramètre.
- Nouvelle page de doc « Dépannage » : les erreurs de connexion classées par symptôme (base injoignable, chaîne refusée, identification refusée, TLS, version du serveur), avec quoi faire pour chacune.
- Le jeu du serveur apparaît dans `info()` (champ `game`, tiré de la convar `gamename` : `"gta5"` sur FiveM, `"rdr3"` sur RedM) et à la fin de la première ligne de `orvexorm status`. Un rapport de bug dit ainsi sur quel jeu il tourne.
- `OrvexORM.stats()` et `OrvexORM.ping()` : une ressource qui importe l'ORM lit les statistiques du pilote sans passer par l'export ni son enveloppe, et mesure un aller-retour avec la base. `stats()` répond tout de suite, même hors d'un thread ; `ping()` attend la base et lève une erreur typée si elle ne répond pas. Avec un adaptateur perso dont le pilote n'a pas ces méthodes, l'appel lève une erreur qui le dit.
- Journal des requêtes dans le Studio (« Query log ») : pendant une session du Studio, le pilote garde en mémoire les 500 dernières requêtes, avec l'heure, la ressource, la durée, le nombre de lignes ou le code d'erreur, et le SQL avec ses `?` (ses 2048 premiers caractères, espaces regroupés). Le Studio masque les mots de passe écrits en dur dans le SQL, puis le coupe à 300 caractères pour l'afficher. Jamais de valeur de paramètre, rien sur le disque. La page filtre par ressource, cherche dans le SQL, trie par durée et surligne les requêtes qui atteignent `orvex_slow_query_ms`. Le journal démarre avec `orvexstudio`, s'efface avec `orvexstudio stop` ou à l'expiration du token, et passe par `GET /api/queries`, derrière le token du Studio. Un lot qui échoue sans requête en cause (pool plein, base injoignable, options invalides, `COMMIT` en échec) tient sur une seule ligne, `batch of N statements`. Seule la ressource `orvexorm` peut se servir du nouvel export `queryLog`.
- Scopes du profiler de FXServer : pendant un `profiler record`, le travail Lua de l'ORM apparaît dans la ressource qui l'importe sous `orvexorm:sql` (construction du SQL), `orvexorm:hydrate` (lignes transformées en instances) et `orvexorm:cache` (clés, stockage, invalidation). Aucun scope ne reste ouvert pendant un appel à la base ni autour des hooks. Rien à activer : l'état du profiler est relu au plus une fois par seconde, et hors enregistrement un appel couvert ne coûte qu'une lecture de l'horloge.
- `OrvexORM.rawSingle(sql, params?)` renvoie la première ligne d'une requête brute, ou `nil` s'il n'y en a pas. `OrvexORM.rawScalar(sql, params?)` renvoie la première colonne de cette ligne, dans l'ordre du `SELECT`, ou `nil` s'il n'y a pas de ligne ou si la valeur est `NULL` : `rawScalar("SELECT COUNT(*) FROM users WHERE job = ?", { job })`. Mêmes paramètres liés et même invalidation du cache que `ORM.raw`. `rawScalar` a besoin des noms de colonnes que renvoie le pilote fourni ; avec un adaptateur perso qui ne les donne pas, il lève une erreur qui le dit. Il lève aussi une erreur quand le nom de la première colonne revient plus loin dans le `SELECT` (`SELECT a.id, b.id ...`), puisque la ligne n'en garde qu'une valeur : un alias règle le problème.
- `:orderByRaw(sql, params?)` trie selon une expression avec des paramètres liés : `:orderByRaw("FIELD(status, ?, ?)", { "open", "closed" })`. Ses `?` sont liés après ceux du `WHERE` et du `HAVING`, et ses paramètres sont contrôlés comme ceux de `whereRaw`. Elle remplace le tri précédent ; `paginate()` et `chunk()` ajoutent la clé primaire derrière pour départager les égalités, sauf sur une requête groupée, `DISTINCT` ou avec `HAVING`. `chunkById()` et les curseurs trient sur leur propre colonne. `count()` et les agrégats l'ignorent, `exists()` aussi, sauf quand les lignes sont verrouillées par `lockForUpdate()`. Le texte est inséré tel quel : jamais de saisie du joueur dedans.
- `:keyBy(column)` retourne les lignes d'une requête dans une table indexée par une colonne (des instances sur un modèle), et `:pluckKeyed(valueColumn, keyColumn)` une colonne indexée par une autre, sans créer d'instances : `User.query():pluckKeyed("money", "identifier")` donne `{ ["license:abc"] = 1500 }`. Les raccourcis `Model.keyBy(column, where?)` et `Model.pluckKeyed(valueColumn, keyColumn, where?)` prennent un `where` comme `pluck`. Sur une clé en double, la dernière ligne l'emporte ; une clé `NULL` ou une colonne de clé absente du `SELECT` lève une erreur. Les colonnes sont citées par le dialecte, comme pour `pluck`, et `pluckKeyed` refuse deux colonnes qui reviendraient sous le même nom (`jobs.id` et `users.id`).
- `OrvexORM.onShutdown(fn, opts?)` lance `fn` dans un thread quand txAdmin annonce l'arrêt du serveur (`txAdmin:events:serverShuttingDown`), une seule fois. Seul l'événement envoyé par la ressource `monitor` compte. `fn` reçoit `delayMs`, le délai laissé par txAdmin, et `budgetMs`, le temps dans lequel finir : `opts.budgetMs` plafonné à 80 % du délai (la valeur par défaut), pour que l'avertissement tombe avant l'arrêt. Un callback qui tourne encore au-delà de son budget, ou qui lève une erreur, est signalé dans le log. Un callback enregistré après l'annonce tourne tout de suite avec le temps qui reste ; s'il n'en reste plus, il tourne quand même et le log le signale. Sans txAdmin, rien ne change. À la même annonce, le pilote écrit une ligne avec les connexions occupées, les requêtes en attente d'une connexion et les transactions interactives ouvertes. Rien n'est refusé ni fermé avant l'arrêt d'`orvexorm`. Le guide « Connexion » explique comment sauvegarder sur les annonces de redémarrage (`scheduledRestart`) plutôt qu'à la dernière seconde.

### Changements cassants

- **OrvexORM n'utilise plus que son propre pilote.** L'AutoDriver 1.x (`database/mysql.lua`), qui
  passait par oxmysql ou mysql-async, est supprimé, avec la globale `OrvexMySQLDriver`. L'adapter
  par défaut est maintenant `OrvexAdapter.new(OrvexDriver.new())` : `ensure orvexorm` suffit, sans
  oxmysql ni mysql-async, et `ORM.ready()` donne à cet adapter la variante du serveur. Les autres
  ressources peuvent garder oxmysql, mais OrvexORM ne s'en sert plus. Les valeurs de retour de
  `execute`, `scalar`, `transaction` et `ORM.transaction` ne changent pas. Un pilote personnalisé
  passé à `OrvexAdapter.new(driver)` doit fournir `run(sql, params, opts)` pour `adapter:run()`
  (`Result.fromLegacy` disparaît) ; `execute` et `scalar` suffisent pour le reste.
  `Helpers.quoteId`, `Helpers.quoteColumnList`, `Helpers.quoteLiteral` et `Helpers.placeholders`
  sont retirés : les identifiants et les littéraux passent par le dialecte
  (`adapter.dialect:quoteId(nom)`). `OrvexDriver.isQueryTimeout` ne reconnaît plus que le code
  `QUERY_TIMEOUT`, plus le texte d'erreur de l'AutoDriver.
  Un pilote personnalisé dont la requête a pu s'appliquer malgré l'erreur (délai dépassé, commit
  incertain) doit lever `OrvexDriver.newError("QUERY_TIMEOUT", message)` ou `"COMMIT_UNKNOWN"` :
  avec une autre erreur, une migration en échec libère sa réservation.
- **SQL brut sur PostgreSQL : l'id d'un `INSERT` passe par `RETURNING`.** PostgreSQL ne renvoie
  pas d'id généré sans `RETURNING`. Sur PostgreSQL, `ORM.rawExec("INSERT ...")` renvoie donc `nil` :
  écrivez `INSERT ... RETURNING id` pour obtenir l'id (la première colonne de la ligne renvoyée).
  `ORM.raw` renvoie les lignes de toute requête qui en produit, `INSERT ... RETURNING` compris, et
  la réponse d'écriture (`affectedRows`, `insertId`, `changedRows`) sinon.
- **Studio : forme normalisée des colonnes.** `GET /api/tables/:t/schema` renvoie
  `{ schema, primaryKey }`, où chaque colonne a la forme d'`ORM.introspect` (`name`, `rawType`,
  `type`, `nullable`, `default`, `primary`, `autoIncrement`, `generated`, `enumValues`) au lieu des
  lignes de `DESCRIBE` (`Field`, `Type`, `Null`, `Key`, `Default`, `Extra`). La liste des tables
  vient d'`information_schema` (tables de base du schéma courant ; les vues n'y sont plus). Un
  `studio.html` personnalisé doit lire ces nouveaux champs.
- **Studio : clé primaire vérifiée par le serveur.** `PUT` et `DELETE /api/tables/:t/rows`
  exigent que `pk` nomme exactement la clé primaire de la table : une clé partielle, une colonne
  hors de la clé, une table sans clé primaire ou une clé primaire binaire reçoivent `422`. Les
  colonnes écrites, filtrées ou triées doivent exister dans la table (`422` sinon), et
  `GET /api/tables/:t/count` ne compte plus qu'une table de base que liste l'introspection (une
  vue ou une table du catalogue reçoit `404`). Une colonne binaire (`BLOB`, `bytea`) n'est plus
  modifiable par le Studio et s'affiche `[binary, N bytes]` ; elle ne se trie plus et ne se filtre
  qu'avec `IS NULL` / `IS NOT NULL`. Une colonne JSON ne se trie plus et ne se filtre qu'avec
  `LIKE`, `IS NULL` et `IS NOT NULL`. Une colonne générée est en lecture seule sur les trois bases,
  et le serveur refuse de l'écrire. Les dates s'affichent et s'écrivent en
  `AAAA-MM-JJ HH:MM:SS[.mmm]`, heure locale du serveur, millisecondes gardées à l'édition.
- **Studio : erreurs de la base.** Une erreur du pilote arrive au navigateur avec un code Studio,
  un message générique et le code stable du pilote dans `error.reason` (`UNIQUE_VIOLATION`,
  `INVALID_VALUE`…), jamais le texte du serveur : une valeur en double reçoit `409 CONFLICT`, une
  valeur invalide `422`, un délai dépassé `504`, une base injoignable `503` (avant : `500` pour
  toute erreur).

- **`ORM.introspect()` et `ORM.fromTable()` lisent `information_schema`** au lieu de `DESCRIBE`.
  Une colonne `varchar` en collation binaire (`utf8mb4_bin`) devient un champ `exact_string`, et une
  colonne JSON de MariaDB (`LONGTEXT` avec `json_valid()`) un champ `json` au lieu de `string`.
  Seuls `tinyint(1)` (signé ou non) et `bit(1)` deviennent `boolean` : un `bit(n)` plus large,
  que la 1.x lisait en `boolean`, devient un champ `string`. Sur PostgreSQL, une colonne
  `GENERATED ALWAYS AS (…) STORED` porte son expression (`generationExpression`), comme sur MySQL.
  `ORM.fromTable()` refuse une table à clé primaire composite sans `opts.primaryKey` (la 1.x prenait
  la dernière colonne de la clé).
- **`Model.sync()` et le Schema Builder passent par le dialecte.** Une colonne `json` ou `auto`
  nullable de `Model.sync()` s'écrit `JSON NULL` / `TEXT NULL`, sans `DEFAULT NULL` (comme
  `t:json()` et `t:text()`). `OrvexMigration.generateCreateSQL()` renvoie une liste de requêtes
  (plusieurs sur PostgreSQL) au lieu d'une chaîne, `OrvexMigration.TYPE_MAP` disparaît
  (remplacé par `FIELD_COLUMN_TYPES`, types de colonne et non SQL), et les colonnes d'un
  `TableBuilder` sont des descriptions (`OrvexColumnSpec`) et non du SQL. `schema:toSQL()` peut
  contenir une fonction : le renommage différé de MariaDB avant 10.5.2.
- **Une migration dont le résultat est incertain garde sa réservation** : en plus du délai
  dépassé, `COMMIT_UNKNOWN` et `DRIVER_UNRESPONSIVE` laissent la ligne de `orvex_migrations`
  en place, à vérifier à la main.

- **L'upsert ne met plus à jour les colonnes de la cible du conflit.** `Model.upsert` ne réécrit
  plus la clé primaire (`id = VALUES(id)` disparaît de `ON DUPLICATE KEY UPDATE`) : sur MySQL,
  une ligne trouvée par une autre clé unique garde son id au lieu de prendre celui des données.
- **Paramètres nommés refusés partout.** `ORM.raw`, `whereRaw`, `having`, `tx:addRaw` et les
  sous-requêtes refusent des paramètres `{ ["@id"] = 1 }`, quel que soit le pilote, avec une
  erreur qui renvoie au guide de migration : utiliser des `?` et un tableau.
- **`Model.create` sans `AUTO_INCREMENT`.** Un id généré de `0` (table sans `AUTO_INCREMENT`,
  clé primaire absente des données) est lu comme « pas d'id » : l'instance n'a plus `id = 0`. Un
  `update` ou un `delete` sur cette instance lève `<méthode>(): the instance has no 'id' value`
  au lieu de viser la ligne `id = 0` : il faut fournir la clé dans les données du `create`.
- **Callbacks de relation typées.** `whereHas`, le chargement (`include`) et `countByRelation`
  connaissent maintenant les champs déclarés du modèle lié : une valeur y est contrôlée contre
  leur type, comme dans `Model.query()`. `q:where("user_id", "5")` sur un champ `number`, accepté
  avant, lève `expected number, got string` (passer `5`). Sur PostgreSQL, une égalité sur un
  champ `string` y passe par `LOWER()`.
- **`ORM.binary()` ne se contrefait pas.** Seule une valeur créée par `ORM.binary()` dans la
  ressource s'écrit en binaire. Une table `{ __orvex_b64 = "…" }` venue d'un client, ou passée
  par un export d'une autre ressource, est refusée comme toute table : par la validation d'un
  champ `string` (`expected string, got table`), dans les données d'une écriture et dans les
  paramètres de `ORM.raw`, `whereRaw` ou `tx:addRaw`.
- **`conflict` d'un upsert contrôlé.** `Model.upsert`, `tx:upsert` et `Query.upsert` refusent un
  `conflict` qui n'est pas un tableau non vide de noms de colonnes, sur toutes les bases (une
  chaîne comme `{ conflict = "identifier" }` passait en silence sur MySQL et mettait à jour toutes
  les colonnes). Avec un `conflict` qui ne contient pas la clé primaire, des données qui la
  contiennent sont refusées : sur MySQL, une clé primaire envoyée par un client pouvait réécrire
  la ligne d'un autre joueur, puisque `ON DUPLICATE KEY UPDATE` réagit à toute clé unique.

- **FXServer 12913 ou plus récent et Node 22 requis.** Le manifeste déclare
  `node_version '22'` et `dependencies { '/server:12913' }`, et charge le bundle de pilote
  `dist/orvex-driver.js` en premier. Sur un runtime plus ancien, la ressource ne démarre pas ; si
  le bundle tourne malgré tout sous Node 20, ses exports répondent `RUNTIME_UNSUPPORTED`. La
  description du manifeste ne mentionne plus oxmysql.
- **Toutes les erreurs de la librairie commencent par `[OrvexORM]`**, y compris celles du query
  builder, des migrations, de l'adaptateur et des drivers (avant : sans préfixe, ou `OrvexORM:`).
  Du code qui compare un message d'erreur en entier doit être adapté.
- **Écritures sans résultat.** Une écriture de modèle (`create`, `update`, `delete`, `increment`,
  `restore`...) dont le driver retourne `nil` lève maintenant
  `[OrvexORM] write on '<table>' failed: the driver returned no result`, au lieu de renvoyer une
  instance ou un succès fictifs. Le pilote intégré renvoie toujours un résultat pour ces
  requêtes : seul un pilote personnalisé est concerné.
- **`createMany` lève une erreur** si la transaction d'un lot (au-delà de 1000 lignes) échoue.
- **`include` avec une relation inconnue** lève une erreur au lieu d'être ignoré.
- **`update()` sans colonne à modifier** lève une erreur au lieu d'envoyer un `SET` vide.
- **Liste de migrations validée.** Une migration sans `name`, ou un nom en double, lève une erreur
  avant toute exécution.
- **`Model.sync()` et `Migration.sync()`** lèvent une erreur si le `CREATE TABLE` échoue.
- **`t:timestamps()`** ne pose plus `DEFAULT CURRENT_TIMESTAMP` ni `ON UPDATE` : MySQL les
  remplissait dans le fuseau de la session alors que l'ORM écrit en UTC. Une ligne insérée en SQL
  brut doit maintenant fournir `created_at`/`updated_at`.
- **Dates relues en chaîne.** À chaque lecture de modèle (`find`, `findAll`, `query`, `refresh`,
  relations), une colonne `date`, `datetime` ou `timestamp`, y compris `created_at`, `updated_at`
  et `deleted_at`, que le driver renvoie en nombre (epoch en millisecondes ou en secondes, comme
  oxmysql) devient la chaîne `"AAAA-MM-JJ[ HH:MM:SS]"` stockée, au lieu d'un nombre. Une valeur lue
  peut ainsi être réécrite sans l'erreur `expected string, got number`. Du code qui faisait des
  calculs sur ces nombres doit être adapté. `Serializer.decode` renvoie maintenant l'heure locale
  au lieu de l'heure UTC.
- **Paramètres bruts contrôlés.** `whereRaw`, `whereInSub`, `whereNotInSub`, `whereExists`,
  `having`, `ORM.raw`, `ORM.rawExec` et `tx:addRaw` lèvent
  `[OrvexORM] <méthode> param <n>: the value must be a string, number or boolean, got <type>` pour
  une table, une fonction, `nil` ou `ORM.NULL` en paramètre (message `finite number` pour `NaN` et
  l'infini), et `[OrvexORM] <méthode>: the params array has a nil hole` pour un tableau à trou
  comme `{ 1, nil, 3 }`. `params` doit être une table. Un `NULL` s'écrit directement dans le SQL.
  `having()` avec une clause qui n'est pas une chaîne lève
  `[OrvexORM] having() requires a SQL string, got <type>`.
- **Valeurs d'écriture contrôlées.** Une table (hors champ `json`/`auto`), une fonction, `NaN` ou
  l'infini dans les données d'une écriture lèvent
  `[OrvexORM] <méthode>('<table>') column '<colonne>': the value must be ...`, y compris pour
  `tx:insert`, `tx:update` et `tx:upsert`, qui les envoyaient sans contrôle. Les champs `number` et
  `float` refusent aussi `NaN` et l'infini à la validation :
  `[OrvexORM] Field 'x': expected a finite number, got nan`.
- **`upsert` sur un modèle `softDelete` restaure la ligne** : `deleted_at` est remis à `NULL` dans
  l'`INSERT` et dans `ON DUPLICATE KEY UPDATE`. `afterUpsert` reçoit `deleted_at = ORM.NULL`.
- **`restore` ne touche plus les lignes actives** : la requête ajoute `deleted_at IS NOT NULL`, donc
  `updated_at` des lignes actives n'est plus modifié et elles ne sont plus comptées. `inst:delete()`
  sur une instance déjà supprimée renvoie `0` et garde la date de suppression d'origine ;
  `inst:restore()` sur une ligne active renvoie `0` sans modifier l'instance.
- **`min()` et `max()` ne convertissent plus que les décimaux canoniques** : `"0612345678"`,
  `"0x1F"`, `" 12 "` ou `"1e5"` sont renvoyés tels quels (avant : `612345678`, `31`, `12`,
  `100000`). `"42"`, `"-3.25"` et `"0.5"` restent convertis. `sum` et `avg` ne changent pas.
- **Agrégats sur une requête regroupée.** `sum`, `avg`, `min` et `max` sur un builder avec
  `groupBy`, `having` ou `distinct` portent sur les lignes retournées, à travers une table dérivée,
  comme `count()` (avant : seul le premier groupe était lu). Avec la sélection par défaut et un
  `groupBy`, agréger une colonne absente du `groupBy` fait lever par MySQL `Unknown column 't.x'`
  au lieu de renvoyer une valeur fausse.
- **`whereHas` sur une relation vers la même table** aliase la table liée en `orvex_rel`
  (`OrvexRelations.SUBQUERY_ALIAS`) pour corréler la sous-requête. Dans la callback, une colonne
  qualifiée doit s'écrire `orvex_rel.colonne` : le nom de la table désigne désormais la ligne
  parente. Entre deux tables différentes, le SQL ne change pas.
- **Studio : `404 NOT_FOUND` sur une ligne absente.** `PUT` ou `DELETE /api/tables/:t/rows` sur
  une ligne qui n'existe pas renvoie `404` avec le code `NOT_FOUND` au lieu de `200` avec
  `affectedRows = 0`. Un `UPDATE` qui ne change aucune valeur d'une ligne existante renvoie
  toujours `200`, avec `affectedRows = 1` (lignes trouvées) : la requête de vérification qui
  suivait un `UPDATE` sans effet est retirée.
- **Studio : tokens périodiques refusés.** `orvex_studio_token` refuse un motif répété
  (`0123456789` quatre fois, un motif de 16 caractères doublé), même s'il passait le contrôle
  d'entropie : le Studio ne démarre pas. Régénère le token avec `openssl rand -hex 32`.
- **Requêtes longues** : une requête de plus de 60 secondes lève maintenant `QUERY_TIMEOUT`
  (`orvex_query_timeout`). Une migration longue doit relever ce convar ; la requête a pu
  s'exécuter sur le serveur malgré l'erreur.
- **Migrations : ordre des requêtes et messages.** La ligne de suivi est écrite **avant** le `up`
  (et supprimée s'il échoue) ; `rollback()` passe le lot de la ligne en négatif avant le `down`.
  Si la ligne de suivi ne peut pas être écrite, la migration n'est plus exécutée du tout :
  `migration 'X' could not be recorded, so it was not run (N migration(s) applied before it)`
  remplace `was applied but could not be recorded`. Un serveur arrêté pendant un `up` laisse la
  migration enregistrée (elle n'est plus rejouée) ; arrêté pendant un `down`, il laisse la ligne
  avec un lot négatif, à rétablir à la main.
- **`where` vide refusé.** `find`, `findAll`, `findOrFail`, `first`, `exists`, `count`, `pluck`,
  `sum` / `avg` / `min` / `max`, `countByRelation` et `query():where(table)` lèvent
  `[OrvexORM] <méthode>(): empty where (a nil value removes its key); use Model.all() / Model.first() for no filter`
  pour une table vide passée explicitement. En Lua, `{ discord = nil }` vaut `{}` : la recherche
  visait jusqu'ici toutes les lignes (`exists` renvoyait `true` pour un joueur sans Discord lié).
  Une valeur qui n'est pas une table (`false`, une chaîne) lève `<méthode>(): where must be a table,
  got <type>`. Sans argument, ces méthodes restent sans filtre. `findOrCreate` et `updateOrCreate`
  exigent un `where` non vide (avant, `updateOrCreate({}, data)` modifiait la première ligne).
- **Type des valeurs de `where` contrôlé.** Une valeur dont le type ne correspond pas à celui de sa
  colonne déclarée lève `[OrvexORM] <méthode> where '<colonne>': Field '<colonne>': expected
  string, got number` (ou l'équivalent dans le query builder), y compris pour une clé qualifiée
  (`["codes.code"]`), les éléments de `IN` / `BETWEEN`, `after` et `before`. MySQL convertissait
  sinon la colonne : `code = 0` correspondait à toutes les chaînes non numériques. Une colonne
  `number` ou `float` accepte aussi une chaîne décimale (`"42"`), une colonne `boolean` `0` et `1`.
  Les colonnes `auto` et `json`, les colonnes non déclarées, `LIKE` et `IS` ne sont pas contrôlés.
- **Studio : en-tête `Host` contrôlé.** Seuls `localhost`, une adresse IP et les noms du nouveau
  convar `orvex_studio_host` sont acceptés ; un autre nom, ou une requête marquée
  `Sec-Fetch-Site: cross-site`, reçoit un `404` silencieux, sans être compté. Une page tierce ne
  peut plus épuiser la limite de requêtes ni, par DNS rebinding, verrouiller l'adresse de
  l'opérateur. Un Studio ouvert par un nom d'hôte doit ajouter ce nom au convar.
- **Studio : méthodes HTTP.** La page ne répond qu'à `GET` et `HEAD` ; une autre méthode, ou une
  méthode non prévue sur une route `/api/*`, reçoit `405` avec l'en-tête `Allow` (avant : la page,
  ou `404`).
- **Migrations concurrentes : le perdant lève une erreur.** Le `migrate()` qui perd la réservation
  d'une migration lève `[OrvexORM] migration '<nom>' is recorded but its run could not be confirmed
  ...` au lieu de renvoyer un compte partiel sans erreur, puisqu'il ne sait pas si le `up` du
  gagnant a abouti.
- **Migrations : un délai dépassé garde la ligne de suivi.** Un `up` qui dépasse
  `orvex_query_timeout` ne supprime plus sa réservation, car la base peut encore exécuter le DDL ; il
  lève `[OrvexORM] migration '<nom>' timed out and may still be running on the database server ...`.
  Une réservation dont l'`INSERT` expire lève `the reservation of migration '<nom>' timed out and
  may still be written` : la migration n'est pas lancée.
- **`maxRows` vaut 10 000 par défaut** (50 000 avant). Un résultat arrive en Lua d'un bloc sur le
  thread principal : 50 000 lignes y coûtaient 290 ms de saccade (spike S1). Un résultat de plus
  de 10 000 lignes lève maintenant `RESULT_TOO_LARGE`. Pagine ces lectures, ou relève `maxRows`
  dans la chaîne de connexion (jusqu'à 10 000 000). L'avertissement au-delà de 10 000 lignes
  reste actif quand `maxRows` est relevé.

### Changements

- Documentation : l'anglais devient la langue par défaut du site, servi à la racine
  (`https://fxstack-labs.github.io/orvexOrm/`). Le français passe sous `/fr/` et se choisit dans le
  sélecteur de langue ; les anciennes adresses en `/en/` n'existent plus.
- README : `README.md` est désormais en anglais, avec un sélecteur vers `README.fr.md`, qui garde
  le même contenu en français. Les deux fichiers sont livrés dans le zip de la release.
- Vérification dès la déclaration :
  - un hook à l'événement inconnu, ou dont la fonction n'est pas appelable, est refusé ;
  - un scope doit avoir un nom en chaîne et une fonction appelable ;
  - hasOne, hasMany et belongsTo exigent `opts.foreignKey` ;
  - le modèle lié doit être un modèle de `ORM.model` ;
  - `opts.relations` doit être une fonction.
- chunk, chunkById et whereHas vérifient leur rappel. whereRaw, whereExists, select et groupBy exigent une chaîne SQL non vide. `groupBy(nil)` retire toujours le GROUP BY.
- Les notes de release pointent vers la documentation française ; les README livrés dans le zip renvoient au CHANGELOG et au guide de contribution sur GitHub.
- Site : l'image de partage (`social-card.jpg`) est refaite pour la 2.0 et ne cite plus oxmysql ni mysql-async.
- Tests : `up.sh` recrée les bases de test quand `gen-certs.sh` renouvelle les certificats (moins de 2 jours de validité), pour qu'elles les chargent. Recette FXServer : ressource `tests/fivem/audit-consumer` (`orvexaudit`), `orvex_slow_query_ms` et jeton du Studio ajoutés à la section 13 de la checklist, résultats du 8 décembre dans `RESULTS-2.0.0-rc.1.md`.
- Tests : l'image luacheck locale (`scripts/luacheck/Dockerfile`) tourne par défaut sous un utilisateur non privilégié (65534) ; `scripts/luacheck.sh` la reconstruit seule.

### Sécurité

- **Contrôle du type des valeurs d'un `where`.** Il se contournait en écrivant la colonne
  autrement (`Code` pour `code`, ou `base.table.code`) : sur MySQL, `Code = 0` correspond à toute
  valeur non numérique, et un `delete` visait alors d'autres lignes. Les colonnes sont reconnues
  quelle que soit la casse, avec ou sans nom de base.
- **Mots de passe dans le journal.** `SET PASSWORD FOR … = '…'`, `REPLACE '…'`, `PASSWORD E'…'` et
  les littéraux qui contiennent une apostrophe échappée sont masqués en entier.
- **Cible de `KILL QUERY` lue après authentification.** L'identifiant de connexion du message
  d'accueil MySQL circule en clair avant TLS : un intermédiaire pouvait le remplacer par celui
  d'une autre session, et une requête expirée faisait alors arrêter la requête de cette autre
  session. Avec TLS, le pilote lit désormais l'identifiant par `SELECT CONNECTION_ID()` une fois
  authentifié, sur MySQL comme sur MariaDB. Si cette lecture échoue, la connexion n'est pas ouverte.
  Une connexion TLS coûte donc un aller-retour de plus à l'ouverture.
- **Journal à coût linéaire.** Le masquage des mots de passe dans les URL (`scheme://user:mdp@`)
  prenait un temps quadratique sur une longue suite de lettres : une valeur envoyée par un client
  et reprise dans une erreur journalisée (`findOrFail` dans `ORM.interactive`, par exemple)
  pouvait bloquer le thread Lua plusieurs secondes. Le masquage est maintenant linéaire, et chaque
  chaîne d'une ligne de journal est **coupée à 2 048 octets** (suivis de `...`) après masquage.
- **Détection des tables du cache sur le SQL seul.** Le cache cherchait les tables lues dans sa
  clé, paramètres compris, avec un motif quadratique : une valeur faite de `from a ` répétés
  coûtait des secondes de CPU à chaque recherche avec le cache actif. Seul le texte SQL est
  maintenant analysé, en temps linéaire. Une valeur liée n'ajoute plus de fausse table à l'index.
- **Cache séparé par adaptateur.** Deux modèles du même nom sur deux bases (`opts.adapter`)
  partageaient les entrées du cache global : la seconde base pouvait recevoir les lignes de la
  première. Chaque adaptateur préfixe désormais ses clés. `Cache.makeKey(sql, params, scope?)`
  accepte ce préfixe (lettres et chiffres).
- **DDL dans une transaction interactive.** Sur MySQL et MariaDB, un `ALTER TABLE` ou un autre
  ordre qui valide la transaction de lui-même écrivait ce qui le précédait, et les requêtes
  suivantes partaient en autocommit, alors que `ORM.interactive` annonçait une annulation. La
  session répond maintenant `COMMIT_UNKNOWN` (non rejouable) à cette requête et refuse la suite
  (`TX_ABORTED`). `ORM.interactive` lève `COMMIT_UNKNOWN`, même si `fn` a intercepté l'erreur,
  et invalide le cache des tables écrites.
- **Verrous qui restaient sur une connexion du pool.** `FLUSH TABLES ... WITH READ LOCK`,
  `FLUSH TABLES ... FOR EXPORT` et `BACKUP STAGE` / `BACKUP LOCK` (MariaDB) sont refusés
  (`STATEMENT_UNSUPPORTED`) hors session comme dans une session ou un lot. Une variable utilisateur
  affectée par une requête (`SELECT @v := ...`, `... INTO @v`) fait maintenant détruire la
  connexion après usage, comme `SET`, pour ne pas fuiter vers une autre ressource.
- **Socket distant refusé.** Un socket se connecte sans TLS : un chemin qui commence par `//`
  (sous Windows, un canal nommé sur une autre machine, joint par SMB) ou qui contient `\` est
  refusé (`CONFIG_INVALID`). Seul `//./pipe/<nom>`, le canal nommé local, est accepté sous cette
  forme, avec un seul nom après `//./pipe/` : sans `/` ni `\`, ni `.` ou `..`, même encodés en `%`
  (Windows réécrit `//./pipe/../UNC/hôte/...` en canal distant).
- **Flux de messages PostgreSQL borné.** Une connexion inactive acceptait sans limite les
  `NoticeResponse` et `ParameterStatus` du serveur, ce qui occupait la boucle d'événements de
  FXServer. Au-delà de 64 messages de ce type entre deux commandes, ou de 100 000 pendant une
  commande, la connexion est fermée (`PROTOCOL_ERROR`) et le pool en ouvre une autre.
- **Annulations en échec visibles.** Un `KILL QUERY` refusé par le serveur, une connexion
  d'annulation impossible à ouvrir, une file de `KILL` pleine ou un `CancelRequest` PostgreSQL
  impossible à envoyer étaient ignorés en silence, alors que la requête expirée pouvait encore
  aboutir. Ils sont comptés dans `stats().counters.cancelFailures` et signalés par un
  avertissement, au plus une fois par minute, sans SQL ni valeur.
- **Mises à jour de GitHub Actions relues à la main.** L'auto-merge de Dependabot ne fusionne plus
  les mises à jour d'actions, même mineures : `release.yml` et `deploy-docs.yml` les exécutent avec
  des jetons en écriture, sans que les tests ne les fassent tourner. Ces PR sont signalées sur
  Discord pour relecture.
- Studio : sur un hôte sans `/dev/urandom` (Windows), le nonce CSP est désormais tiré du générateur
  sécurisé du pilote embarqué (`node:crypto`) au lieu de `math.random`, qui ne reste qu'un ultime
  repli quand le pilote ne peut pas fournir d'aléa. Le nonce est ainsi solide sur toutes les
  plateformes. Le nonce ne protège que contre l'injection de script et la page n'a aucun point
  d'injection HTML : il s'agit de défense en profondeur, et le token n'a jamais dépendu de cette
  source.
- Journal : le masquage des mots de passe dans les URL de connexion reste linéaire face à une
  suite de schémas sans lettre (`1://1://…`). La recherche de la première lettre du schéma
  parcourait jusqu'à la fin du texte, si bien qu'une erreur de 64 Ko contenant ce motif, par exemple
  une valeur envoyée par un joueur, bloquait le thread du serveur une quinzaine de secondes.
- Pilote : une valeur BIT de plus de 8 octets, ou un entier en texte de plus de 255 caractères,
  est refusé en `PROTOCOL_ERROR` avant la conversion en BigInt. Le coût de cette conversion
  croît avec le carré de la longueur : un serveur de base de données hostile, ou un intermédiaire
  sur une connexion non vérifiée, pouvait figer la boucle d'événements de FXServer pendant
  plusieurs minutes avec une seule valeur de quelques centaines de Ko. La limite de 255 couvre
  l'affichage `ZEROFILL` de MySQL.
- Pilote : la garde de session (`altersSession`) reste linéaire sur un SQL qui contient beaucoup de `/*` jamais fermés. Le retrait des commentaires reparcourait le texte depuis chaque ouverture : 80 000 répétitions de `x/*` bloquaient le pool environ 8 s.
- Journal : le masquage couvre désormais tout le token `Bearer` (y compris `+`, `/` et `=` du base64, et le schéma écrit en majuscules), tout paramètre d'URL dont le nom finit par `token` (`access_token`, `Refresh_Token`…) et la forme JSON ou table Lua d'un mot de passe entre guillemets (`"password": "…"`).
- Studio : toutes les réponses, et plus seulement la page, portent `Permissions-Policy: camera=(), microphone=(), geolocation=()`.

### Performances

- Lecture : la liste de colonnes d'un `SELECT` n'est plus relexée à chaque requête. Chaque dialecte
  mémoïse le résultat de son `quoteColumnList` (fonction pure, cache borné par famille de dialecte)
  et la fermeture `quoteId` sort du chemin chaud. La génération SQL d'un `SELECT` simple passe sous
  la cible de 0,01 ms/op du benchmark, un `find` devient environ 17 % plus rapide, et une lecture
  avec liste de colonnes (`select` / `include`) économise l'essentiel des ~27 µs de lexage par appel.
- Les libellés d'erreur ne sont plus formatés pour chaque valeur liée valide (insert, insertMany, IN).
- Un createMany ou un createWith en plusieurs INSERT ne revalide plus ses params et ne relexe plus son SQL dans la transaction.
- `tx:insert`, `tx:update`, `tx:delete` et `tx:upsert` ne relisent plus leur propre SQL pour trouver la table écrite, environ 4 fois plus rapide avec le cache. L'invalidation ne change pas.
- La vérification des paramètres liés est plus rapide : les libellés d'erreur ne sont formatés qu'en cas d'échec.
- Studio : la barre latérale ne recompte plus toutes les tables à chaque clic ni à chaque frappe du filtre. Chaque table est comptée au chargement, puis seulement la table ouverte et celle qu'on vient de modifier (insert, delete). Les autres comptes ne se mettent à jour qu'au rechargement de la page.
- La table des noms de colonnes est construite une fois par résultat, et non plus à chaque ligne (MySQL et PostgreSQL).
- Garde de session : les longues requêtes sans appel de fonction de session (gros INSERT multi-lignes) ne passent plus par l'analyse lexicale complète (environ 14 ms → 0,1 ms pour un INSERT de 1000 lignes).
- Les messages d'erreur des contrôles d'arguments ne sont plus formatés à chaque appel (find, update, delete, upsert, increment).
- `Helpers.trim` (utilisé pour la chaîne `findOpts.select`) reste linéaire sur une longue suite d'espaces : son coût croissait avec le carré de la longueur.

### Corrections

- **Écritures perdues avec `autocommit = 0`.** Sur un serveur MySQL ou MariaDB réglé ainsi, une
  écriture annonçait un succès puis était annulée avec sa connexion. Chaque connexion du pool
  active maintenant `autocommit`. Une procédure qui laisse sa transaction ouverte lève
  `STATEMENT_UNSUPPORTED` au lieu d'annoncer un succès.
- **`updateOrCreate` sur une ligne supprimée entre-temps.** Une ligne lue en cache mais absente de
  la base donnait un succès sans rien écrire. La recherche est refaite dans la base, puis la ligne
  est créée.
- **Index sauté sur PostgreSQL.** Les noms d'index y sont communs à tout le schéma : quand deux
  tables donnaient le même nom, `CREATE INDEX IF NOT EXISTS` sautait le second index, et la
  contrainte d'unicité manquait sans erreur. Les migrations et `Model.sync()` lisent à qui
  appartient le nom et ajoutent un suffixe en cas de conflit. Les autres noms ne changent pas.
- **`migrate()` lancé pendant un autre.** Il prenait une migration en cours pour appliquée et
  lançait la suivante. La table `orvex_migrations` gagne une colonne `finished`, ajoutée toute
  seule ; `migrate()` et `rollback()` refusent une migration commencée et jamais terminée, y compris
  après un arrêt du serveur. Les lignes existantes comptent comme terminées. `getApplied` ne liste
  que les migrations terminées.
- **Relations entre deux bases.** `countByRelation` et `createWith` envoyaient leurs requêtes à la
  base du parent. Elles vont à la base du modèle lié ; un `createWith` dont les lignes imbriquées
  visent deux bases est refusé avant toute écriture.
- **`createWith` et hook `afterCreate` en échec.** La ligne liée restait dans la base. Elle est
  supprimée avec le parent. Si le serveur n'a pas répondu à un `INSERT`, le message dit que la
  ligne a pu être écrite.
- **`createMany` interrompu dans une transaction interactive.** Si le code attrapait l'erreur, la
  moitié du lot pouvait être validée. La transaction ne peut plus qu'être annulée (`TX_ABORTED`).
- **`changedRows` faux au-delà de quelques dizaines de milliers de lignes.** Le pilote lisait la
  longueur du texte de MySQL comme un chiffre et rendait le nombre de lignes trouvées.
- **Délai d'acquisition dépassé.** `acquireTimeout` ne couvrait pas la vérification des
  connexions au repos : sur un serveur figé, l'attente durait bien plus longtemps.
- **DDL bloqué par un verrou dans un lot.** Sur MySQL et MariaDB, les écritures précédentes sont
  déjà validées : l'erreur est `COMMIT_UNKNOWN`, plus `LOCK_TIMEOUT` ni `QUERY_TIMEOUT`, qui
  invitaient à recommencer.
- **`createMany` de lignes vides sur PostgreSQL** produisait un SQL invalide.
- **Message de `findOrFail`.** Les valeurs y sont coupées à 80 caractères, sans retour à la ligne
  ni code couleur de la console.
- **Site de documentation.** Menu mobile sur toute la hauteur, contraste du code, contour de
  sélection des onglets, champ de recherche annoncé en français.
- **Doc 1.3.0 marquée « non maintenue ».** La copie figée de la 1.3.0 (`/docs/1.3.0/`) garde le
  bandeau « non maintenue » : elle ne reçoit plus de correctifs de sécurité. Elle
  porte aussi `noindex` et sort du sitemap, pour que les moteurs de recherche n'indexent que la doc
  courante. Politique complète : ADR 0012.
- **Étiquette de la doc pour une préversion corrective.** Une version `2.0.1-dev` ou `2.0.1-rc.1`
  s'affiche « 2.0.1 (préversion) », plus « 2.0 (préversion) », et une préversion de la même
  version majeure ne demande plus de copie figée de la doc stable (`check:i18n`). La version de
  `fxmanifest.lua`, écrite dans chaque page du site, doit suivre la règle de `release.yml`, sinon le
  build de la doc échoue.
- **Guide « Revenir à la 1.3.0 » complété et essayé.** Le retour a été essayé sur MySQL 8.4 avec
  oxmysql (`tests/fivem/rollback-1.3.0/`). La section 12 du guide de migration dit maintenant que
  la 1.3.0 n'impose plus TLS avec une base distante, qu'elle n'a pas les correctifs de sécurité de
  la 2.0 (journal et cache à coût quadratique, cache partagé entre adaptateurs), et que les dates
  d'un modèle y reviennent en millisecondes.
- **`ORM.getAdapter()` en lecture seule.** La référence de l'API dit ce que prévoyait l'ADR 0011 :
  l'adaptateur et son dialecte se lisent sans se modifier, `ORM.setAdapter` sert à les remplacer.
- **Notes de release : version vérifiée.** `scripts/release-notes.sh` refuse (code 2) une version
  hors de la règle `MAJOR.MINOR.PATCH[-PRERELEASE]`, et ne laisse plus `awk` interpréter les
  séquences `\` de la version.
- **Image luacheck locale installée comme la CI.** `scripts/luacheck/Dockerfile` télécharge
  argparse, luafilesystem et luacheck, les vérifie avec la liste d'empreintes que la CI lit aussi
  (`scripts/luacheck/rocks.sha256`), puis les installe sans résolution de dépendances.
  `scripts/luacheck.sh` reconstruit l'image quand ses fichiers changent.
- **Aucun texte du serveur dans les journaux.** Le journal de l'ORM retire tout champ `dbMessage`
  (le texte brut de la base, qui peut contenir les valeurs d'une ligne) des contextes qu'il
  écrit, même quand une erreur entière y est passée ; le code, `sqlState` et la contrainte
  restent. L'erreur reçue par l'appelant garde son `dbMessage`.
- **Lecture des lignes plus rapide côté Lua.** La recherche des colonnes qui portent le nom d'une
  méthode d'instance parcourt les colonnes de la ligne et non plus toutes les méthodes, et seules
  les valeurs de type table sont examinées comme binaires : `findAll` de 1 000 lignes revient au
  temps de la 1.3.0 dans `tests/benchmark.lua`.
- **Studio : écritures refusées dans FXServer.** FXServer passe `req.setDataHandler` sous forme de
  référence de fonction (une table appelable), que le Studio prenait pour une absence de corps :
  tout ajout, modification ou suppression recevait `422 Missing JSON body`. Les doubles de test
  passent désormais une table appelable, comme FXServer.

- **Migration dont la réservation dépasse le délai.** Avec le pilote intégré, l'erreur
  `QUERY_TIMEOUT` de l'`INSERT` de réservation perdait son code en passant par le suivi des
  migrations : le message « peut encore être écrite » n'apparaissait pas. Le code et les champs
  de l'erreur sont maintenant conservés.

- Avec le pilote intégré, une écriture de modèle lit le résultat complet de la requête : un
  `create` sur une table sans `AUTO_INCREMENT` et un `upsert` ne lèvent plus « the driver
  returned no result » faute d'id d'insertion.

- Un `\'` dans un littéral MySQL ne coupe plus une liste de colonnes en deux, et un `;` ou un
  mot comme `UPDATE` écrit dans une chaîne ou un commentaire ne vide plus tout le cache. Le
  découpage du SQL passe désormais par un lexer qui connaît les règles de MySQL et de
  PostgreSQL (`E'…'`, `"…"`, `$tag$…$tag$`, commentaires imbriqués).
  Une chaîne qui contient un `\` suivie d'un `;` vide encore tout le cache, car le serveur
  peut la lire autrement (`NO_BACKSLASH_ESCAPES`). Un commentaire jamais fermé ne bloque plus
  le serveur : le lexer reste linéaire sur une entrée hostile.

- **Studio : la recherche `LIKE` est littérale.** `%`, `_` et `!` tapés dans le filtre ne
  servent plus de jokers : la valeur est échappée et la requête porte `ESCAPE '!'`.

- **`lib/import.lua` ne charge plus que les scripts `.lua`** du manifeste d'`orvexorm`. Le manifeste
  liste désormais le bundle du pilote (`dist/orvex-driver.js`), qui tourne dans le runtime Node
  d'`orvexorm` et ne doit pas passer par `load()`. Un chemin non canonique (`./`, `..`, `\`, `@`,
  `//` ou `/` en tête) est aussi ignoré, pour qu'aucun script `lib/*` réservé à `orvexorm` ne
  s'exécute dans une ressource consommatrice.
- **Migrations concurrentes** : deux `migrate()` lancés en même temps (deux serveurs ou deux
  threads) n'exécutent plus deux fois le même `up` ; le perdant s'arrête avec une erreur (voir
  Changements cassants). Deux `rollback()` concurrents n'exécutent plus deux fois le même `down`.
  `ensureTrackingTable` tolère qu'un autre processus ajoute la colonne `resource` en même temps.
- `after()` et `before()` sont des contraintes placées en `AND` devant les conditions de
  l'utilisateur, mises entre parenthèses : `where(a):orWhere(b):after("id", 100)` produit
  `` `id` > ? AND (a OR b) `` au lieu de laisser le `OR` contourner le curseur. Le paramètre du
  curseur vient désormais en premier.
- Deux appels à `having()` se combinent en `HAVING (a) AND (b)` au lieu que le second remplace le
  premier en silence. Un paramètre `nil` passé à `having()` lève une erreur au lieu de décaler les
  suivants.
- `pluck(column)` entoure toujours le nom de backticks : `pluck("CURRENT_USER")` lit une colonne et
  non la fonction SQL.
- `include` et `countByRelation` découpent les clés en lots de `OrvexBuilder.MAX_IN_VALUES` au lieu
  de lever `IN(...) accepts at most N values` au-delà de 10 000 parents. Une valeur invalide de
  `MAX_IN_VALUES` lève `[OrvexORM] Builder.MAX_IN_VALUES must be a positive integer, got <valeur>`.
- L'eager loading et `countByRelation` apparient `1`, `1.0` et `"1"` comme la même clé, comme le
  fait MySQL en chargement paresseux.
- `find`, `findAll`, `all` et `findOrFail` avec `select` et `include` ajoutent les clés des
  relations incluses au `SELECT` : la relation est chargée au lieu de valoir `nil` en silence.
- Une instance servie par le cache est copiée en profondeur : modifier une table imbriquée (colonne
  JSON décodée) ne corrompt plus l'entrée du cache.
- Les caches internes d'identifiants SQL sont bornés (4096 entrées) : des clés de `where`
  distinctes envoyées par des clients ne font plus grossir la mémoire sans limite.
- `whereLike` et `OrvexORM.op("LIKE" / "NOT LIKE")` produisent `LIKE ? ESCAPE '!'` : l'échappement
  de `escapeLike` tient sous tous les modes SQL, `NO_BACKSLASH_ESCAPES` compris.
- Studio : l'éditeur n'envoie plus que les colonnes modifiées, ce qui n'écrase plus une valeur
  changée par le jeu pendant l'édition ; une édition sans changement n'envoie rien (« No changes
  to save »). Une colonne `TINYINT(1)` qui vaut autre chose que 0 ou 1 s'édite dans un champ
  numérique au lieu d'être réécrite à 0.
- Studio : un mauvais token passé en paramètre d'URL (`/?token=`) ne compte plus pour le
  verrouillage, ce qui empêchait une page tierce de verrouiller l'adresse locale. Il a son propre
  plafond : au-delà de 20 par minute, tout token d'URL, même valide, reçoit `429` jusqu'à la fin de
  la minute. Les requêtes portant le bon token ne sont plus freinées par la limite de 120 requêtes
  par minute, qui ne compte que les requêtes non authentifiées. Les réponses JSON et les `404`
  portent une CSP `default-src 'none'`, et toutes les réponses `Cross-Origin-Resource-Policy` et
  `Cross-Origin-Opener-Policy: same-origin`. Après les
  30 minutes d'expiration, `orvexstudio` démarre une nouvelle session au lieu de répondre
  « Already running », et efface les verrouillages de l'ancienne.
- Documentation : `t:timestamps()` n'est plus décrit comme rempli par MySQL ; message exact de
  l'erreur de type inconnu (préfixe `[OrvexORM]` et `float`) ; `groupBy` signalé parmi les méthodes qui insèrent leur
  argument tel quel.
- `paginate()` et `chunk()` trient par clé primaire quand aucun ordre ne la contient, pour ne plus
  sauter ni répéter de lignes d'une page à l'autre. Les requêtes avec `groupBy`, `distinct` ou
  `having` gardent leur propre ordre.
- `first()` et `paginate()` ne modifient plus le `LIMIT`/`OFFSET` du builder.
- Le cache de lecture ne stocke plus un résultat si une écriture sur la même table a eu lieu
  pendant la requête. Une transaction dont le commit lève une erreur invalide aussi le cache.
- Toutes les requêtes (query builder, transactions, pivots, migrations) passent par `Logger.query`.
- `insertMany`/`createMany` découpent les gros lots, et les listes `IN` passées par `ORM.op`
  respectent `MAX_IN_VALUES`.
- Migrations : colonnes entières non signées, clés primaires composées, valeurs par défaut des
  colonnes TEXT/JSON, longueur de VARCHAR vérifiée.
- Les dates en millisecondes renvoyées par le pilote sont converties correctement.
- Studio : édition et suppression sur les tables à clé composée, champ vidable et case `NULL`
  dans le formulaire, rechargement de la page qui ne compte plus comme une tentative de token ratée,
  accessibilité (focus de la fenêtre de confirmation, contrastes, onglets, annonces d'erreur).
- **`attach()` ne lève plus après avoir écrit la ligne pivot.** Sur une table pivot sans
  `AUTO_INCREMENT` (clé primaire composite, le cas du guide des relations), le pilote 2.0 ne
  renvoie pas d'identifiant : `attach()` levait « the driver returned no result » alors que la
  ligne était écrite, et le cache du pivot restait périmé. Sur PostgreSQL, chaque `attach()`
  échouait ainsi. `attach()` et `detach()` passent maintenant par le résultat complet du pilote,
  renvoient `true` et invalident le cache du pivot même quand le pilote lève. Seul un pilote 1.x
  qui renvoie `nil` fait encore échouer l'appel.
- **Code d'erreur conservé par `createMany` et `createWith`.** Des lignes aux colonnes
  différentes partent en plusieurs `INSERT` dans une transaction : un doublon y levait une chaîne
  sans `err.code`, alors que le même doublon dans un seul `INSERT` donnait `UNIQUE_VIOLATION`.
  `createMany` lève maintenant l'`OrvexDbError` du pilote (avec `code` et `index`). `createWith`
  lève elle aussi une `OrvexDbError` du même code, dont le message dit ce qu'il est advenu des
  lignes créées. Les messages de ces deux erreurs changent. `ORM.transaction` et
  `tx:commit()` renvoient en quatrième valeur l'erreur typée de la requête qui a échoué.
- **Pas de compensation quand l'issue est inconnue dans `createWith`.** Si le `COMMIT` de la
  transaction des lignes imbriquées lève `COMMIT_UNKNOWN`, `DRIVER_UNRESPONSIVE` ou un
  `QUERY_TIMEOUT` survenu hors d'une requête du lot, ces lignes ont peut-être été écrites :
  `createWith` ne supprime plus le parent (les enfants seraient restés orphelins). Elle lève
  l'erreur typée, dont le message liste les lignes créées (`table#clé`) à vérifier.
  `OrvexDriver.isOutcomeUnknown(err)` dit si une erreur est de ce type. Une requête du lot qui
  dépasse son délai (`QUERY_TIMEOUT` avec `index`) a été annulée avec tout le lot : les lignes
  créées sont supprimées, comme pour toute autre erreur.
- **`tx:model` accepte un modèle déjà lié.** Passer à `tx:model` la valeur qu'il a renvoyée le
  renvoie tel quel, au lieu de lever une erreur « another adapter » trompeuse.
- **`tx:model` refuse un modèle d'un autre adaptateur.** Dans `ORM.interactive`, un modèle
  déclaré avec `opts.adapter`, ou avant un `ORM.setAdapter`, était lié à la session de
  l'adaptateur par défaut : ses écritures partaient dans la mauvaise base. `tx:model` lève
  maintenant une erreur (la transaction renvoie `false`). Une relation vers un tel modèle ne
  bloque pas la liaison, mais l'utiliser dans la transaction lève la même erreur.
- **Requêtes du pool dans `ORM.interactive`.** Un modèle non lié, `ORM.raw` ou `ORM.transaction`
  appelés dans `fn` partent hors de la transaction. En mode debug, l'ORM émet maintenant un
  avertissement pour chacune de ces requêtes ; le guide des transactions explique le piège
  (écriture déjà validée, attente des verrous de la transaction).
- **Cache et fonctions qui écrivent.** Le guide du cache signale qu'un `SELECT` qui appelle une
  fonction d'écriture (`SELECT add_money(?, ?)`) n'invalide rien, et conseille `flushCache()`.
- **Cache et clés étrangères en cascade.** Écrire dans une table parente n'invalidait que cette
  table : les lignes enfants supprimées ou modifiées par `ON DELETE CASCADE` (le défaut des
  migrations) ou `SET NULL` restaient en cache jusqu'au TTL. Une relation `belongsTo`, `hasOne`,
  `hasMany` ou `belongsToMany` déclare maintenant le lien : écrire dans le parent invalide aussi
  l'enfant ou la table pivot. La nouvelle option `opts.invalidates = { "table", ... }` de
  `ORM.model` couvre les liens sans modèle déclaré et les triggers. `Cache:addDependent(parent,
  enfant)` fait la même chose pour un cache créé à la main. L'invalidation peut donc vider plus
  d'entrées qu'avant.
- **Tables écrites par du SQL brut.** `TRUNCATE a, b` et `TRUNCATE a CASCADE` n'invalidaient que
  `a` : tout le cache est maintenant vidé. `EXPLAIN ANALYZE` d'une écriture, qui l'exécute, passait
  pour une lecture : il vide aussi tout le cache. Côté lecture, `FROM ONLY t`, `JOIN LATERAL t` et
  `STRAIGHT_JOIN t` sont indexés sous `t`.
- **Réponse et message non sollicité dans le même paquet TCP.** Quand la dernière réponse d'une
  commande et un message que personne n'a demandé (fermeture de session par le serveur)
  arrivaient ensemble, sur MySQL et MariaDB l'`OK` d'une écriture appliquée était perdu et
  l'appel échouait en `PROTOCOL_ERROR` ; sur PostgreSQL, la connexion morte restait dans le pool
  et la requête suivante recevait `PROTOCOL_ERROR`. La commande reçoit maintenant sa réponse,
  puis la connexion est fermée avec `CONNECTION_LOST` (`PROTOCOL_ERROR` pour un autre message).
- **Reprise après `FLUSH PRIVILEGES` avec `sslmode=require`.** Sur MySQL 8, le refus
  d'authentification `caching_sha2_password` sur un TLS non vérifié (cache du serveur vide après
  un redémarrage ou `FLUSH PRIVILEGES`) ouvrait le disjoncteur pour 5 min. Ce refus garde le code
  `AUTH_UNSUPPORTED`, mais il est maintenant rejouable (`retryable = true`) : le pool réessaie
  avec un délai qui double, plafonné à 2 min (et non 30 s comme une panne réseau : chaque refus
  coupe la connexion en pleine authentification, ce qu'un MySQL au cache d'hôtes actif peut
  compter dans `max_connect_errors`), et repart seul dès qu'un autre client a rempli le cache.
  Pendant l'attente, l'erreur rapide du disjoncteur est `CONNECT_FAILED` rejouable, comme pour
  une panne réseau. Le mot de passe n'est toujours jamais envoyé sur un TLS non vérifié (ADR 0003).
- **`timezone=utc` sur MySQL et MariaDB.** Le pilote relisait les `TIMESTAMP` en UTC sans régler
  le fuseau de la session : sur un serveur dont le `time_zone` n'est pas UTC, les dates étaient
  décalées. Avec `timezone=utc` ou un décalage (`+02:00`), chaque connexion envoie maintenant
  `SET time_zone` à son ouverture, comme le pilote envoie déjà `TimeZone` à PostgreSQL. Avec
  `local` (le défaut), rien ne change (ADR 0007).
  - Ce réglage vaut aussi pour les fonctions du serveur : `NOW()`, `CURRENT_TIMESTAMP`,
    `CURDATE()` et les colonnes `DATETIME` en `DEFAULT CURRENT_TIMESTAMP` donnent désormais
    l'heure UTC (ou celle du décalage), et non plus l'heure locale du serveur.
  - **Migration** : si tu utilises `timezone=utc` sur un serveur MySQL ou MariaDB qui n'est pas en
    UTC, les lignes `DATETIME` écrites avant la mise à jour restent en heure locale. Vérifie ces
    colonnes : une même colonne peut mêler les deux fuseaux. Avec `local`, rien à faire.
  - Un décalage que le serveur refuse (MariaDB n'accepte que `-12:59..+13:00`, MySQL
    `-13:59..+14:00` : `+14:00` sur MariaDB, par exemple) faisait échouer chaque ouverture de
    connexion, et le pool réessayait sans fin. L'ouverture échoue maintenant en `CONFIG_INVALID`,
    avec la plage acceptée dans le message, et `ORM.ready` s'arrête tout de suite.
- **Verrous de session cachés par un commentaire ou des guillemets.** `GET_LOCK/**/(`,
  `"pg_advisory_lock"(1)` ou `pg_advisory_lock /* x */ (1)` échappaient à la garde : la connexion
  revenait au pool avec le verrou. Ces formes ferment maintenant la connexion après usage, comme
  la forme simple (ADR 0006). La garde lit aussi le code sans ses chaînes ni ses commentaires :
  une ouverture de commentaire dans une chaîne (`SELECT '/*', pg_advisory_lock/**/(1)`), les
  commentaires imbriqués de PostgreSQL, les commentaires exécutables de MySQL et MariaDB
  (`/*!GET_LOCK*/('l', 0)`) et les identifiants `U&"…"` ne cachent plus un verrou.
- **Octets en trop dans une ligne PostgreSQL.** Une ligne `DataRow` suivie d'octets en trop était
  acceptée ; elle donne maintenant `PROTOCOL_ERROR`, comme sur MySQL.
- **Gros résultats : avertissement répété.** L'avertissement au-delà de 10 000 lignes n'était
  écrit qu'une fois par ressource, pour toute la vie du serveur. Il revient au plus une fois par
  minute et par ressource, avec le nombre de gros résultats non signalés depuis le précédent.
- **Colonnes binaires 3 à 9 fois plus rapides en Lua.** Le base64 de `ORM.binary` et des
  `BLOB`/`bytea` lus traitait un caractère à la fois : sous FXServer, 1 Mio coûtait environ
  350 ms à l'écriture et 140 ms à la lecture sur le thread principal. Le codage passe par des
  tables précalculées et des blocs de 768 octets : environ 40 ms et 55 ms pour 1 Mio. Le texte
  produit et les valeurs refusées ne changent pas.
- **Site de la documentation : la 1.3.0 et la 2.0 séparées** (revue ARGUS A-06). Les guides 2.0
  ne sont plus publiés sous l'étiquette « 1.3.0 » : un
  menu de versions mène à la documentation figée de la 1.3.0 (`/docs/1.3.0/`, reprise du tag
  `v1.3.0`, en français et en anglais) et un bandeau y renvoie les serveurs restés en 1.3.0. La page
  d'accueil décrit la 2.0 (pilote intégré, MySQL, MariaDB, PostgreSQL, TLS) au lieu de
  oxmysql et mysql-async ; un contrôle de `docs-check` refuse ces deux noms hors du guide de
  migration et de la documentation 1.3.0. Le guide de migration décrit le retour à la 1.3.0 (A-21).
- **Notes des releases GitHub** (revue ARGUS A-24) : elles reprennent la section du CHANGELOG de la
  version et les étapes d'installation complètes (FXServer 12913, `set orvex_connection_string`,
  jamais `setr` ni `sets`), au lieu de la liste des commits depuis le tag précédent.
- createMany, createWith (hasMany, belongsToMany), whereIn, whereNotIn, `ORM.op("IN")`, `findOpts.include` et `findOpts.select`, ainsi que la cible `conflict` d'upsert, refusent une liste trouée au lieu de perdre sans rien dire les éléments situés après le trou.
- createWith refuse des données hasMany ou belongsToMany qui ne sont pas un tableau de lignes.
- createWith écrit la table pivot belongsToMany dans le dialecte de la base, ce qui la rend utilisable sur PostgreSQL.
- createWith n'écrit plus de lignes enfants sans clé étrangère quand la ligne parente ou liée a été créée sans clé.
- Après un commit partiel en transaction non atomique, son message dit que des lignes imbriquées ont pu être validées.
- `Instance:refresh()` efface les colonnes passées à NULL en base.
- Le filtre de suppression logique porte le nom de sa table (`table.deleted_at`) et n'est plus ambigu avec une jointure.
- `exists()` retire l'ORDER BY : avec `distinct()` ou un tri sur un alias, la base ne refuse plus la requête.
- Sur PostgreSQL, une clé de where qualifiée par la table du modèle (`players.identifier`) ignore la casse comme dans le query builder.
- find et findAll avec un include inconnu lèvent une erreur même quand aucune ligne n'est trouvée.
- `update()`, `delete()` et `forceDelete()` d'une instance sans clé primaire sont refusés avant les hooks before*.
- Des données, un where ou des options qui ne sont pas des tables lèvent une erreur `[OrvexORM]` au lieu d'une erreur Lua brute (create, update, upsert, createWith, createMany, `tx:insert/update/delete/upsert`, find, findAll, all, findOrFail, findOrCreate, updateOrCreate, relations).
- L'alias de type des opérateurs de where accepte `<>` (autocomplétion).
- Migrations : une liste qui contient un `nil` (fichier de migration non chargé) est refusée par `ORM.migrations`, `migrate()` et `rollback()` avant toute requête, au lieu de sauter sans erreur les migrations suivantes. `ORM.migrations` refuse aussi une migration seule passée à la place d'une liste.
- Schéma : `t:enum`, `t:index` et `t:unique` refusent une liste avec un trou `nil`, au lieu de ne garder que son début ou de lever une erreur Lua brute.
- `ORM.model` : `opts.invalidates` refuse une chaîne ou une liste trouée, qui n'enregistraient aucune dépendance.
- `ORM.enableCache` refuse un `ttl` qui n'est pas un nombre (ou qui vaut `NaN`). Une chaîne lue par `GetConvar` faisait échouer chaque lecture en cache.
- `ORM.ready(timeoutMs)` avec une valeur qui n'est ni un nombre ni une chaîne numérique lève une erreur `[OrvexORM]` claire au lieu d'une erreur Lua d'arithmétique.
- Réservation d'une migration : une relecture qui échoue ne masque plus l'erreur de l'INSERT, et un `DRIVER_UNRESPONSIVE` est traité comme un délai dépassé (« may still be written »). Une vérification qui échoue après un `ALTER` raté sur `orvex_migrations` lève l'erreur de l'`ALTER`.
- `rollback()` : un `down` en `QUERY_TIMEOUT`, `COMMIT_UNKNOWN` ou `DRIVER_UNRESPONSIVE` précise qu'il peut encore tourner et qu'il faut vérifier le schéma. Le lot est toujours rétabli.
- `ORM.interactive` : un COMMIT refusé en `SESSION_BUSY` annule la session au lieu de la laisser ouverte jusqu'à son délai.
- `ORM.raw`, `ORM.rawExec` et `tx:query` avec un SQL qui n'est pas une chaîne lèvent `PARAMS_INVALID` au lieu d'une erreur du lexer ; `tx:addRaw` le refuse dès l'appel.
- PostgreSQL : une clé primaire renommée puis indexée dans le même `schema:table()` n'est plus indexée sur `LOWER()`.
- Les erreurs suivantes portent désormais le préfixe `[OrvexORM]` et sont levées dès l'appel :
  - `ORM.setAdapter` avec autre chose qu'une table ;
  - un adaptateur qui n'est pas une table passé à `ORM.transaction`, `migrate`, `rollback`, `introspect`, `fromTable` ou `opts.adapter` ;
  - un `opts` qui n'est pas une table dans `ORM.model` et `ORM.fromTable` ;
  - `ORM.seed` sans fonction ;
  - `schema:create` ou `schema:table` sans rappel ;
  - les options mal typées de `t:string`, `t:integer`, `t:bigInteger`, `t:index`, `t:unique` et `t:foreignKey`, dont un `onDelete` ou `onUpdate` qui n'est pas une chaîne.

  `nil` et `false` restent acceptés là où ils l'étaient.
- Les dates en millisecondes antérieures au 31 octobre 1966 ne sont plus lues comme des secondes. La plage du 31 octobre 1966 au 3 mars 1973 reste ambiguë.
- Cache : les écritures sur une table dont le nom finit par `_join` (`guild_join`) invalident bien ses lectures. Une requête avec un commentaire juste après `FROM` ou `JOIN` n'est plus servie périmée.
- Le lexer SQL reconnaît un commentaire MySQL `--` suivi d'un caractère de contrôle.
- `Cache.new` refuse dès la création une option `ttl`, `maxEntries`, `maxRows` ou `sweepInterval` qui n'est pas un nombre, au lieu d'échouer plus tard.
- Le mode debug activé avec une valeur vraie autre que `true` se comporte comme `true` partout.
- Pilote : un appel `info()` ou `stats()` avant le démarrage du pool ne raccourcit plus l'attente de démarrage. Après un redémarrage de la ressource orvexorm, les délais lus sur l'ancien pilote sont oubliés. Les deux évitent des `DRIVER_UNRESPONSIVE` à tort.
- Dans `ORM.interactive`, un `createMany` ou `createWith` qui échoue lève l'erreur typée (`UNIQUE_VIOLATION`…) au lieu d'un message brut.
- Les valeurs d'enum et les colonnes d'index qui contiennent un trou (`nil`) sont refusées par le dialecte.
- Une clé non textuelle dans une table de colonnes (`where`, données d'écriture) lève `[OrvexORM] Invalid SQL identifier` au lieu d'une erreur Lua de tri.
- Studio : une réponse arrivée après l'ouverture d'une autre table, ou d'une autre page, est ignorée. Elle pouvait faire modifier ou supprimer une ligne de la mauvaise table.
- Studio : un double-clic sur « Insert row » ou « Save changes » n'envoie plus deux écritures.
- Studio : une table qui ne s'ouvre pas (nom refusé, délai dépassé) laisse la table précédente ouverte et utilisable.
- Studio : supprimer la dernière ligne de la dernière page affiche la nouvelle dernière page, au lieu d'une page vide sans pagination.
- Studio : une colonne générée booléenne ou enum n'empêche plus l'ajout d'une ligne.
- Studio (PostgreSQL) : un booléen `DEFAULT true` est coché dans la fenêtre d'ajout. La ligne était insérée à `false`.
- Studio : un nombre flottant (DOUBLE) s'affiche avec tous ses chiffres, et non plus arrondi à 14 chiffres.
- Studio : une colonne répétée dans `nulls`, ou un `null` dans cette liste, est refusée par un 422. On obtenait avant un 500 ou une écriture partielle.
- Studio : un refus de droits SQL (`PERMISSION_DENIED`) répond 403 sans être relancé, au lieu d'un 500 relancé.
- Studio : « Add row » depuis l'onglet Schema ne dessine plus la grille sous cet onglet.
- Studio : le bouton « Clear » du filtre s'affiche aussi quand le filtre ne trouve rien.
- Studio : relâcher une sélection de texte hors de la fenêtre d'édition ne la ferme plus.
- Studio : les messages « Check the highlighted fields » et « Please sign in again » sont remplacés par des textes conformes à la page.
- Studio : la liste des tables indique si elle n'a pas pu être chargée ou si la base est vide.
- Studio (accessibilité) : le focus reste dans la zone principale après une modification ou une suppression, et chaque case NULL porte le nom de sa colonne.
- MySQL : un KILL QUERY n'est plus perdu quand le serveur a fermé la connexion annexe inactive (ERR 4031). Elle est rouverte et le KILL relancé.
- MySQL : l'ouverture d'une connexion du pool, réglage du niveau d'isolation compris, respecte `connectTimeout`. Un serveur muet après l'authentification donne `CONNECT_TIMEOUT`.
- MySQL : une instruction préparée invalidée (erreur 1615) pendant une requête expirée est fermée sur le serveur au début de la requête suivante.
- MySQL : une réponse malformée à un ping ferme la connexion (`PROTOCOL_ERROR`) au lieu de la laisser réutilisable.
- MySQL : l'arrêt de la ressource interrompt aussi l'ouverture en cours de la connexion KILL et vide les KILL en attente.
- PostgreSQL : un mot de passe que SASLprep laisse tel quel est maintenant accepté, comme par PostgreSQL.
- PostgreSQL : une erreur FATAL reçue pendant une requête ou un ping donne aussitôt `CONNECTION_LOST` avec son SQLSTATE.
- PostgreSQL : un booléen ou une description de colonnes malformés donnent `PROTOCOL_ERROR`.
- PostgreSQL : l'annulation d'une requête expirée vise l'adresse de la connexion, sans résoudre le nom d'hôte une seconde fois.
- Six erreurs de certificat ressortent en `TLS_CERT_INVALID` au lieu de `TLS_UNAVAILABLE`.
- Configuration : l'avertissement pour port, database, pwd, uid ou socket placés après « ? » indique où les écrire. Un `host=/chemin` ignoré à côté de `socketPath` est signalé.
- Le `PROTOCOL_ERROR` d'un paquet ou message trop grand indique la limite en octets.
- Pool avec `maxWaiting = 0` : une requête refusée (POOL_BUSY) déclenche maintenant l'ouverture d'une connexion. Le pool grandit jusqu'à sa taille et remplace une connexion perdue, au lieu de rester bloqué sur la connexion de démarrage.
- CONNECT_TIMEOUT avant la première connexion : le message cite le délai réellement accordé à la requête, et non plus le boot wait (qui pouvait afficher « 0 ms »).
- `batch` : un contrôle de transaction ou un verrou de table dans un lot est refusé (STATEMENT_UNSUPPORTED) avec un message propre au lot, qui ne conseille plus de passer par `batch`.
- `randomBytes` : un nombre d'octets hors de [1, 4096] renvoie PARAMS_INVALID au lieu de INTERNAL_ERROR, sans recopier la valeur reçue.
- Erreurs inattendues du pilote (INTERNAL_ERROR) : la console FXServer reçoit le type et la pile de l'exception d'origine, jamais son message, au plus une fois par minute. Lua reçoit toujours le message générique.
- Documentation : sur PostgreSQL, les paramètres partent en texte et le serveur en déduit le type ; en SQL brut sans contexte (`SELECT ?`), écrire `CAST(? AS integer)`.
- Documentation : `sslrootcert=system` désigne les autorités que Node reconnaît par défaut (liste Mozilla et `NODE_EXTRA_CA_CERTS`), pas le magasin de certificats du système.
- Documentation : dans une URL de connexion, un `?` du mot de passe s'écrit `%3F` ; en forme clé=valeur, un `;` final garde les espaces finaux d'un mot de passe placé en dernier.
- Documentation : une ligne de résultat de plus de 64 Mio ferme la connexion en `PROTOCOL_ERROR` ; `t:binary` (`BLOB`) est limité à 64 Kio sur MySQL et MariaDB.
- Documentation : `increment` et `decrement` posent `updated_at` avec `timestamps = true` ; `Model.upsert` accepte `opts.conflict` ; un pilote personnalisé sans `dialectName` parle `mysql` ; `tinyint(1)` et `bit(1)` sont lus en `boolean` ; `orWhere` en table relie chaque clé par OR.
- Documentation : descriptions de `COMMIT_UNKNOWN`, `STATEMENT_UNSUPPORTED`, `OUT_OF_RANGE` et du champ `index` complétées ; le défaut des clés étrangères des migrations est `CASCADE`.
- Site : les tableaux larges défilent au lieu de déborder sur mobile ; l'interface de recherche et les libellés d'accessibilité du site français sont traduits.

- Transactions : un `commit()` réussi vide la liste des requêtes. Un `tx:commit()` appelé dans le rappel d'`ORM.transaction` n'est plus suivi d'un second envoi du même lot par le commit automatique, et un second `commit()` en mode builder n'écrit plus rien deux fois. Un commit en échec garde ses requêtes et peut toujours être relancé.
- Hors thread, un appel à la base (requête, lot, `begin`, `commit`…) lève `THREAD_REQUIRED` avant d'atteindre le pilote : la requête ne s'exécute plus en arrière-plan et aucune session ne reste ouverte jusqu'à son délai.
- Lot (`batch`) et transaction interactive sur MySQL/MariaDB : une commande DDL qui échoue (table déjà existante, colonne inconnue…) après des écritures lève désormais `COMMIT_UNKNOWN`, comme une commande DDL qui réussit. Le serveur valide la transaction avant d'exécuter une commande DDL : les écritures précédentes étaient déjà enregistrées, alors que l'erreur les présentait comme annulées.
- `Model.scope()` et `opts.scopes` refusent un nom de méthode intégrée (`query`, `count`, `hook`…) au lieu de l'écraser ou de faire déborder la pile.
- `instance:increment()` et `decrement()` refusent une valeur locale non numérique avant l'UPDATE, et ne changent ni la valeur locale ni `updated_at` si aucune ligne n'est touchée.
- MySQL : un KILL interrompu par l'arrêt de la ressource n'écrit plus « KILL QUERY failed » dans la console.
- Limite connue, documentée : les dates entre le 31 octobre 1966 et le 3 mars 1973 sont encore mal relues par les modèles.
- Pilote : un `poolSize` de 1 ou 2 déclenche un avertissement au démarrage. Les transactions interactives (`ORM.interactive`) reçoivent au plus `poolSize - 2` connexions et n'en avaient alors aucune : chaque appel échouait en `POOL_BUSY`, sans explication. La valeur reste acceptée.
- Migrations PostgreSQL : chaque colonne de clé étrangère reçoit un index `<table>_<colonne>_fk_idx` (`CREATE INDEX IF NOT EXISTS`), sauf si la clé primaire, un `UNIQUE` ou un index de la même déclaration commence déjà par elle. InnoDB le fait seul sur MySQL et MariaDB. Sans cet index, chaque `ON DELETE CASCADE` et chaque relation `hasMany` parcourait toute la table enfant. `schema:table()` ne voit pas les index déjà en base et peut donc créer un doublon d'un index posé par une migration précédente.
- Studio : chaque `429` (verrouillage, limite de 120 requêtes par minute, limite des tokens d'URL) porte un en-tête `Retry-After` avec les secondes restantes.
- Studio : une requête illisible ne répond plus `422`, mais `400` pour un JSON malformé, `413` pour un corps de plus de 1 Mio et `414` pour un chemin de plus de 2048 caractères. Le code reste `VALIDATION_ERROR`, avec une `reason` stable (`MALFORMED_JSON`, `BODY_TOO_LARGE`, `URI_TOO_LONG`). Un champ invalide reçoit toujours `422`.
- Studio (accessibilité) : un lien d'évitement mène directement à la zone des tables ; la grille annonce son chargement (`aria-busy`) ; la grille et la table du schéma ont un nom accessible et des en-têtes `scope="col"` ; la colonne des actions porte un libellé « Actions » ; les points de suspension de la pagination sont plus lisibles (contraste 5,26:1) ; le bouton « Clear » mesure au moins 24 px de haut.
- Pilote : quand des appels ne trouvent pas de connexion libre (`POOL_TIMEOUT`, `POOL_BUSY`), la console l'indique au plus une fois par minute, avec le nombre d'appels refusés depuis le dernier message et le `poolSize` en cours. Ces refus n'apparaissaient jusqu'ici que dans `stats()`.
- Migrations PostgreSQL : deux index du même appel sur les mêmes colonnes, l'un sur `LOWER()` et l'autre `caseSensitive`, recevaient le même nom par défaut, et `IF NOT EXISTS` sautait le second sans prévenir. Le second s'appelle désormais `<table>_<colonnes>_cs_idx` (ou `_cs_key`). Les noms sans collision ne changent pas.
- Site : la page de recherche porte un `<meta name="robots" content="noindex, follow">` lisible par les moteurs. Le plugin de recherche l'écrivait en `property`, une forme qu'ils ignorent.
- Site : sur le thème clair, le trait qui marque l'onglet ouvert des fonctionnalités de l'accueil atteint un contraste de 3:1.
- Une ressource arrêtée par un script (`StopResource`, ou `ExecuteCommand("stop …")` depuis un menu d'administration) voit maintenant ses transactions interactives annulées tout de suite. FXServer donne à ce vrai arrêt le nom du script qui l'a demandé, et OrvexORM le prenait pour un faux `onResourceStop` lancé par `TriggerEvent` : le verrou restait pris jusqu'à 25 s. Un arrêt annoncé par un script compte désormais quand la ressource n'est plus démarrée au tick suivant, ou quand elle redémarre ; seules les sessions de l'instance arrêtée sont annulées. Un faux `onResourceStop` ne change toujours rien. Même correction pour les appels Lua qui attendent le pilote quand un script arrête `orvexorm`.
- `ORM.ready(timeoutMs)` accepte un délai non entier (`ORM.ready(1500.5)`) : il est arrondi à la milliseconde supérieure. Avant, Lua 5.4 refusait ce nombre dans le message d'erreur, et l'appelant recevait une erreur Lua à la place de `CONNECT_TIMEOUT`. Un délai infini ou `NaN` est maintenant refusé avec un message qui le dit ; `ORM.ready(math.huge)` attendait jusqu'ici sans fin.
- Pilote MySQL : une date ou un `TIME` binaire dont la longueur n'est pas l'une de celles que prévoit le protocole (0, 4, 7 ou 11 octets pour une date, 0, 8 ou 12 pour un `TIME`) lève `PROTOCOL_ERROR`. Avant, la lecture des colonnes suivantes se décalait sans erreur.
- Pilote PostgreSQL : un `BackendKeyData` dont la clé dépasse les 4 octets du protocole 3.0 lève `PROTOCOL_ERROR` au lieu d'être tronqué. Sur un serveur ou un proxy qui n'envoie pas de clé, une requête trop longue n'est plus suivie d'une annulation vouée à l'échec : le log dit que l'annulation est impossible.
- Studio : le bandeau de `orvexstudio` affiche le port HTTP du serveur (`netPort`) dans l'URL et dans la commande du tunnel SSH, au lieu de 30120 en dur. La page est lue par `LoadResourceFile`.
- `fxmanifest.lua` : les valeurs par défaut et les bornes de `convar_category` sont des nombres et un booléen, comme le montre la doc FxDK. La directive `provide 'orvexorm'`, qui désignait la ressource elle-même, est retirée.
- Un échec du build du pilote (`bun run build`) affiche la cause donnée par Bun, plus seulement « Bundle failed ».

### Tests et CI

Aucun changement du code livré : ces entrées concernent les contributeurs.

- **Tests sans marge de temps fragile.** Les attentes fixes (dormir 1,3 s puis vérifier) sont
  remplacées par une attente bornée qui rend la main dès que la condition est vraie
  (`driver/tests/support/wait.ts`). Les bornes du contrat (verrou relâché en moins d'une seconde,
  par exemple) restent vérifiées, avec une marge pour une CI chargée. Chaque fichier de test qui
  attend ainsi porte son délai à 30 s : le délai par défaut de Bun (5 s) coupait le test avant la
  fin de l'attente (10 s), avec un simple « timed out » au lieu de l'assertion en échec. Le test
  d'une requête interrompue ne compte plus que sa propre requête `SLEEP`, marquée par un
  commentaire unique : un `SLEEP` laissé par un test précédent ne le fait plus passer sans rien
  vérifier. Les budgets CPU absolus des suites Lua (moins de 50 ms) deviennent un rapport de coût
  entre une entrée de taille n et une de taille 2n (`tests/support/scaling.lua`) : environ 2 pour
  un coût linéaire, 4 pour un coût quadratique, quelle que soit la vitesse de la machine. Le contrôle des paramètres creux compte
  les lectures au lieu de les chronométrer.
- **Rejeu des migrations PostgreSQL protégé.** Le test crée lui-même une table
  `public.orvex_migrations` appartenant à `postgres` avant de rejouer : la situation qui l'avait
  fait échouer (table laissée par un autre rôle) est désormais vérifiée à chaque exécution.
- **Rejeu du corpus SQL réparé sur MySQL.** Le schéma de rejeu déclarait en `TEXT` une clé
  primaire de type `auto` (modèles de `tests/test_model_cache.lua`), ce que MySQL refuse
  (erreur 1170) : l'étape « Replay the Lua SQL corpus » de la CI échouait. Une telle clé est
  maintenant un `VARCHAR(255)` sur MySQL.
- **TLS par nom d'hôte réel.** Chaque base de test a un nom DNS `<service>.orvex-it.test`, inscrit
  dans le certificat de test. `bun run test:hostname` lance le pilote dans un conteneur Bun sur le
  réseau Docker, sans toucher à `/etc/hosts` : `verify-full` accepte le bon nom, refuse un nom
  absent du certificat, et un nom distant exige TLS. PostgreSQL, qui passe en TLS par son propre
  chemin, est vérifié comme MySQL et MariaDB : refus de la CA de test par la politique par défaut,
  refus d'un nom absent du certificat (`unnamed-pg.orvex-it.test`) en `verify-full`, acceptation en
  `verify-ca`. Le conteneur ne monte le pilote qu'en lecture. La CI le lance après les tests
  d'intégration.
- **Une seule source par version d'outil.** Bun : `packageManager` de `driver/package.json`, lu par
  chaque étape `setup-bun` ; `bun run build` avertit quand le Bun local est différent. Node :
  `driver/.node-version`. Lua : 5.4.9 exact en CI (`'5.4'` donnait la dernière 5.4.x) et en
  local. `engines.bun` de la doc passe à `>=1.5.0`. `tests/test_toolchain_versions.lua` vérifie
  que tout concorde.
- **Images locales épinglées et suivies.** Les images Lua, Node 22 et Bun des scripts sont
  épinglées par digest dans `driver/tests/docker/compose.yml` (profil `tools`), à côté des bases.
  Dependabot surveille ce fichier (écosystème `docker-compose`, sans majeure ni mineure pour les
  bases et Lua). Comme celles de GitHub Actions, ces PR ne fusionnent jamais seules, même pour un
  correctif d'image de base : elles sont signalées sur Discord pour relecture. `scripts/lua-tests.sh`
  lance les suites Lua dans l'image épinglée, avec l'utilisateur courant et le dépôt en lecture
  seule.
- **Fuzz nocturne qui explore.** Le fuzz du pilote tire chaque nuit une nouvelle graine, affichée
  dans le log et le résumé du run ; `ORVEX_FUZZ_SEED=<graine>` rejoue un échec, et un lancement
  manuel accepte une graine (entier de 0 à 4294967295, vérifié avant d'être écrit dans le résumé du
  run ; 0 rejoue les graines fixes). La CI garde des graines fixes. Un échec nocturne est signalé sur
  Discord, comme le déploiement de la doc.
- Outils à jour : Bun 1.5.0, Node 22.24.0, TypeScript 7.1.2 (pilote et doc), Biome 2.6.12, mysql2 3.27.0 (référence des tests, jamais livré) et docusaurus-plugin-llms 0.7.0. Le bundle du pilote reste identique, octet pour octet, à celui que produisait Bun 1.4.5.

## [1.3.0] - 2026-11-10

Version de corrections issue d'un audit complet (sécurité, exactitude du SQL, drivers, cache, Studio,
documentation). La plupart des corrections sont invisibles pour un code correct ; les changements
de comportement à vérifier avant de mettre à jour sont regroupés dans
[Changements cassants](#changements-cassants-1).

### Changements cassants

- **Plafonds de taille.** `paginate()` refuse un `perPage` supérieur à `OrvexBuilder.MAX_PER_PAGE`
  (1000 par défaut) et `whereIn`/`whereNotIn` une liste de plus de `OrvexBuilder.MAX_IN_VALUES`
  valeurs (10 000 par défaut). Pour relever ces plafonds, modifie les deux valeurs au démarrage.
- **Import entre ressources.** `server_script '@orvexorm/lib/import.lua'` charge maintenant l'ORM
  **dans la ressource qui l'inclut** au lieu de passer par `exports.orvexorm:lib()`. Chaque ressource
  a donc sa propre instance : son cache, son `OrvexORM.debug()`, son `enableCache()` et son
  adaptateur. Les globales `Orvex*` (dont `OrvexAdapter`, `OrvexCache`, `OrvexMySQLDriver`) existent
  aussi dans la ressource. Si `orvexorm` n'est pas démarré, l'import lève une erreur claire au lieu
  de retomber sur l'export.
- **`migrate()` et `rollback()` lèvent une erreur** à la première migration en échec, au lieu de
  continuer. La migration en échec n'est pas enregistrée ; les suivantes ne sont pas lancées. Un
  driver qui retourne `nil` pour une requête DDL est considéré en échec.
- **`t:id()` dans `schema:table()`** ajoute la colonne avec `AUTO_INCREMENT PRIMARY KEY`.
- **Studio : loopback uniquement par défaut.** Seules `127.0.0.1` et `::1` sont acceptées ; le
  convar `orvex_studio_allow` élargit la liste. Le token en paramètre d'URL n'est accepté que pour le
  chargement de la page : `/api/*` exige l'en-tête `X-Studio-Token` (`?token=` y renvoie `403`). Un
  Studio arrêté, ou une adresse non autorisée, reçoit un `404` texte, sans log (avant, un Studio arrêté répondait `503` en JSON).
  La CSP n'autorise plus `'unsafe-inline'` : un `studio.html` personnalisé doit utiliser
  `{{NONCE}}` et aucun gestionnaire inline.
- **Détection du driver.** Sans oxmysql ni mysql-async démarré, le premier appel lève
  `No MySQL library found` (avant, le mode export oxmysql était choisi à tort et la première
  requête échouait). Sous mysql-async, `transaction()` demande mysql-async 3.3+ et lève une erreur
  sur une version plus ancienne (avant, un faux succès non atomique). Toujours sous mysql-async,
  `scalar("SELECT ...")` retourne des lignes au lieu d'un nombre de lignes touchées.
- **Le cache est limité à 1000 entrées** par défaut (éviction LRU), y compris le cache global.
- **Les clés de cache** commencent par un en-tête de longueurs et de types. Du code qui construit ses
  clés à la main pour `invalidatePrefix` ne correspond plus (rien dans OrvexORM ne le fait).
- **Colonnes nommées comme une méthode d'instance** (`update`, `get`, `delete`, `refresh`...) : elles
  ne masquent plus la méthode. Lis-les avec `instance:getAttribute(nom)` ; `toTable()` les inclut.
- **API internes supprimées** (non documentées) : `Schema:typeOf`, `Schema:hasField`,
  `Schema.fieldNames`, `Errors.definition`.
- **`whereIn` / `whereNotIn` n'acceptent plus une chaîne comme sous-requête.** Une chaîne était
  insérée telle quelle dans le SQL : `whereIn("id", payload.ids)` devenait une injection SQL dès
  qu'un client envoyait une chaîne au lieu d'un tableau. Ces méthodes lèvent maintenant une erreur
  pour tout autre type qu'un tableau. Pour une sous-requête, utilise
  `whereInSub(col, subSQL, params?)` / `whereNotInSub(col, subSQL, params?)`.
- **Hooks des lignes imbriquées de `createWith`.** Les enfants `hasOne` / `hasMany` sont insérés en
  lot (`INSERT` multi-lignes) au lieu d'un `create()` par ligne. Ils déclenchent toujours
  `beforeCreate` (une fois par ligne, clé étrangère remplie, sur une copie), mais **plus
  `afterCreate`** : aucune instance n'est construite. À la place, `afterBulkCreate(rows)` est
  déclenché une fois par relation après la transaction. Les lignes `belongsToMany` passent toujours
  par `create()` et déclenchent tous leurs hooks.
- **`attach()` / `detach()` lèvent une erreur** si la clé du parent ou de la ligne liée est `nil`
  (avant, la condition disparaissait : `detach` supprimait les liens de **tous** les parents).
- **Le comptage de `count()` / `paginate()` avec `having()` sans `groupBy()`** passe par une table
  dérivée (avant, `paginate()` ignorait `having`).
- **Opérateurs en table : `ORM.op(operateur, valeur)`.** La forme `{ colonne = { operateur, valeur } }`
  est supprimée partout (`where` / `orWhere` en table, `find`, `findAll`, `findOrFail`, `first`,
  `exists`, `count`, `pluck`, agrégations, `countByRelation`, scopes) : écris
  `{ money = ORM.op(">", 1000) }` (alias `OrvexBuilder.op`). Une table ordinaire comme valeur lève une
  erreur. Seule une valeur créée par `ORM.op` côté serveur est lue comme un opérateur : un argument
  d'event client de la forme `{ "LIKE", "%" }` ne peut plus transformer une égalité en `LIKE '%'`.
- **Égalités uniquement** dans le `where` de `update` / `updateWhere`, `delete` / `deleteWhere`,
  `forceDelete`, `restore`, `increment` / `decrement` (classe), `findOrCreate`, `updateOrCreate` et
  `tx:update` / `tx:delete` : un `ORM.op` y lève une erreur.
- **Valeurs liées vérifiées.** Les valeurs de `where` / `orWhere`, les éléments de `IN` / `BETWEEN`,
  `whereBetween`, les curseurs `after` / `before`, les clés de relation et de pivot (`attach` /
  `detach`) doivent être une chaîne, un booléen ou un nombre fini : une table, `NaN` ou l'infini lèvent
  une erreur. Un tableau `IN` avec un trou `nil` lève une erreur. Le montant de `increment` /
  `decrement` doit être un nombre fini.
- **Jointures sur un modèle** : avec la sélection par défaut, une requête de modèle avec jointure
  sélectionne `table.*` (la table du modèle) au lieu de `*`. Les colonnes des tables jointes doivent
  être listées avec `:select()`.
- **`whereColumn`** n'accepte que les opérateurs de comparaison (`=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`).
- **`chunk` / `chunkById` respectent `limit()`** (nombre total de lignes parcourues) ; `chunk` part de
  `offset()`, `chunkById` refuse `offset()`. `paginate` lève une erreur quand la page ferait déborder
  l'`OFFSET`.
- **Identifiants** : un nom avec un segment vide (`a..b`, `.a`, `a.`) est refusé (`Invalid SQL identifier`).
- **Types de champs** : un type inconnu (`"int"`, `"text"`...) lève une erreur dès `ORM.model()` au
  lieu de désactiver la vérification du champ. Types acceptés : `string`, `number`, `boolean`, `json`,
  `auto`, `date`, `datetime`, `timestamp`.
- **`belongsToMany` exige `foreignKey` et `otherKey`** (en plus de `pivot`) : sans l'un d'eux, la
  définition lève une erreur (avant, la clé manquante produisait un SQL invalide).
- **Soft delete et écritures de classe.** Sur un modèle `softDelete`, `update` / `updateWhere`,
  `increment` / `decrement` et `delete` (le soft delete lui-même) ajoutent `deleted_at IS NULL` : une
  ligne déjà supprimée n'est plus modifiée et garde sa date de suppression. Un `where` qui contient
  `deleted_at` vise volontairement les lignes supprimées, sans filtre ajouté. `restore` vise toujours
  les lignes supprimées ; `forceDelete` est inchangé.
- **Colonnes gérées refusées dans les données.** `create`, `createMany`, `createWith`, `upsert`,
  `update` / `updateWhere` et `instance:update` lèvent une erreur si les données contiennent
  `deleted_at` (utilise `delete()` / `restore()`), ou `created_at` / `updated_at` sur un modèle
  `timestamps`, sauf avec la nouvelle option de modèle `allowManagedColumns = true` (imports). Les
  hooks `before*` peuvent toujours les fixer, et l'ORM les remplit toujours. `instance:update` garde
  maintenant un `updated_at` fixé (par un hook ou avec `allowManagedColumns`), comme `Model.update`,
  au lieu de l'écraser.
- **Écritures et `refresh()` d'une instance** : elles exigent la valeur de la clé primaire (une instance
  lue par un `:select()` sans la clé lève une erreur claire au lieu d'envoyer un `UPDATE ... WHERE` invalide).
- **Migrations par ressource.** `orvex_migrations` gagne une colonne `resource` (ajoutée
  automatiquement). `rollback()` n'annule que le dernier lot **de la ressource qui l'appelle**, et
  seulement les migrations qu'elle liste. Les noms de migration sont uniques sur toute la base : un
  nom déjà enregistré par une autre ressource lève une erreur avant toute exécution (avant, la
  migration était ignorée en silence). Préfixe tes noms avec le nom de ta ressource. Les valeurs
  `DEFAULT` d'une colonne n'acceptent que des chaînes, booléens et nombres finis.
- **Studio : token vérifié.** Un `orvex_studio_token` trop court ou trop peu aléatoire (moins de 32
  caractères, moins de 10 caractères différents ou moins d'environ 128 bits) bloque le démarrage
  (avant, toute chaîne de 32 caractères était acceptée). Génère-le avec `openssl rand -hex 32`. Sans
  `/dev/urandom` (Windows), le token doit être configuré.
- **Studio : valeurs scalaires.** Les écritures n'acceptent que des chaînes, nombres, booléens ou
  `null` pour les colonnes et la clé primaire ; un objet ou un tableau JSON reçoit un `422`.
- **Drivers personnalisés sans `:transaction()`** : les transactions sont refusées (erreur) au lieu de
  s'exécuter requête par requête sans atomicité. Pour garder l'ancien comportement :
  `OrvexAdapter.new(driver, { allowNonAtomicTransactions = true })`.
- **mysql-async** : une lecture pour laquelle mysql-async retourne `nil` (requête en échec) lève une
  erreur au lieu de retourner une liste vide.

### Ajouts

- `lib/types/orvexorm.d.lua` : définitions LuaLS (`---@meta`) de toutes les méthodes des modèles,
  des hooks, des options de `find`, du résultat de `paginate`, des options et statistiques du cache
  et du contrat d'un driver. `OrvexORM.transaction` est déclaré avec ses deux formes (`---@overload`).
- Hooks des écritures de classe : `beforeBulkUpdate(data, where)`, `afterBulkUpdate(data, where, affected)`,
  `beforeBulkDelete(where)`, `afterBulkDelete(where, affected)`, `beforeUpsert(data)`,
  `afterUpsert(data)`, `afterBulkCreate(rows)`. La liste est exposée dans `OrvexModelFactory.HOOK_EVENTS`.
- `Builder:chunkById(size, callback, column?)` : parcours par lots en pagination keyset.
- `Builder:whereColumn(a, op?, b)` et `Builder:clone()` documentés.
- `instance:getAttribute(name)`.
- `ORM.op(operateur, valeur)` / `OrvexBuilder.op` : conditions avec opérateur dans une table.
- `OrvexAdapter.new(driver, opts?)` et son option `allowNonAtomicTransactions`.
- Option de modèle `allowManagedColumns` (voir [Changements cassants](#changements-cassants-1)).
- `OrvexORM.op` et `OrvexOpMarker` déclarés dans `lib/types/orvexorm.d.lua`.
- `OrvexMigration.migrate(migrations, adapter, resource?)` / `rollback(...)` : nom de ressource
  explicite (par défaut : `GetCurrentResourceName()`).
- Cache : option `maxRows` de `OrvexCache.new` (5000 par défaut, y compris pour le cache global) : un
  résultat plus grand n'est pas mis en cache.
- Cache : options `maxEntries` et `sweepInterval` de `OrvexCache.new`, 4e argument `tables` de
  `cache:set`, `cache:purgeExpired()`, champ `maxEntries` de `stats()` / `OrvexORM.cacheStats()`.
- Studio : convar `orvex_studio_allow` (adresses, plages IPv4 CIDR, `*`), conseil de tunnel SSH
  dans la bannière, nonce CSP par chargement.
- CI : workflow `test.yml` (luacheck + toutes les suites `tests/test_*.lua`), lancé aussi avant
  chaque release ; `.luacheckrc`.
- `CHANGELOG.md`.

### Changements

- **CI.** luacheck et ses dépendances sont téléchargés, vérifiés par empreinte SHA-256 puis installés
  depuis les fichiers locaux.
- **Valeurs de retour** : `update`, `updateWhere`, `delete`, `deleteWhere`, `forceDelete`, `restore`,
  `increment`, `decrement` (classe et instance) retournent le **nombre de lignes touchées**
  (`0` = rien n'a changé) au lieu de `true`. Comme un nombre reste vrai en Lua, `if User.update(...) then`
  continue de fonctionner.
- **Erreurs** : les erreurs d'utilisation (where manquant, validation, `findOrFail`, `restore` sans
  soft delete...) pointent vers la ligne de l'appelant. Quand plusieurs champs sont invalides, c'est
  toujours le premier dans l'ordre alphabétique qui est signalé.
- **Validation** : `created_at` / `updated_at` (avec `timestamps`) et `deleted_at` (avec
  `softDelete`) sont acceptés sans être déclarés dans `fields`.
- `create`, `createMany`, `upsert`, `update` et les hooks `before*` travaillent sur une copie : la
  table de l'appelant n'est plus modifiée.
- `find()` / `findAll()` acceptent un `where` absent ; `find` ajoute `LIMIT 1`.
- Tous les identifiants SQL générés sont entourés de backticks : les colonnes `group`, `key`,
  `order`... fonctionnent.
- `Model.sync()` ajoute une clé primaire `INT UNSIGNED NOT NULL AUTO_INCREMENT` quand elle n'est pas
  déclarée dans `fields`.
- `SchemaBuilder` exécute ses requêtes dans l'ordre d'appel ; plusieurs `table()` s'additionnent ;
  `t:index`, `t:unique` et `t:foreignKey` fonctionnent dans `table()`.
- `createWith` valide d'abord toutes les lignes, insère les enfants en `INSERT` multi-lignes dans une
  seule transaction, et supprime les lignes déjà créées en cas d'échec avant de lever l'erreur.
- L'eager loading `belongsToMany` charge tous les parents en une seule requête.
- `findOpts.select` accepte aussi une chaîne de noms séparés par des virgules (`"name, money"`) ;
  une valeur qui n'est ni une chaîne ni un tableau lève une erreur (avant, une chaîne était ignorée
  en silence et seule la clé primaire était lue).
- Si une suppression de compensation de `createWith` échoue, l'erreur levée le dit et liste les
  lignes restées en base.
- `:select()` et `:groupBy()` gardent tels quels `NULL`, `TRUE`, `FALSE`, `DEFAULT`,
  `CURRENT_TIMESTAMP`, `CURRENT_DATE`, `CURRENT_TIME`, `CURRENT_USER`, `LOCALTIME` et
  `LOCALTIMESTAMP` au lieu de les entourer de backticks comme des colonnes.
- La version de la documentation est lue dans `fxmanifest.lua`. La release vérifie que la version
  de `fxmanifest.lua` (et une section du `CHANGELOG.md`) correspond au tag au lieu de la réécrire.
- Tests : `tests/test_standalone.lua` est découpé en suites par module (`test_query`, `test_utils`,
  `test_builder_sql`, `test_model_crud`, `test_model_query`, `test_model_hooks_scopes`,
  `test_relations`, `test_transaction`, `test_model_cache`, `test_migration_schema`,
  `test_orm_helpers`) qui partagent `tests/support/fivem_mock.lua` et `tests/support/harness.lua`.
- CI : `bun run check:i18n` tourne avant chaque déploiement de la documentation, et un workflow
  `docs-check.yml` (i18n, typecheck, build) tourne sur les pull requests qui touchent `docs/`.
- Driver oxmysql global : il utilise les formes `.await`, donc une erreur SQL lève une erreur Lua au
  lieu de bloquer le thread. Un appel hors thread lève un message explicite
  (`database calls yield and must run inside Citizen.CreateThread...`).
- mysql-async est détecté via `exports['mysql-async']` (avant, seulement via un global `MySQL` que
  le manifest ne chargeait pas). oxmysql l'emporte si les deux sont démarrés.
- `exports.orvexorm:lib()` affiche un avertissement au premier appel (les exports perdent les
  métatables).
- `ORM.version` est lu dans le `fxmanifest.lua` d'orvexorm.
- Studio : la limite de requêtes passe avant les autres contrôles, et les refus (limite, verrouillage)
  sont journalisés une fois par fenêtre au lieu d'une fois par requête.
- `createMany` avec des lignes aux jeux de clés différents fait un `INSERT` par jeu de clés, dans une
  seule transaction.
- Une colonne `json` au contenu invalide est lue comme la chaîne brute, avec un avertissement qui nomme
  le champ (avant, chaque lecture de la ligne levait une erreur).
- Cache : l'invalidation reconnaît les noms qualifiés ou entre backticks (`` `users` ``, `db.users`) ;
  une lecture avec une liste de tables séparées par des virgules (`FROM a, b`) est invalidée par toute
  écriture ; les paramètres flottants sont gardés sans perte dans la clé.
- mysql-async : les requêtes `WITH`, `DESC` et `(SELECT ...)` entre parenthèses passent par `fetchAll`
  (lectures).
- Migrations : l'écriture et la suppression des lignes de `orvex_migrations` sont vérifiées (une
  migration appliquée mais non enregistrée lève une erreur).
- Logger : les caractères de contrôle et les codes couleur FiveM `^0`-`^9` des données journalisées
  sont échappés.
- Studio : sous l'URL (qui contient le token), la console avertit qu'elle peut être recopiée dans
  txAdmin ou des fichiers de log, et qu'il faut arrêter le Studio après usage.
- Transactions non atomiques (`allowNonAtomicTransactions`) : quand une requête échoue après
  d'autres déjà appliquées, `adapter:transaction()` le signale (2e valeur de retour) et la
  transaction invalide quand même le cache des tables touchées (avant, le cache pouvait servir des
  lignes périmées).
- `createMany` avec plusieurs jeux de clés invalide le cache via sa transaction, une fois validée.
- Studio : la console rappelle que la liste d'autorisation et le verrouillage utilisent l'adresse TCP
  (derrière un reverse proxy sur la même machine, tous les clients sont `127.0.0.1`). Sans
  `/dev/urandom`, le nonce CSP utilise `math.random` et un avertissement s'affiche.
- CI : une release n'est publiée que pour un tag pointant sur un commit de `main` ; le déploiement de
  la documentation ne part que de `main`, et seul le job de déploiement a les droits Pages.

### Corrections

- **Sécurité**
  - Studio : XSS stockée dans la fenêtre d'édition (une valeur de ligne pouvait exécuter du script).
  - `Builder:limit()` / `offset()` validaient mal leurs valeurs (concaténées au SQL).
  - `after()` / `before()` acceptaient une direction arbitraire dans `ORDER BY`.
  - `findOpts.select` concaténait des noms de colonnes non valides.
  - Migrations : les valeurs `DEFAULT` et `ENUM` n'échappaient pas les backslashes ; une valeur
    finissant par `\'` sortait du littéral SQL.
  - Studio : encodeur JSON invalide sur les caractères de contrôle et `NaN`.
  - Une table envoyée par un client à la place d'une valeur (`{ "LIKE", "%" }`, `{ ">", 0 }`) était lue
    comme un opérateur : `User.find({ identifier = payload })` pouvait renvoyer n'importe quelle ligne.
    Une table liée en paramètre pouvait aussi être développée par le driver.
  - Une requête de modèle avec jointure pouvait recevoir l'`id` de la table jointe : les écritures de
    l'instance visaient une autre ligne.
  - Studio : les écritures acceptaient des objets et tableaux JSON comme valeurs.
  - Studio : quand les tables de verrouillage atteignaient 2048 adresses, elles étaient vidées d'un
    coup (ce qui levait les verrouillages en cours) ; les entrées expirées puis les plus anciennes sont
    maintenant évincées en premier.
  - Logger : une valeur journalisée pouvait injecter des séquences de contrôle ou des couleurs dans la
    console.
  - Migrations : un `DEFAULT` table (avec `__tostring`), `NaN` ou infini était inséré tel quel dans le DDL.
  - CI : les sujets de commit étaient développés par le shell dans les notes de release.
- **SQL et requêtes**
  - `orWhere` n'était pas groupé : il contournait le filtre du soft delete et la corrélation de
    `whereHas`.
  - `where(field, op, value)` ignorait `IN` / `NOT IN` / `BETWEEN` / `IS` ; une valeur `nil`
    devenait une condition fausse (elle lève maintenant une erreur).
  - Une relation avec une clé `nil` faisait une requête sans `WHERE` et renvoyait une ligne au hasard.
  - `Model.find` avec un opérateur, sur un modèle sans soft delete, liait une table Lua en paramètre.
  - `whereHas` / `countByRelation` comptaient les lignes liées supprimées en douceur ; `whereHas` sur
    `belongsToMany` appliquait la callback à la table pivot.
  - `count()` et `paginate()` donnaient un total faux avec `distinct`, `groupBy` ou `limit`/`offset`.
    Avec la sélection `*` et une jointure, la table dérivée du comptage sélectionne `table.*` ou
    les colonnes du `groupBy` (sinon MySQL refuse les noms de colonnes en double).
  - `offset()` sans `limit()`, et `pluck()` sur une colonne qualifiée, généraient un SQL invalide.
  - `restore()` était dupliqué et générait un SQL invalide avec un `where` vide.
  - `instance:update()` de la clé primaire laissait l'ancienne valeur dans le `WHERE` suivant.
  - `createMany` avec des lignes aux clés différentes perdait les colonnes absentes de la première ligne.
  - `whereColumn` avec `IN`, `BETWEEN` ou `IS` générait un SQL invalide.
  - Un tableau `IN` avec un trou `nil` décalait tous les paramètres suivants.
  - `chunk` / `chunkById` ignoraient `limit()` ; `paginate` avec une page énorme donnait un `OFFSET`
    négatif.
  - Un identifiant avec un segment vide (`a..b`) générait des backticks vides.
  - Un type de champ inconnu désactivait la validation du champ en silence.
- **Transactions et drivers**
  - Les écritures faites par `OrvexORM.transaction`, `raw` et `rawExec` n'invalidaient pas le cache.
  - La transaction mysql-async envoyait `BEGIN` / `COMMIT` sur des connexions différentes du pool :
    elle n'était pas atomique et son échec ne pouvait pas être détecté.
  - Un driver sans `:transaction()` exécutait les transactions sans atomicité, sans avertissement.
  - mysql-async : `WITH`, `DESC` et `(SELECT ...)` étaient envoyés comme des écritures ; une lecture en
    échec était prise pour un résultat vide (et mise en cache).
- **Studio**
  - Les écritures (ajout, modification, suppression) ne fonctionnaient pas sur un vrai FXServer : le
    corps était lu dans `req.body`, qui n'existe pas. Il est maintenant lu via `req.setDataHandler`,
    après la vérification du token, et limité à 1 Mio.
- **Migrations**
  - `SchemaBuilder:table()` écrasait les appels précédents et ignorait index et clés étrangères.
  - `Model.sync()` générait un DDL invalide quand la clé primaire n'était pas déclarée.
  - Une migration en échec était enregistrée comme appliquée.
  - `rollback()` annulait le dernier lot de n'importe quelle ressource ; une migration d'une ressource
    portant le même nom qu'une migration d'une autre ressource était ignorée en silence.
  - L'échec de l'écriture d'une ligne de suivi passait inaperçu.
- **Cache**
  - Collisions de clés : une requête pouvait recevoir les lignes en cache d'une autre
    (`{"x:y","z"}` et `{"x","y:z"}`, ou `1` et `"1"`).
  - `invalidateTable` parcourait tout le cache à chaque écriture et vidait aussi les tables au nom
    proche (`users` vidait `users_logs`).
  - Le cache n'avait pas de taille maximale et ne purgeait pas les entrées expirées.
  - Une écriture sur `` `users` `` ou `db.users` n'invalidait pas les lectures de `users` ; une lecture
    `FROM a, b` n'était pas invalidée par une écriture sur `b`.
  - Deux flottants proches (au-delà de 14 chiffres significatifs) partageaient une entrée.
  - Un résultat de taille illimitée pouvait occuper le cache.
- **JSON** : une colonne `json` invalide en base rendait sa ligne illisible.
- **Hooks** : les écritures de classe (`update`, `delete`, `upsert`, `createMany`) ne déclenchaient
  aucun hook.
- **Performance** : `find` sans `LIMIT 1`, eager loading `belongsToMany` en N+1, `createWith` en une
  requête par enfant, instances qui copiaient 9 champs internes par ligne, `chunk` au coût
  quadratique (utilise `chunkById`).
- **Documentation**
  - Le README indiquait `@orvexorm/import.lua` au lieu de `@orvexorm/lib/import.lua`.
  - Les exemples de transfert d'argent et d'achat de véhicule pouvaient créer de l'argent : ils
    utilisent maintenant une requête conditionnelle unique ou un `SELECT ... FOR UPDATE`, avec
    vérification du résultat.
  - La détection du driver, le rejet des colonnes inconnues, les options de `ORM.model`, le contrat
    d'un driver pour `setAdapter`, l'ordre des arguments et le fonctionnement asynchrone (section
    *Async et threads*) sont documentés.
  - La page Auto-complétion ne promet plus de complétions inexistantes.

### Limites connues

- Sous mysql-async, une erreur SQL hors transaction peut ne jamais rappeler le callback : le thread
  attend indéfiniment (limite de l'API mysql-async). Préfère oxmysql.
- Selon le driver, l'échec d'une transaction peut lever une erreur au lieu de retourner `false`
  (l'export `transactionSync` d'oxmysql).
- MySQL ne peut pas annuler le DDL : les requêtes d'une migration exécutées avant l'échec restent
  appliquées.
- Le cache est propre à chaque ressource : une écriture d'une autre ressource ne l'invalide pas.
- `createWith` n'est pas entièrement atomique : le parent et les lignes `belongsToMany` sont créés
  avant la transaction des enfants et retirés par des `DELETE` de compensation en cas d'échec.
- Deux ressources qui lancent `migrate()` au même instant peuvent partager un numéro de lot (sans
  conséquence : `rollback()` ne touche que les lignes de la ressource appelante).
- Studio : la liste d'autorisation et le verrouillage utilisent l'adresse TCP du pair ; derrière un
  reverse proxy sur la même machine, tous les clients sont `127.0.0.1`. Sans `/dev/urandom`
  (Windows), le nonce CSP est plus faible (le token, lui, doit être configuré).
- Studio : l'URL affichée dans la console contient le token ; la console peut être recopiée dans
  txAdmin ou des fichiers de log.
- Un modèle avec son propre cache (`opts.cache`) qui joint une autre table range le résultat dans son
  cache : une écriture faite via le modèle de la table jointe ne le purge pas (voir
  [Un cache par modèle](docs/docs/guides/cache.md#un-cache-par-modèle)).
- `findOrCreate` / `updateOrCreate` ne voient pas les lignes supprimées en douceur : si une ligne
  supprimée correspond, une nouvelle ligne est créée. Pose un index unique sur les colonnes du `where`.
- `createWith` traite toute clé portant le nom d'une relation comme une écriture imbriquée : ne lui
  passe jamais une table venue d'un client sans la filtrer.
- Les transactions non atomiques (`allowNonAtomicTransactions`) gardent en base les requêtes passées
  avant l'échec (seul le cache est invalidé).

## [1.2.1] - 2026-08-19

- Mutualisation de l'exécution et de la gestion des erreurs SQL du Studio.
- Centralisation des conventions de clés et de tables pour les relations.
- Suppression de traitements dupliqués lors du comptage des relations.

## [1.2.0] - 2026-08-19

- Les lectures via l'API globale oxmysql utilisent `MySQL.query` (et non `MySQL.prepare`, qui
  pouvait aplatir le résultat) ; sous mysql-async, `create()` récupère le vrai `insertId`.
- Eager loading par lots : `findAll(where, { include = {...} })` charge chaque relation en une requête.
- `countByRelation` en une seule requête `GROUP BY`.
- `instance:toTable()`, `instance:refresh()`, `Model.all()`, `Builder:whereRaw()`,
  `OrvexORM.cacheStats()`.
- Cache : les lignes en cache ne sont plus modifiées par le décodage JSON ; compteurs hits/misses.
- `upsert` avec `timestamps = true` ne réécrit plus `created_at`.
- Studio : anti-bruteforce par IP, compatible mysql-async.

## [1.1.0] - 2026-03-14

- OrvexORM Studio : explorateur de base intégré, lancé par la commande `orvexstudio`, protégé par
  token (tables, filtres, tri, pagination, CRUD, schéma).
- `findOrFail`, `first`, `exists`, `pluck`, `updateWhere`, `deleteWhere`.
- `whereBetween`, `whereNotBetween`, `whereLike`, `whereIn` avec un tableau.
- `orderByDesc`, `orderByAsc`, `latest`, `oldest`, `paginate(page, perPage)`, `chunk(size, callback)`.
- Transactions en callback avec commit automatique.
- Scopes, hooks et relations déclarés dans la définition du modèle ; scopes appelés en méthode
  (`User.rich():get()`).
- Types `date`, `datetime`, `timestamp` ; `sync()` ajoute les colonnes de timestamps et de
  suppression douce ; plusieurs `create()` par migration.
- Détection automatique d'oxmysql et de mysql-async, avec repli sur l'API globale `MySQL`.
- Caches internes (clés triées, identifiants, placeholders) et décodage JSON limité aux colonnes
  `json`.
