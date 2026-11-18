---
sidebar_position: 1
slug: /introduction
title: "Introduction — ORM Lua pour serveurs FiveM"
sidebar_label: "Introduction"
description: "Découvre OrvexORM, un ORM Lua pour serveurs FiveM : définir un modèle, lire et écrire dans MySQL sans écrire le SQL à la main, et les prérequis."
---

# Introduction

## C'est quoi OrvexORM ?

Quand tu fais un serveur FiveM, tu dois souvent sauvegarder des choses dans une base de données : l'argent d'un joueur, ses véhicules, son job, etc.

Normalement, pour faire ça, tu dois écrire du **SQL** à la main. Ça ressemble à ça :

```lua
-- Sans ORM : tu écris le SQL toi-même 😩
MySQL.prepare("SELECT * FROM users WHERE identifier = ?", { identifier }, function(result)
    -- ...
end)

MySQL.prepare("UPDATE users SET money = ? WHERE identifier = ?", { 1000, identifier }, function()
    -- ...
end)
```

C'est long, répétitif, et facile de faire des erreurs.

**OrvexORM** te permet de faire la même chose, mais de manière beaucoup plus simple :

```lua
-- Avec OrvexORM : c'est propre et lisible 😎
local player = User.find({ identifier = "license:abc" })
player:update({ money = 1000 })
```

**C'est tout.** Pas besoin d'écrire du SQL. OrvexORM le génère automatiquement pour toi.

---

## Pourquoi utiliser OrvexORM ?

| Sans ORM | Avec OrvexORM |
|---|---|
| Tu écris du SQL à la main | Le SQL est généré automatiquement |
| Risque de fautes dans les requêtes | Impossible de se tromper |
| Code long et difficile à lire | Code court et clair |
| Pas de validation des données | Les types sont vérifiés automatiquement |
| Difficile à maintenir | Facile à faire évoluer |

---

## Comment ça marche en 30 secondes ?

**Étape 1** : Tu définis un "modèle" (une représentation de ta table SQL) :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
})
```

**Étape 2** : Tu utilises ce modèle pour interagir avec la base de données (dans un event, une commande ou un `CreateThread` : chaque appel attend la réponse de MySQL) :

```lua
-- Créer un joueur
User.create({ identifier = "license:abc", money = 500, job = "unemployed" })

-- Chercher un joueur
local player = User.find({ identifier = "license:abc" })

-- Modifier son argent
player:update({ money = 1000 })

-- Supprimer le joueur
player:delete()
```

C'est aussi simple que ça. Pas de SQL, pas de callbacks compliqués.

---

## Pré-requis

Pour utiliser OrvexORM, tu as besoin de :

- Un serveur **FiveM** qui fonctionne
- **[oxmysql](https://github.com/overextended/oxmysql)** ou **[mysql-async](https://github.com/brouznouf/fivem-mysql-async)** installé et configuré
- Une base de données **MySQL** ou **MariaDB** connectée à ton serveur

OrvexORM utilise oxmysql s'il est démarré, sinon mysql-async (3.3+ pour les transactions), sans configuration. Passe à la page [Installation](/docs/installation).
