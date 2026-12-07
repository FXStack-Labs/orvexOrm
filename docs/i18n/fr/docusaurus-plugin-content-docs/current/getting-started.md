---
sidebar_position: 3
slug: /getting-started
title: "Premiers pas — ORM Lua pour serveurs FiveM"
sidebar_label: "Premiers pas"
description: "Prends en main OrvexORM sur ton serveur FiveM : définir un modèle Lua, appeler la base dans un thread, puis créer, lire, modifier et supprimer des joueurs."
---

# Premiers pas

Ce guide parcourt OrvexORM de bout en bout sur un exemple concret : **gérer les joueurs de ton serveur**.

## Le concept de "Model"

Un **modèle**, c'est comme un plan qui décrit une table de ta base de données.

Imagine ta table `users` dans ta base. Elle a des colonnes : `identifier`, `money`, `job`. Le modèle décrit la même chose, en Lua :

```lua
local User = OrvexORM.model("users", {
    identifier = "string",   -- le type de la colonne
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

Dans le détail :

| Partie | Signification |
|---|---|
| `"users"` | Le nom de ta table dans la base |
| `identifier = "string"` | La colonne `identifier` contient du texte |
| `money = "number"` | La colonne `money` contient un nombre |
| `primaryKey = "identifier"` | La colonne qui identifie chaque joueur de façon unique |

:::info[C'est quoi une primaryKey ?]
La **primaryKey** (clé primaire), c'est la colonne qui permet d'identifier chaque ligne de façon unique. Pour les joueurs FiveM, c'est souvent `identifier` (la licence du joueur). Pour d'autres tables, ça peut être `id` (un numéro qui augmente tout seul).

Sans `primaryKey`, OrvexORM prend `id` par défaut.
:::

---

## Async et threads

Chaque appel qui touche la base (`create`, `find`, `update`, `query():get()`, `sync()`, `migrate()`, `transaction`...) **attend la réponse de la base** : il suspend (*yield*) la coroutine FiveM courante jusqu'au résultat. Il doit donc tourner dans un contexte qui peut être suspendu :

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
    OrvexORM.ready()     -- attend que la base réponde (lève une erreur sinon)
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
Les threads avancent en même temps : un handler peut s'exécuter avant la fin de `migrate()`. Si tes handlers ont besoin des tables, attends que les migrations soient terminées : un drapeau comme `ready` ci-dessus suffit. Tu peux aussi les lancer dans une ressource démarrée avant celle-ci.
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

Dans la suite de la documentation, on suppose que les extraits de code tournent dans l'un de ces contextes.

### Quand une requête échoue

Une requête qui échoue (doublon, base injoignable, délai dépassé...) **lève une erreur**. Cette erreur porte un code stable, le même sur MySQL, MariaDB et PostgreSQL : rattrape-la avec `pcall` et compare son code, jamais son texte.

```lua
local ok, err = pcall(User.create, { identifier = license, money = 500 })
if not ok and OrvexDriver.errorCode(err) == "UNIQUE_VIOLATION" then
    print("Ce joueur existe déjà")
end
```

La liste des codes est dans [Codes d'erreur](/docs/guides/errors).

---

## Créer un joueur

Pour ajouter un joueur dans la base :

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

OrvexORM écrit la requête SQL à ta place :

```sql
INSERT INTO users (identifier, job, money) VALUES (?, ?, ?)
```

---

## Chercher un joueur

Pour retrouver un joueur qui existe déjà :

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    print("Joueur trouvé ! Il a " .. player.money .. "$")
else
    print("Joueur introuvable")
end
```

:::tip[Toujours vérifier si le joueur existe]
`User.find()` retourne `nil` si aucun joueur ne correspond. Vérifie toujours le retour avec `if player then` avant de l'utiliser.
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
Remarque le `:` (deux-points) dans `player:update()`. Ici, `update` est une méthode d'**instance** : elle s'applique à un joueur précis, déjà trouvé.

- `player:update()` = modifier ce joueur-là (avec `:`)
- `User.update()` = modifier des joueurs par condition (avec `.`)

La page [CRUD](/docs/guides/crud) détaille la différence.
:::

---

## Supprimer un joueur

```lua
local player = User.find({ identifier = "license:abc123" })

if player then
    player:delete()
    print("Joueur supprimé !")
end
```

---

## Exemple complet

Un cas réaliste sur un serveur FiveM : le joueur est chargé (ou créé) à la connexion, et son argent est sauvegardé quand il se déconnecte.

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
    OrvexORM.ready()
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
        print("Nouveau joueur créé : " .. identifier)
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
    print("Argent sauvegardé pour " .. identifier)
end)
```

---

## Et ensuite ?

Les bases sont posées. Chaque guide approfondit ensuite un sujet :

| Guide | Description |
|---|---|
| **[Connexion et TLS](/docs/guides/connection)** | Chaîne de connexion, TLS, pool, délais et convars |
| **[Bases de données](/docs/guides/databases)** | MySQL, MariaDB et PostgreSQL : types renvoyés et écarts |
| **[Les Models](/docs/guides/models)** | Tout sur la création et la configuration des modèles |
| **[CRUD](/docs/guides/crud)** | Créer, lire, modifier, supprimer en détail |
| **[Query Builder](/docs/guides/query-builder)** | Requêtes avancées : filtres, tri, pagination, jointures |
| **[Relations](/docs/guides/relations)** | Lier des tables entre elles (véhicules d'un joueur, etc.) |
| **[Migrations](/docs/guides/migrations)** | Créer tes tables automatiquement ou faire évoluer ton schéma |
| **[Transactions](/docs/guides/transactions)** | Exécuter plusieurs requêtes de manière atomique, ou lire puis écrire dans une transaction interactive |
| **[Codes d'erreur](/docs/guides/errors)** | Rattraper une erreur et lire son code |
| **[Cache](/docs/guides/cache)** | Réduire les requêtes SQL avec un cache TTL |
| **[JSON](/docs/guides/json-columns)** | Stocker des tables Lua dans des colonnes JSON, sans conversion manuelle |
| **[Studio](/docs/guides/studio)** | Interface web pour visualiser et gérer ta base de données |
| **[Conventions de l'API](/docs/api/model#conventions)** | Valeurs de retour, erreurs, ordre des arguments |
