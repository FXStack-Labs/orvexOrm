---
sidebar_position: 1
title: "Définir les modèles — ORM Lua FiveM"
sidebar_label: "Les Models"
description: "Déclare un modèle OrvexORM pour une table MySQL en Lua sur FiveM : types de colonnes, champs json, clé primaire, options, hooks, scopes, relations."
---

# Les Models

Un **modèle** est le lien entre ton code Lua et une table dans ta base de données. C'est grâce au modèle que tu peux créer, lire, modifier et supprimer des données sans écrire de SQL.

## Créer un modèle

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

### Les 3 arguments de `OrvexORM.model()`

| Argument | Description | Exemple |
|---|---|---|
| `tableName` | Le nom exact de ta table MySQL | `"users"` |
| `fields` | Les colonnes et leurs types | `{ money = "number" }` |
| `opts` | Options (optionnel) | `{ primaryKey = "identifier" }` |

## Les types disponibles

Quand tu définis ton schéma, tu dois dire quel **type** de donnée chaque colonne contient :

| Type | Description | Exemple de valeur |
|---|---|---|
| `"string"` | Du texte | `"license:abc"`, `"police"` |
| `"number"` | Un nombre | `500`, `3.14` |
| `"float"` | Un nombre décimal (colonne `DOUBLE` avec `sync()`) | `19.99` |
| `"boolean"` | Vrai ou faux | `true`, `false` |
| `"json"` | Une table Lua (sauvegardée en JSON) | `{ x = 1, y = 2 }` |
| `"date"` | Une date | `"2024-03-15"` |
| `"datetime"` | Date et heure | `"2024-03-15 14:30:00"` |
| `"timestamp"` | Horodatage | `"2024-03-15 14:30:00"` |

### Le type `json` en détail

Le type `json` est spécial : il te permet de sauvegarder des **tables Lua** directement dans la base de données. OrvexORM les convertit automatiquement en JSON pour le stockage, et les reconvertit en table quand tu les lis.

```lua
local Player = OrvexORM.model("players", {
    identifier = "string",
    position   = "json",    -- sera stocké comme '{"x":100,"y":200,"z":50}'
    inventory  = "json",    -- sera stocké comme '[{"item":"bread","count":5}]'
})

-- Sauvegarder une position
Player.create({
    identifier = "license:abc",
    position   = { x = 100.0, y = 200.0, z = 50.0 },   -- table Lua
    inventory  = { { item = "bread", count = 5 } },
})

-- Quand tu lis, c'est automatiquement reconverti en table Lua
local p = Player.find({ identifier = "license:abc" })
print(p.position.x)  -- 100.0 (c'est une table, pas du texte)
```

## La clé primaire

La **clé primaire** (`primaryKey`) indique à OrvexORM quelle colonne identifie chaque ligne de façon unique.

```lua
-- Clé primaire personnalisée
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

-- Clé primaire par défaut (= "id")
local Vehicle = OrvexORM.model("vehicles", {
    id    = "number",
    plate = "string",
    model = "string",
})
-- Pas besoin de préciser primaryKey, c'est "id" par défaut
```

