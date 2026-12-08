---
sidebar_position: 8
title: "Cache des requêtes — ORM Lua FiveM"
sidebar_label: "Cache"
description: "Active le cache des requêtes d'OrvexORM sur FiveM : TTL, éviction LRU, invalidation automatique après écriture, statistiques et cache par modèle."
---

# Cache

Le **cache** stocke les résultats de requêtes en mémoire pour éviter les allers-retours inutiles avec la base de données. Si tu cherches le même joueur 10 fois en une seconde, la base n'est interrogée qu'une fois.

## Activer le cache

Par défaut, le cache est **désactivé**. Pour l'activer :

```lua
-- Activer avec un TTL de 60 secondes (durée de vie des données en cache)
OrvexORM.enableCache({ ttl = 60 })
```

Le **TTL** (Time To Live) est la durée en secondes pendant laquelle une donnée reste en cache avant d'être considérée comme périmée.

Le cache global garde au plus **1000 entrées**. Quand il est plein, l'entrée **la moins récemment lue** est évincée (LRU). Les entrées expirées sont purgées au fil des écritures, au plus une fois par TTL : la mémoire ne grossit pas indéfiniment. Un résultat de plus de **5000 lignes** n'est pas mis en cache (option `maxRows` d'un [cache par modèle](#un-cache-par-modèle)) : une grosse lecture ne peut pas occuper la mémoire à elle seule. Le cache est aussi borné en taille : **64 Mio** par cache, estimés à partir des lignes (en-têtes de tables, champs, texte des chaînes). Au-delà, les entrées les moins récemment lues partent, et un résultat plus gros que ce budget n'est pas mis en cache. L'estimation majore plutôt la mémoire réelle. Elle coûte un parcours des lignes à chaque mise en cache.

:::info[Un cache par ressource]
Le cache vit dans la mémoire de la ressource. Avec `@orvexorm/lib/import.lua`, chaque ressource a **son propre** cache : `enableCache()` dans la ressource A n'active rien dans la ressource B, et une écriture faite par B n'invalide pas le cache de A. Si plusieurs ressources (ou un autre script, ou un outil comme HeidiSQL) écrivent dans les mêmes tables, garde un TTL court ou laisse le cache désactivé pour ces modèles.
:::

## Comment ça marche

### Sans cache

```lua
-- Chaque appel interroge la base de données
local p1 = User.find({ identifier = "license:abc" })  -- → requête SQL
local p2 = User.find({ identifier = "license:abc" })  -- → requête SQL (encore)
local p3 = User.find({ identifier = "license:abc" })  -- → requête SQL (encore)
-- = 3 requêtes SQL
```

### Avec cache

```lua
OrvexORM.enableCache({ ttl = 30 })

local p1 = User.find({ identifier = "license:abc" })  -- → requête SQL (cache miss)
local p2 = User.find({ identifier = "license:abc" })  -- → cache (pas de SQL !)
local p3 = User.find({ identifier = "license:abc" })  -- → cache (pas de SQL !)
-- = 1 seule requête SQL
```

## Invalidation automatique

Dès que tu modifies des données, le cache est **invalidé automatiquement** : tu n'as rien à gérer.

```lua
local player = User.find({ identifier = "license:abc" })  -- cache miss → SQL
local player = User.find({ identifier = "license:abc" })  -- cache hit

-- Modification → le cache de la table "users" est vidé
User.update({ money = 1000 }, { identifier = "license:abc" })

local player = User.find({ identifier = "license:abc" })  -- cache miss → SQL (données fraîches)
```

Les opérations qui invalident le cache :

| Opération | Invalide le cache ? |
|---|---|
| `create()`, `createMany()`, `createWith()` | Oui |
| `upsert()` | Oui |
| `update()` / `updateWhere()` (classe et instance) | Oui |
| `delete()`, `forceDelete()`, `restore()` (classe et instance) | Oui |
| `increment()` / `decrement()` | Oui |
| `attach()` / `detach()` | Oui (table pivot) |
| `OrvexORM.transaction` / `tx:commit()` | Oui, pour chaque table écrite, **après** un commit réussi |
| `OrvexORM.raw()` / `rawExec()` qui écrit | Oui : la table écrite, ou **tout** le cache si elle ne peut pas être déterminée |
| `find()` / `findAll()` | Non (lecture seule) |
| `query():get()` | Non (lecture seule) |

L'invalidation est **exacte** : écrire dans `users` ne vide que les entrées qui lisent `users` (y compris via une jointure ou une sous-requête), pas celles de `users_logs`. Elle ne coûte que le nombre d'entrées de cette table. Un nom qualifié ou entre backticks (`` `users` ``, `db.users`, `` `db`.`users` ``) correspond à la même table `users`. Une lecture avec une liste de tables séparées par des virgules (`FROM users, vehicles`) est invalidée par **toute** écriture, faute de pouvoir lister ses tables à coup sûr.

### Tables modifiées par une clé étrangère

Une clé étrangère `ON DELETE CASCADE` (le défaut des migrations) ou `SET NULL`, ou un trigger modifie d'autres tables que celle écrite. L'ORM invalide ces tables quand il connaît le lien :

- une relation `belongsTo` déclarée sur l'enfant, ou `hasOne` / `hasMany` sur le parent : écrire dans le parent vide aussi le cache de l'enfant ;
- `belongsToMany` : écrire dans l'un des deux modèles vide aussi la table pivot ;
- `opts.invalidates` : les autres tables qu'une écriture sur ce modèle peut changer.

```lua
local Character = OrvexORM.model("characters", { id = "auto" }, {
    invalidates = { "character_logs" },  -- trigger ou clé étrangère sans modèle déclaré
})
```

Chaque adaptateur a ses propres clés de cache : deux modèles du même nom sur deux bases (`opts.adapter`) ne partagent jamais leurs lignes.

:::caution[Ce que le cache ne voit pas]
Une écriture faite **hors de cette ressource** (autre ressource, autre script SQL, Studio, outil externe) n'invalide rien : les lectures peuvent rester périmées jusqu'au TTL. Les transactions et `raw` n'invalident que le cache **global** : un modèle avec son propre `opts.cache` doit être vidé à la main (`Model.flushCache()`).

Un `SELECT` reste une lecture pour l'ORM, même quand il appelle une fonction qui écrit : `OrvexORM.raw("SELECT add_money(?, ?)", { id, 100 })` n'invalide rien, et `User.find` peut renvoyer l'ancien solde jusqu'au TTL. Après un tel appel, vide le cache des tables concernées (`User.flushCache()`, ou `OrvexORM.flushCache()`).
:::

## Gérer le cache manuellement

### Vider le cache d'un modèle

```lua
User.flushCache()
```

### Vider tout le cache

```lua
OrvexORM.flushCache()
```

### Désactiver le cache

```lua
OrvexORM.disableCache()  -- désactive et vide le cache global
```

### Consulter les statistiques

`OrvexORM.cacheStats()` te dit si ton cache est efficace :

```lua
local stats = OrvexORM.cacheStats()

print(stats.hits)     -- lectures servies depuis le cache
print(stats.misses)   -- lectures qui ont interrogé la base
print(stats.hitRate)  -- ratio hits / (hits + misses)
print(stats.entries)  -- nombre d'entrées actuellement en cache
print(stats.maxEntries) -- taille maximale (1000 pour le cache global)
print(stats.bytes)    -- taille estimée des entrées, en octets
print(stats.maxBytes) -- budget en octets (64 Mio par défaut)
```

:::tip[Interpréter le hitRate]
Un `hitRate` proche de 1 signifie que la plupart des lectures viennent du cache. S'il est très bas, ton TTL est peut-être trop court, ou tes requêtes sont trop variées pour bénéficier du cache.
:::

## Quel TTL choisir ?

| Situation | TTL recommandé |
|---|---|
| Données qui changent rarement (configs, rôles) | `300` (5 minutes) |
| Données qui changent souvent (argent, inventaire) | `10` - `30` secondes |
| Données en temps réel (position, santé) | Ne pas utiliser le cache |

:::caution[Attention au cache avec les données critiques]
Le cache peut retourner des données légèrement obsolètes (jusqu'au TTL). Pour des opérations critiques comme les transferts d'argent, mieux vaut ne **pas** mettre ces données en cache, ou utiliser un TTL très court.
:::

## Le cache avec le Query Builder

Le cache fonctionne aussi avec le Query Builder :

```lua
-- Cette requête est mise en cache
local cops = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :limit(10)
    :get()

-- Si la même requête est refaite dans le TTL, le cache est utilisé
local cops2 = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :limit(10)
    :get()
-- → pas de requête SQL, résultat identique depuis le cache
```

Les agrégations (`count`, `sum`, `avg`, `min`, `max`) sont aussi mises en cache. Les parcours `chunk` / `chunkById` ne le sont pas (ils évinceraient les entrées utiles).

Une requête dont un paramètre est une table, une fonction ou un userdata n'est **pas** mise en cache (sa clé ne serait pas fiable). Les paramètres sont distingués par leur type : `1` et `"1"`, ou `true` et `"true"`, donnent des entrées différentes. Les nombres à virgule sont gardés sans perte de précision dans la clé : deux flottants différents ne partagent jamais une entrée.

## Un cache par modèle

Un modèle peut avoir son propre cache, avec ses propres réglages, via l'option `cache`. La classe globale `OrvexCache` est disponible dans orvexorm et dans chaque ressource qui utilise `lib/import.lua` :

```lua
local Config = OrvexORM.model("server_config", { key = "string", value = "json" }, {
    primaryKey = "key",
    cache = OrvexCache.new({
        ttl = 300,          -- 5 minutes
        maxEntries = 200,   -- défaut : 1000
        maxRows = 500,      -- défaut : 5000
    }),
})
```

| Option de `OrvexCache.new` | Défaut | Description |
|---|---|---|
| `ttl` | `60` | Durée de vie en secondes |
| `maxEntries` | `1000` | Nombre maximal d'entrées (éviction LRU) |
| `maxRows` | `5000` | Nombre maximal de lignes d'un résultat mis en cache ; un résultat plus grand n'est pas mis en cache |
| `maxBytes` | `67108864` (64 Mio) | Taille estimée de toutes les entrées ; au-delà, éviction LRU. Un résultat plus gros que ce budget n'est pas mis en cache |
| `sweepInterval` | `ttl` (min. 1 s) | Intervalle minimal entre deux purges des entrées expirées |
| `enabled` | `true` | Un cache créé ainsi est **actif** dès sa création, même si le cache global est désactivé |

Ce cache n'est pas touché par `OrvexORM.enableCache`, `disableCache`, `flushCache` ni `cacheStats`. Utilise ses méthodes : `cache:setEnabled(bool)`, `cache:flush()`, `cache:stats()`, `cache:purgeExpired()` (retourne le nombre d'entrées supprimées), ou `Model.flushCache()`.

:::warning[Jointures et caches séparés]
Une écriture n'invalide que le cache **du modèle qui écrit**. Si le modèle A a son propre cache et qu'une de ses requêtes joint la table B (`A.query():join("b", ...)`, `whereHas`), le résultat est rangé dans le cache de A : une écriture faite via le modèle B (ou son cache) ne le purge pas, et A peut servir des lignes de B périmées jusqu'à l'expiration du `ttl`. Garde les modèles liés sur le même cache (le cache global par défaut), ou appelle `A.flushCache()` après avoir écrit dans B.
:::
