---
sidebar_position: 3
slug: /getting-started
title: "Premiers pas — ORM Lua pour serveurs FiveM"
sidebar_label: "Premier pas"
description: "Prends en main OrvexORM sur ton serveur FiveM : définir un modèle Lua, appeler la base dans un thread, puis créer, lire, modifier et supprimer des joueurs."
---

# Premier pas

Ce guide va te montrer comment utiliser OrvexORM de A à Z avec un exemple concret : **gérer les joueurs de ton serveur**.

## Le concept de "Model"

Un **modèle**, c'est comme un plan qui décrit une table de ta base de données.

Imagine ta table `users` dans MySQL. Elle a des colonnes : `identifier`, `money`, `job`. Le modèle, c'est la même chose mais en Lua :

```lua
local User = OrvexORM.model("users", {
    identifier = "string",   -- le type de la colonne
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

Décomposons ce code :

| Partie | Signification |
|---|---|
| `"users"` | Le nom de ta table dans MySQL |
| `identifier = "string"` | La colonne `identifier` contient du texte |
| `money = "number"` | La colonne `money` contient un nombre |
| `primaryKey = "identifier"` | La colonne qui identifie chaque joueur de façon unique |

:::info[C'est quoi une primaryKey ?]
La **primaryKey** (clé primaire), c'est la colonne qui permet d'identifier chaque ligne de façon unique. Pour les joueurs FiveM, c'est souvent `identifier` (le license du joueur). Pour d'autres tables, ça peut être `id` (un numéro qui augmente tout seul).

Si tu ne mets pas de `primaryKey`, OrvexORM utilisera `id` par défaut.
:::

---

## Async et threads

Chaque appel qui touche la base (`create`, `find`, `update`, `query():get()`, `sync()`, `migrate()`, `transaction`...) **attend la réponse de MySQL** : il suspend (*yield*) la coroutine FiveM courante jusqu'au résultat. Il doit donc tourner dans un contexte qui peut être suspendu :

| Contexte | Appels à l'ORM ? |
|---|---|
| `Citizen.CreateThread(function() ... end)` / `CreateThread` | Oui |
| Handler `AddEventHandler` / `RegisterNetEvent` | Oui |
| Callback de `RegisterCommand` | Oui |
| Niveau supérieur d'un fichier (`server.lua` chargé par le manifest) | **Non** |
| Définir un modèle, une relation, un scope ou un hook (`OrvexORM.model`, `User.hasMany`...) | Oui partout : aucune requête |

Hors thread, l'appel échoue avec un message explicite :

```
[OrvexORM] database calls yield and must run inside Citizen.CreateThread, an event handler or another thread (...)
```

### Le schéma d'un script serveur

```lua title="server.lua"
-- 1. Niveau supérieur : seulement des définitions (aucune requête)
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

local ready = false

-- 2. Un thread de démarrage : migrations / sync une seule fois, avant le reste
CreateThread(function()
    OrvexORM.migrate()   -- ou User.sync()
    ready = true
end)

-- 3. Les handlers utilisent les modèles
RegisterNetEvent("monScript:getMoney", function()
    local src = source
    if not ready then return end
    local player = User.find({ identifier = GetPlayerIdentifierByType(src, "license") })
    TriggerClientEvent("monScript:money", src, player and player.money or 0)
end)
```

:::tip[Ordre migrations / premières requêtes]
Les threads tournent en parallèle : un handler peut s'exécuter avant la fin de `migrate()`. Si tes handlers ont besoin des tables, attends la fin des migrations (un drapeau comme `ready` ci-dessus, ou fais tes migrations dans une ressource démarrée avant).
:::

:::caution[playerConnecting]
`playerConnecting` laisse le joueur entrer dès que le handler cède la main, sauf si tu utilises les **deferrals**. Pour lire la base pendant la connexion :

```lua
AddEventHandler("playerConnecting", function(name, setKickReason, deferrals)
    local src = source
    deferrals.defer()
    Wait(0)                       -- obligatoire avant d'utiliser les deferrals
    deferrals.update("Chargement de ton profil...")

    local license = GetPlayerIdentifierByType(src, "license")
    local player = User.findOrCreate({ identifier = license }, { money = 500 })

    deferrals.done()              -- ou deferrals.done("raison") pour refuser
end)
```
:::

Dans la suite de la documentation, les extraits de code supposent qu'ils tournent dans un de ces contextes.

---

## Créer un joueur

Pour ajouter un nouveau joueur dans la base de données :

```lua
local player = User.create({
    identifier = "license:abc123",
    money      = 500,
    job        = "unemployed",
})

