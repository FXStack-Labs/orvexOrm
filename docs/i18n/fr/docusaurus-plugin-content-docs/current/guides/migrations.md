---
sidebar_position: 10
title: "Migrations et création de tables — ORM Lua FiveM"
sidebar_label: "Migrations & création de tables"
description: "Crée tes tables MySQL, MariaDB ou PostgreSQL avec sync() ou des migrations OrvexORM versionnées : Schema Builder, index, clés étrangères et rollback sur un serveur FiveM."
---

# Migrations & création de tables

OrvexORM peut **créer tes tables automatiquement** à partir de tes modèles. Pour faire évoluer ta base au fil du temps, tu écris des **migrations**.

## Création rapide avec `sync()`

Le plus simple : tu définis ton modèle, puis tu appelles `.sync()`, qui crée la table si elle n'existe pas encore.

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

-- Crée la table "users" si elle n'existe pas (dans un thread : sync() attend la base)
CreateThread(function()
    User.sync()
end)
```

:::tip[Quand utiliser sync() ?]
`sync()` convient bien au **développement** et aux **premiers tests**. Il crée la table si elle manque, mais ne touche pas à une table qui existe déjà. Pour changer une structure, passe par les **migrations**.
:::

### Correspondance des types

Quand tu utilises `sync()`, OrvexORM convertit tes types de schéma en types de la base :

| Type OrvexORM | MySQL / MariaDB | PostgreSQL |
|---|---|---|
| `"string"` | `VARCHAR(255)` | `VARCHAR(255)` |
| `"exact_string"` | `VARCHAR(255)` en `utf8mb4_bin` | `VARCHAR(255)` |
| `"number"` | `INT` | `INTEGER` |
| `"float"` | `DOUBLE` | `DOUBLE PRECISION` |
| `"boolean"` | `TINYINT(1)` | `BOOLEAN` |
| `"json"` | `JSON` | `JSONB` |
| `"date"` | `DATE` | `DATE` |
| `"datetime"` | `DATETIME` | `TIMESTAMP` |
| `"timestamp"` | `TIMESTAMP` | `TIMESTAMPTZ` |
| `"auto"` | `TEXT` | `TEXT` |

La **clé primaire** est toujours créée en `NOT NULL`, et aussi en `AUTO_INCREMENT` si c'est un champ `"number"`.

Un champ `"number"` crée une colonne entière : une valeur comme `19.99` y est arrondie par MySQL. Pour stocker des décimales, déclare le champ en `"float"`.

Si la clé primaire n'est **pas déclarée** dans `fields` (par exemple l'`id` par défaut, que tu n'as pas listé), `sync()` l'ajoute en première colonne : `` `id` INT UNSIGNED NOT NULL AUTO_INCREMENT ``, la même colonne que `t:id()`. Une clé primaire déclarée est gardée telle quelle.

```lua
local Log = OrvexORM.model("logs", { message = "string" })  -- primaryKey = "id", non déclarée
-- sync() crée : `id` INT UNSIGNED NOT NULL AUTO_INCREMENT, `message` VARCHAR(255), PRIMARY KEY (`id`)
```

Avec `timestamps = true`, `sync()` ajoute aussi `created_at` et `updated_at` ; avec `softDelete = true`, `deleted_at`.

## Migrations

Une migration versionne un changement de ta base. Chacune a un nom unique, une fonction `up` qui applique le changement et une fonction `down` qui l'annule.

### Définir des migrations

```lua
OrvexORM.migrations({
    {
        name = "maressource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
                t:json("position")
                t:timestamp("created_at")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
    {
        name = "maressource_002_create_vehicles",
        up = function(schema)
            schema:create("vehicles", function(t)
                t:id()
                t:string("owner", 60)
                t:string("plate", 10)
                t:string("model")
                t:integer("fuel")
                t:json("mods")
            end)
        end,
        down = function(schema)
            schema:drop("vehicles")
        end,
    },
})
```

### Appliquer les migrations

```lua
CreateThread(function()
    local count = OrvexORM.migrate()
    print(count .. " migration(s) appliquée(s)")
end)
```

OrvexORM note les migrations appliquées dans une table `orvex_migrations` : une migration déjà exécutée n'est jamais rejouée.

### Plusieurs ressources sur la même base

`orvex_migrations` est partagée par toutes les ressources qui utilisent la base. Chaque ligne enregistre, dans la colonne `resource`, la **ressource** qui l'a appliquée. Si la table a été créée par une version précédente, cette colonne y est ajoutée automatiquement ; les anciennes lignes restent sans ressource et appartiennent à la ressource qui les liste. La colonne `finished`, ajoutée de la même façon, dit si le `up` est allé au bout ; les anciennes lignes comptent comme terminées.

:::caution[Préfixe tes noms de migration]
Le nom d'une migration est **unique sur toute la base**. Si deux ressources ont chacune une migration `001_create_users`, la seconde à appeler `migrate()` reçoit une erreur avant toute exécution :

```
[OrvexORM] Migration '001_create_users' is already recorded by resource 'garage': migration names are shared by every resource on the database, prefix them with your resource name
```

Préfixe donc chaque nom par celui de ta ressource : `"garage_001_create_vehicles"`, `"bank_001_create_accounts"`.
:::

Deux ressources qui appellent `migrate()` au même instant peuvent recevoir le même numéro de lot. C'est sans conséquence : `rollback()` ne touche que les lignes de la ressource qui l'appelle.

### Migrations lancées en même temps

Deux `migrate()` concurrents (deux serveurs sur la même base, ou deux threads) n'exécutent jamais deux fois le même `up`. Avant de lancer `up`, OrvexORM écrit la ligne de suivi de la migration dans `orvex_migrations`, et la contrainte d'unicité sur le nom sert de réservation : un seul appel réussit cet `INSERT`. Celui qui perd s'arrête là et lève une erreur, puisqu'il ne peut pas savoir si le `up` du gagnant a abouti ; le gagnant applique la suite :

```
[OrvexORM] migration '<nom>' is recorded but its run could not be confirmed (another migrate() may be running it, or the reservation timed out): check it and delete its tracking row to retry
```

Un `migrate()` qui démarre **pendant** qu'un autre exécute encore un `up` s'arrête aussi, avant de lancer quoi que ce soit : la colonne `finished` de la ligne reste fausse tant que le `up` n'est pas terminé.

```
[OrvexORM] migration '<nom>' was started but never finished (another migrate() may be running it, or the server stopped during its up): check the schema, then delete its row from orvex_migrations to run it again, or, if it is complete, UPDATE orvex_migrations SET finished = 1 for it
```

Si un autre `migrate()` tournait bien, il n'y a rien à faire : il applique les migrations, et le démarrage suivant passe. Sinon (serveur arrêté, réservation expirée, voir plus bas), vérifie la base avant de toucher à la ligne. De la même façon, `rollback()` réclame chaque ligne avant son `down` en passant son numéro de lot en négatif : deux `rollback()` concurrents n'exécutent jamais deux fois le même `down`.

Limites à connaître :

- si le serveur s'arrête pendant un `up`, la ligne reste là, non terminée : tout `migrate()` ou `rollback()` qui a besoin de cette migration lève ensuite l'erreur ci-dessus. Regarde ce que le `up` a eu le temps de faire (sur MySQL et MariaDB, chaque instruction DDL s'applique seule ; sur PostgreSQL, c'est en général tout ou rien), puis supprime la ligne pour le relancer, ou passe `finished` à `1` (`TRUE` sur PostgreSQL) ;
- si l'arrêt survient pendant un `down`, la ligne garde un numéro de lot négatif : la migration reste considérée comme appliquée, mais `rollback()` ne la vise plus tant que tu ne lui rends pas son numéro à la main ;
- une requête qui dépasse `orvex_query_timeout` (voir [Connexion et TLS](/docs/guides/connection#délais-et-annulation)) fait échouer la migration, alors que la base peut encore l'exécuter. Il en va de même pour un `COMMIT_UNKNOWN` ou un `DRIVER_UNRESPONSIVE`. La ligne de suivi est alors **conservée** et `migrate()` lève `[OrvexORM] migration '<nom>' timed out and may still be running on the database server (N migration(s) applied before it): its tracking row is kept, check the schema, then delete its row from orvex_migrations to run it again, or, if it is complete, UPDATE orvex_migrations SET finished = 1 for it: <cause>`. Si c'est l'`INSERT` de réservation qui expire, la migration n'est pas lancée et l'erreur commence par `[OrvexORM] the reservation of migration '<nom>' timed out and may still be written` : si la ligne apparaît ensuite, supprime-la avant de relancer. Augmente ce convar avant une migration longue.

### Quand une migration échoue

`migrate()` s'arrête à la **première** migration en échec et **lève une erreur** :

```
[OrvexORM] Migration of migration 'maressource_003_create_roles' failed (2 migration(s) applied before it): <erreur de la base>
```

- la migration en échec n'est **pas** enregistrée dans `orvex_migrations` (sa réservation est supprimée) : elle sera retentée au prochain `migrate()`. Si cette suppression échoue elle aussi, l'erreur se termine par `the tracking row of migration '<nom>' could not be removed, delete it before retrying` : supprime la ligne à la main avant de relancer ;
- les migrations suivantes ne sont **pas** lancées ;
- les migrations précédentes du même appel restent appliquées et enregistrées.

Une requête en erreur (le pilote lève une [erreur typée](/docs/guides/errors)) compte comme un échec, de même qu'une requête pour laquelle un pilote personnalisé retourne `nil`. Une erreur levée dans ta fonction `up` aussi.

Si la ligne de suivi ne peut pas être écrite, la migration n'est pas lancée du tout et `migrate()` lève `[OrvexORM] migration '<nom>' could not be recorded, so it was not run (N migration(s) applied before it): <cause>`.

Pour décider quoi faire au démarrage, capture l'erreur :

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.migrate)
    if not ok then
        print("^1[Migrations] " .. tostring(result) .. "^0")
        return  -- ne démarre pas la suite du script
    end
    print(result .. " migration(s) appliquée(s)")
end)
```

:::caution[MySQL ne peut pas annuler le DDL]
`CREATE TABLE`, `ALTER TABLE` et `DROP TABLE` sont validés immédiatement par MySQL et MariaDB, même dans une transaction. Si une migration contient plusieurs requêtes et que la troisième échoue, les deux premières **restent appliquées**. Corrige la base à la main (ou écris un `up` idempotent, par exemple avec `dropIfExists`) avant de relancer. Une seule modification par migration limite les dégâts.

Sur PostgreSQL, le DDL est transactionnel : toutes les requêtes d'un `up` (ou d'un `down`) partent dans une seule transaction, et une erreur n'en applique **aucune**.
:::

