---
sidebar_position: 10
title: "Migrations et création de tables — ORM Lua FiveM"
sidebar_label: "Migrations & création de tables"
description: "Crée tes tables MySQL avec sync() ou des migrations OrvexORM versionnées : Schema Builder, index, clés étrangères et rollback sur un serveur FiveM."
---

# Migrations & création de tables

OrvexORM peut **créer tes tables automatiquement** à partir de tes modèles, ou te permettre d'écrire des **migrations** pour gérer l'évolution de ta base de données au fil du temps.

## Création rapide avec `sync()`

La méthode la plus simple : tu définis ton modèle et tu appelles `.sync()`. La table est créée automatiquement si elle n'existe pas.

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
`sync()` est parfait pour le **développement** et les **premiers tests**. Il crée la table si elle n'existe pas, mais ne la modifie pas si elle existe déjà. Pour des modifications de structure, utilise les **migrations**.
:::

### Correspondance des types

Quand tu utilises `sync()`, OrvexORM convertit tes types de schéma en types MySQL :

| Type OrvexORM | Type MySQL |
|---|---|
| `"string"` | `VARCHAR(255)` |
| `"number"` | `INT` |
| `"float"` | `DOUBLE` |
| `"boolean"` | `TINYINT(1)` |
| `"json"` | `JSON` |
| `"date"` | `DATE` |
| `"datetime"` | `DATETIME` |
| `"timestamp"` | `TIMESTAMP` |
| `"auto"` | `TEXT` |

La **clé primaire** est automatiquement configurée comme `NOT NULL`. Si c'est un champ `"number"`, il est aussi `AUTO_INCREMENT`.

Un champ `"number"` crée une colonne entière : une valeur comme `19.99` y est arrondie par MySQL. Pour stocker des décimales, déclare le champ en `"float"`.

Si la clé primaire n'est **pas déclarée** dans `fields` (par exemple le `id` par défaut, que tu n'as pas listé), `sync()` l'ajoute en première colonne : `` `id` INT UNSIGNED NOT NULL AUTO_INCREMENT ``, la même colonne que `t:id()`. Une clé primaire déclarée est gardée telle quelle.

```lua
local Log = OrvexORM.model("logs", { message = "string" })  -- primaryKey = "id", non déclarée
-- sync() crée : `id` INT UNSIGNED NOT NULL AUTO_INCREMENT, `message` VARCHAR(255), PRIMARY KEY (`id`)
```

Avec `timestamps = true`, `sync()` ajoute aussi `created_at` et `updated_at` ; avec `softDelete = true`, `deleted_at`.

## Migrations

Les migrations te permettent de versionner les changements de ta base de données. Chaque migration a un nom unique, une fonction `up` (appliquer) et une fonction `down` (annuler).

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
    print(count .. " migration(s) appliquee(s)")
end)
```

OrvexORM garde une trace des migrations déjà appliquées dans une table `orvex_migrations`. Les migrations déjà exécutées ne sont jamais rejouées.

### Plusieurs ressources sur la même base

`orvex_migrations` est partagée par toutes les ressources qui utilisent la base. Chaque ligne enregistre la **ressource** qui l'a appliquée (colonne `resource`, ajoutée automatiquement à une table créée par une version précédente ; les anciennes lignes restent sans ressource et appartiennent à la ressource qui les liste).

:::caution[Préfixe tes noms de migration]
Le nom d'une migration est **unique sur toute la base**. Si deux ressources ont chacune une migration `001_create_users`, la seconde à appeler `migrate()` reçoit une erreur avant toute exécution :

```
[OrvexORM] Migration '001_create_users' is already recorded by resource 'garage': migration names are shared by every resource on the database, prefix them with your resource name
```

Préfixe donc chaque nom avec celui de ta ressource : `"garage_001_create_vehicles"`, `"bank_001_create_accounts"`.
:::

Deux ressources qui appellent `migrate()` au même instant peuvent recevoir le même numéro de lot. C'est sans conséquence : `rollback()` ne touche que les lignes de la ressource qui l'appelle.

### Quand une migration échoue

`migrate()` s'arrête à la **première** migration en échec et **lève une erreur** :

```
[OrvexORM] Migration of migration 'maressource_003_create_roles' failed (2 migration(s) applied before it): <erreur MySQL>
```

- la migration en échec n'est **pas** enregistrée dans `orvex_migrations` : elle sera retentée au prochain `migrate()` ;
- les migrations suivantes ne sont **pas** lancées ;
- les migrations précédentes du même appel restent appliquées et enregistrées.

Une requête pour laquelle le driver retourne `nil` (oxmysql le fait sur une erreur SQL, sans lever d'erreur) compte comme un échec. Une erreur levée dans ta fonction `up` aussi.

Pour décider quoi faire au démarrage, capture l'erreur :

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.migrate)
    if not ok then
        print("^1[Migrations] " .. tostring(result) .. "^0")
        return  -- ne démarre pas la suite du script
    end
    print(result .. " migration(s) appliquee(s)")
end)
```