print(player.identifier)  -- "license:abc123"
print(player.money)        -- 500
print(player.job)          -- "unemployed"
```

Ce code génère automatiquement cette requête SQL :

```sql
INSERT INTO users (identifier, job, money) VALUES (?, ?, ?)
```

Tu n'as pas besoin de l'écrire toi-même !

---

## Chercher un joueur

Pour retrouver un joueur qui existe déjà :

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    print("Joueur trouve ! Il a " .. player.money .. "$")
else
    print("Joueur introuvable")
end
```

:::tip[Toujours vérifier si le joueur existe]
`User.find()` retourne `nil` si aucun joueur ne correspond. Pense toujours à vérifier avec `if player then` avant d'utiliser le résultat.
:::

---

## Modifier un joueur

Une fois que tu as trouvé un joueur, tu peux le modifier :

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    player:update({ money = 1000, job = "police" })
    print(player.money)  -- 1000 (la valeur est aussi mise à jour localement)
end
```

:::caution[Attention à la syntaxe]
Remarque le `:` (deux-points) dans `player:update()`. C'est parce que `update` est une méthode d'**instance** — elle s'applique à un joueur spécifique qu'on a déjà trouvé.

- `player:update()` = modifier CE joueur (avec `:`)
- `User.update()` = modifier des joueurs par condition (avec `.`)

On verra la différence plus en détail dans la page [CRUD](/docs/guides/crud).
:::

---

## Supprimer un joueur

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    player:delete()
    print("Joueur supprime !")
end
```

---

## Exemple complet

Voici un exemple réaliste pour un serveur FiveM — un système qui sauvegarde l'argent d'un joueur quand il se déconnecte :

```lua
-- server.lua

-- Définir le modèle (niveau supérieur : aucune requête)
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

-- Créer la table au démarrage, dans un thread
CreateThread(function()
    User.sync()
end)

-- Quand un joueur se connecte (deferrals : la connexion attend la base)
AddEventHandler("playerConnecting", function(name, setKickReason, deferrals)
    local src = source
    deferrals.defer()
    Wait(0)

    local identifier = GetPlayerIdentifierByType(src, "license")

    -- Chercher ou créer le joueur
    local player, created = User.findOrCreate(
        { identifier = identifier },
        { money = 500, job = "unemployed" }
    )

    if created then
        print("Nouveau joueur cree : " .. identifier)
    else
        print("Joueur existant : " .. identifier .. " avec " .. player.money .. "$")
    end
    deferrals.done()
end)

-- Quand un joueur se déconnecte, sauvegarder son argent
AddEventHandler("playerDropped", function()
    local src = source
    local identifier = GetPlayerIdentifierByType(src, "license")
    local currentMoney = GetPlayerMoney(src) -- ta fonction pour récupérer l'argent

    User.update({ money = currentMoney }, { identifier = identifier })
    print("Argent sauvegarde pour " .. identifier)
end)
```

---

## Et ensuite ?

Maintenant que tu connais les bases, tu peux explorer les guides :

| Guide | Description |
|---|---|
| **[Les Models](/docs/guides/models)** | Tout sur la création et la configuration des modèles |
| **[CRUD](/docs/guides/crud)** | Créer, lire, modifier, supprimer en détail |
| **[Query Builder](/docs/guides/query-builder)** | Requêtes avancées : filtres, tri, pagination, jointures |
| **[Relations](/docs/guides/relations)** | Lier des tables entre elles (véhicules d'un joueur, etc.) |
| **[Migrations](/docs/guides/migrations)** | Créer tes tables automatiquement ou gérer l'évolution de ta BDD |
| **[Transactions](/docs/guides/transactions)** | Exécuter plusieurs requêtes de manière atomique (avec auto-commit) |
| **[Cache](/docs/guides/cache)** | Réduire les requêtes SQL avec un cache TTL |
| **[JSON](/docs/guides/json-columns)** | Stocker des tables Lua en JSON automatiquement |
| **[Studio](/docs/guides/studio)** | Interface web pour visualiser et gérer ta base de données |
| **[Conventions de l'API](/docs/api/model#conventions)** | Valeurs de retour, erreurs, ordre des arguments |