Sur PostgreSQL, cette transaction unique a trois conséquences :

- **délai** : toute l'étape partage un seul délai, deux fois `orvex_query_timeout`, au lieu d'un délai par requête. Une étape qui enchaîne plusieurs opérations lourdes (des index sur de grosses tables) peut dépasser ce délai alors que chaque requête seule passerait ;
- **verrous** : chaque `ALTER TABLE` et chaque `CREATE INDEX` (index `LOWER()` compris) verrouille sa table jusqu'au `COMMIT` final. Pendant toute l'étape, les écritures sur cette table attendent, et les lectures aussi après un `ALTER TABLE` : les threads du serveur qui l'interrogent pendant le démarrage de la ressource s'accumulent derrière le verrou. Garde l'index d'une grosse table dans une migration à part ;
- **requêtes refusées dans une transaction** : `CREATE INDEX CONCURRENTLY`, `DROP INDEX CONCURRENTLY` ou `VACUUM` passés par `schema:raw()` échouent. Déclare alors la migration avec `transaction = false` : ses requêtes partent une par une, comme sur MySQL, et une erreur laisse appliquées celles qui l'ont précédée. Mets-y une seule requête.

```lua
{
    name = "maressource_004_index_concurrent",
    transaction = false,
    up = function(schema)
        schema:raw({ postgres = 'CREATE INDEX CONCURRENTLY IF NOT EXISTS "players_name_idx" ON "players" (LOWER("name"))' })
    end,
    down = function(schema)
        schema:raw({ postgres = 'DROP INDEX CONCURRENTLY IF EXISTS "players_name_idx"' })
    end,
}
```

