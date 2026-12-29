---
sidebar_position: 2
title: "MySQL, MariaDB et PostgreSQL — ORM Lua FiveM"
sidebar_label: "Bases de données"
description: "Les trois bases d'OrvexORM 2.0 (MySQL, MariaDB, PostgreSQL) : versions, types renvoyés en Lua, ce qui est identique, les écarts à connaître et le passage de MySQL à PostgreSQL."
---

# Bases de données

OrvexORM 2.0 fonctionne sur trois bases, avec le même code Lua. Les modèles, le query builder, les relations, les transactions, les migrations et le Studio écrivent le SQL de la base choisie par la [chaîne de connexion](/docs/guides/connection).

## Versions supportées

| Base | Versions | Dialecte | Testée en CI sur |
|---|---|---|---|
| MySQL | 8.0 ou plus | `mysql` | 8.0 et 8.4 |
| MariaDB | 10.4 ou plus (XAMPP compris) | `mysql` | 10.4 et 11.4 |
| PostgreSQL | 14 ou plus | `postgres` | 14 et 17 |

MySQL et MariaDB partagent le même dialecte. Le moteur réel (`flavor`), lu à la connexion, ne sert qu'au DDL : par exemple, MariaDB avant 10.5.2 ne connaît pas `RENAME COLUMN`, et la migration passe alors par `CHANGE COLUMN`.

`OrvexORM.dialect()` renvoie `"mysql"` ou `"postgres"` sans toucher la base ; après `OrvexORM.ready()`, `OrvexORM.serverInfo()` donne aussi `flavor` et `serverVersion`.

## Ce qui est identique partout

