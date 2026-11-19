---
sidebar_position: 1
title: "Module ORM : API principale — ORM Lua FiveM"
sidebar_label: "ORM"
description: "Référence du module principal d'OrvexORM pour FiveM : model, transaction, cache, migrations, SQL brut, introspection et adaptateur MySQL en Lua."
---

# ORM

Le module principal, point d'entrée de la librairie.

```lua
-- OrvexORM est une table globale, dans orvexorm et dans chaque ressource
-- qui inclut server_script '@orvexorm/lib/import.lua'
print(OrvexORM.version)  -- version lue dans le fxmanifest.lua d'orvexorm
```

:::info[Async]
Toutes les fonctions qui touchent la base (`transaction`, `migrate`, `rollback`, `raw`, `rawExec`, `seed` selon son contenu, `introspect`, `fromTable`) attendent la réponse de MySQL : appelle-les depuis un thread, un event ou une commande. Voir [Async et threads](/docs/getting-started#async-et-threads). `model`, `enableCache`, `debug`, `setAdapter`, `migrations` et `schema` ne font aucune requête.
:::

---

## `ORM.model(tableName, fields, opts?)`

Crée un nouveau modèle lié à une table MySQL.

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `tableName` | `string` | Oui | Nom de la table MySQL |
| `fields` | `table` | Oui | Schéma : `{ colonne = "type", ... }` |
| `opts` | `table` | Non | Options (voir ci-dessous) |

### Options (`opts`)

| Option | Type | Défaut | Description |
|---|---|---|---|
| `primaryKey` | `string` | `"id"` | Nom de la colonne clé primaire |
| `timestamps` | `boolean` | `false` | Remplit `created_at` / `updated_at` ; ces colonnes sont acceptées même si elles ne sont pas dans `fields` |
| `softDelete` | `boolean` | `false` | `delete()` remplit `deleted_at` au lieu de supprimer ; les lectures et les écritures de classe excluent ces lignes |
| `allowManagedColumns` | `boolean` | `false` | Autorise `created_at` / `updated_at` dans les données de `create`, `createMany`, `upsert`, `update` (sinon erreur). `deleted_at` reste toujours refusé |
| `hooks` | `table` | `nil` | Un hook par événement : `{ beforeCreate = fn, afterBulkUpdate = fn, ... }` (voir [Hooks](/docs/api/model#hooks-lifecycle)) |
| `scopes` | `table` | `nil` | Filtres réutilisables : `{ rich = function(b) b:where(...) end }`, appelables comme `User.rich()` |
| `relations` | `function` | `nil` | `function(M) M.hasMany(...) end`, exécutée par `Model.applyRelations()` |
| `adapter` | `OrvexAdapter` | adaptateur par défaut | Adaptateur de ce modèle (autre base, driver de test...) |
| `cache` | `OrvexCache` | cache global | Cache propre à ce modèle (voir [Cache](/docs/guides/cache#un-cache-par-modèle)) |

### Types de champs disponibles

| Type | Description |
|---|---|
| `"string"` | Texte |
| `"number"` | Nombre |
| `"float"` | Nombre décimal |
| `"boolean"` | Vrai/faux |
| `"json"` | Table Lua convertie en JSON automatiquement |
| `"date"` | Date (`"2024-03-15"`) |
| `"datetime"` | Date et heure (`"2024-03-15 14:30:00"`) |
| `"timestamp"` | Horodatage (`"2024-03-15 14:30:00"`) |
| `"auto"` | Détection automatique (table → JSON, chaîne JSON → table) |

Un autre type (une faute de frappe comme `"int"` ou `"text"`) lève une erreur dès la définition du modèle : `Field 'x': unknown type 'int' (supported: string, number, boolean, json, auto, date, datetime, timestamp)`.

### Retour

`OrvexModel` — Un objet modèle avec toutes les méthodes CRUD, le query builder et les relations.

### Exemple

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
    position   = "json",
    metadata   = "auto",
}, { primaryKey = "identifier" })
```

---

## `ORM.transaction(fn, adapter?)` / `ORM.transaction(adapter?)`

Crée un nouveau builder de transaction, ou exécute une callback transactionnelle avec auto-commit. Seules les méthodes `tx:*` font partie de la transaction ; lis le [guide Transactions](/docs/guides/transactions) avant d'écrire une opération conditionnelle (transfert, achat).

### Mode callback (recommandé)

```lua
local success = OrvexORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:abc", money = 500 })
    tx:update("vehicles", { owner = "license:abc" }, { plate = "ABC123" })
end) -- auto-commit !
```

### Mode builder

```lua
local tx = OrvexORM.transaction()
tx:insert("users", { identifier = "license:abc", money = 500 })
tx:update("vehicles", { owner = "license:abc" }, { plate = "ABC123" })
local success = tx:commit()
```

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `fn` | `function` | Non | Callback qui reçoit le builder de transaction. Si elle est fournie, la transaction est validée automatiquement à la fin. Si elle lève une erreur, rien n'est envoyé et l'erreur remonte. |
| `adapter` | `OrvexAdapter` | Non | Adaptateur personnalisé (utilise le défaut sinon). En mode callback, c'est le **2e** argument : `ORM.transaction(fn, adapter)`. |

### Retour

- Mode callback : `boolean` — `true` si la transaction a réussi. Selon le driver, un échec peut aussi lever une erreur (voir [commit](/docs/guides/transactions#txcommit--boolean)).
- Mode builder : `OrvexTransaction` — Un objet transaction avec les méthodes `insert`, `update`, `delete`, `upsert`, `addRaw`, `getQueries`, `commit`

Après un commit réussi, le cache global est invalidé pour chaque table écrite.

---

## `ORM.enableCache(opts?)`

Active le cache global avec un TTL optionnel. Le cache global garde au plus **1000 entrées** ; au-delà, les moins récemment lues sont évincées (LRU). Un résultat de plus de **5000 lignes** n'est pas mis en cache. Pour d'autres limites (`maxEntries`, `maxRows`), donne à un modèle son propre cache (`opts.cache`, voir [Cache](/docs/guides/cache#un-cache-par-modèle)).

### Paramètres

| Option | Type | Défaut | Description |
|---|---|---|---|
| `ttl` | `number` | `60` | Durée de vie en secondes |

Le cache vit dans la ressource qui l'active : avec `lib/import.lua`, chaque ressource a le sien.

### Exemple

```lua
OrvexORM.enableCache({ ttl = 30 })
```

---

## `ORM.disableCache()`

Désactive et vide le cache global.

```lua
OrvexORM.disableCache()
```

---

## `ORM.flushCache()`

Vide toutes les entrées du cache sans le désactiver.

```lua
OrvexORM.flushCache()
```

---

## `ORM.cacheStats()`

Retourne les statistiques du cache global.

### Retour

| Champ | Type | Description |
|---|---|---|
| `hits` | `number` | Nombre de lectures servies depuis le cache |
| `misses` | `number` | Nombre de lectures qui ont interrogé la base |
| `hitRate` | `number` | Ratio hits / (hits + misses) |
| `entries` | `number` | Nombre d'entrées actuellement en cache |
| `maxEntries` | `number` | Taille maximale du cache (1000 pour le cache global) |

### Exemple

```lua
local stats = OrvexORM.cacheStats()
print(("Cache : %d hits, %d misses (%.0f%%), %d entrées")
    :format(stats.hits, stats.misses, stats.hitRate * 100, stats.entries))
```

---

## `ORM.setAdapter(adapter)`

Remplace l'adaptateur de base de données par défaut (utilisé par les modèles créés **après** l'appel, les transactions, `raw`, `rawExec` et les migrations). Un adaptateur se construit avec la classe globale `OrvexAdapter`, disponible dans orvexorm et dans chaque ressource qui utilise `lib/import.lua` : `OrvexAdapter.new(driver, opts?)`.

```lua
local MyDriver = {}
MyDriver.__index = MyDriver

function MyDriver:execute(sql, params)   -- SELECT : retourne une liste de lignes
    return exports.oxmysql:executeSync(sql, params) or {}
end

function MyDriver:scalar(sql, params)    -- INSERT : id inséré ; UPDATE / DELETE : lignes touchées
    if sql:match("^%s*[Ii][Nn][Ss][Ee][Rr][Tt]") then
        return exports.oxmysql:insertSync(sql, params)
    end
    return exports.oxmysql:updateSync(sql, params)
end

function MyDriver:transaction(queries)   -- optionnel : { { query = "...", values = {...} }, ... }
    return exports.oxmysql:transactionSync(queries) == true
end

OrvexORM.setAdapter(OrvexAdapter.new(setmetatable({}, MyDriver)))
```

### Contrat d'un driver

| Méthode | Obligatoire | Reçoit | Retourne |
|---|---|---|---|
| `driver:execute(sql, params)` | Oui | requête et tableau de paramètres | `table[]` : les lignes (`{}` si aucune) |
| `driver:scalar(sql, params)` | Oui | requête d'écriture | `INSERT` : l'id inséré ; `UPDATE`/`DELETE` : le nombre de lignes touchées (`number` ou `{ affectedRows = n }`) |
| `driver:transaction(queries)` | Non | `{ { query, values }, ... }` | `boolean` : `true` si tout a été appliqué |

Sans `transaction`, l'adaptateur **refuse** les transactions : `OrvexORM.transaction`, `createMany` avec plusieurs jeux de clés et `createWith` lèvent une erreur (`this driver has no :transaction(), so a transaction cannot be atomic`). Pour accepter quand même une exécution requête par requête, **non atomique**, active-la explicitement :

```lua
OrvexORM.setAdapter(OrvexAdapter.new(setmetatable({}, MyDriver), {
    allowNonAtomicTransactions = true,  -- une requête en échec n'annule pas les précédentes
}))
```

Dans ce mode, un échec retourne `false`. Si des requêtes étaient déjà passées avant l'échec (commit partiel), la transaction invalide quand même le cache de toutes les tables qu'elle touche (tout le cache pour une requête brute dont les tables sont inconnues) : aucune lecture ne peut servir de ligne périmée. La base, elle, garde ces modifications partielles. Les méthodes du driver peuvent *yield* (`Citizen.Await`).

Le driver livré est `OrvexMySQLDriver` (`OrvexAdapter.new(OrvexMySQLDriver.new())`), voir [Driver MySQL](/docs/installation#driver-mysql).

---

## `ORM.migrations(migrations)`

Enregistre une liste de migrations à appliquer.

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `migrations` | `table[]` | Oui | Liste de migrations avec `name`, `up`, `down` |

### Exemple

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
```

---

## `ORM.migrate(adapter?)`

Exécute toutes les migrations en attente, dans l'ordre, dans un nouveau lot enregistré au nom de la ressource qui appelle (`GetCurrentResourceName()`). Le nom d'une migration est **unique sur toute la base** : un nom déjà enregistré par une autre ressource lève une erreur avant toute exécution. Préfixe donc tes noms avec le nom de ta ressource (`"garage_001_create_vehicles"`). **À la première migration en échec**, elle n'est pas enregistrée, les suivantes ne sont pas lancées, et une erreur est levée : `[OrvexORM] Migration of migration '<nom>' failed (N migration(s) applied before it): <erreur du driver>`. Une requête pour laquelle le driver retourne `nil` compte comme un échec. Une migration appliquée dont la ligne de suivi ne peut pas être écrite lève aussi une erreur.

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `adapter` | `OrvexAdapter` | Non | Adaptateur personnalisé (utilise le défaut sinon) |

### Retour

`number` — Le nombre de migrations appliquées.

### Exemple

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.migrate)
    if ok then
        print(result .. " migration(s) appliquée(s)")
    else
        print("^1Migration en échec : " .. tostring(result) .. "^0")
    end
end)
```

:::caution[DDL non transactionnel]
MySQL valide chaque `CREATE` / `ALTER` immédiatement : si une migration contient plusieurs requêtes et que la 3e échoue, les 2 premières restent appliquées. Corrige la base à la main ou écris des migrations d'une seule requête.
:::

---

## `ORM.rollback(adapter?)`

Annule le dernier lot de migrations **de la ressource qui appelle** (la plus récente d'abord). Seules les migrations que cette ressource a enregistrées (`OrvexORM.migrations`) et appliquées sont annulées : `rollback()` ne touche jamais les migrations d'une autre ressource. Si un `down` échoue, sa migration reste enregistrée et une erreur est levée, comme pour `migrate()`.

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `adapter` | `OrvexAdapter` | Non | Adaptateur personnalisé (utilise le défaut sinon) |

### Retour

`number` — Le nombre de migrations annulées.

### Exemple

```lua
CreateThread(function()
    local count = OrvexORM.rollback()
    print(count .. " migration(s) annulée(s)")
end)
```

---

## `ORM.schema()`

Crée un `OrvexSchemaBuilder` autonome, le même objet que reçoivent les fonctions `up(schema)` et `down(schema)` d'une migration. Ses méthodes (`create`, `table`, `drop`, `dropIfExists`, `raw`) ne lancent aucune requête : elles collectent les instructions SQL, que `toSQL()` renvoie. Pratique pour relire le SQL d'une migration avant de l'appliquer.

### Retour

`OrvexSchemaBuilder` — Le builder de schéma. `toSQL()` renvoie une copie de la liste des instructions (`string[]`).

### Exemple

```lua
local schema = OrvexORM.schema()
schema:create("garages", function(t)
    t:id()
    t:string("name")
end)
schema:dropIfExists("old_garages")

