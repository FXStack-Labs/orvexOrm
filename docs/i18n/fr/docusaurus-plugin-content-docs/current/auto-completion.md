---
sidebar_position: 4
slug: /auto-completion
title: "Auto-complétion Lua (LuaLS) pour FiveM"
sidebar_label: "Auto-complétion (IDE)"
description: "Configure LuaLS dans VS Code, Neovim ou IntelliJ pour l'auto-complétion et la vérification des types d'OrvexORM, l'ORM Lua pour serveurs FiveM."
---

# Auto-complétion (IDE)

OrvexORM est livré avec des **annotations LuaLS** (Lua Language Server) : les fichiers source sont annotés, et le fichier de définitions `lib/types/orvexorm.d.lua` décrit l'API publique que LuaLS ne peut pas deviner seul (les méthodes des modèles, qui sont assemblées à l'exécution). Ton IDE peut donc te proposer l'auto-complétion, vérifier les types et afficher la doc inline pendant que tu codes.

Vérifié avec LuaLS 3.19 : un script qui utilise les modèles, les instances, le query builder, les transactions et le cache ne produit aucun avertissement `undefined-field`.

---

## Configurer VS Code

### 1. Installer l'extension Lua

Il te faut l'extension **Lua Language Server** de sumneko :

- Cherche **« Lua »** dans les extensions VS Code
- Installe celle publiée par **sumneko**

:::tip
Le nom officiel de l'extension de sumneko est **« Lua »**. Son ID est `sumneko.lua`.
:::

### 2. Configurer `.luarc.json`

Crée un fichier `.luarc.json` à la racine de ta ressource :

```json title="ta-ressource/.luarc.json"
{
    "runtime": {
        "version": "Lua 5.4"
    },
    "workspace": {
        "library": [
            "../orvexorm"
        ],
        "checkThirdParty": false
    },
    "diagnostics": {
        "globals": [
            "MySQL", "Citizen", "CreateThread", "Wait", "promise", "json", "exports",
            "source", "AddEventHandler", "RegisterNetEvent", "RegisterCommand",
            "TriggerClientEvent", "TriggerEvent", "GetPlayerIdentifierByType"
        ]
    },
    "completion": {
        "callSnippet": "Replace",
        "keywordSnippet": "Replace"
    }
}
```

:::caution[Adapter le chemin]
Le chemin `"../orvexorm"` dépend de la position de ta ressource par rapport à OrvexORM dans le dossier `resources/`. Avec cette organisation :

```
resources/
├── orvexorm/
└── ma-ressource/
```

`"../orvexorm"` est le bon chemin. Sinon, adapte-le.

`OrvexORM`, `OrvexAdapter` et `OrvexCache` n'ont pas besoin d'être déclarés dans `globals` : LuaLS les trouve dans la bibliothèque.
:::

### 3. Profiter de l'auto-complétion

Une fois le fichier en place, tu obtiens :

**Auto-complétion sur `OrvexORM`**, avec toutes ses méthodes :

```lua
OrvexORM.model()        -- Créer un modèle
OrvexORM.transaction()  -- Créer une transaction
OrvexORM.enableCache()  -- Activer le cache
OrvexORM.migrate()      -- Lancer les migrations
OrvexORM.introspect()   -- Introspecter une table
OrvexORM.fromTable()    -- Générer un modèle depuis une table
OrvexORM.raw()          -- Requête SQL brute
-- etc.
```

**Auto-complétion sur les modèles** (`User.`, `Vehicle.`, etc.), dont les méthodes sont déclarées dans `lib/types/orvexorm.d.lua` :

```lua
User.create()          -- Créer           → OrvexInstance
User.find()            -- Trouver un seul → OrvexInstance|nil
User.findAll()         -- Trouver plusieurs → OrvexInstance[]
User.update()          -- Modifier (data, where) → integer (lignes touchées)
User.delete()          -- Supprimer       → integer
User.query()           -- Query Builder   → OrvexBuilder
User.count()           -- Compter         → integer
User.whereHas()        -- Filtrer par relation → OrvexBuilder
User.sync()            -- Créer la table
User.hook()            -- Ajouter un hook
User.beforeCreate()    -- Hook raccourci (les 13 événements sont déclarés)
-- etc. : toutes les méthodes de la référence Model
```

Les scopes que tu déclares (`User.rich()`) n'apparaissent pas dans la liste, car leurs noms ne sont connus qu'à l'exécution, mais leur appel est typé et retourne un `OrvexBuilder` : la suite de la chaîne (`:where()`, `:get()`) est complétée normalement.

**Auto-complétion sur les instances** (`player:`, `vehicle:`, etc.) :

