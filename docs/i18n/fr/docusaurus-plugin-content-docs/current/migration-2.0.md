---
sidebar_position: 3
slug: /migration-2.0
title: "Passer d'OrvexORM 1.x à 2.0 — ORM Lua FiveM"
sidebar_label: "Migrer vers la 2.0"
description: "Guide de migration d'OrvexORM 1.x vers 2.0 : prérequis FXServer et Node 22, retrait d'oxmysql, convars, TLS, types, résultats, SQL brut, API, casse, relations et passage à PostgreSQL."
---

# Migrer vers la 2.0

OrvexORM 2.0 se connecte lui-même à la base, sans oxmysql ni mysql-async, et ajoute PostgreSQL, les transactions interactives et les erreurs typées. Le code des modèles change peu, mais plusieurs comportements changent. Lis ce guide en entier avant de mettre à jour un serveur en production, et teste d'abord sur une copie de la base.

## En bref

| Sujet | 1.x | 2.0 |
|---|---|---|
| Pilote | oxmysql ou mysql-async, détecté au premier appel | Pilote intégré à `orvexorm` |
| Prérequis | FiveM, Lua 5.4 | FXServer 12913 ou plus, Node 22 |
| Bases | MySQL, MariaDB | MySQL 8+, MariaDB 10.4+, PostgreSQL 14+ |
| Réglage | `mysql_connection_string` (lue par oxmysql) | `orvex_connection_string`, repli `mysql_connection_string` |
| Base distante | Clair accepté | TLS obligatoire |
| Erreur SQL | `nil` ou erreur selon le pilote | Erreur levée, avec un `code` stable |
| `update` / `delete` | Lignes modifiées (oxmysql) | Lignes trouvées |
| BLOB | Tableau d'octets | Chaîne Lua binaire |
| Paramètres `@name` | Acceptés | Refusés |
| Plusieurs requêtes en une | Selon `multipleStatements` | Refusées |
| Lire puis écrire dans une transaction | Impossible | `OrvexORM.interactive` |

## 1. Prérequis

OrvexORM 2.0 demande **FXServer 12913 ou plus récent**, avec son runtime **Node 22**. Le manifeste le déclare (`node_version '22'`, `dependencies { '/server:12913' }`) : sur un serveur plus ancien, la ressource ne démarre pas.

Si tu ne peux pas mettre FXServer à jour, reste sur la 1.x : le tag `v1.3.0` est la dernière version pour les anciens serveurs.

Le pilote est livré déjà construit (`dist/orvex-driver.js`) : rien à installer, pas de Bun ni de npm sur ton serveur.

## 2. Retirer oxmysql (si plus rien ne l'utilise)

```cfg title="server.cfg"
# 1.x
ensure oxmysql
ensure orvexorm

# 2.0
ensure orvexorm
```

Si d'autres ressources ont encore besoin d'oxmysql (ESX, QBCore, Qbox), garde-le : les deux cohabitent. Il y a alors **deux pools** de connexions : vérifie que `max_connections` de la base couvre les deux (10 connexions par défaut pour OrvexORM, voir `poolSize`).

Une transaction ne peut pas mêler oxmysql et OrvexORM : chacun a ses propres connexions.

`orvexorm` n'a plus besoin de démarrer après une librairie MySQL. Elle doit seulement démarrer avant les ressources qui l'importent, sinon leurs appels échouent avec `DRIVER_NOT_LOADED`.

## 3. Convars

| 1.x (oxmysql) | 2.0 |
|---|---|
| `mysql_connection_string` | `orvex_connection_string`, repli `mysql_connection_string` |
| `mysql_transaction_isolation_level` | `orvex_transaction_isolation_level`, repli `mysql_transaction_isolation_level` |
| `orvex_query_timeout` (mysql-async seulement) | `orvex_query_timeout`, pour toutes les requêtes |
| — | `orvex_transaction_timeout`, `orvex_boot_wait_ms`, `orvex_slow_query_ms` |
| `mysql_slow_query_warning`, `mysql_debug`, `mysql_ui`, `mysql_log_size` | Sans effet |

Une chaîne de connexion qui marchait avec oxmysql marche en général telle quelle. À vérifier :

- dans une URL, le mot de passe est décodé (encodage pourcent) : un `%` littéral s'écrit `%25` ; un mot de passe qui contient à la fois `@` et `/` doit les écrire `%40` et `%2F` ;
- les options `multipleStatements`, `charset`, `namedPlaceholders` et les autres options de mysql2 sont ignorées, avec un avertissement (sauf `charset=utf8mb4`, ce que le pilote utilise de toute façon) ;
- écris la convar avec `set`, jamais `setr` ni `sets`, qui publient la valeur.