`transaction = false` ne change rien sur MySQL et MariaDB, où les requêtes partent déjà une par une.

### Annuler les migrations

```lua
CreateThread(function()
    local count = OrvexORM.rollback()
    print(count .. " migration(s) annulée(s)")
end)
```

`rollback()` annule le **dernier lot de la ressource qui l'appelle** (son dernier `migrate()`), de la plus récente à la plus ancienne. Seules les migrations que cette ressource enregistre avec `OrvexORM.migrations` sont annulées : les migrations d'une autre ressource ne sont jamais touchées. Si un `down` échoue, sa migration **reste enregistrée** avec son numéro de lot d'origine, les suivantes ne sont pas annulées, et une erreur est levée, comme pour `migrate()`. Quand le `down` a dépassé son délai ou que son issue est inconnue (`QUERY_TIMEOUT`, `COMMIT_UNKNOWN`, `DRIVER_UNRESPONSIVE`), le numéro est rétabli quand même, mais la base peut encore exécuter le `down` : l'erreur dit `[OrvexORM] Rollback of migration '<nom>' failed (N migration(s) rolled back before it): its down may still be running on the database server, check the schema before retrying: <cause>`. Si ce numéro ne peut pas être rétabli, l'erreur se termine par `the batch of migration '<nom>' could not be restored, set it back to N`. Une ligne qui ne peut pas être réclamée lève `[OrvexORM] migration '<nom>' could not be claimed for rollback: <cause>`.