for _, sql in ipairs(schema:toSQL()) do
    print(sql)  -- CREATE TABLE `garages` (...), puis DROP TABLE IF EXISTS `old_garages`
end
```

---

## `ORM.raw(sql, params?)`

Exécute une requête SQL brute (SELECT) et retourne les lignes (`{}` si aucune). Les lignes sont des tables simples, pas des instances.

```lua
local rows = OrvexORM.raw("SELECT * FROM users WHERE money > ?", { 1000 })
```

Si la requête écrit (`INSERT`, `UPDATE`, `DELETE`...), le cache global est invalidé pour la table écrite, ou vidé entièrement quand la table ne peut pas être déterminée (jointures, sous-requêtes complexes).

---

## `ORM.rawExec(sql, params?)`

Exécute une requête SQL brute (INSERT/UPDATE/DELETE) et retourne ce que le driver renvoie : l'id inséré pour un `INSERT`, le nombre de lignes touchées pour un `UPDATE` / `DELETE`. Invalide le cache global comme `ORM.raw`.

```lua
local affected = OrvexORM.rawExec("UPDATE users SET money = money + ? WHERE job = ?", { 100, "police" })
print(affected .. " policier(s) payé(s)")
```

---

## `ORM.debug(enabled)`

Active ou désactive le mode debug. Une fois activé, il affiche toutes les requêtes SQL dans la console.

```lua
OrvexORM.debug(true)   -- Active les logs SQL
OrvexORM.debug(false)  -- Désactive les logs
```

---

## `ORM.seed(fn)`

Exécute une fonction de seed qui remplit la base avec des données initiales.

```lua
CreateThread(function()
    OrvexORM.seed(function(orm)
        local User = orm.model("users", { identifier = "string", money = "number" })
        User.create({ identifier = "license:admin", money = 99999 })
        User.create({ identifier = "license:test", money = 500 })
    end)
end)
```

---

## `ORM.introspect(tableName, adapter?)`

Analyse une table MySQL existante et retourne sa définition de champs et sa clé primaire. Utilise `DESCRIBE` en interne.

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `tableName` | `string` | Oui | Nom de la table MySQL à analyser |
| `adapter` | `OrvexAdapter` | Non | Adaptateur personnalisé |

### Retour

`table<string, OrvexFieldType>, string` — Les champs détectés et le nom de la clé primaire.

### Mapping des types MySQL

| Type MySQL | Type OrvexORM |
|---|---|
| `int`, `bigint`, `tinyint`, `smallint`, `mediumint` | `"number"` |
| `float`, `double`, `decimal` | `"float"` |
| `varchar`, `char`, `text`, `enum` | `"string"` |
| `tinyint(1)` | `"boolean"` |
| `json` | `"json"` |
| `date` | `"date"` |
| `datetime` | `"datetime"` |
| `timestamp` | `"timestamp"` |

### Exemple

```lua
local fields, pk = OrvexORM.introspect("users")
-- fields = { id = "number", name = "string", money = "number", ... }
-- pk = "id"

-- Créer un modèle automatiquement
local User = OrvexORM.model("users", fields, { primaryKey = pk })
```

---

## `ORM.fromTable(tableName, opts?)`

Raccourci qui combine `introspect()` et `model()` : analyse la table et crée le modèle automatiquement.

```lua
local User = OrvexORM.fromTable("users")
-- Équivalent à :
-- local fields, pk = OrvexORM.introspect("users")
-- local User = OrvexORM.model("users", fields, { primaryKey = pk })
```

---

## `ORM.unpack()`

Retourne les fonctions les plus courantes pour éviter de répéter `OrvexORM.` partout.

### Retour

`function, function, function, function` — `model`, `raw`, `migrate`, `transaction` (types pour LuaLS : chaque fonction garde la signature de `OrvexORM.*`)

### Exemple

```lua
local model, raw, migrate, transaction = OrvexORM.unpack()

local User = model("users", { identifier = "string", money = "number" })

CreateThread(function()
    migrate()
    local rows = raw("SELECT * FROM logs")
end)
```