- **Paramètres liés** : toutes les valeurs partent séparément du SQL, jamais interpolées. Le SQL s'écrit avec des `?` ; sur PostgreSQL, le pilote les numérote lui-même en `$1…$n`.
- **Lignes trouvées** : `update` et `delete` renvoient le nombre de lignes qui correspondent à la condition, même si leur valeur ne change pas. Le nombre de lignes réellement modifiées est dans `changedRows` (MySQL et MariaDB seulement, `nil` sur PostgreSQL).
- **Recherche sans casse** : `LIKE` et l'égalité sur un champ `string` ignorent la casse, comme les collations par défaut de MySQL. Un champ `exact_string` garde la casse partout. Voir [Les Models](/docs/guides/models#string-ou-exact_string).
- **Tri des `NULL`** : en premier en `ASC`, en dernier en `DESC`, comme MySQL.
- **Erreurs** : mêmes [codes d'erreur](/docs/guides/errors) sur les trois bases (`UNIQUE_VIOLATION`, `DEADLOCK`...).
- **Transactions** : `OrvexORM.transaction` est atomique, et une [transaction interactive](/docs/guides/transactions#transactions-interactives) est annulée à la première erreur, sur les trois bases.

## Types renvoyés en Lua

Ce que le pilote renvoie, avant le décodage des modèles :

| MySQL / MariaDB | PostgreSQL | Valeur Lua |
|---|---|---|
| `TINYINT`, `SMALLINT`, `MEDIUMINT`, `INT`, `YEAR` | `int2`, `int4` | nombre |
| `BIGINT` | `int8` | nombre jusqu'à 2^53, chaîne au-delà |
| `TINYINT(1)`, `BIT(1)` | `bool` | booléen |
| `FLOAT`, `DOUBLE` | `float4`, `float8` | nombre |
| `DECIMAL` | `numeric` | chaîne (aucune précision perdue) |
| `DATETIME`, `TIMESTAMP`, `DATE` | `timestamp`, `timestamptz`, `date` | nombre de millisecondes |
| `TIME` | `time` | chaîne |
| `JSON` | `json`, `jsonb` | chaîne (un champ `json` du modèle la décode) |
| texte, `ENUM`, `SET` | `text`, `varchar`, `uuid` | chaîne |
| `BLOB`, `BINARY` | `bytea` | chaîne Lua binaire |
| `NULL` | `NULL` | clé absente (`nil`) |

- **Dates** : une date sans fuseau est lue dans le fuseau de l'option `timezone` (`local` par défaut, comme en 1.x). Un modèle convertit ces millisecondes en chaîne `"AAAA-MM-JJ HH:MM:SS"` ; `OrvexORM.raw` les laisse en nombre. Entre le 31 octobre 1966 et le 3 mars 1973, un modèle les lit comme des secondes et rend une autre date : c'est une limite connue, décrite dans la référence d'`ORM.model`. Sur PostgreSQL, `infinity` et les dates au-delà de l'an 275760 reviennent en chaîne.
- **Grands entiers** : un entier Lua hors de ±2^53 (identifiant Discord, Steam64) part en chaîne, pour ne pas être arrondi. Garde ces identifiants en chaîne dans ton code. Comparée à une colonne `BIGINT` (`WHERE id = ?`, en lecture, mise à jour ou suppression), cette chaîne désigne bien la seule ligne voulue : un test de conformance le vérifie sur MySQL 8.0 et 8.4 et MariaDB 10.4 et 11.4, avec et sans index.
- **Binaire** : les octets bruts ne traversent pas le pont FiveM intacts. Pour écrire du binaire, enveloppe la valeur : `OrvexORM.binary(octets)`. À la lecture, tu reçois une chaîne Lua binaire.

## Les écarts à connaître

### Casse et accents

- MySQL et MariaDB ignorent aussi les **accents** (`é` = `e`) avec leurs collations par défaut ; PostgreSQL, non. L'ORM n'efface pas cet écart.
- Sur PostgreSQL, une **clé primaire** texte reste sensible à la casse : `find({ identifier = "License:A" })` ne trouve pas `license:a`.
- Un `enum` créé par une migration devient `VARCHAR` + `CHECK (col IN (...))` sur PostgreSQL et respecte la casse, alors que l'`ENUM` de MySQL accepte toute casse.

### Upsert

Sur MySQL et MariaDB, `ON DUPLICATE KEY UPDATE` réagit à **toute** clé unique ; sur PostgreSQL, seule la cible `conflict` compte (la clé primaire par défaut). Ne passe jamais à un `upsert` une clé venue d'un client. Détails dans [CRUD](/docs/guides/crud#modelupsertdata).

### SQL brut

L'ORM traduit son propre SQL, pas le tien. Dans `OrvexORM.raw`, `whereRaw`, `tx:addRaw` ou `tx:query` :

- les fonctions propres à une base ne sont pas traduites (`JSON_EXTRACT`, `IFNULL`, `NOW()` contre `->>`, `COALESCE`, `now()`...) ;
- sur PostgreSQL, un identifiant sans guillemets est mis en minuscules : `"Players"` et `Players` désignent deux tables différentes ;
- sur PostgreSQL, un `INSERT` ne renvoie son id qu'avec `RETURNING` : `OrvexORM.rawExec("INSERT ... RETURNING id", params)` ;
- sur PostgreSQL, `??` écrit un `?` littéral, pour les opérateurs `jsonb` `?`, `?|` et `?&` : `whereRaw("data ?? ?", { "clé" })` ;
- `UPDATE ... LIMIT` et `DELETE ... LIMIT` n'existent pas sur PostgreSQL.

### Ce qui est refusé

- **Plusieurs requêtes en une** (`SELECT 1; SELECT 2`) : refusé sur les trois bases.
- **Paramètres nommés** (`{ ["@id"] = 1 }`) : refusés ; utilise des `?` et un tableau.
- **`BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`, `LOCK TABLES`** dans une requête simple : `STATEMENT_UNSUPPORTED`. Les connexions sont partagées entre ressources : passe par `OrvexORM.transaction` ou `OrvexORM.interactive`.
- **`LOAD DATA LOCAL INFILE`** et **`COPY`** : refusés.
- Après une requête qui modifie la connexion (`SET`, `USE`, table temporaire, `GET_LOCK`, `LISTEN`, `pg_advisory_lock`...), la connexion est fermée au lieu de revenir au pool : son état ne fuit pas vers une autre ressource. Un commentaire ou un nom entre guillemets (`GET_LOCK/**/(`, `"pg_advisory_lock"(1)`) ne cache pas l'appel.

### Paramètres typés

Sur MySQL et MariaDB, les valeurs sont envoyées avec leur type : un entier Lua part en entier, un décimal en flottant, un booléen en booléen. Sur PostgreSQL, elles partent en texte, sans type, et le serveur déduit le type de la place du `?` (la colonne comparée ou écrite) ; seuls les binaires partent en `bytea`. En SQL brut, quand rien ne donne le type (`SELECT ?`, une expression), un nombre revient donc en chaîne : écris le type toi-même, `CAST(? AS integer)`. `LIMIT ?` avec `10.5` est refusé par la base, et `NaN` ou l'infini par l'ORM. Sur PostgreSQL, un `0` ou un `1` comparé à un champ `boolean` devient un booléen.

### DDL

Sur PostgreSQL, le DDL est transactionnel : toutes les requêtes d'une migration réussissent ou aucune. Sur MySQL et MariaDB, chaque `CREATE` ou `ALTER` est validé tout de suite. Voir [Migrations](/docs/guides/migrations#selon-la-base-de-données).

Sur PostgreSQL, `t:foreignKey` indexe aussi la colonne de clé étrangère (`<table>_<colonne>_fk_idx`), comme InnoDB le fait de lui-même sur MySQL et MariaDB. Voir [Index et clés étrangères](/docs/guides/migrations#index-et-clés-étrangères).

### Les id que tu choisis toi-même

Sur MySQL et MariaDB, insérer une ligne avec un `id` explicite avance le compteur `AUTO_INCREMENT` au-delà. PostgreSQL ne le fait pas : sa séquence continue de compter d'où elle était, et un `create` sans `id` échoue plus tard avec `UNIQUE_VIOLATION` quand elle atteint une valeur déjà prise. Après avoir inséré des lignes avec leur `id` (un import, des données de départ), règle la séquence toi-même :

```lua
OrvexORM.raw([[SELECT setval(pg_get_serial_sequence('users', 'id'), (SELECT MAX(id) FROM users))]])
```

## Passer de MySQL à PostgreSQL

Ce que l'ORM couvre sans changement de ton code :

- les modèles, le query builder, les relations, `OrvexORM.transaction` et `OrvexORM.interactive` ;
- les migrations écrites avec le Schema Builder et `Model.sync()` (types, index, clés étrangères) ;
- la recherche sans casse sur les champs `string`, avec un index `UNIQUE (LOWER(col))` créé pour les colonnes `string` uniques.

Ce que tu dois adapter :

1. **Le SQL brut** : fonctions, `RETURNING` pour les ids, identifiants entre guillemets, `LIMIT` dans `UPDATE`/`DELETE` (voir ci-dessus). Une migration en SQL brut peut donner les deux versions : `schema:raw({ mysql = "...", postgres = "..." })`.
2. **Les jetons et secrets** : déclare-les `exact_string`, sinon ils se comparent sans casse.
3. **Les clés primaires texte et les `enum`** : sensibles à la casse sur PostgreSQL.
4. **Les données** : l'ORM ne copie pas une base vers l'autre. Utilise un outil dédié (pgloader, par exemple), puis vérifie les types (`TINYINT(1)` devient `boolean`, `DATETIME` devient `timestamp`).
5. **Les autres ressources** : un framework qui garde son propre connecteur MySQL reste sur MySQL ; seules les ressources qui passent par OrvexORM changent de base.