:::caution[MySQL ne peut pas annuler le DDL]
`CREATE TABLE`, `ALTER TABLE` et `DROP TABLE` sont validés immédiatement par MySQL, même dans une transaction. Si une migration contient plusieurs requêtes et que la troisième échoue, les deux premières **restent appliquées**. Corrige la base à la main (ou écris un `up` idempotent, par exemple avec `dropIfExists`) avant de relancer. Écrire une seule modification par migration limite le problème.
:::

### Annuler les migrations

```lua
CreateThread(function()
    local count = OrvexORM.rollback()
    print(count .. " migration(s) annulee(s)")
end)
```

`rollback()` annule le **dernier lot de la ressource qui l'appelle** (son dernier `migrate()`), de la plus récente à la plus ancienne. Seules les migrations que cette ressource enregistre avec `OrvexORM.migrations` sont annulées : les migrations d'une autre ressource ne sont jamais touchées. Si un `down` échoue, sa migration **reste enregistrée**, les suivantes ne sont pas annulées, et une erreur est levée, comme pour `migrate()`.

## Le Schema Builder

Dans les migrations, tu as accès à un **Schema Builder** pour définir tes tables de manière lisible.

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
| `t:id(name?)` | `INT UNSIGNED AUTO_INCREMENT` | Clé primaire auto-incrément (défaut: `"id"`) |
| `t:primaryString(name, length?)` | `VARCHAR(n) NOT NULL` | Clé primaire texte (défaut: 60 caractères) |
| `t:string(name, length?)` | `VARCHAR(n)` | Texte (défaut: 255 caractères) |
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
| `t:index(columns, name?)` | Index simple (`columns` : un nom ou un tableau) | `idx_<colonnes>` |
| `t:unique(columns, name?)` | Index unique | `uq_<colonnes>` |
| `t:foreignKey(column, refTable, refColumn, opts?)` | Clé étrangère ; `opts.onDelete` / `opts.onUpdate` parmi `CASCADE` (défaut), `RESTRICT`, `SET NULL`, `NO ACTION`, `SET DEFAULT` | `fk_<table>_<colonne>` |
| `t:enum(name, values)` | Colonne `ENUM(...)` | — |
| `t:timestamps()` | `created_at` et `updated_at` (`DATETIME`, remplis par MySQL) | — |
| `t:softDeletes()` | `deleted_at` (`DATETIME NULL`) | — |

Ils fonctionnent dans `schema:create()` comme dans `schema:table()`.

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

`t:renameColumn` génère `RENAME COLUMN`, qui demande MySQL 8.0+ ou MariaDB 10.5+.

`schema:toSQL()` retourne une copie de la liste des requêtes, utile pour vérifier une migration sans l'exécuter.

### SQL brut

Si tu as besoin d'une opération spéciale, tu peux ajouter du SQL brut :

```lua
schema:raw("ALTER TABLE users ADD INDEX idx_job (job)")
```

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

1. OrvexORM crée une table `orvex_migrations` pour suivre les migrations appliquées
2. Quand tu appelles `OrvexORM.migrate()`, il compare tes migrations avec celles déjà appliquées
3. Les nouvelles migrations sont exécutées dans l'ordre ; chaque requête de leur `up` est envoyée dans l'ordre d'appel
4. Une migration n'est enregistrée qu'après le succès de toutes ses requêtes ; au premier échec, `migrate()` lève une erreur. L'écriture de la ligne de suivi est vérifiée elle aussi : si elle échoue, `migrate()` lève une erreur
5. Chaque lot de migrations reçoit un numéro de "batch" et le nom de la ressource (utiles pour le rollback)
6. `OrvexORM.rollback()` annule uniquement le dernier batch de la ressource qui l'appelle

`OrvexORM.migrate()` et `rollback()` utilisent le nom de la ressource courante (`GetCurrentResourceName()`). Le module bas niveau accepte un nom explicite : `OrvexMigration.migrate(migrations, adapter, resource?)` et `OrvexMigration.rollback(migrations, adapter, resource?)`.

:::caution[En production]
Les migrations modifient la structure de ta base de données. Fais toujours un **backup** avant d'appliquer des migrations en production. Et teste tes migrations sur un serveur de développement d'abord !
:::