```lua
player:update()        -- Modifier cette instance → integer
player:delete()        -- Supprimer
player:increment()     -- Incrémenter un champ
player:decrement()     -- Décrémenter un champ
player:get()           -- Charger une relation
player:attach()        -- Attacher (many-to-many)
player:detach()        -- Détacher
player:restore()       -- Restaurer (soft delete)
player:toTable()       -- Copie plate
player:getAttribute()  -- Lire une colonne nommée comme une méthode
-- etc.
```

Les colonnes (`player.money`) sont typées `any` : LuaLS ne connaît pas ton schéma.

**Transactions** : les deux formes de `OrvexORM.transaction` sont déclarées avec `---@overload` :

```lua
local tx = OrvexORM.transaction()                 -- OrvexTransaction : tx:insert(), tx:commit()...
local ok = OrvexORM.transaction(function(tx) end) -- boolean
```

**Documentation inline** : survole une méthode pour voir sa description, ses paramètres et ses types. Par exemple, pour `OrvexORM.model` :

```lua
---@param tableName string      Le nom de la table MySQL
---@param fields table          Les champs et leurs types
---@param opts? OrvexModelOpts  Options (primaryKey, softDelete, timestamps, hooks, scopes, relations, adapter, cache)
---@return OrvexModel
```

---

## Types disponibles

OrvexORM définit les types suivants pour LuaLS :

| Type | Description |
|---|---|
| `OrvexORM` | Le module principal |
| `OrvexModel` | Un modèle (User, Vehicle, etc.) |
| `OrvexInstance` | Une instance (un joueur trouvé, un véhicule, etc.) |
| `OrvexBuilder` | Le Query Builder |
| `OrvexTransaction` | Une transaction |
| `OrvexSchemaBuilder` | Le schema builder pour les migrations |
| `OrvexTableBuilder` | Le builder de colonnes dans les migrations |
| `OrvexCache` | Le système de cache |
| `OrvexAdapter` | L'adaptateur de base de données |
| `OrvexFieldType` | `"string"` \| `"exact_string"` \| `"number"` \| `"float"` \| `"boolean"` \| `"json"` \| `"auto"` \| `"date"` \| `"datetime"` \| `"timestamp"` |
| `OrvexModelOpts` | Options du modèle (primaryKey, softDelete, timestamps, hooks, scopes, relations, adapter, cache) |
| `OrvexHookMap` | Les hooks inline de `opts.hooks`, un champ typé par événement |
| `OrvexFindOpts` | Options de `find` / `findAll` / `all` (`select`, `include`) |
| `OrvexWhere` | Une clause where : `{ colonne = valeur }` ou `{ colonne = OrvexORM.op(operateur, valeur) }` |
| `OrvexOpMarker` | Une condition avec opérateur, créée par `OrvexORM.op(operateur, valeur)` |
| `OrvexPaginateResult` | Retour de `:paginate()` (`data`, `total`, `page`, `perPage`, `lastPage`) |
| `OrvexRelationCount` | Une entrée de `countByRelation` (`instance`, `count`) |
| `OrvexCacheOpts` | Options de `OrvexCache.new` (`ttl`, `enabled`, `maxEntries`, `maxRows`, `maxBytes`, `sweepInterval`) |
| `OrvexCacheStats` | Retour de `OrvexORM.cacheStats()` |
| `OrvexDriver` | Le contrat d'un driver (`execute`, `scalar`, `transaction?`) pour `OrvexAdapter.new` |
| `OrvexAdapterOptions` | Options de `OrvexAdapter.new(driver, opts?)` (`allowNonAtomicTransactions`) |
| `OrvexMigration` | Définition d'une migration (name, up, down) |
| `OrvexRelationDef` | Définition d'une relation |

---

## Autres IDE

### IntelliJ / Rider

Installe le plugin **EmmyLua** et configure le workspace de la même manière.

### Neovim

Si tu utilises `nvim-lspconfig` avec `lua_ls` :

```lua
require('lspconfig').lua_ls.setup({
    settings = {
        Lua = {
            runtime = { version = "Lua 5.4" },
            workspace = {
                library = { "/chemin/vers/resources/orvexorm" },
                checkThirdParty = false,
            },
            diagnostics = {
                globals = { "MySQL", "Citizen", "CreateThread", "Wait", "promise", "json", "exports", "source" },
            },
        },
    },
})
```

---

## Distribution source

OrvexORM est distribué sous forme de fichiers source `.lua` annotés, avec le fichier de définitions `lib/types/orvexorm.d.lua` (un fichier `---@meta`, jamais chargé par FiveM). Pour en profiter, ajoute le dossier OrvexORM à `workspace.library` dans ton `.luarc.json`.
