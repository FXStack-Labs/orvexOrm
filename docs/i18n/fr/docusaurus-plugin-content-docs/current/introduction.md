---
sidebar_position: 1
slug: /introduction
title: "Introduction — ORM Lua pour serveurs FiveM et RedM"
sidebar_label: "Introduction"
description: "Découvre OrvexORM, un ORM Lua pour serveurs FiveM et RedM : définir un modèle, lire et écrire dans MySQL, MariaDB ou PostgreSQL sans écrire le SQL à la main, et les prérequis."
---

# Introduction

## C'est quoi OrvexORM ?

Sur un serveur FiveM ou RedM, il faut sans cesse enregistrer des données : l'argent d'un joueur, ses véhicules, son job…

Sans outil dédié, tu écris le **SQL** à la main, comme ceci :

```lua
-- Sans ORM : tu écris le SQL toi-même 😩
MySQL.prepare("SELECT * FROM users WHERE identifier = ?", { identifier }, function(result)
    -- ...
end)

MySQL.prepare("UPDATE users SET money = ? WHERE identifier = ?", { 1000, identifier }, function()
    -- ...
end)
```

C'est long, répétitif, et une faute dans la requête passe vite inaperçue.

Avec **OrvexORM**, le même travail tient en deux lignes :

```lua
-- Avec OrvexORM : c'est propre et lisible 😎
local player = User.find({ identifier = "license:abc" })
player:update({ money = 1000 })
```

**C'est tout.** Tu n'écris pas de SQL : OrvexORM le génère pour toi.

---

## Pourquoi utiliser OrvexORM ?

| Sans ORM | Avec OrvexORM |
|---|---|
| Tu écris du SQL à la main | Le SQL est généré automatiquement |
| Risque de fautes dans les requêtes | Requêtes générées, valeurs passées en paramètres liés |
| Code long et difficile à lire | Code court et lisible |
| Pas de validation des données | Types vérifiés à chaque écriture par le modèle |
| Difficile à maintenir | Un modèle par table, plus simple à faire évoluer |

---

## Comment ça marche en 30 secondes ?

**Étape 1** : tu définis un « modèle », c'est-à-dire la description de ta table SQL en Lua :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
})
```

**Étape 2** : tu passes par ce modèle pour lire et écrire en base (dans un event, une commande ou un `CreateThread` : chaque appel attend la réponse de la base) :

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

Pas de SQL, et pas de callbacks imbriqués : chaque appel renvoie directement son résultat.

---

## Pré-requis

Pour utiliser OrvexORM, il te faut :

- un serveur **FiveM** ou **[RedM](https://redm.net/)** avec **FXServer 12913 ou plus récent** (il embarque Node 22) ;
- une base **MySQL 8.0+**, **MariaDB 10.4+** ou **PostgreSQL 14+**.

OrvexORM se connecte lui-même à la base, avec son propre pilote : aucune autre ressource de base de données n'est nécessaire. Tu indiques ta base dans une convar, et le même code Lua fonctionne sur les trois. La suite se passe sur la page [Installation](/docs/installation).
