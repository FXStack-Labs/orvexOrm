---
sidebar_position: 2
slug: /installation
title: "Installation sur un serveur FiveM — ORM Lua"
sidebar_label: "Installation"
description: "Installe OrvexORM sur ton serveur FiveM : prérequis oxmysql ou mysql-async, ordre de démarrage, détection du driver MySQL, import et création des tables."
---

# Installation

## Prérequis

- Un serveur **FiveM** fonctionnel
- **oxmysql** ou **mysql-async** installé et configuré (l'un des deux suffit)
- Une base de données **MySQL** ou **MariaDB**

:::info[Compatibilité]
OrvexORM choisit le driver MySQL tout seul, au premier appel. Le détail est dans [Driver MySQL](#driver-mysql).
:::

---

## Méthode 1 : GitHub Release (recommandée)

1. Télécharge la dernière release sur [GitHub Releases](https://github.com/slayercode1/orvexOrm/releases)
2. Extrais le dossier `orvexorm` dans ton dossier `resources/`
3. C'est tout !

```
ton-serveur/
└── resources/
    └── orvexorm/
        ├── core/*.lua
        ├── database/*.lua
        ├── utils/*.lua
        ├── lib/*.lua
        └── fxmanifest.lua
```

---

## Démarrer la ressource

```cfg title="server.cfg"
# Avec oxmysql :
ensure oxmysql
ensure orvexorm

# OU avec mysql-async :
ensure mysql-async
ensure orvexorm
```

:::caution[Important]
Ta librairie MySQL (`oxmysql` ou `mysql-async`) doit **toujours** être démarrée avant `orvexorm` : la détection a lieu au premier appel, et si aucune des deux ne tourne, l'appel échoue avec `[OrvexORM] No MySQL library found. Ensure oxmysql or mysql-async is started before orvexorm.`
:::

## Driver MySQL

Au premier appel, OrvexORM essaie, dans cet ordre (le premier trouvé gagne). La détection a lieu **dans chaque ressource qui importe l'ORM** : avec `lib/import.lua`, l'ORM s'exécute dans ta ressource et lit les globales de ta ressource.

| Ordre | Condition | Mode | Fonctions utilisées |
|---|---|---|---|
| 1 | Global `MySQL` d'oxmysql (`@oxmysql/lib/MySQL.lua` chargé dans la ressource) | `oxmysql_global` | `MySQL.query.await`, `MySQL.insert.await`, `MySQL.update.await`, `MySQL.transaction.await` |
| 2 | Global `MySQL.Async` (`@mysql-async/lib/MySQL.lua` chargé dans la ressource) | `mysql-async` | `MySQL.Async.fetchAll`, `execute`, `insert`, `transaction` |
| 3 | Ressource `oxmysql` démarrée | `oxmysql_export` | `exports.oxmysql:executeSync`, `insertSync`, `updateSync`, `transactionSync` |
| 4 | Ressource `mysql-async` démarrée | `mysql-async` | `exports['mysql-async']:mysql_fetch_all`, `mysql_execute`, `mysql_insert`, `mysql_transaction` |

C'est donc le `fxmanifest.lua` de ta ressource qui décide. S'il charge `@oxmysql/lib/MySQL.lua` avant `@orvexorm/lib/import.lua`, comme le font la plupart des ressources ESX et QBCore, ton instance de l'ORM passe en mode 1 (`oxmysql_global`). S'il charge `@mysql-async/lib/MySQL.lua`, elle passe en mode 2. Sinon, ce sont les **exports** (lignes 3 et 4) qui servent. Deux ressources peuvent donc utiliser deux modes différents. Si oxmysql et mysql-async sont démarrés tous les deux sans `MySQL.lua` chargé, **oxmysql est choisi**. Avec l'ancien `exports.orvexorm:lib()`, l'ORM tourne dans la ressource orvexorm, dont le `fxmanifest.lua` livré ne charge aucun `MySQL.lua` : ce sont alors les exports.

Bon à savoir :

- Les lectures passent par `MySQL.query` / `executeSync` (protocole texte), pas par `MySQL.prepare`, qui aplatit les résultats d'une seule ligne et interprète une table de paramètres comme un lot.
- En mode `oxmysql_global`, une erreur SQL lève une erreur Lua (la forme `.await` est utilisée). Dans les versions précédentes, le thread pouvait rester bloqué.
- **mysql-async 3.3 ou plus** est nécessaire pour les transactions : OrvexORM utilise sa transaction native (`MySQL.Async.transaction`), seule façon atomique sous mysql-async. Sur une version plus ancienne, `commit()` lève `atomic transactions need mysql-async >= 3.3` sans rien envoyer.
- Sous mysql-async, les requêtes qui commencent par `SELECT`, `SHOW`, `DESCRIBE` / `DESC`, `EXPLAIN` ou `CALL` (y compris un `(SELECT ...) UNION (SELECT ...)` entre parenthèses) passent par `fetchAll` et retournent des lignes. Les commentaires placés en tête (`/* ... */`, `-- ` suivi d'un espace, `#`) sont ignorés pour ce choix, sauf `/*! ... */`, que MySQL exécute. Un `WITH` suit la requête qui vient après ses CTE : `WITH ... SELECT` est une lecture, `WITH ... UPDATE` ou `WITH ... DELETE` une écriture ; si cette requête ne peut pas être repérée, le `WITH` reste traité comme une lecture. Une lecture pour laquelle mysql-async ne retourne rien (`nil`, la requête a échoué) lève une erreur au lieu d'être prise pour un résultat vide (et mise en cache comme tel).
- Sous mysql-async, une erreur SQL hors transaction peut ne jamais rappeler le callback (limite de mysql-async). Pour ne pas bloquer le thread indéfiniment, chaque requête mysql-async, transactions comprises, a un délai maximal fixé par le convar `orvex_query_timeout`, en millisecondes : 60000 par défaut, `0` ou une valeur négative le désactive. Le convar est relu à chaque requête. Passé ce délai, l'appel lève `[OrvexORM] query timed out after 60000 ms: <les 80 premiers caractères de la requête>`. Une réponse qui arrive plus tard est ignorée, mais la requête a pu s'exécuter côté MySQL : une écriture expirée n'est pas forcément annulée. Une migration dont le DDL dure plus longtemps échoue de la même façon (voir [Migrations](/docs/guides/migrations)) : augmente le convar avant de lancer une migration longue. Ce délai ne concerne pas oxmysql. Préfère oxmysql quand c'est possible.
- Tous les appels **attendent** la base : voir [Async et threads](/docs/getting-started#async-et-threads).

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
- Importer deux fois ne recharge rien. Inclus côté client (`shared_script`), le fichier ne fait rien : l'ORM est serveur uniquement.
- Si la ressource `orvexorm` est absente, l'import échoue avec un message qui demande d'ajouter `dependency 'orvexorm'`.

:::danger[N'utilise plus `exports.orvexorm:lib()`]
L'export existe encore pour la compatibilité, mais les exports FiveM passent par msgpack, qui **supprime les metatables** : les lignes renvoyées par `find`/`findAll`, les builders de `User.query()` et le `tx` des transactions arrivent **sans leurs méthodes** (`player:update` vaut `nil`). Le premier appel affiche un avertissement dans la console. Remplace-le par `server_script '@orvexorm/lib/import.lua'`.
:::

---

## Configuration de la base de données

Si ce n'est pas déjà fait, configure la connexion dans ton `server.cfg` :

```cfg title="server.cfg"
set mysql_connection_string "mysql://user:password@localhost/nom_de_ta_base?charset=utf8mb4"
```

Remplace :
- `user` par ton nom d'utilisateur MySQL
- `password` par ton mot de passe
- `nom_de_ta_base` par le nom de ta base de données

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
    -- Génère le modèle depuis la table MySQL existante (lance un DESCRIBE)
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
