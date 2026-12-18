---
sidebar_position: 2
slug: /installation
title: "Installation sur un serveur FiveM ou RedM — ORM Lua"
sidebar_label: "Installation"
description: "Installe OrvexORM 2.0 sur ton serveur FiveM ou RedM : prérequis FXServer et Node 22, chaîne de connexion MySQL, MariaDB ou PostgreSQL, import dans ta ressource et création des tables."
---

# Installation

## Prérequis

- Un serveur **FiveM** ou **RedM** avec **FXServer 12913 ou plus récent** (runtime **Node 22**)
- Une base **MySQL 8.0+**, **MariaDB 10.4+** (XAMPP compris) ou **PostgreSQL 14+**

OrvexORM 2.0 se connecte lui-même à la base, avec son propre pilote : **aucune autre ressource de base de données n'est nécessaire**. Les autres ressources de ton serveur peuvent garder la leur.

:::info[Serveur plus ancien]
Sur un FXServer antérieur à 12913, la ressource ne démarre pas. Reste alors sur la version 1.x (tag `v1.3.0`). Tu viens de la 1.x ? Lis [Migrer vers la 2.0](/docs/migration-2.0).
:::

:::info[RedM]
Un serveur [RedM](https://redm.net/) tourne sur le même FXServer, avec `set gamename rdr3` : OrvexORM s'installe et se configure exactement comme sur FiveM. Le manifeste d'OrvexORM déclare `game 'common'` : la ressource se charge telle quelle, sans ligne `rdr3_warning`. Dans ta ressource, l'import reste la même ligne `server_script '@orvexorm/lib/import.lua'` que sur FiveM. La première ligne de `orvexorm status` se termine par `game rdr3`, et `info().game` vaut `"rdr3"` : précise-le dans un rapport de bug.
:::

---

## Méthode 1 : GitHub Release (recommandée)

1. Télécharge le fichier `orvexorm-2.x.y.zip` d'une release 2.x sur [GitHub Releases](https://github.com/FXStack-Labs/orvexOrm/releases). Pendant la bêta, c'est la préversion `2.0.0-rc.N` (étiquette « Pre-release ») : GitHub marque encore la 1.3.0 comme « Latest », et la 1.3.0 ne lit pas `orvex_connection_string`.
2. Extrais le dossier `orvexorm` dans ton dossier `resources/`
3. C'est tout !

```
ton-serveur/
└── resources/
    └── orvexorm/
        ├── dist/orvex-driver.js   ← le pilote, déjà construit
        ├── core/*.lua
        ├── database/*.lua
        ├── utils/*.lua
        ├── lib/*.lua
        └── fxmanifest.lua
```

---

## Méthode 2 : recette txAdmin

Un serveur créé par une recette txAdmin peut recevoir OrvexORM au moment du déploiement. Ajoute ces tâches à la recette, en remplaçant `2.x.y` par la version voulue :

```yaml title="recipe.yaml"
tasks:
  # ... les tâches de ta recette
  - action: download_file
    url: https://github.com/FXStack-Labs/orvexOrm/releases/download/v2.x.y/orvexorm-2.x.y.zip
    path: ./tmp/orvexorm.zip
  - action: unzip
    src: ./tmp/orvexorm.zip
    dest: ./resources/[db]      # le zip contient le dossier orvexorm
```

Dans le `server.cfg` que la recette écrit, donne à OrvexORM la chaîne que txAdmin construit à partir de ce que tu as saisi à l'étape base de données, et démarre-le avant les ressources qui l'importent :

```cfg title="server.cfg"
set orvex_connection_string "{{dbConnectionString}}"

ensure orvexorm
```

De lui-même, txAdmin ne remplit que `{{svLicense}}` dans le `server.cfg`. Si ta recette n'en a pas déjà une, termine-la par une tâche qui remplit les autres variables :

```yaml title="recipe.yaml"
  - action: replace_string
    mode: all_vars
    file: ./server.cfg
```

txAdmin écrit `mysql://user:motdepasse@hote[:port]/base?charset=utf8mb4`. OrvexORM accepte `charset=utf8mb4` sans avertissement, puisque le pilote parle toujours en utf8mb4. Toute autre valeur de `charset` est ignorée avec un avertissement.

:::caution[Le mot de passe est recopié tel quel]
txAdmin n'encode pas le mot de passe. `@`, `#`, `:`, `&` ou un `/` seul passent sans souci. Trois cas coincent :

- un `?` coupe le mot de passe : le démarrage est refusé avec `CONFIG_INVALID`, et le message te dit de l'écrire `%3F` ;
- un `%` est lu comme le début d'un caractère encodé : suivi d'autre chose que deux chiffres hexadécimaux, il est refusé, et `%41` serait lu comme `A`, donc la connexion échoue ;
- un mot de passe qui contient à la fois `@` et `/` est refusé, car ambigu.

Avec un mot de passe de ce genre, corrige la ligne du `server.cfg` après le déploiement : `?` s'écrit `%3F`, `%` s'écrit `%25`, `@` s'écrit `%40` et `/` s'écrit `%2F`. Plus simple : choisis un mot de passe fait de lettres, de chiffres, de `-` et de `_`.
:::

---

## Configurer la connexion

Indique ta base dans le `server.cfg`, **avant** `ensure orvexorm` :

```cfg title="server.cfg"
set orvex_connection_string "mysql://user:motdepasse@127.0.0.1/nom_de_ta_base"
```

Le début de l'URL choisit la base : `mysql://` (MySQL ou MariaDB), `mariadb://` ou `postgres://`. Si tu as déjà une `mysql_connection_string` (celle d'oxmysql ou de mysql-async), OrvexORM la lit quand `orvex_connection_string` est absente : tu n'as rien à changer. {/* legacy-driver: compat 1.x */}