## Le Schema Builder

Dans une migration, le **Schema Builder** te permet de décrire tes tables de façon lisible.

### Créer une table

```lua
schema:create("players", function(t)
    t:id()                        -- INT UNSIGNED NOT NULL AUTO_INCREMENT (PK)
    t:string("name", 100)         -- VARCHAR(100)
    t:integer("money")            -- INT
    t:bigInteger("experience")    -- BIGINT
    t:float("rating")             -- FLOAT
    t:double("coordinates")       -- DOUBLE
    t:boolean("vip")              -- TINYINT(1)
    t:text("bio")                 -- TEXT
    t:json("inventory")           -- JSON
    t:date("birth_date")          -- DATE
    t:datetime("last_login")      -- DATETIME
    t:timestamp("created_at")     -- TIMESTAMP
end)
```

### Types de colonnes disponibles

| Méthode | Type MySQL | Description |
|---|---|---|
| `t:id(name?)` | `INT UNSIGNED AUTO_INCREMENT` | Clé primaire auto-incrément (défaut : `"id"`) |
| `t:primaryString(name, length?)` | `VARCHAR(n) NOT NULL` | Clé primaire texte (défaut : 60 caractères) |
| `t:string(name, length?)` | `VARCHAR(n)` | Texte (défaut : 255 caractères) |
| `t:integer(name)` | `INT` | Nombre entier |
| `t:bigInteger(name)` | `BIGINT` | Grand nombre entier |
| `t:float(name)` | `FLOAT` | Nombre décimal (simple précision) |
| `t:double(name)` | `DOUBLE` | Nombre décimal (double précision) |
| `t:boolean(name)` | `TINYINT(1)` | Vrai/faux |
| `t:text(name)` | `TEXT` | Texte long |
| `t:json(name)` | `JSON` | Données JSON |
| `t:date(name)` | `DATE` | Date seule |
| `t:datetime(name)` | `DATETIME` | Date et heure |
| `t:timestamp(name)` | `TIMESTAMP` | Horodatage (auto `CURRENT_TIMESTAMP`) |
| `t:binary(name)` | `BLOB` | Données binaires, à écrire avec `ORM.binary()` |

