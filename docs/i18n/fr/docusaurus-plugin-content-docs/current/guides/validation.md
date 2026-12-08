---
sidebar_position: 6
title: "Validation des données — ORM Lua FiveM"
sidebar_label: "Validation"
description: "Comment OrvexORM valide types et colonnes à chaque écriture sur FiveM : types Lua attendus, colonnes inconnues, colonnes gérées et gestion des erreurs."
---

# Validation

Avant chaque écriture, OrvexORM vérifie que tes données respectent les types déclarés dans le schéma. Une valeur du mauvais type est arrêtée avant d'atteindre la base.

## Comment ça marche ?

En définissant un modèle, tu donnes un type à chaque colonne :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
})
```

À chaque `create`, `update` ou `upsert`, OrvexORM contrôle deux choses :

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
-- Error: [OrvexORM] Field 'money': expected number, got string
```

## Les types vérifiés

| Type déclaré | Type Lua attendu | Exemples valides |
|---|---|---|
| `"string"` | `string` | `"hello"`, `"license:abc"` |
| `"exact_string"` | `string` | `"aB3xZ9"`, `"license:abc"` |
| `"number"` | `number` | `500`, `3.14`, `0` |
| `"float"` | `number` | `19.99`, `0.5` |
| `"boolean"` | `boolean` | `true`, `false` |
| `"json"` | `table` | `{ x = 1 }`, `{ "a", "b" }` |
| `"date"` | `string` | `"2024-03-15"` |
| `"datetime"` | `string` | `"2024-03-15 14:30:00"` |
| `"timestamp"` | `string` | `"2024-03-15 14:30:00"` |
| `"auto"` | n'importe lequel | une table est encodée en JSON, le reste est écrit tel quel |

Pour les dates, seul le type Lua (`string`) est vérifié, pas le format. Une date mal formée sera rejetée par MySQL.

Un champ `number` ou `float` refuse aussi `NaN` et l'infini, que MySQL ne sait pas stocker : `[OrvexORM] Field 'money': expected a finite number, got nan` (la fin du message est `nan`, `-nan`, `inf` ou `-inf` selon la valeur et le système). C'est le cas typique d'un calcul sur une valeur venue d'un client (`tonumber(x) / 0`).

Au moment d'écrire le SQL, chaque valeur est contrôlée une dernière fois, y compris pour `tx:insert`, `tx:update` et `tx:upsert`, qui ne passent pas par le schéma : une table (hors champ `json` ou `auto`), une fonction, `NaN` ou l'infini lèvent `[OrvexORM] <méthode>('<table>') column '<colonne>': the value must be ...`.

`OrvexORM.NULL` est accepté pour tous les types, `json` compris : il écrit un `NULL` SQL.

## Colonnes inconnues

Une clé qui n'est **pas dans le schéma** du modèle est refusée, même si la colonne existe dans la table MySQL :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
})

User.create({ identifier = "license:abc", money = 500, bank = 1000 })
-- Error: [OrvexORM] Unknown field 'bank'
```

C'est voulu : une faute de frappe (`mony = 500`) ou un champ envoyé par le client ne se retrouve pas en SQL sans que tu le saches. Déclare donc toutes les colonnes que tu écris.

### Les colonnes gérées par l'ORM

Quand l'option correspondante est active, les colonnes que l'ORM remplit lui-même sont **acceptées sans déclaration** :

| Option | Colonnes acceptées sans déclaration |
|---|---|
| `timestamps = true` | `created_at`, `updated_at` |
| `softDelete = true` | `deleted_at` |

Elles sont typées `"datetime"` (une chaîne `"AAAA-MM-JJ HH:MM:SS"`, en UTC quand c'est l'ORM qui les remplit). Les données que tu passes à `create`, `createMany`, `createWith`, `upsert`, `update` / `updateWhere` et `instance:update` ne peuvent **pas** les écrire, pour qu'un champ venu du client ne puisse falsifier ni une date ni une suppression :

- `deleted_at` est toujours refusé (`'deleted_at' is managed by soft delete, use delete() / restore() instead`) ;
- `created_at` / `updated_at` sont refusés, sauf si le modèle a l'option `allowManagedColumns = true` (un import qui garde les dates d'origine, par exemple).

L'ORM les remplit toujours lui-même, et un hook `before*` garde le droit de les fixer :

```lua
local User = ORM.model("users", { identifier = "string" }, { timestamps = true })

User.create({ identifier = "license:abc", created_at = "2024-01-01 00:00:00" })
-- Error: [OrvexORM] create(): 'created_at' is stamped by the ORM (timestamps = true); set allowManagedColumns = true ...

User.beforeCreate(function(data)
    data.updated_at = "2024-01-01 00:00:00"  -- OK : un hook peut les fixer
end)

local Imported = ORM.model("users", { identifier = "string" }, {
    timestamps = true,
    allowManagedColumns = true,
})
Imported.create({ identifier = "license:abc", created_at = "2024-01-01 00:00:00" })  -- OK
```

`Model.update` et `instance:update` gardent un `updated_at` fixé par un hook (ou par tes données avec `allowManagedColumns`) et le remplissent dans le cas contraire.

Sans l'option, ce sont des colonnes ordinaires, à déclarer comme les autres. Et si tu les déclares toi-même, c'est ton type qui est conservé.

:::caution[Les hooks sont validés aussi]
Les hooks `before*` s'exécutent **avant** la validation : une colonne qu'un hook ajoute doit être déclarée (ou être une colonne gérée ci-dessus), sinon l'écriture échoue avec `Unknown field`.
:::

## Les valeurs nil sont acceptées

Un champ que tu ne fournis pas n'est pas validé. Tes colonnes peuvent donc rester optionnelles :

```lua
-- OK : job n'est pas fourni, pas d'erreur
User.create({
    identifier = "license:abc",
    money      = 500,
    -- job n'est pas précisé → la base de données utilisera sa valeur par défaut
})
```

## Quand la validation se déclenche

Voici les méthodes qui valident, et celles qui ne le font pas :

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

Une colonne inconnue ou un type qui ne correspond pas déclenche une **erreur Lua**. Elle pointe vers **ta** ligne de code (le fichier et la ligne de l'appel à `create`/`update`), pas vers l'intérieur d'OrvexORM. Si plusieurs champs sont invalides, seul le premier dans l'ordre alphabétique est signalé : d'un appel à l'autre, c'est donc toujours le même. Pour capturer l'erreur, utilise `pcall` :

```lua
local ok, err = pcall(function()
    User.create({
        identifier = 123,          -- devrait être un string
        money      = "beaucoup",   -- devrait être un number
    })
end)

if not ok then
    print("Erreur de validation : " .. err)
    -- "Erreur de validation : server.lua:12: [OrvexORM] Field 'identifier': expected string, got number"
end
```

:::tip[Conseil]
La plupart du temps, inutile de capturer ces erreurs. Elles signalent un bug : si tu envoies le mauvais type, c'est ta logique qu'il faut corriger.
:::