```cfg
# MariaDB de XAMPP, utilisateur root sans mot de passe
set orvex_connection_string "mysql://root@localhost/fivem"

# PostgreSQL
set orvex_connection_string "postgres://fivem:motdepasse@127.0.0.1:5432/fivem"
```

:::danger[`set`, jamais `setr` ni `sets`]
`setr` envoie la valeur à tous les joueurs et `sets` la publie dans la liste des serveurs : ton mot de passe serait public.
:::

:::caution[Base sur une autre machine]
Vers un hôte qui n'est pas `localhost`, `127.0.0.1`, `::1` ou un socket local, TLS est **obligatoire** et le certificat est vérifié. Une base dans un autre conteneur Docker ou sur le réseau local est concernée. Voir [Connexion et TLS](/docs/guides/connection#tls).
:::

Toutes les options (pool, délais, fuseau, TLS, socket) sont dans [Connexion et TLS](/docs/guides/connection).

## Démarrer la ressource

```cfg title="server.cfg"
set orvex_connection_string "mysql://user:motdepasse@127.0.0.1/fivem"

ensure orvexorm
ensure ta-ressource      # les ressources qui importent l'ORM, après orvexorm
```

`orvexorm` doit démarrer **avant** les ressources qui l'importent : sinon leurs appels échouent avec `DRIVER_NOT_LOADED`. La base, elle, peut démarrer après : les requêtes attendent la première connexion jusqu'à `orvex_boot_wait_ms` (60 s).