Les types indiqués sont ceux de MySQL ; la section [Selon la base de données](#selon-la-base-de-données) donne ceux de PostgreSQL.

Sur MySQL et MariaDB, le `BLOB` de `t:binary` contient au plus 65 535 octets (64 Kio) : une valeur plus grande ne s'écrit pas (`DATA_TOO_LONG`). Pour des données binaires plus grandes, crée la colonne en [SQL brut](#sql-brut), par exemple `schema:raw({ mysql = "ALTER TABLE files ADD content LONGBLOB", postgres = 'ALTER TABLE "files" ADD "content" BYTEA' })`. Sur PostgreSQL, `t:binary` crée un `BYTEA`, sans cette limite de 64 Kio.

`t:string(name, length?, { caseSensitive = true })` crée une colonne comparée avec sa casse (`utf8mb4_bin` sur MySQL et MariaDB), comme un champ `exact_string` : pour les jetons, licences et hachages.

### Supprimer une table

```lua
schema:drop("old_table")

-- Ou en mode "safe" (ne fait rien si la table n'existe pas)
schema:dropIfExists("maybe_table")
```

### Modifier une table existante

```lua
schema:table("users", function(t)
    -- Ajouter des colonnes
    t:string("email", 255)
    t:boolean("verified")

    -- Supprimer une colonne
    t:dropColumn("old_column")

    -- Renommer une colonne
    t:renameColumn("name", "full_name")

    -- Index et clés étrangères (ADD INDEX / ADD CONSTRAINT)
    t:index("email")                         -- idx_email
    t:unique({ "email", "verified" })        -- uq_email_verified
    t:foreignKey("job_id", "jobs", "id", { onDelete = "SET NULL" })  -- fk_users_job_id
end)
```

Dans un même appel à `table()`, les instructions `ALTER TABLE` sont générées dans cet ordre : ajouts de colonnes, suppressions, renommages, **puis** index, **puis** clés étrangères. Un index ou une clé étrangère peut donc viser une colonne ajoutée ou renommée dans le même appel. `t:id()` dans `table()` ajoute la colonne avec `AUTO_INCREMENT PRIMARY KEY`.

### Index et clés étrangères

| Méthode | Effet | Nom par défaut |
|---|---|---|
| `t:index(columns, name?, opts?)` | Index simple (`columns` : un nom ou un tableau) | `idx_<colonnes>` |
| `t:unique(columns, name?, opts?)` | Index unique | `uq_<colonnes>` |
| `t:foreignKey(column, refTable, refColumn, opts?)` | Clé étrangère ; `opts.onDelete` / `opts.onUpdate` parmi `CASCADE` (défaut), `RESTRICT`, `SET NULL`, `NO ACTION`, `SET DEFAULT` | `fk_<table>_<colonne>` |
| `t:enum(name, values)` | Colonne `ENUM(...)` | — |
| `t:timestamps()` | `created_at` et `updated_at` (`DATETIME NULL`, sans valeur par défaut). L'ORM les remplit en UTC ; une ligne insérée en SQL brut (`rawExec`, Studio, script externe) doit les fournir elle-même | — |
| `t:softDeletes()` | `deleted_at` (`DATETIME NULL`) | — |

Toutes ces méthodes fonctionnent dans `schema:create()` comme dans `schema:table()`.

Sur MySQL, `t:unique("email")` crée un index nommé `uq_email`, alors que `Model.sync()` déclare l'unicité d'un champ dans la colonne (`UNIQUE`), et MySQL nomme alors l'index d'après la colonne (`email`). Pense-y si tu supprimes l'index à la main.

Sur PostgreSQL, `t:foreignKey` crée aussi un index simple sur la colonne de clé étrangère, nommé `<table>_<colonne>_fk_idx` (`CREATE INDEX IF NOT EXISTS`). MySQL et MariaDB (InnoDB) le font d'eux-mêmes ; PostgreSQL non, et sans cet index chaque `ON DELETE CASCADE` et chaque lecture `hasMany` ou `belongsTo` parcourt toute la table enfant. L'index n'est pas créé quand la colonne commence déjà un index déclaré dans le même appel à `schema:create()` ou `schema:table()` : la clé primaire, une colonne `unique` ou un `t:index`/`t:unique` qui commence par elle. `schema:table()` ne voit pas les index déjà présents en base : il peut donc ajouter un index qui fait doublon avec celui d'une migration précédente.

### Ordre d'exécution

Chaque appel au schema builder (`create`, `table`, `drop`, `dropIfExists`, `raw`) ajoute ses requêtes **dans l'ordre où tu l'appelles**, et plusieurs appels à `table()` dans la même migration s'additionnent :

```lua
up = function(schema)
    schema:create("jobs", function(t) t:id() t:string("label") end)
    schema:table("users", function(t) t:integer("job_id") end)
    schema:table("users", function(t)
        t:foreignKey("job_id", "jobs", "id")  -- jobs existe déjà : créée juste avant
    end)
    schema:raw("INSERT INTO jobs (label) VALUES ('unemployed')")
end
```

`t:renameColumn` génère `RENAME COLUMN`. MariaDB avant 10.5.2 ne le connaît pas : la migration lit alors la définition complète de la colonne (type, collation, valeur par défaut, commentaire, `ON UPDATE`) et passe par `CHANGE COLUMN`. Une colonne JSON, qui est sur MariaDB un `LONGTEXT` avec un contrôle `json_valid()`, garde ce contrôle sous son nouveau nom. Le lanceur de migrations demande lui-même la version du serveur, une fois la première connexion à la base ouverte : `ORM.ready()` n'est pas nécessaire pour ça, même au démarrage de la ressource. Une colonne générée ne peut pas être renommée ainsi : renomme-la à la main.

`schema:toSQL()` retourne une copie de la liste des requêtes, utile pour vérifier une migration sans l'exécuter.

### SQL brut

Pour une opération que le builder ne couvre pas, ajoute du SQL brut :

```lua
schema:raw("ALTER TABLE users ADD INDEX idx_job (job)")
```

Le SQL brut n'est pas traduit. Si ta ressource tourne sur plusieurs bases, donne une version par dialecte ; la clé de la variante (`mariadb`) passe avant celle du dialecte, et une table sans SQL pour la base utilisée est refusée :

```lua
schema:raw({
    mysql = "UPDATE `users` SET `vip` = 0 WHERE `vip` IS NULL",
    postgres = 'UPDATE "users" SET "vip" = FALSE WHERE "vip" IS NULL',
})
```

## Selon la base de données

Les migrations et `sync()` écrivent le DDL de la base de la chaîne de connexion. Sur PostgreSQL :

| Schema Builder | PostgreSQL |
|---|---|
| `t:id()` | `INTEGER GENERATED BY DEFAULT AS IDENTITY` (clé primaire) |
| `t:integer(name, { unsigned = true })` | `INTEGER` avec `CHECK (col >= 0)` |
| `t:boolean(name)` | `BOOLEAN` (défaut `FALSE`) |
| `t:json(name)` | `JSONB` |
| `t:datetime(name)` | `TIMESTAMP` |
| `t:timestamp(name)` | `TIMESTAMPTZ` |
| `t:enum(name, values)` | `VARCHAR` avec `CHECK (col IN (...))`, qui respecte la casse |
| `t:binary(name)` | `BYTEA` |

- **Index et casse** : un champ `string` se compare sans casse sur PostgreSQL (`LOWER(col) = LOWER(?)`). Un index ou une unicité sur une colonne `string` (hors clé primaire) est donc créé sur `LOWER(col)` : `License:A` et `license:a` sont un doublon, comme sur MySQL. Pour indexer une colonne existante, la migration lit son type dans la base ; pour une colonne créée ou ajoutée plus tôt dans la même étape (`schema:create()` puis `schema:table()`, ou deux `schema:table()`), elle reprend le type déclaré. `{ caseSensitive = true }` sur `t:string()`, `t:index()` ou `t:unique()` garde l'index sur la colonne elle-même. Quand un même appel déclare sur les mêmes colonnes un index sur `LOWER(col)` et un index `caseSensitive`, le second reçoit `_cs_` dans son nom par défaut (`<table>_<colonnes>_cs_idx` ou `_cs_key`), pour que `IF NOT EXISTS` ne le saute pas.
- **Index des clés étrangères** : `t:foreignKey` ajoute un index simple `<table>_<colonne>_fk_idx` sur la colonne, sauf si un index du même appel commence déjà par elle (voir [Index et clés étrangères](#index-et-clés-étrangères)).
- **Noms d'index** : ils sont globaux à un schéma PostgreSQL, d'où les noms par défaut `<table>_<colonnes>_idx` et `<table>_<colonnes>_key`. Un nom trop long (plus de 63 octets) est raccourci avec un hachage ; un nom que tu donnes et qui dépasse est refusé. Deux tables peuvent donner le même nom (`a_b` avec la colonne `c`, `a` avec la colonne `b_c`) : les migrations et `Model.sync()` lisent à qui appartient le nom, et le second index reçoit un suffixe haché (`a_b_c_1f2e3d4c_key`). Un nom que tu donnes et qu'un autre index utilise déjà est refusé. Avant la 2.0.0, un tel index était sauté sans erreur : le prochain `Model.sync()` crée l'index unique manquant, et lève une erreur si la table contient déjà des doublons.
- **Table de suivi** : `orvex_migrations` est créée avec le DDL de chaque base ; son contrat ne change pas (nom unique, ressource, lot, `finished`). Sur PostgreSQL, `CREATE TABLE IF NOT EXISTS` peut échouer quand deux ressources créent la table au même instant : la requête est alors renvoyée une fois, et trouve la table. Il en va de même pour les tables et index de `Model.sync()`.
- **Relecture** : `ORM.introspect()` et `ORM.fromTable()` lisent en `exact_string` une colonne texte couverte par un index unique simple (sans `LOWER`), celui de `{ caseSensitive = true }` par exemple : l'index respecte la casse, le modèle aussi. Sur MySQL, c'est la collation `utf8mb4_bin` qui donne ce type.
- **Atomicité** : voir [Quand une migration échoue](#quand-une-migration-échoue).

## Exemples complets

### Serveur FiveM typique

```lua
OrvexORM.migrations({
    {
        name = "maressource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
                t:json("position")
                t:json("inventory")
                t:timestamp("created_at")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
    {
        name = "maressource_002_create_vehicles",
        up = function(schema)
            schema:create("vehicles", function(t)
                t:id()
                t:string("owner", 60)
                t:string("plate", 10)
                t:string("model")
                t:integer("fuel")
                t:json("mods")
            end)
        end,
        down = function(schema)
            schema:drop("vehicles")
        end,
    },
    {
        name = "maressource_003_create_roles",
        up = function(schema)
            schema:create("roles", function(t)
                t:id()
                t:string("name", 50)
            end)
            schema:create("user_roles", function(t)
                t:id()
                t:string("user_id", 60)
                t:integer("role_id")
            end)
        end,
        down = function(schema)
            schema:drop("user_roles")
            schema:drop("roles")
        end,
    },
})

-- Au démarrage du serveur
CreateThread(function()
    OrvexORM.migrate()
end)
```

### Ajouter une colonne plus tard

```lua
OrvexORM.migrations({
    -- ... migrations précédentes ...
    {
        name = "maressource_004_add_email_to_users",
        up = function(schema)
            schema:table("users", function(t)
                t:string("email", 255)
            end)
        end,
        down = function(schema)
            schema:table("users", function(t)
                t:dropColumn("email")
            end)
        end,
    },
})

CreateThread(function()
    OrvexORM.migrate() -- Seule la migration 004 est exécutée
end)
```

## Comment ça marche en interne

1. OrvexORM crée une table `orvex_migrations` pour suivre les migrations appliquées, avec le DDL de la base (MySQL, MariaDB ou PostgreSQL)
2. Quand tu appelles `OrvexORM.migrate()`, il compare tes migrations avec celles déjà appliquées
3. Les nouvelles migrations sont exécutées dans l'ordre ; chaque requête de leur `up` est envoyée dans l'ordre d'appel
4. La ligne de suivi d'une migration est écrite juste avant son `up`, pour la réserver ; si une requête du `up` échoue, la ligne est supprimée et `migrate()` lève une erreur. Si la ligne ne peut pas être écrite, la migration n'est pas lancée et `migrate()` lève une erreur. Une fois le `up` terminé, la ligne est marquée `finished`
5. Chaque lot de migrations reçoit un numéro de lot (« batch ») et le nom de la ressource (utiles pour le rollback)
6. `OrvexORM.rollback()` annule uniquement le dernier batch de la ressource qui l'appelle : chaque ligne est réclamée (lot passé en négatif), puis le `down` s'exécute, puis la ligne est supprimée

`OrvexORM.migrate()` et `rollback()` utilisent le nom de la ressource courante (`GetCurrentResourceName()`). Le module bas niveau accepte un nom explicite : `OrvexMigration.migrate(migrations, adapter, resource?)` et `OrvexMigration.rollback(migrations, adapter, resource?)`.

:::caution[En production]
Les migrations modifient la structure de ta base de données. Fais toujours une **sauvegarde** avant d'appliquer des migrations en production, et teste-les d'abord sur un serveur de développement.
:::