:::info[Pourquoi c'est important ?]
La clé primaire est utilisée automatiquement par `:update()` et `:delete()` pour savoir **quelle ligne** modifier ou supprimer. Si tu définis mal la clé primaire, OrvexORM pourrait modifier la mauvaise ligne !
:::

## Exemples de modèles courants

### Joueurs

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    bank       = "number",
    job        = "string",
    group      = "string",
}, { primaryKey = "identifier" })
```

### Véhicules

```lua
local Vehicle = OrvexORM.model("vehicles", {
    id       = "number",
    owner    = "string",
    plate    = "string",
    model    = "string",
    garage   = "string",
    fuel     = "number",
    mods     = "json",
}, { primaryKey = "id" })
```

### Maisons

```lua
local House = OrvexORM.model("houses", {
    id       = "number",
    owner    = "string",
    label    = "string",
    price    = "number",
    locked   = "boolean",
    coords   = "json",
}, { primaryKey = "id" })
```

### Inventaire

```lua
local Inventory = OrvexORM.model("inventories", {
    id         = "number",
    owner      = "string",
    item_name  = "string",
    quantity   = "number",
    metadata   = "json",
}, { primaryKey = "id" })
```

## Colonnes aux noms réservés

Les noms de colonnes et de tables sont toujours entourés de backticks dans le SQL généré : une colonne `group`, `key`, `order` ou `rank` (comme dans l'exemple *Joueurs* ci-dessus) fonctionne sans précaution. Les noms ne peuvent contenir que des lettres, des chiffres, `_` et `.`, sans segment vide (`a..b`, `.a` et `a.` sont refusés).

## Ce que le schéma contrôle

Le schéma (`fields`) n'est pas qu'une indication : une écriture avec une clé absente du schéma est **refusée** (`Unknown field 'x'`). Déclare toutes les colonnes que tu écris. Seules exceptions : `created_at` / `updated_at` avec `timestamps = true` et `deleted_at` avec `softDelete = true`, que l'ORM gère. Tes données ne peuvent pas les écrire : `deleted_at` jamais (utilise `delete()` / `restore()`), `created_at` / `updated_at` seulement avec `allowManagedColumns = true`. Voir [Validation](/docs/guides/validation#colonnes-inconnues).

Chaque type doit être l'un de `string`, `number`, `boolean`, `json`, `auto`, `date`, `datetime`, `timestamp`. Un type inconnu (une faute de frappe comme `"int"` ou `"text"`) lève une erreur dès `OrvexORM.model(...)`, au lieu de désactiver la vérification de ce champ.

## Toutes les options

| Option | Défaut | Rôle |
|---|---|---|
| `primaryKey` | `"id"` | Colonne qui identifie une ligne |
| `timestamps` | `false` | Remplit `created_at` / `updated_at` |
| `softDelete` | `false` | `delete()` remplit `deleted_at` au lieu de supprimer |
| `allowManagedColumns` | `false` | Laisse tes données fixer `created_at` / `updated_at` (imports) |
| `hooks` | `nil` | Un hook par événement (voir [Hooks](/docs/api/model#hooks-lifecycle)) |
| `scopes` | `nil` | Filtres réutilisables, appelables comme méthodes |
| `relations` | `nil` | Callback de déclaration des relations, lancée par `applyRelations()` |
| `adapter` | défaut | Adaptateur propre à ce modèle |
| `cache` | cache global | Cache propre à ce modèle (voir [Cache](/docs/guides/cache#un-cache-par-modèle)) |

## Hooks et Scopes inline

Tu peux déclarer les hooks et scopes directement dans la définition du modèle (un seul hook par événement dans `hooks` ; utilise `User.hook(event, fn)` pour en ajouter d'autres) :

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, {
    primaryKey = "identifier",
    hooks = {
        beforeCreate = function(data)
            data.money = data.money or 500  -- valeur par défaut
        end,
        afterDelete = function(instance)
            print("Joueur supprime : " .. instance.identifier)
        end,
        -- Écriture de classe (User.update(data, where)) : pas d'instance
        afterBulkUpdate = function(data, where, affected)
            print(affected .. " joueur(s) modifie(s)")
        end,
    },
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        cops = function(b) b:where({ job = "police" }) end,
    },
})

-- Les scopes sont accessibles comme méthodes directes !
local riches = User.rich():get()
local richCops = User.rich():where({ job = "police" }):get()
```

## Relations inline

Tu peux aussi déclarer les relations dans la définition du modèle via une callback :

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
}, {
    primaryKey = "identifier",
    relations = function(M)
        M.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
        M.hasOne("profile", Profile, { foreignKey = "user_id" })
    end,
})

-- Appeler après que tous les modèles sont créés
User.applyRelations()
```

:::tip[Pourquoi `applyRelations()` ?]
Les relations référencent d'autres modèles. Si tu les déclares inline, il faut que ces modèles existent déjà. Appelle `applyRelations()` une fois que tous tes modèles sont créés.
:::