Au démarrage, la console affiche `[OrvexORM] vX.Y.Z loaded — ready to use`. Si la chaîne est absente ou mal écrite, le message d'erreur donne la cause (`CONFIG_MISSING`, `CONFIG_INVALID`) sans jamais recopier ton mot de passe. Pour vérifier que la base répond, appelle `OrvexORM.ready()` (voir [Vérifier l'installation](#vérifier-linstallation)).

---

## Utiliser dans ta ressource

Déclare OrvexORM dans ta ressource :

```lua title="ta-ressource/fxmanifest.lua"
fx_version 'cerulean'
game 'common'

dependency 'orvexorm'
server_script '@orvexorm/lib/import.lua'   -- Charge OrvexORM, avant tes scripts

server_script 'server.lua'
```

```lua title="ta-ressource/server.lua"
-- OrvexORM est une table globale de ta ressource
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

### Comment marche l'import

Chaque ressource FiveM a son propre état Lua. `lib/import.lua` lit la liste des `server_script` du `fxmanifest.lua` d'orvexorm et exécute ces fichiers **dans ta ressource**. Conséquences :

- `OrvexORM` est une vraie table Lua chez toi : les instances (`player:update()`), les query builders (`User.query():where()`) et les transactions (`tx:insert()`) gardent leurs méthodes. Toutes les fonctionnalités (migrations, schema builder, introspection, `OrvexAdapter`, `OrvexCache`) sont disponibles.
- **Chaque ressource a sa propre instance de l'ORM** : son cache, son `OrvexORM.debug()`, son `enableCache()` et son adaptateur. Activer le cache dans la ressource A ne l'active pas dans la ressource B, et une écriture faite par B n'invalide pas le cache de A. Si plusieurs ressources écrivent dans les mêmes tables, garde le cache désactivé ou un TTL court.
- **Le pilote, lui, est unique** : il tourne dans la ressource `orvexorm`, et toutes les ressources partagent son pool de connexions. Ta ressource l'appelle par les exports de `orvexorm`.
- Importer deux fois ne recharge rien. Inclus côté client (`shared_script`), le fichier ne fait rien : l'ORM est serveur uniquement.
- Si la ressource `orvexorm` est absente, l'import échoue avec un message qui demande d'ajouter `dependency 'orvexorm'`.

:::danger[N'utilise plus `exports.orvexorm:lib()`]
L'export existe encore pour la compatibilité, mais les exports FiveM passent par msgpack, qui **supprime les metatables** : les lignes renvoyées par `find`/`findAll`, les builders de `User.query()` et le `tx` des transactions arrivent **sans leurs méthodes** (`player:update` vaut `nil`). Le premier appel affiche un avertissement dans la console. Remplace-le par `server_script '@orvexorm/lib/import.lua'`.
:::

---

## Créer tes tables

Tu as **4 options** :

### Option A : `sync()` — Création automatique

C'est la plus simple : tu définis ton modèle, puis tu appelles `.sync()`.

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

CreateThread(function()
    User.sync() -- Crée la table si elle n'existe pas
end)
```

### Option B : Migrations

Dès que le projet grandit, passe par les **migrations** :

```lua
OrvexORM.migrations({
    {
        name = "maressource_001_create_users",
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
})

CreateThread(function()
    OrvexORM.migrate()
end)
```

Voir le guide complet : [Migrations](/docs/guides/migrations)

### Option C : Introspection — Table existante

Si ta table existe déjà, OrvexORM peut lire sa structure et en tirer le modèle :

```lua
CreateThread(function()
    -- Génère le modèle depuis la table existante (lit information_schema)
    local User = OrvexORM.fromTable("users")

    -- Ou récupère juste les champs
    local fields, pk = OrvexORM.introspect("users")
end)
```

### Option D : SQL à la main

```sql
CREATE TABLE IF NOT EXISTS `users` (
    `identifier` VARCHAR(60) NOT NULL,
    `money` INT NOT NULL DEFAULT 0,
    `job` VARCHAR(50) NOT NULL DEFAULT 'unemployed',
    PRIMARY KEY (`identifier`)
);
```

:::tip[Astuce]
Tu peux utiliser **HeidiSQL**, **phpMyAdmin** ou **DBeaver** pour créer tes tables visuellement.
:::

---

## Vérifier l'installation

Ajoute ce code dans ta ressource pour vérifier que tout fonctionne :

```lua
Citizen.CreateThread(function()
    local ORM = OrvexORM  -- chargé par @orvexorm/lib/import.lua
    local info = ORM.ready()  -- attend la base, lève une erreur typée si elle est injoignable
    print(("[OrvexORM] %s %s, TLS : %s"):format(info.flavor, info.serverVersion, tostring(info.tls)))
    ORM.debug(true)  -- Active les logs SQL

    local User = ORM.model("users", {
        identifier = "string",
        money      = "number",
    }, { primaryKey = "identifier" })

    User.sync()
    print("^2[OrvexORM] Installation OK !^0")
end)
```

Dans la console, tu devrais voir les lignes ci-dessous. La première vient de la ressource `orvexorm` elle-même, au démarrage, et `vX.Y.Z` y est la version installée :
```
[OrvexORM] vX.Y.Z loaded — ready to use
[OrvexORM] Installation OK !
```

Passe à la page [Premiers pas](/docs/getting-started).
