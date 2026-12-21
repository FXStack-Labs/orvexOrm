---
sidebar_position: 1
title: "Module ORM : API principale — ORM Lua FiveM"
sidebar_label: "ORM"
description: "Référence du module principal d'OrvexORM pour FiveM : model, transaction, cache, migrations, SQL brut, introspection, connexion, transactions interactives et adaptateur en Lua."
---

# ORM

Le module principal, point d'entrée de la librairie.

```lua
-- OrvexORM est une table globale, dans orvexorm et dans chaque ressource
-- qui inclut server_script '@orvexorm/lib/import.lua'
print(OrvexORM.version)  -- version lue dans le fxmanifest.lua d'orvexorm
```

:::info[Async]
Toutes les fonctions qui touchent la base (`ready`, `ping`, `transaction`, `interactive`, `migrate`, `rollback`, `raw`, `rawExec`, `rawSingle`, `rawScalar`, `seed` selon son contenu, `introspect`, `fromTable`) attendent la réponse de la base : appelle-les depuis un thread, un event ou une commande. Voir [Async et threads](/docs/getting-started#async-et-threads). `model`, `enableCache`, `debug`, `setAdapter`, `getAdapter`, `dialect`, `serverInfo`, `stats`, `onShutdown`, `binary`, `migrations` et `schema` ne font aucune requête.
:::

---

## `ORM.model(tableName, fields, opts?)`

Crée un nouveau modèle lié à une table de la base.

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `tableName` | `string` | Oui | Nom de la table |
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
| `invalidates` | `string[]` | `nil` | Autres tables qu'une écriture sur ce modèle peut changer (clé étrangère en cascade, trigger) : leur cache est vidé avec celui du modèle (voir [Cache](/docs/guides/cache#tables-modifiées-par-une-clé-étrangère)) |

### Types de champs disponibles

| Type | Description |
|---|---|
| `"string"` | Texte, comparé sans casse sur les trois bases |
| `"exact_string"` | Texte comparé avec sa casse (jetons, licences, hachages) |
| `"number"` | Nombre |
| `"float"` | Nombre décimal |
| `"boolean"` | Vrai/faux |
| `"json"` | Table Lua convertie en JSON automatiquement |
| `"date"` | Date (`"2024-03-15"`) |
| `"datetime"` | Date et heure (`"2024-03-15 14:30:00"`) |
| `"timestamp"` | Horodatage (`"2024-03-15 14:30:00"`) |
| `"auto"` | Détection automatique (table → JSON, chaîne JSON → table) |

Un autre type (une faute de frappe comme `"int"` ou `"text"`) lève une erreur dès la définition du modèle : `[OrvexORM] Field 'x': unknown type 'int' (supported: string, exact_string, number, float, boolean, json, auto, date, datetime, timestamp)`.

Les champs `date`, `datetime` et `timestamp` sont décodés à chaque lecture d'une instance (`pluck`, `min` et `max` rendent la valeur du pilote telle quelle) : si le pilote renvoie un nombre (epoch en millisecondes, ou en secondes pour un pilote personnalisé), le modèle le convertit en chaîne `"AAAA-MM-JJ"` ou `"AAAA-MM-JJ HH:MM:SS"`, en heure locale du serveur, identique à la valeur stockée. Une chaîne reste telle quelle. `created_at`, `updated_at` et `deleted_at` sont décodés aussi. Une valeur lue peut donc être réécrite telle quelle.

Une limite demeure : un nombre compris entre -10¹¹ et 10¹¹ est lu comme des secondes. Avec le pilote intégré, qui renvoie toujours des millisecondes, une date comprise entre le 31 octobre 1966 et le 3 mars 1973 est donc mal décodée par les modèles : ils la changent en une autre date. La valeur brute d'`OrvexORM.raw`, de `pluck`, de `min` et de `max` reste juste.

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

- Mode callback : `boolean, boolean, string?, OrvexDbError?` — `success` (`true` si la transaction a réussi), `partiallyCommitted` (`true` si un commit non atomique en échec a appliqué une partie des requêtes), `cause` (la raison de l'échec, quand l'adaptateur la connaît) et `err` (l'erreur typée de la requête en échec, avec le pilote intégré ou un pilote perso qui en lève une, `allowNonAtomicTransactions` compris). Une requête en échec donne `false` ; une panne de la base ou un `COMMIT_UNKNOWN` lève une erreur typée (voir [commit](/docs/guides/transactions#txcommit--boolean)).
- Mode builder : `OrvexTransaction` — Un objet transaction avec les méthodes `insert`, `update`, `delete`, `upsert`, `addRaw`, `getQueries`, `commit`

Après un commit réussi, le cache global est invalidé pour chaque table écrite.

---

## `ORM.interactive(fn, opts?)`

Ouvre une transaction sur une connexion réservée : `fn(tx)` lit, décide puis écrit, et le `COMMIT` part à la fin de la fonction. Détails, limites et exemples : [Transactions interactives](/docs/guides/transactions#transactions-interactives).

```lua
local ok, result = OrvexORM.interactive(function(tx)
    local Accounts = tx:model(Account)
    local acc = Accounts.query():where("owner", id):lockForUpdate():first()
    if acc.balance < price then error("solde insuffisant", 0) end
    Accounts.update({ balance = acc.balance - price }, { owner = id })
    return acc.balance - price
end, { timeoutMs = 5000 })
```

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `fn` | `function(tx)` | Oui | Corps de la transaction. `tx:query(sql, params, opts)`, `tx:model(Model)`, `tx:isOpen()` |
| `opts.isolation` | `string` | Non | `READ UNCOMMITTED`, `READ COMMITTED`, `REPEATABLE READ` ou `SERIALIZABLE` |
| `opts.readOnly` | `boolean` | Non | Refuse toute écriture |
| `opts.timeoutMs` | `integer` | Non | Délai maximal, plafonné par `orvex_transaction_timeout` (30 s par défaut) |
| `opts.retries` | `integer` | Non | De 0 à 10, 0 par défaut. Relance `fn` dans une nouvelle session après un `DEADLOCK` ou un `SERIALIZATION_FAILURE`, jamais après une autre erreur ni après une erreur levée par une requête que `fn` lance hors de `tx`. Ce que `fn` fait hors de `tx`, écritures comprises, est refait : voir [Options](/docs/guides/transactions#options) |

### Retour

`true` et la valeur renvoyée par `fn` une fois le commit fait, ou `false` et la cause (erreur Lua ou [erreur typée](/docs/guides/errors)) quand rien n'a été écrit. Une connexion perdue pendant le `COMMIT` **lève** `COMMIT_UNKNOWN`. Un appel imbriqué, une `fn` absente ou des options invalides lèvent aussi une erreur.

---

## `ORM.ready(timeoutMs?)`

Attend que la base réponde, vérifie que le pilote parle le dialecte de la chaîne de connexion, et garde ses informations. Appelle-la dans un thread avant la première migration. Elle lève une [erreur typée](/docs/guides/errors) si la base reste injoignable (`CONNECT_TIMEOUT`, `AUTH_FAILED`, `TLS_REQUIRED`, `CONFIG_INVALID`...).

```lua
CreateThread(function()
    local info = OrvexORM.ready()
    print(info.dialect, info.flavor, info.serverVersion, info.tls)
    OrvexORM.migrate()
end)
```

| Paramètre | Type | Défaut | Description |
|---|---|---|---|
| `timeoutMs` | `number` | `orvex_boot_wait_ms` + 5 s | Attente maximale, en millisecondes (arrondie à la milliseconde supérieure ; doit être finie) |

Retour : `{ version, dialect, flavor, serverVersion, ready, tls, limits, game }`. `flavor` vaut `"mysql"`, `"mariadb"` ou `"postgres"`. `game` reprend la convar `gamename` du serveur : `"gta5"` sur FiveM, `"rdr3"` sur RedM. L'adaptateur par défaut apprend alors le moteur réel, dont le DDL a besoin (MariaDB avant 10.5.2, par exemple).

---

## `ORM.dialect()`

Renvoie `"mysql"` (MySQL et MariaDB) ou `"postgres"`, d'après le début de la chaîne de connexion. Aucune requête n'est envoyée : utilisable au niveau supérieur d'un script.

---

## `ORM.serverInfo()`

Renvoie les informations gardées par le dernier `ORM.ready()` réussi, ou `nil` s'il n'a pas encore réussi.

---

## `ORM.stats()`

Renvoie les statistiques du pilote de l'adaptateur par défaut : pool, transactions interactives, compteurs, erreurs par code, latences et temps passé en base par ressource. Le détail des champs est dans [Surveiller le pilote](/docs/guides/connection#surveiller-le-pilote). La réponse est déjà prête : aucune requête, aucune attente, tu peux l'appeler hors d'un thread.

```lua
local stats = OrvexORM.stats()
print(stats.pool.busy, stats.pool.waiting, stats.latency.queries.recent.p95Ms)
```

On n'y trouve ni SQL ni paramètre. Si tu as installé avec `ORM.setAdapter` un adaptateur dont le pilote n'a pas de `:stats()`, l'appel lève `[OrvexORM] ORM.stats(): the default adapter's driver has no :stats()`.

---

## `ORM.ping()`

Fait un aller-retour avec la base sur une connexion du pool (`COM_PING` sur MySQL et MariaDB, un message `Sync` sur PostgreSQL) et renvoie `{ latencyMs }`. L'appel attend la réponse : lance-le depuis un thread.

```lua
CreateThread(function()
    local ok, result = pcall(OrvexORM.ping)
    if ok then
        print(("base joignable en %.1f ms"):format(result.latencyMs))
    else
        print("base injoignable : " .. tostring(result.code))
    end
end)
```

Si la base ne répond pas, il lève une erreur typée (`CONNECT_TIMEOUT`, `POOL_TIMEOUT`...), comme n'importe quelle requête : voir [Erreurs](/docs/guides/errors). Avec un adaptateur dont le pilote n'a pas de `:ping()`, il lève `[OrvexORM] ORM.ping(): the default adapter's driver has no :ping()`.

---

## `ORM.onShutdown(fn, opts?)`

Lance `fn` quand txAdmin annonce l'arrêt du serveur (`txAdmin:events:serverShuttingDown`), une seule fois, dans son propre thread : `fn` peut donc interroger la base. Seul compte l'événement envoyé par la ressource de txAdmin, `monitor` ; le même événement envoyé par une autre ressource ne lance rien. Sans txAdmin, `fn` ne tourne jamais. L'appel lui-même ne fait aucune requête et ne renvoie rien.

```lua
OrvexORM.onShutdown(function(info)
    -- info.delayMs : le délai laissé par txAdmin avant de tuer le processus
    -- info.budgetMs : le temps dans lequel ce callback doit finir
    savePlayers()
end, { budgetMs = 3000 })
```

| Option | Type | Description |
|---|---|---|
| `budgetMs` | `integer` | Temps dans lequel le callback doit finir, plafonné à 80 % du délai annoncé pour que l'avertissement tombe avant l'arrêt. 80 % du délai par défaut |

L'ORM ne peut pas interrompre un callback en retard : s'il tourne encore à la fin de son budget, un avertissement donne le budget, le délai et la ressource. Un délai de 0 donne un budget de 0, sans avertissement. Un callback enregistré après l'annonce tourne tout de suite, dans son propre thread, avec dans `info.delayMs` le temps qui reste avant l'arrêt et un budget calculé sur ce temps ; s'il ne reste plus rien, il tourne quand même et un avertissement signale qu'il arrive trop tard. Un callback qui lève une erreur est logué avec sa cause et n'empêche pas les autres de tourner. Rien n'est refusé ni retenu pendant le délai, et rien n'est garanti après : sauvegarde plutôt sur les annonces de redémarrage qu'à la dernière seconde, voir [Arrêt du serveur avec txAdmin](/docs/guides/connection#arrêt-du-serveur-avec-txadmin).

---

## `ORM.binary(bytes)`

Enveloppe une chaîne d'octets à écrire dans une colonne binaire (`BLOB`, `bytea`). Les octets bruts ne traversent pas le pont FiveM intacts : la valeur part encodée et le pilote la décode. À la lecture, une colonne binaire revient en chaîne Lua.

```lua
Avatar.create({ owner = id, image = OrvexORM.binary(pngBytes) })
OrvexORM.rawExec("UPDATE avatars SET image = ? WHERE owner = ?", { OrvexORM.binary(pngBytes), id })
```

Seule une valeur créée par `ORM.binary` dans ta ressource est lue comme binaire : une table de même forme venue d'un client est refusée.

Le codage et le décodage se font en Lua, sur le thread principal : compte environ 40 ms par Mio à l'écriture et 55 ms par Mio à la lecture. Un avatar de 300 Kio coûte ainsi environ 12 ms à l'écriture et 16 ms à chaque lecture ; au-delà de quelques Mio, garde le fichier hors de la base et n'y stocke que son chemin.

---

## `ORM.enableCache(opts?)`

Active le cache global avec un TTL optionnel. Le cache global garde au plus **1000 entrées** ; au-delà, les moins récemment lues sont évincées (LRU). Un résultat de plus de **5000 lignes** n'est pas mis en cache. Pour d'autres limites (`maxEntries`, `maxRows`), donne à un modèle son propre cache (`opts.cache`, voir [Cache](/docs/guides/cache#un-cache-par-modèle)).

### Paramètres

| Option | Type | Défaut | Description |
|---|---|---|---|
| `ttl` | `number` | `60` | Durée de vie en secondes |

Un `ttl` qui n'est pas un nombre (une chaîne lue avec `GetConvar`, par exemple) lève `[OrvexORM] ORM.enableCache: ttl must be a number of seconds`.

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
-- Un pilote qui journalise chaque requête avant de la passer au pilote intégré
local inner = OrvexDriver.new()
local MyDriver = {}
MyDriver.__index = MyDriver

function MyDriver:execute(sql, params)   -- lignes d'une lecture
    print("[sql] " .. OrvexLogger.excerpt(sql)) -- 80 caractères, mots de passe masqués
    return inner:execute(sql, params)
end

function MyDriver:scalar(sql, params)    -- INSERT : id inséré ; UPDATE / DELETE : lignes trouvées
    return inner:scalar(sql, params)
end

function MyDriver:run(sql, params, opts) -- résultat complet (rows, affectedRows, insertId)
    return inner:run(sql, params, opts)
end

function MyDriver:transaction(queries)   -- { { query = "...", values = {...} }, ... }
    return inner:transaction(queries)
end

function MyDriver:dialectName()          -- "mysql" ou "postgres" : le dialecte de l'adaptateur
    return inner:dialectName()
end

OrvexORM.setAdapter(OrvexAdapter.new(setmetatable({}, MyDriver)))
```

### Contrat d'un driver

| Méthode | Obligatoire | Reçoit | Retourne |
|---|---|---|---|
| `driver:execute(sql, params)` | Oui | requête et tableau de paramètres | `table[]` : les lignes (`{}` si aucune) |
| `driver:scalar(sql, params)` | Oui | requête d'écriture | `INSERT` : l'id inséré ; `UPDATE`/`DELETE` : le nombre de lignes touchées (`number` ou `{ affectedRows = n }`) |
| `driver:run(sql, params, opts)` | Pour `adapter:run()` | requête, paramètres, options (`insertIdColumn`, `timeoutMs`...) | `{ rows, affectedRows, changedRows, insertId }` ; utilisé aussi par les écritures des modèles et les migrations |
| `driver:transaction(queries)` | Non | `{ { query, values }, ... }` | `boolean, boolean?, string?` : succès, commit partiel, cause |

Sans `transaction`, l'adaptateur **refuse** les transactions : `OrvexORM.transaction`, `createMany` avec plusieurs jeux de clés et `createWith` lèvent une erreur (`this driver has no :transaction(), so a transaction cannot be atomic`). Pour accepter quand même une exécution requête par requête, **non atomique**, active-la explicitement :

```lua
OrvexORM.setAdapter(OrvexAdapter.new(setmetatable({}, MyDriver), {
    allowNonAtomicTransactions = true,  -- une requête en échec n'annule pas les précédentes
}))
```

Dans ce mode, un échec retourne `false`. Si des requêtes étaient déjà passées avant l'échec (commit partiel), la transaction invalide quand même le cache de toutes les tables qu'elle touche (tout le cache pour une requête brute dont les tables sont inconnues) : aucune lecture ne peut servir de ligne périmée. La base, elle, garde ces modifications partielles. Les méthodes du driver peuvent *yield* (`Citizen.Await`).

Le pilote livré est `OrvexDriver` : l'adaptateur par défaut est `OrvexAdapter.new(OrvexDriver.new())`, voir [Connexion et TLS](/docs/guides/connection). Un pilote personnalisé dont la requête a pu s'appliquer malgré l'erreur (délai dépassé, commit incertain) doit lever `OrvexDriver.newError("QUERY_TIMEOUT", message)` ou `OrvexDriver.newError("COMMIT_UNKNOWN", message)` : avec une autre erreur, une migration en échec libère sa réservation. Sans `dialectName`, et sans `{ dialect = "postgres" }` passé à `OrvexAdapter.new`, l'adaptateur parle `mysql` : seul `OrvexDriver` lit la chaîne de connexion.

---

## `ORM.getAdapter()`

Renvoie l'adaptateur par défaut : celui du pilote intégré, ou celui que `ORM.setAdapter` a mis à sa place. Son dialecte est dans `adapter.dialect` (`quoteId`, `listTablesQuery`, `columnsQuery`…). Le Studio l'utilise pour parler la langue de la base. Aucune requête n'est envoyée.

L'adaptateur et son dialecte se lisent, ils ne se modifient pas. Pour changer d'adaptateur, passe par [`ORM.setAdapter`](#ormsetadapteradapter).

```lua
local adapter = OrvexORM.getAdapter()
print(adapter.dialect.name) -- "mysql" ou "postgres"
```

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

:::caution[DDL non transactionnel sur MySQL et MariaDB]
MySQL et MariaDB valident chaque `CREATE` / `ALTER` immédiatement : si une migration contient plusieurs requêtes et que la 3e échoue, les 2 premières restent appliquées. Corrige la base à la main ou écris des migrations d'une seule requête. Sur PostgreSQL, les requêtes d'une migration partent dans une seule transaction (voir [Migrations](/docs/guides/migrations#quand-une-migration-échoue)).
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

Exécute une requête SQL brute et retourne les lignes (`{}` si aucune) d'une requête qui en produit (`SELECT`, `INSERT ... RETURNING`), et sinon la réponse d'écriture (`affectedRows`, `insertId`, `changedRows`). Les lignes sont des tables simples, pas des instances. Les dates y restent en millisecondes.

```lua
local rows = OrvexORM.raw("SELECT * FROM users WHERE money > ?", { 1000 })
```

Si la requête écrit (`INSERT`, `UPDATE`, `DELETE`...), le cache global est invalidé pour la table écrite, ou vidé entièrement quand la table ne peut pas être déterminée (jointures, sous-requêtes complexes). Les commentaires placés en tête de la requête sont ignorés pour le savoir.

`params` doit être une table, et chaque valeur une chaîne, un booléen ou un nombre fini. Les paramètres nommés (`{ ["@id"] = 1 }`) sont refusés : écris des `?` et passe un tableau. Une table ou une fonction en paramètre lèvent `[OrvexORM] ORM.raw() param <n>: the value must be a string, number or boolean, got table`, et `OrvexORM.NULL` lève `[OrvexORM] ORM.raw() param <n>: ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL` ; `NaN` et l'infini sont refusés avec un message `finite number`. Un tableau avec un trou (`{ 1, nil, 3 }`) lève `[OrvexORM] ORM.raw(): the params array has a nil hole`. Pour un `NULL`, écris-le directement dans le SQL (`SET job = NULL`). Les mêmes règles valent pour `ORM.rawExec`, `tx:addRaw` et les méthodes brutes du query builder.

---

## `ORM.rawExec(sql, params?)`

Exécute une requête SQL brute (INSERT/UPDATE/DELETE) et retourne l'id inséré pour un `INSERT`, le nombre de lignes trouvées pour un `UPDATE` / `DELETE`. Invalide le cache global comme `ORM.raw`.

Sur PostgreSQL, un `INSERT` ne renvoie d'id qu'avec `RETURNING` : `OrvexORM.rawExec("INSERT INTO logs (msg) VALUES (?) RETURNING id", { msg })` renvoie la première colonne de la ligne, et sans `RETURNING` l'appel renvoie `nil`. Le SQL brut n'est pas traduit d'une base à l'autre : voir [Bases de données](/docs/guides/databases#sql-brut).

```lua
local affected = OrvexORM.rawExec("UPDATE users SET money = money + ? WHERE job = ?", { 100, "police" })
print(affected .. " policier(s) payé(s)")
```

---

## `ORM.rawSingle(sql, params?)`

Exécute une requête SQL brute et renvoie sa première ligne, ou `nil` si elle n'en renvoie aucune. Une écriture ne renvoie pas de ligne : l'appel renvoie donc `nil` aussi. La ligne est une table simple, comme avec `ORM.raw` : une colonne `NULL` y est une clé absente.

```lua
local user = OrvexORM.rawSingle("SELECT * FROM users WHERE identifier = ?", { identifier })
if user then print(user.name) end
```

Ajoute un `LIMIT 1` quand la requête peut trouver plusieurs lignes : la base n'en envoie alors qu'une. Les paramètres et le cache suivent les règles de `ORM.raw` ; une erreur de paramètre nomme `ORM.rawSingle()`.

---

## `ORM.rawScalar(sql, params?)`

Exécute une requête SQL brute et renvoie la première colonne de sa première ligne, dans l'ordre du `SELECT`. Renvoie `nil` s'il n'y a pas de ligne ou si la valeur est `NULL`.

```lua
local count = OrvexORM.rawScalar("SELECT COUNT(*) FROM users WHERE job = ?", { "police" })
local money = OrvexORM.rawScalar("SELECT money FROM users WHERE identifier = ?", { identifier })
```

La première colonne se lit dans les noms de colonnes que renvoie le pilote. Le pilote fourni les renvoie toujours. Un adaptateur posé par `ORM.setAdapter` (ou le pilote d'un `Adapter.new`) doit avoir un `:run()` qui les renvoie, sinon l'appel lève `[OrvexORM] ORM.rawScalar() needs :run() on the default adapter...` avant d'envoyer quoi que ce soit ou `[OrvexORM] ORM.rawScalar(): the driver did not return the column names...`. Dans ce cas, passe par `ORM.rawSingle` et lis la colonne par son nom. Les paramètres et le cache suivent les règles de `ORM.raw`.

La ligne est indexée par nom de colonne : la première colonne doit donc porter un nom à elle. Dans `SELECT a.id, b.id FROM a JOIN b ...`, les deux colonnes s'appellent `id` et la ligne ne garde qu'une des deux valeurs. L'appel lève alors `[OrvexORM] ORM.rawScalar(): the first column "id" is not the only one with that name...`. Donne-lui un alias : `SELECT a.id AS aid, b.id ...`.

Le SQL brut n'est pas traduit d'une base à l'autre : voir [Bases de données](/docs/guides/databases#sql-brut).

---

## `ORM.NULL`

Valeur à écrire pour mettre une colonne à `NULL` SQL. Une valeur `nil` disparaît de la table Lua et n'est donc jamais envoyée ; `ORM.NULL` est envoyée.

```lua
User.update({ job = OrvexORM.NULL }, { identifier = "license:abc" })
-- UPDATE `users` SET `job` = NULL WHERE `identifier` = ?

player:update({ gang = OrvexORM.NULL })   -- player.gang vaut ensuite nil
```

- Acceptée dans les données d'écriture : `create`, `createMany`, `update`, `updateWhere`, `upsert`, `instance:update()`, `tx:insert`, `tx:update` et `tx:upsert`. Elle produit `NULL` dans le `VALUES` ou `` `col` = NULL `` dans le `SET`, sans paramètre lié, quel que soit le type du champ (`json` compris).
- Sur l'instance, la clé devient `nil`.
- **Refusée dans un `where`** (erreur `ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL`) : utilise `whereNull()` / `whereNotNull()`. Refusée aussi dans les paramètres bruts (`ORM.raw`, `whereRaw`, `tx:addRaw`...) et sur `deleted_at`.
- C'est une valeur unique en lecture seule : `OrvexORM.NULL.x = 1` lève `[OrvexORM] ORM.NULL is read-only`. `OrvexHelpers.isNull(value)` dit si une valeur est `ORM.NULL`.

---

## `ORM.escapeLike(text)`

Échappe `!`, `%` et `_` en les faisant précéder de `!`, pour qu'un texte venu d'un joueur soit cherché tel quel dans un motif `LIKE` :

```lua
local search = "100%"
User.query():whereLike("name", "%" .. OrvexORM.escapeLike(search) .. "%"):get()
-- motif : %100!%%  (le % du joueur n'est plus un joker)
```

Retourne une chaîne. Un argument qui n'est pas une chaîne lève `[OrvexORM] escapeLike(): expected a string, got <type>`.

`whereLike` et `OrvexORM.op("LIKE")` déclarent `!` comme caractère d'échappement (`ESCAPE '!'`), quel que soit le mode SQL du serveur. Dans un `whereRaw`, écris-le toi-même : `whereRaw("name LIKE ? ESCAPE '!'", { motif })`.

---

## `ORM.debug(enabled)`

Active ou désactive le mode debug. Une fois activé, il affiche toutes les requêtes SQL dans la console.

```lua
OrvexORM.debug(true)   -- Active les logs SQL
OrvexORM.debug(false)  -- Désactive les logs
```

Chaque ligne contient le SQL et le nombre de paramètres, jamais leurs valeurs.

Dès qu'elle est renseignée, la convar `orvex_debug` passe avant `ORM.debug()` : `true` active le mode debug dans toutes les ressources, `false` le coupe partout, et une liste séparée par des virgules (`set orvex_debug "esx_core,my_shop"`) ne l'active que dans les ressources listées. Vide (le défaut), chaque ressource suit son propre `ORM.debug()`. L'ORM relit la convar au plus une fois par seconde : un changement s'applique sans redémarrage. Voir [les convars](/docs/guides/connection#les-convars).

---

## `OrvexLogger.setSink(sink)`

Envoie les lignes du journal de l'ORM à une fonction plutôt qu'à la console.

```lua
OrvexLogger.setSink(function(line, fields)
    if fields.level == "error" or fields.level == "warn" then
        print(line) -- ou envoie-la à ton service de logs
    end
end)
```

- `line` est la ligne JSON que la console aurait affichée.
- `fields` est la table que cette ligne encode, avec les mêmes champs : `level`, `message`, `timestamp`, `service` et le contexte de la ligne (`sql`, `resource`, `durationMs`...). Les mots de passe et les jetons y sont déjà masqués, et `dbMessage` en est retiré.

Chaque ressource fait tourner sa propre copie de l'ORM : `setSink` ne capte que les lignes de la ressource qui l'appelle. Si la fonction lève une erreur, la ligne part dans la console. `OrvexLogger.setSink(nil)` renvoie les lignes vers la console.

Pour regrouper les erreurs de base de toutes les ressources au même endroit, écoute l'[événement `orvexorm:error`](/docs/guides/errors#événement-derreur).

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

Analyse une table existante et retourne sa définition de champs et sa clé primaire. La lecture passe par `information_schema`, avec le nom de table envoyé en paramètre lié, dans le dialecte de l'adaptateur (MySQL, MariaDB ou PostgreSQL).

### Paramètres

| Paramètre | Type | Requis | Description |
|---|---|---|---|
| `tableName` | `string` | Oui | Nom de la table à analyser |
| `adapter` | `OrvexAdapter` | Non | Adaptateur personnalisé |

### Retour

`table<string, OrvexFieldType>, string, OrvexIntrospection` : les champs détectés, la clé primaire (sa première colonne, `"id"` s'il n'y en a pas) et le détail :

| Champ | Description |
|---|---|
| `columns` | Colonnes normalisées (`OrvexColumnInfo` : `name`, `rawType`, `type`, `nullable`, `default`, `primary`, `autoIncrement`…), dans l'ordre de la table |
| `primaryKey` | Toutes les colonnes de la clé primaire, dans l'ordre des colonnes de la table (pas forcément celui de la clé) |
| `compositeKey` | `true` si la clé primaire a plusieurs colonnes |
| `caseSensitiveUnique` | PostgreSQL : colonnes texte couvertes par un index unique simple (sans `LOWER`). Cet index respecte la casse : ces colonnes reviennent en `"exact_string"`, pour que le modèle compare comme l'index. Toujours vide sur MySQL et MariaDB, où la collation suffit |

### Correspondance des types

| Type de la base | Type OrvexORM |
|---|---|
| `int`, `bigint`, `tinyint`, `smallint`, `mediumint`, `integer` | `"number"` |
| `float`, `double`, `decimal`, `real`, `numeric` | `"float"` |
| `varchar`, `char`, `text`, `enum`, `uuid`, `bytea`, `blob` | `"string"` |
| `varchar` en collation binaire (`utf8mb4_bin`), ou sous un index unique simple sur PostgreSQL | `"exact_string"` |
| `tinyint(1)` (signé ou non), `bit(1)`, `boolean` | `"boolean"` |
| `json`, `jsonb`, `LONGTEXT` avec `json_valid()` (MariaDB) | `"json"` |
| `date` | `"date"` |
| `datetime`, `timestamp` sans fuseau (PostgreSQL) | `"datetime"` |
| `timestamp` (MySQL), `timestamptz` | `"timestamp"` |

Tout autre type (`time`, `year`…) devient `"string"`.

### Exemple

```lua
local fields, pk, details = OrvexORM.introspect("users")
-- fields = { id = "number", name = "string", money = "number", ... }
-- pk = "id"
-- details.columns[1].rawType = "int(10) unsigned"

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

Une table à clé primaire composite est refusée sans `opts.primaryKey` : un modèle lit et écrit ses lignes par une seule colonne.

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