Tout est détaillé dans [Connexion et TLS](/docs/guides/connection).

## 4. TLS pour une base distante

En 1.x, oxmysql n'activait TLS que si tu le demandais. En 2.0, une base qui n'est pas sur `localhost`, `127.0.0.1`, `::1` ou un socket local **doit** accepter TLS, et son certificat est vérifié. Une base dans un autre conteneur Docker, sur le réseau local ou derrière une IP privée est concernée.

Si ton serveur démarre avec `TLS_REQUIRED`, `TLS_UNAVAILABLE` ou `TLS_CERT_INVALID` :

- active TLS sur la base ([comment faire](/docs/guides/connection#activer-tls-sur-le-serveur)) ;
- pour un certificat auto-signé, ajoute `?sslmode=verify-ca&sslrootcert=certs/ca.pem` ;
- si la base tourne sur la même machine, connecte-toi par `127.0.0.1`.

## 5. Types renvoyés

| Colonne | 1.x (oxmysql) | 2.0 |
|---|---|---|
| `TINYINT(1)`, `BIT(1)` | booléen | booléen (inchangé) |
| `BLOB`, `BINARY` | tableau d'octets | chaîne Lua binaire |
| `BIGINT` au-delà de 2^53 | selon le pilote | chaîne |
| `DECIMAL` | chaîne | chaîne (inchangé) |
| `DATETIME`, `DATE`, `TIMESTAMP` | millisecondes | millisecondes (inchangé), fuseau `local` par défaut |

Pour écrire du binaire, enveloppe la valeur : `OrvexORM.binary(octets)`. Un entier Lua hors de ±2^53 (Discord, Steam64) part en chaîne.

Les modèles relisent toujours les dates en chaîne `"AAAA-MM-JJ HH:MM:SS"` (voir le point 9). Pour qu'un modèle relise une date telle qu'elle est en base, garde l'option `timezone=local`, la valeur par défaut. L'option `timezone` change seulement la façon dont une date sans fuseau devient des millisecondes, et le fuseau de la session : `TimeZone` sur PostgreSQL (donc `NOW()` et les `timestamptz`), `time_zone` sur MySQL et MariaDB (donc `NOW()`, `CURRENT_TIMESTAMP` et les colonnes `DATETIME` en `DEFAULT CURRENT_TIMESTAMP`, qui passent à l'heure UTC avec `timezone=utc`). Avec `timezone=utc` sur une machine qui n'est pas en UTC, chaque date d'un modèle reviendrait décalée du fuseau de la machine, et ce décalage serait écrit en base au prochain enregistrement.

## 6. Résultats et erreurs

- **`update` et `delete` comptent les lignes trouvées**, plus les lignes modifiées : `User.update({ money = 100 }, where)` renvoie `1` même si `money` valait déjà `100`. Un code qui testait `== 0` pour savoir si la valeur avait changé doit relire la ligne. `ORM.raw` renvoie `changedRows` sur MySQL et MariaDB pour ce cas.
- **`insertId = 0` devient `nil`** : sur une table sans `AUTO_INCREMENT`, un `create` sans la clé primaire donne une instance sans id. Un `update` ou un `delete` sur cette instance lève `<méthode>(): the instance has no 'id' value` : fournis la clé dans les données.
- **Les erreurs sont levées**, plus renvoyées en `nil`. Une erreur du pilote est une table avec un `code` stable ; `tostring(err)` donne `[OrvexORM] CODE: message`. Compare `err.code` (ou `OrvexDriver.errorCode(err)`), jamais le texte. Voir [Codes d'erreur](/docs/guides/errors).
- **Un résultat de plus de 10 000 lignes lève `RESULT_TOO_LARGE`** (option `maxRows`). oxmysql n'avait pas de limite. Pagine les grosses lectures (`paginate`, `chunkById`), ou relève `maxRows` dans la chaîne de connexion si une lecture en a vraiment besoin.
- `OrvexORM.transaction` garde son retour `(success, partiallyCommitted, cause)`, et `partiallyCommitted` vaut toujours `false` : le pilote est atomique. La cause prend la forme `query N failed: CODE: message`.

## 7. SQL brut

- **Paramètres nommés refusés** : `OrvexORM.raw("... WHERE id = @id", { ["@id"] = 1 })` lève une erreur. Écris `OrvexORM.raw("... WHERE id = ?", { 1 })`.
- **Plusieurs requêtes en une refusées** : découpe `"UPDATE ...; UPDATE ..."` en deux appels, ou mets-les dans une `OrvexORM.transaction`.
- **Paramètres typés** : un entier part en entier, un décimal en flottant. `LIMIT ?` avec `10.5` est refusé par la base.
- **`BEGIN`, `COMMIT`, `ROLLBACK`, `LOCK TABLES` refusés** dans `OrvexORM.raw` : utilise `OrvexORM.transaction` ou `OrvexORM.interactive`.
- **Sur PostgreSQL** : `?` est numéroté en `$n` par le pilote, `??` écrit un `?` littéral ; les fonctions MySQL ne sont pas traduites ; `OrvexORM.rawExec("INSERT ...")` renvoie `nil`, écris `INSERT ... RETURNING id` pour obtenir l'id.

## 8. API

- **Pilote personnalisé** : `OrvexAdapter.new(driver)` attend toujours `execute` et `scalar`, plus `run(sql, params, opts)` pour `adapter:run()`. `transaction` reste nécessaire pour les transactions, sauf avec `{ allowNonAtomicTransactions = true }`. Un pilote dont la requête a pu s'appliquer malgré l'erreur (délai dépassé, commit incertain) doit lever `OrvexDriver.newError("QUERY_TIMEOUT", message)` ou `"COMMIT_UNKNOWN"`.
- **Retirés** : la globale `OrvexMySQLDriver` (l'ancien AutoDriver), `Helpers.quoteId`, `Helpers.quoteColumnList`, `Helpers.quoteLiteral` et `Helpers.placeholders`. Les identifiants passent par le dialecte : `OrvexORM.getAdapter().dialect:quoteId(nom)`.
- **`OrvexORM.introspect` et `OrvexORM.fromTable`** lisent `information_schema` et renvoient une forme normalisée, la même sur les trois bases. Une colonne `utf8mb4_bin` devient `exact_string`, un JSON de MariaDB devient `json`, seuls `tinyint(1)` (signé ou non) et `bit(1)` deviennent `boolean` (un `bit(n)` plus large, non). `fromTable` refuse une clé primaire composite sans `opts.primaryKey`.
- **Studio** : `GET /api/tables/:t/schema` renvoie cette forme normalisée au lieu des lignes de `DESCRIBE`. Un `studio.html` personnalisé doit être adapté.
- **`orvex_query_timeout`** s'applique à toutes les requêtes (60 s par défaut), plus seulement sous mysql-async.
- **Threads** : tout appel à la base doit tourner dans un thread, un handler d'événement ou de commande (`THREAD_REQUIRED` sinon), comme en 1.x.
- **Nouveau** : `OrvexORM.ready()`, `OrvexORM.dialect()`, `OrvexORM.serverInfo()`, `OrvexORM.interactive()`, `OrvexORM.binary()`, `OrvexORM.getAdapter()`. Voir [ORM](/docs/api/orm).

## 9. Changements déjà publiés dans les versions de développement

Ces changements de la branche principale arrivent aussi avec la 2.0. Le [CHANGELOG](https://github.com/FXStack-Labs/orvexOrm/blob/main/CHANGELOG.md) en donne le détail :

- **Préfixe** : toutes les erreurs de la librairie commencent par `[OrvexORM]`.
- **`where` vide refusé** : `find({})`, `exists({ discord = nil })`... lèvent `empty where`. Sans argument, ces méthodes restent sans filtre.
- **Type des valeurs de `where` contrôlé** : `where({ code = 0 })` sur un champ `string` lève une erreur.
- **Paramètres bruts et valeurs d'écriture contrôlés** : une table, une fonction, `nil`, `NaN` ou un tableau à trou lèvent une erreur. Un `NULL` s'écrit avec `OrvexORM.NULL` dans une écriture, ou en toutes lettres dans du SQL brut.
- **Dates relues en chaîne** : une colonne `date`, `datetime` ou `timestamp` d'un modèle revient en `"AAAA-MM-JJ[ HH:MM:SS]"`, plus en nombre.
- **`t:timestamps()`** ne pose plus de valeur par défaut : une ligne insérée en SQL brut fournit `created_at` et `updated_at`.
- **Écritures** : `createMany`, `Model.sync()` et une écriture sans résultat lèvent une erreur ; `update()` sans colonne aussi ; `include` d'une relation inconnue aussi.
- **Upsert** : la clé primaire n'est plus réécrite, un modèle `softDelete` est restauré, et `conflict` doit être un tableau.
- **Migrations** : la ligne de suivi est écrite avant le `up`, deux `migrate()` concurrents n'exécutent jamais deux fois la même migration, et un délai dépassé ou un commit incertain garde la réservation.
- **Agrégats** : `min()` et `max()` ne convertissent plus que les décimaux canoniques ; `sum`, `avg`, `min` et `max` sur une requête regroupée portent sur les lignes renvoyées.
- **Relations** : dans `whereHas` vers la même table, la table liée s'appelle `orvex_rel`.
- **Studio** : en-tête `Host` contrôlé (`orvex_studio_host`), méthodes HTTP limitées, tokens périodiques refusés, `404` sur une ligne absente, clé primaire complète exigée, erreurs sans texte de la base.

## 10. Casse et relations

- **Sur PostgreSQL, un champ `string` se compare sans casse** (`LOWER()`, `ILIKE`), comme sur MySQL. Les jetons, clés API, hachages et licences dont la casse compte doivent être déclarés `exact_string`, sur toutes les bases.
- **Callbacks de relation typées** : dans `whereHas`, `include` et `countByRelation`, une valeur est contrôlée contre le type du champ du modèle lié. `q:where("user_id", "5")` sur un champ `number` lève `expected number, got string` : passe `5`.
- **`conflict` d'un upsert** : un tableau non vide de colonnes. Sur MySQL et MariaDB, la cible n'est pas imposée (toute clé unique déclenche la mise à jour) : ne passe jamais de clé venue d'un client.
- **Instance sans id** : une instance créée sans id (table sans `AUTO_INCREMENT`) ne peut pas être mise à jour sans clé explicite (voir le point 6).

## 11. Passer de MySQL à PostgreSQL

Rien ne t'y oblige : MySQL et MariaDB restent pleinement supportés. Si tu veux changer de base, change le début de la chaîne de connexion, migre les données avec un outil dédié, puis lis [Passer de MySQL à PostgreSQL](/docs/guides/databases#passer-de-mysql-à-postgresql). En résumé :

- l'ORM traduit son propre SQL (modèles, builder, relations, migrations), pas ton SQL brut ;
- une colonne `string` unique reçoit un index `UNIQUE (LOWER(col))` ;
- un `enum` devient `VARCHAR` + `CHECK (col IN (...))` et respecte la casse, alors que l'`ENUM` de MySQL accepte toute casse ;
- une clé primaire texte est sensible à la casse ;
- les accents comptent sur PostgreSQL.

## 12. Revenir à la 1.3.0

Si une régression apparaît en production après la montée, tu peux revenir à la 1.3.0 sur MySQL ou MariaDB. Prépare ce retour avant de monter : le faire pendant l'incident est bien plus risqué.

### Avant de monter en 2.0

- Sauvegarde la base (`mysqldump --single-transaction` ou l'outil de ton hébergeur) juste avant la montée, et garde le dossier `orvexorm` 1.3.0 et ton `server.cfg` 1.x à côté.
- Garde aussi ton connecteur 1.x (oxmysql ou mysql-async) dans `resources/`, même arrêté.
- Note les migrations que tu ajoutes après la montée : ce sont elles qui compliquent le retour.

### Ce qui casse en revenant

Le code de tes ressources écrit pour la 2.0 ne tourne pas tel quel sur la 1.3.0 :

- **API absentes de la 1.3.0** : `OrvexORM.ready()`, `OrvexORM.interactive()` et `tx:model`, `Builder:lockForUpdate()`, `OrvexORM.binary()`, `OrvexORM.dialect()`, `OrvexORM.serverInfo()`, `OrvexORM.getAdapter()`, `OrvexDriver.errorCode()`, le type de champ `exact_string`, `t:binary()`, `schema:raw({ mysql = …, postgres = … })` et `transaction = false` sur une migration. Le code qui s'en sert échoue en 1.3.0.
- **Erreurs** : la 2.0 lève une erreur avec un `code` stable là où la 1.x renvoyait souvent `nil`. Un `pcall` qui lit `err.code` ne trouve plus de code.
- **Valeurs lues** : les BLOB, `DECIMAL` et grands `BIGINT` reviennent sous la forme du connecteur 1.x (tableau d'octets, nombres), plus en chaîne. Les dates d'un modèle reviennent en millisecondes, plus en chaîne `"AAAA-MM-JJ HH:MM:SS"`.
- **`update` et `delete`** comptent de nouveau les lignes modifiées (selon le connecteur) et non les lignes trouvées.
- **Configuration** : la 1.3.0 ne lit pas `orvex_connection_string` ni les autres convars `orvex_*`. Elle passe par le connecteur 1.x et sa `mysql_connection_string`.
- **TLS** : avec une base distante, la 1.3.0 n'impose plus TLS. C'est le connecteur 1.x qui décide, et une `mysql_connection_string` sans option SSL se connecte en clair ou sans vérifier le certificat. Active TLS dans la chaîne du connecteur, avec la vérification du certificat, avant de redescendre.
- **Sécurité** : la 1.3.0 ne reçoit plus de correctifs de sécurité. Ceux de la 2.0 ne lui seront pas reportés, en particulier :
  - le masquage des mots de passe du journal, à coût quadratique : une valeur envoyée par un client et reprise dans une erreur journalisée peut bloquer le thread Lua plusieurs secondes ;
  - la détection des tables du cache, faite sur toute la clé (paramètres compris) avec un motif quadratique : une valeur choisie coûte des secondes de CPU à chaque recherche quand le cache est actif ;
  - le cache global partagé entre adaptateurs : deux modèles du même nom sur deux bases peuvent recevoir les lignes l'un de l'autre.

  Le détail est dans la [section Sécurité de la 2.0.0](https://github.com/FXStack-Labs/orvexOrm/blob/v2.0.0/CHANGELOG.md#s%C3%A9curit%C3%A9) du CHANGELOG. Garde ce retour aussi court que possible.

### Les données et `orvex_migrations`

Les données écrites par la 2.0 se relisent en 1.3.0 : ce sont les mêmes tables et les mêmes colonnes. La table `orvex_migrations` a une seule colonne de plus en 2.0, `finished`, qui a une valeur par défaut : la 1.3.0 l'ignore et reprend l'historique sans conversion.

Trois cas à vérifier avant de redescendre :

- Une ligne avec un `batch` négatif ou nul vient d'un retour arrière 2.0 interrompu. La 1.3.0 la compterait comme appliquée sans pouvoir l'annuler. Cherche-les avec `SELECT name, resource, batch FROM orvex_migrations WHERE batch <= 0;` et règle-les sous la 2.0 (relance `OrvexORM.rollback()` ou `OrvexORM.migrate()`) avant de changer de version.
- Une ligne dont `finished` vaut `0` vient d'une migration qui n'est pas allée au bout. La 1.3.0 la compterait comme appliquée. Cherche-les avec `SELECT name, resource FROM orvex_migrations WHERE finished = 0;` et règle-les d'abord (voir [Migrations lancées en même temps](/docs/guides/migrations#migrations-lancées-en-même-temps)).
- Une migration écrite avec une API 2.0 (`t:binary`, `schema:raw` par dialecte, `transaction = false`) reste marquée appliquée : la 1.3.0 ne la rejoue pas, mais son `down` échouerait. Annule-la sous la 2.0 (`OrvexORM.rollback()`) si tu dois pouvoir la défaire en 1.3.0, ou retire-la de la liste de migrations de ta ressource et garde ses tables.

### Étapes

1. Vérifie `orvex_migrations` comme ci-dessus, encore en 2.0.
2. Arrête le serveur.
3. Remplace le dossier `resources/orvexorm` par celui de la release 1.3.0 (tag `v1.3.0`).
4. Dans `server.cfg`, remets ton connecteur avant `orvexorm`, avec sa chaîne écrite par `set` (jamais `setr` ni `sets`) :

```cfg title="server.cfg"
set mysql_connection_string "mysql://user:motdepasse@127.0.0.1/fivem"
ensure oxmysql
ensure orvexorm
```

5. Ramène le code de tes ressources à sa version 1.x (voir « Ce qui casse en revenant »).
6. Redémarre, puis teste les écrans qui écrivent en base. Lis la [documentation 1.3.0](/docs/1.3.0/introduction) pendant ce temps.

### PostgreSQL

La 1.3.0 ne parle qu'à MySQL et MariaDB. Une base passée sur PostgreSQL n'a pas de retour direct : reste en 2.0, ou recopie les données vers MySQL avant de redescendre (export, import, puis les étapes ci-dessus).

## Liste de contrôle

1. FXServer 12913 ou plus, Node 22.
2. `ensure orvexorm` avant les ressources qui l'importent ; `ensure oxmysql` retiré s'il ne sert plus.
3. `set orvex_connection_string "..."` (ou `mysql_connection_string` gardée).
4. Base distante : TLS actif et `sslmode` adapté.
5. `OrvexORM.ready()` avant `OrvexORM.migrate()`.
6. Recherche dans ton code : `@` dans du SQL brut, requêtes séparées par `;`, tests `== 0` sur `update`, lecture de BLOB, `pcall` qui comparent un texte d'erreur.
7. Champs secrets déclarés `exact_string`.
8. Test complet sur une copie de la base.
9. Sauvegarde de la base prise juste avant la montée, et retour à la 1.3.0 préparé (section 12).
