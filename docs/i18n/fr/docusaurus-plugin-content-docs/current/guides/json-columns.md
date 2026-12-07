---
sidebar_position: 9
title: "Colonnes JSON automatiques — ORM Lua FiveM"
sidebar_label: "Colonnes JSON automatiques"
description: "Stocke des tables Lua en JSON avec OrvexORM sur FiveM : types json et auto, leurs différences, écriture, lecture et colonne MySQL recommandée."
---

# Colonnes JSON automatiques

OrvexORM convertit tes **tables Lua** en **JSON** quand il les enregistre, puis les reconvertit en tables quand tu les relis. C'est pratique pour stocker une position, un inventaire ou une configuration dans une seule colonne.

## Le type `"json"` (explicite)

Déclare un champ `"json"` et OrvexORM convertit en JSON les tables que tu y ranges :

```lua
local Player = ORM.model("players", {
    identifier = "string",
    position   = "json",     -- table Lua ↔ JSON automatiquement
    inventory  = "json",
})
```

### Sauvegarde

```lua
Player.create({
    identifier = "license:abc",
    position   = { x = 100.5, y = 200.3, z = 50.0 },
    inventory  = {
        { item = "bread", count = 5 },
        { item = "water", count = 3 },
    },
})
```

En base, `position` est stocké ainsi :
```json
{"x":100.5,"y":200.3,"z":50.0}
```

### Lecture

```lua
local player = Player.find({ identifier = "license:abc" })

-- C'est automatiquement reconverti en table Lua
print(player.position.x)            -- 100.5
print(player.inventory[1].item)     -- "bread"
```

Tu n'as **rien à faire** : la conversion se fait toute seule, dans les deux sens.

:::caution[JSON invalide en base]
Si une colonne `"json"` contient un texte qui n'est pas du JSON valide (écrit par du SQL brut ou un outil externe), la lecture ne lève pas d'erreur : le champ garde la **chaîne brute** (comme avec `"auto"`) et un avertissement nommant le champ (jamais son contenu) est journalisé. Vérifie `type(player.position) == "table"` avant de l'utiliser si la colonne peut être écrite hors de l'ORM.
:::

## Le type `"auto"` (détection automatique)

Avec `"auto"`, OrvexORM décide valeur par valeur s'il faut convertir :

- **à l'écriture**, une table est encodée en JSON ; le reste est écrit tel quel ;
- **à la lecture**, une valeur qui ressemble à du JSON (elle commence par `{` ou `[`) est décodée en table.

```lua
local Config = ORM.model("configs", {
    key   = "string",
    value = "auto",     -- détecte automatiquement
})

-- Sauvegarder une table → stockée en JSON
Config.create({ key = "spawn_point", value = { x = 100, y = 200, z = 50 } })

-- Sauvegarder un string → reste un string
Config.create({ key = "server_name", value = "Mon Serveur RP" })

-- Sauvegarder un nombre → reste un nombre
Config.create({ key = "max_players", value = 64 })

-- À la lecture, tout est reconverti correctement
local spawn = Config.find({ key = "spawn_point" })
print(spawn.value.x)  -- 100 (table Lua)

local name = Config.find({ key = "server_name" })
print(name.value)  -- "Mon Serveur RP" (string)
```

## Différence entre `"json"` et `"auto"`

| | `"json"` | `"auto"` |
|---|---|---|
| Écriture d'une table | Encodé en JSON | Encodé en JSON |
| Écriture d'une chaîne | Refusée par la validation | Écrite telle quelle |
| Lecture d'une chaîne JSON | Décodée en table | Décodée en table |
| Lecture d'une chaîne ordinaire | Reste une chaîne, avec un avertissement | Reste une chaîne |
| Validation | Vérifie que c'est une table | Pas de validation stricte |

:::tip[Lequel choisir ?]
- **`"json"`** : la colonne contient **toujours** une table (position, inventaire, mods d'un véhicule).
- **`"auto"`** : la colonne mélange **plusieurs types** de valeurs (configuration, métadonnées).
:::

## Exemples de colonnes JSON

### Position d'un joueur

```lua
local Player = ORM.model("players", {
    identifier = "string",
    position   = "json",
})

-- Sauvegarde
Player.upsert({
    identifier = "license:abc",
    position   = { x = 123.4, y = 567.8, z = 90.1, heading = 180.0 },
})
```

### Modifications d'un véhicule

```lua
local Vehicle = ORM.model("vehicles", {
    id    = "number",
    plate = "string",
    mods  = "json",
})

Vehicle.create({
    plate = "ABC123",
    mods  = {
        engine   = 3,
        brakes   = 2,
        color    = { r = 255, g = 0, b = 0 },
        neon     = true,
    },
})
```

### Inventaire

```lua
local Inventory = ORM.model("inventories", {
    id    = "number",
    owner = "string",
    items = "json",
})

Inventory.create({
    owner = "license:abc",
    items = {
        { name = "bread", count = 5, metadata = {} },
        { name = "water", count = 3, metadata = {} },
        { name = "phone", count = 1, metadata = { number = "555-0123" } },
    },
})

local inv = Inventory.find({ owner = "license:abc" })
for _, item in ipairs(inv.items) do
    print(item.name .. " x" .. item.count)
end
```

:::caution[Transactions et SQL brut]
C'est le modèle qui encode le JSON. Les méthodes `tx:insert` / `tx:update` des [transactions](/docs/guides/transactions) et `OrvexORM.raw` / `rawExec` ne passent pas par le modèle : encode toi-même avec `json.encode(valeur)`, et décode les lignes de `OrvexORM.raw` avec `json.decode`.
:::

### Table SQL recommandée

Côté MySQL, donne à ces colonnes le type `JSON` ou `LONGTEXT` :

```sql
CREATE TABLE `players` (
    `identifier` VARCHAR(60) NOT NULL,
    `position` JSON DEFAULT NULL,
    `inventory` JSON DEFAULT NULL,
    PRIMARY KEY (`identifier`)
);
```
