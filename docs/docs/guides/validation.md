---
sidebar_position: 6
title: "Validation des données — ORM Lua FiveM"
sidebar_label: "Validation"
description: "Comment OrvexORM valide types et colonnes à chaque écriture sur FiveM : types Lua attendus, colonnes inconnues, colonnes gérées et gestion des erreurs."
---

# Validation

OrvexORM vérifie automatiquement que les données que tu envoies correspondent aux types que tu as définis dans ton schéma. Ça évite de stocker des données incorrectes dans ta base de données.

## Comment ça marche ?

Quand tu définis un modèle, tu déclares les types de chaque colonne :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
})
```

À chaque fois que tu utilises `create`, `update` ou `upsert`, OrvexORM vérifie deux choses :

1. chaque clé de tes données est une **colonne connue** du modèle ;
2. chaque valeur a le **type déclaré**.

### Exemple : ça marche

```lua
-- OK : identifier est un string, money est un number
User.create({
    identifier = "license:abc",
    money      = 500,
    job        = "police",
})
```

### Exemple : ça plante

```lua
-- ERREUR : money devrait être un number, pas un string
User.create({
    identifier = "license:abc",
    money      = "beaucoup",   -- ❌ string au lieu de number
    job        = "police",
})
-- Error: Field 'money': expected number, got string
```

## Les types vérifiés

| Type déclaré | Type Lua attendu | Exemples valides |
|---|---|---|
| `"string"` | `string` | `"hello"`, `"license:abc"` |
| `"number"` | `number` | `500`, `3.14`, `0` |
| `"float"` | `number` | `19.99`, `0.5` |
| `"boolean"` | `boolean` | `true`, `false` |
| `"json"` | `table` | `{ x = 1 }`, `{ "a", "b" }` |
| `"date"` | `string` | `"2024-03-15"` |
| `"datetime"` | `string` | `"2024-03-15 14:30:00"` |
| `"timestamp"` | `string` | `"2024-03-15 14:30:00"` |
| `"auto"` | n'importe lequel | une table est encodée en JSON, le reste est écrit tel quel |

Le format des dates n'est pas vérifié : seul le type Lua (`string`) l'est. MySQL rejettera une date mal formée.

## Colonnes inconnues

Une clé qui n'est **pas dans le schéma** du modèle est refusée, même si la colonne existe dans la table MySQL :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
})

User.create({ identifier = "license:abc", money = 500, bank = 1000 })
-- Error: Unknown field 'bank'
```

C'est une protection : une faute de frappe (`mony = 500`) ou un champ venu du client ne finit pas silencieusement en SQL. Déclare toutes les colonnes que tu écris.

### Les colonnes gérées par l'ORM

Les colonnes que l'ORM remplit lui-même sont **acceptées automatiquement** quand l'option correspondante est active, même si tu ne les déclares pas :

| Option | Colonnes acceptées sans déclaration |
|---|---|
| `timestamps = true` | `created_at`, `updated_at` |
| `softDelete = true` | `deleted_at` |

Elles sont typées `"datetime"` (une chaîne `"AAAA-MM-JJ HH:MM:SS"`, en UTC quand c'est l'ORM qui les remplit). Les données que tu passes à `create`, `createMany`, `createWith`, `upsert`, `update` / `updateWhere` et `instance:update` ne peuvent **pas** les écrire, pour qu'un champ venu du client ne falsifie ni une date ni une suppression :

- `deleted_at` est toujours refusé (`'deleted_at' is managed by soft delete, use delete() / restore() instead`) ;
- `created_at` / `updated_at` sont refusés, sauf si le modèle a l'option `allowManagedColumns = true` (un import qui garde les dates d'origine, par exemple).

L'ORM continue de les remplir lui-même, et un hook `before*` peut toujours les fixer :

```lua
local User = ORM.model("users", { identifier = "string" }, { timestamps = true })

User.create({ identifier = "license:abc", created_at = "2024-01-01 00:00:00" })
-- Error: create(): 'created_at' is stamped by the ORM (timestamps = true); set allowManagedColumns = true ...

User.beforeCreate(function(data)
    data.updated_at = "2024-01-01 00:00:00"  -- OK : un hook peut les fixer
end)

local Imported = ORM.model("users", { identifier = "string" }, {
    timestamps = true,
    allowManagedColumns = true,
})
Imported.create({ identifier = "license:abc", created_at = "2024-01-01 00:00:00" })  -- OK
```

`Model.update` et `instance:update` gardent un `updated_at` fixé par un hook (ou par tes données avec `allowManagedColumns`) et le remplissent sinon.

Sans l'option, ces colonnes sont des colonnes comme les autres : elles doivent être déclarées. Si tu les déclares toi-même, ton type est conservé.

:::caution[Les hooks sont validés aussi]
Les hooks `before*` s'exécutent **avant** la validation : une colonne qu'un hook ajoute doit être déclarée (ou être une colonne gérée ci-dessus), sinon l'écriture échoue avec `Unknown field`.
:::

## Les valeurs nil sont acceptées

Si tu ne fournis pas une valeur pour un champ, OrvexORM ne la valide pas. Ça permet d'avoir des colonnes optionnelles :

```lua
-- OK : job n'est pas fourni, pas d'erreur
User.create({
    identifier = "license:abc",
    money      = 500,
    -- job n'est pas précisé → la base de données utilisera sa valeur par défaut
})
```

## Quand la validation se déclenche

La validation est automatique sur ces méthodes :

| Méthode | Validation |
|---|---|
| `User.create(data)` | Oui |
| `User.createMany(rows)` | Oui (chaque ligne) |
| `User.createWith(data)` | Oui (parent et lignes imbriquées, avant toute écriture) |
| `User.upsert(data)` | Oui |
| `User.update(data, where)` / `User.updateWhere(where, data)` | Oui (sur `data` seulement) |
| `player:update(data)` | Oui |
| `User.find(where)` | Non (pas de données à valider ; les noms de colonnes sont quand même vérifiés) |
| `User.delete(where)` | Non |
| `increment` / `decrement` | Non |
| `tx:insert`, `tx:update`, `tx:upsert` (transactions) | **Non** : elles ne passent pas par le modèle |
| `OrvexORM.raw` / `rawExec` | Non |

## Gérer les erreurs

La validation lance une **erreur Lua** si une colonne est inconnue ou si un type ne correspond pas. L'erreur pointe vers **ta** ligne de code (le fichier et la ligne de l'appel à `create`/`update`), pas vers l'intérieur d'OrvexORM. Quand plusieurs champs sont invalides, c'est le premier dans l'ordre alphabétique qui est signalé, toujours le même d'un appel à l'autre. Tu peux la capturer avec `pcall` :

```lua
local ok, err = pcall(function()
    User.create({
        identifier = 123,          -- devrait être un string
        money      = "beaucoup",   -- devrait être un number
    })
end)

if not ok then
    print("Erreur de validation : " .. err)
    -- "Erreur de validation : server.lua:12: Field 'identifier': expected string, got number"
end
```

:::tip[Conseil]
En général, tu n'as pas besoin de capturer les erreurs de validation. Elles sont là pour te signaler un bug dans ton code — si tu envoies le mauvais type, c'est que quelque chose ne va pas dans ta logique.
:::
