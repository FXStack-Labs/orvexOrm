---
sidebar_position: 4
title: "Query Builder : méthodes et SQL — ORM Lua FiveM"
sidebar_label: "Builder (Query Builder)"
description: "Référence du Query Builder d'OrvexORM pour FiveM : conditions where, tris, jointures, agrégats, pagination et chunks, avec le SQL généré en Lua."
---

# Builder (Query Builder)

Le Query Builder te permet de construire des requêtes complexes en chaînant des méthodes. Tu l'obtiens avec `Model.query()`.

```lua
local builder = User.query()
```

:::info[Identifiants et valeurs]
- Les **valeurs** passent toujours par des paramètres `?` : jamais concaténées au SQL. Une valeur de condition (y compris les éléments de `IN` / `BETWEEN` et les curseurs `after` / `before`) doit être une chaîne, un booléen ou un nombre fini : une table, `NaN` ou l'infini lèvent une erreur. Voir [Valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client).
- Les **noms** de colonnes et de tables sont validés (lettres, chiffres, `_` et `.` uniquement, sans segment vide : `a..b`, `.a` ou `a.` sont refusés ; sinon `Invalid SQL identifier`) puis entourés de backticks : `` `group` ``, `` `users`.`money` ``. Les mots réservés de MySQL (`group`, `key`, `order`, `rank`...) sont donc utilisables comme noms de colonnes.
- Les opérateurs sont limités à `=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`, `LIKE`, `NOT LIKE`, `IN`, `NOT IN`, `BETWEEN`, `IS`, `IS NOT`.
- `:whereRaw()`, `:having()`, `:whereExists()`, `:whereInSub()` et `:whereNotInSub()` sont insérés **tels quels** : n'y mets jamais de données du joueur, passe-les en paramètres. `:whereIn()` / `:whereNotIn()` n'acceptent qu'un tableau, toujours lié en paramètres : une chaîne (par exemple un payload d'event client mal formé) lève une erreur au lieu d'être insérée comme sous-requête.

Un modèle avec `softDelete` ajoute le filtre `deleted_at IS NULL` comme une **contrainte** : elle est toujours combinée en `AND` devant tes conditions, qu'un `orWhere` ne peut pas contourner.
:::

---

## Méthodes chaînables

Toutes ces méthodes retournent le builder, ce qui permet de les chaîner.

### `:where(conditions)`

Ajoute une condition WHERE (reliée par AND).

**4 façons de l'utiliser :**

```lua
-- 1. Égalité simple (table)
:where({ job = "police" })

-- 2. Raccourci égalité (2 arguments, = implicite)
:where("job", "police")

-- 3. Avec opérateur (3 arguments), y compris IN / BETWEEN / IS
:where("money", ">", 1000)
:where("id", "IN", { 1, 2, 3 })
:where("money", "BETWEEN", { 500, 5000 })

-- 4. Opérateur dans la table, avec OrvexORM.op(opérateur, valeur)
:where({ money = OrvexORM.op(">", 1000) })
:where({ job = OrvexORM.op("LIKE", "%poli%") })
:where({ id = OrvexORM.op("IN", { 1, 2, 3 }) })
:where({ money = OrvexORM.op("BETWEEN", { 500, 5000 }) })
:where({ status = OrvexORM.op("!=", "banned") })
:where({ job = OrvexORM.op("IS", "NULL") })
:where({ job = OrvexORM.op("IS NOT", "NULL") })
```

:::caution[Pas de table ordinaire comme valeur]
Dans la forme table, seule une valeur créée par `OrvexORM.op` (alias `OrvexBuilder.op`) est lue comme un opérateur. Une table ordinaire, comme l'ancienne syntaxe `{ money = { ">", 1000 } }`, lève une erreur (`a plain table is not a value; build operator conditions with ORM.op(operator, value)`). Un client ne peut donc pas transformer une égalité en `LIKE '%'` en envoyant `{ "LIKE", "%" }` à la place d'une chaîne.
:::

:::tip[Raccourci 2 arguments]
`:where("job", "police")` est équivalent à `:where({ job = "police" })`. C'est plus court quand tu n'as qu'une seule condition.
:::

:::caution[Valeur `nil`]
`:where("job", nil)` ou `:where("job", "=", nil)` lève une erreur (`value is nil, use whereNull() / whereNotNull()`) au lieu de générer une condition silencieusement fausse. Utilise `:whereNull("job")`. Dans la forme table, une clé à `nil` n'existe pas en Lua et est donc ignorée.
:::

---

### `:orWhere(conditions)`

Ajoute une condition reliée par OR. Mêmes formes que `:where()`.

```lua
:where({ job = "police" })
:orWhere({ job = "medic" })
-- SQL: WHERE `job` = ? OR `job` = ?

-- Sur un modèle avec softDelete, tes conditions sont groupées après le filtre :
-- WHERE `deleted_at` IS NULL AND (`job` = ? OR `job` = ?)
```

:::caution[Priorité de AND / OR]
Tes conditions sont jointes dans l'ordre où tu les ajoutes, et MySQL évalue `AND` avant `OR` : `:where(a):where(b):orWhere(c)` donne `a AND b OR c`, c'est-à-dire `(a AND b) OR c`. Pour un autre groupement, écris-le avec `:whereRaw("(job = ? OR job = ?)", { "police", "medic" })`.
:::

---

### `:whereColumn(first, operator?, second)`

Compare deux colonnes (sans paramètre). Seuls les opérateurs de comparaison sont acceptés : `=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`. `IN`, `BETWEEN`, `LIKE` ou `IS` lèvent une erreur.

```lua
:whereColumn("updated_at", ">", "created_at")
:whereColumn("users.identifier", "vehicles.owner")  -- = implicite
```

---

### `:orderBy(column, direction?)`

Trie les résultats. Un seul tri à la fois : un nouvel appel remplace le précédent.

| Paramètre | Type | Défaut | Description |
|---|---|---|---|
| `column` | `string` | — | Colonne de tri |
| `direction` | `"ASC" \| "DESC"` | `"ASC"` | Sens du tri (insensible à la casse ; toute autre valeur lève une erreur) |

```lua
:orderBy("money", "DESC")
:orderBy("name")  -- ASC par défaut
```

---

### `:orderByDesc(column)`

Raccourci pour ORDER BY ... DESC.

```lua
:orderByDesc("money")
```

---

### `:orderByAsc(column)`

Raccourci pour ORDER BY ... ASC.

```lua
:orderByAsc("name")
```

---

### `:latest(column?)`

Trie par la colonne donnée en DESC. Défaut : `"created_at"`.

```lua
:latest()              -- ORDER BY created_at DESC
:latest("updated_at")  -- ORDER BY updated_at DESC
```

---

### `:oldest(column?)`

Trie par la colonne donnée en ASC. Défaut : `"created_at"`.

```lua
:oldest()  -- ORDER BY created_at ASC
```

---

### `:limit(n)`

Limite le nombre de résultats. `n` doit être un entier >= 0 (un nombre entier ou une chaîne numérique comme `"10"`) ; toute autre valeur lève une erreur, si bien qu'une saisie du joueur ne peut jamais atteindre le SQL.

```lua
:limit(10)
```

---

### `:offset(n)`

Saute les N premiers résultats (pour la pagination). Mêmes règles que `:limit()`. Fonctionne aussi sans `:limit()`.

```lua
:offset(20)
```

---

### `:select(columns)`

Spécifie les colonnes à sélectionner (défaut: `"*"`), sous forme de **chaîne** séparée par des virgules (alors que `opts.select` de `find` prend un tableau). Les noms simples (`money`, `users.money`, `users.*`) sont échappés ; les expressions (`COUNT(*) AS nb`, `SUM(money) AS total`) sont gardées telles quelles : ne construis jamais cette chaîne avec une saisie du joueur.

```lua
:select("identifier, money")
:select("users.*, profiles.bio")
:select("job, COUNT(*) AS nb")
```

---

### `:leftJoin(table, col1, col2)`

Ajoute un LEFT JOIN.

```lua
:select("users.*, profiles.bio")
:leftJoin("profiles", "profiles.user_id", "users.identifier")
```

---

### `:innerJoin(table, col1, col2)`

Ajoute un INNER JOIN.

```lua
:select("users.*, vehicles.plate")
:innerJoin("vehicles", "vehicles.owner_id", "users.identifier")
```

---

### `:rightJoin(table, col1, col2)`

Ajoute un RIGHT JOIN.

```lua
:select("vehicles.*, users.identifier AS owner_name")
:rightJoin("users", "users.identifier", "vehicles.owner_id")
```

:::caution[Sélection par défaut avec une jointure]
Sur une requête de modèle (`Model.query()`) avec une jointure, la sélection par défaut est `table.*` de la table du modèle, pas `*` : sinon une colonne de même nom de la table jointe (`id`...) écraserait la clé primaire de l'instance, et ses écritures viseraient une autre ligne. Les colonnes de la table jointe ne sont lues que si tu les listes avec `:select()`.
:::

---

### `:groupBy(columns)`

Regroupe les résultats.

```lua
:groupBy("job")
:groupBy("job, department")
```

---

### `:having(clause, ...params)`

Filtre les groupes (utilisé avec `groupBy`).

```lua
:having("COUNT(*) > ?", 5)
:having("SUM(money) > ?", 10000)
```

---

### `:distinct()`

Active `SELECT DISTINCT` sur la requête.

```lua
:distinct()
-- SQL: SELECT DISTINCT * FROM users ...
```

---

### `:whereNull(column)`

Filtre les lignes où la colonne est NULL.

```lua
:whereNull("deleted_at")
-- SQL: WHERE deleted_at IS NULL
```

---

### `:whereNotNull(column)`

Filtre les lignes où la colonne n'est pas NULL.

```lua
:whereNotNull("email")
-- SQL: WHERE email IS NOT NULL
```

---

### `:whereIn(column, values)`

Filtre avec une liste de valeurs, liées en paramètres. Une liste vide lève une erreur (`whereIn requires a non-empty array`) : teste `#values > 0` avant d'appeler. Tout autre type qu'un tableau lève une erreur : pour une sous-requête, utilise `:whereInSub()`. La liste est limitée à `OrvexBuilder.MAX_IN_VALUES` valeurs (10 000 par défaut) : au-delà, une erreur est levée avant tout envoi.

```lua
:whereIn("job", { "police", "medic", "fire" })
-- SQL: WHERE job IN (?, ?, ?)
```

---

### `:whereNotIn(column, values)`

Filtre avec NOT IN (tableau uniquement, comme `:whereIn()`).

```lua
:whereNotIn("id", { 1, 2, 3 })
-- SQL: WHERE id NOT IN (?, ?, ?)
```

---

### `:whereInSub(column, subSQL, params?)`

Filtre avec une sous-requête IN. `subSQL` est inséré tel quel : passe les valeurs dans `params`.

```lua
:whereInSub("id", "SELECT user_id FROM active_users WHERE last_login > ?", { "2024-01-01" })
-- SQL: WHERE id IN (SELECT user_id FROM active_users WHERE last_login > ?)
```

---

### `:whereNotInSub(column, subSQL, params?)`

Filtre avec une sous-requête NOT IN.

```lua
:whereNotInSub("id", "SELECT user_id FROM banned_users")
-- SQL: WHERE id NOT IN (SELECT user_id FROM banned_users)
```

---

### `:whereBetween(column, min, max)`

Raccourci pour BETWEEN.

```lua
:whereBetween("money", 500, 5000)
-- SQL: WHERE money BETWEEN ? AND ?
```

---

### `:whereNotBetween(column, min, max)`

Raccourci pour NOT BETWEEN.

```lua
:whereNotBetween("money", 0, 100)
-- SQL: WHERE money NOT BETWEEN ? AND ?
```

---

### `:whereLike(column, pattern)`

Raccourci pour LIKE.

```lua
:whereLike("name", "%john%")
-- SQL: WHERE name LIKE ?
```

---

### `:whereExists(subSQL, params?)`

Filtre avec `WHERE EXISTS` (sous-requête).

```lua
:whereExists("SELECT 1 FROM vehicles WHERE vehicles.owner_id = users.id")
-- SQL: WHERE EXISTS (SELECT 1 FROM vehicles WHERE vehicles.owner_id = users.id)
```

---

### `:whereRaw(clause, params?)`

Ajoute une clause SQL libre, entourée de parenthèses et combinée en AND avec les autres conditions.

```lua
:whereRaw("money > ? OR job = ?", { 1000, "police" })
-- SQL: WHERE (money > ? OR job = ?)

:whereRaw("LOWER(name) = ?", { "john" })
-- SQL: WHERE (LOWER(name) = ?)
```

:::caution[Injection SQL]
Passe **toujours** les valeurs via `params`, jamais par concaténation de chaîne. `:whereRaw("name = '" .. input .. "'")` est une porte ouverte à l'injection SQL.
:::

---

### `:after(column, value, direction?)`

Pagination par curseur : récupère les lignes après une valeur donnée, et trie sur la colonne. `direction` vaut `"ASC"` (défaut) ou `"DESC"` ; en `DESC`, "après" signifie "plus petit".

```lua
-- Récupérer les 10 joueurs après l'ID 50
User.query():after("id", 50):limit(10):get()
-- SQL: WHERE `id` > ? ORDER BY `id` ASC LIMIT 10

User.query():after("id", 50, "DESC"):limit(10):get()
-- SQL: WHERE `id` < ? ORDER BY `id` DESC LIMIT 10
```

---

### `:before(column, value, direction?)`

Pagination par curseur : récupère les lignes avant une valeur donnée.

```lua
User.query():before("id", 50):limit(10):get()
-- SQL: WHERE `id` < ? ORDER BY `id` ASC LIMIT 10
```

---

## Méthodes terminales

Ces méthodes **exécutent** la requête et retournent un résultat. Elles attendent la base : appelle-les depuis un thread, un event ou une commande ([Async et threads](/docs/getting-started#async-et-threads)).

### `:get()` → `OrvexInstance[]`

Exécute la requête et retourne toutes les lignes.

```lua
local results = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :get()
```

---

### `:first()` → `OrvexInstance | nil`

Exécute la requête et retourne la première ligne (ajoute automatiquement `LIMIT 1`).

```lua
local richest = User.query()
    :orderBy("money", "DESC")
    :first()
```

---

### `:count()` → `integer`

Compte les lignes que la requête retournerait, en ignorant `orderBy`, `limit` et `offset`. Avec `:distinct()`, `:groupBy()` ou `:having()`, la requête est comptée comme une table dérivée : `count()` retourne le nombre de lignes distinctes ou de groupes, pas le nombre de lignes brutes. Avec la sélection par défaut, la table dérivée sélectionne les colonnes du `groupBy`, ou sinon `table.*` de la table principale, pour éviter les noms de colonnes en double d'une jointure.

```lua
local nb = User.query()
    :where({ job = "police" })
    :count()
```

---

### `:sum(column)` → `number`

Additionne les valeurs d'une colonne.

```lua
local total = User.query()
    :where({ job = "police" })
    :sum("money")
```

---

### `:avg(column)` → `number`

Calcule la moyenne.

```lua
local avg = User.query():avg("money")
```

---

### `:min(column)` → `any`

Retourne la valeur minimale.

```lua
local min = User.query():min("money")
```

---

### `:max(column)` → `any`

Retourne la valeur maximale.

```lua
local max = User.query():max("money")
```

---

### `:pluck(column)` → `any[]`

Retourne un tableau des valeurs d'une seule colonne. Une colonne qualifiée (`"users.job"`) fonctionne aussi.

```lua
local jobs = User.query():pluck("job")
-- { "police", "medic", "firefighter" }
```

---

### `:exists()` → `boolean`

Vérifie si au moins une ligne correspond. Ne charge pas les données.

```lua
local hasCops = User.query():where("job", "police"):exists()
```

---

### `:chunk(size, callback)`

Traite les résultats par lots avec `LIMIT` / `OFFSET`, pour éviter de tout charger en mémoire. La callback reçoit `(rows, chunkIndex)` ; retourner `false` arrête le parcours. Les lots ne sont pas mis en cache. Un `:limit(n)` posé sur le builder borne le nombre total de lignes parcourues, et le parcours commence à son `:offset()`.

```lua
User.query():chunk(100, function(rows, chunkIndex)
    -- traiter le lot...
    return false -- retourner false pour arrêter
end)
```

:::caution[Préfère `chunkById` sur les grosses tables]
Avec `OFFSET`, MySQL relit toutes les lignes précédentes à chaque lot : le coût grandit avec la table. Et si la callback modifie les lignes de façon qu'elles ne correspondent plus au filtre (ou les supprime), les lots suivants **sautent des lignes**.
:::

---

### `:chunkById(size, callback, column?)`

Traite par lots en pagination **keyset** : `WHERE column > dernierCle ORDER BY column LIMIT size`. Coût constant par lot quelle que soit la taille de la table, et aucune ligne sautée si la callback modifie ou supprime les lignes du lot.

| Paramètre | Type | Défaut | Description |
|---|---|---|---|
| `size` | `integer` | — | Taille d'un lot (>= 1) |
| `callback` | `function(rows, chunkIndex)` | — | Retourner `false` arrête le parcours |
| `column` | `string` | `"id"` | Colonne **unique** et présente dans les colonnes sélectionnées (souvent la clé primaire) |

```lua
User.query():where("job", "police"):chunkById(200, function(cops)
    for _, cop in ipairs(cops) do cop:update({ money = 0 }) end
end, "identifier")
```

Le tri du builder est remplacé par celui de `column`. Un `:limit(n)` posé sur le builder borne le nombre total de lignes parcourues ; `:offset()` est refusé (une page keyset ne saute pas de lignes : filtre avec `:where(column, ">", cle)`).

---

### `:paginate(page, perPage?)` → `table`

Pagine les résultats automatiquement (2 requêtes : un `count()` et la page). Retourne un objet avec les données et les métadonnées de pagination. Le total est juste aussi avec `distinct`, `groupBy` et `having`. `page` et `perPage` doivent être des entiers >= 1 ; une page si grande que l'`OFFSET` déborderait lève une erreur. `perPage` est limité à `OrvexBuilder.MAX_PER_PAGE` (1000 par défaut) : une valeur venue d'un joueur ne peut pas faire charger une table entière.

| Paramètre | Type | Défaut | Description |
|---|---|---|---|
| `page` | `integer` | — | Numéro de la page (commence à 1) |
| `perPage` | `integer` | `15` | Nombre d'éléments par page |

```lua
local page = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :paginate(2, 10)

-- page.data     → OrvexInstance[] (les résultats)
-- page.total    → nombre total d'enregistrements
-- page.page     → 2
-- page.perPage  → 10
-- page.lastPage → ceil(total / perPage)
```

---

### `:toSQL()` → `string, table`

Retourne le SQL généré et les paramètres **sans exécuter** la requête.

```lua
local sql, params = User.query()
    :where({ job = "police" })
    :where("money", ">", 500)
    :toSQL()

print(sql)     -- SELECT * FROM `users` WHERE `job` = ? AND `money` > ?
print(params)  -- { "police", 500 }
```

---

### `:clone()` → `OrvexBuilder`

Retourne une copie indépendante du builder : les conditions ajoutées à la copie n'affectent pas l'original.

```lua
local cops = User.query():where("job", "police")
local richCops = cops:clone():where("money", ">", 10000)
print(cops:count(), richCops:count())
```

---

## Exemples complets

### Classement avec pagination

```lua
-- Page 2 du top des joueurs (10 par page)
local page2 = User.query()
    :where("money", ">", 0)
    :orderBy("money", "DESC")
    :limit(10)
    :offset(10)
    :get()
```

### Statistiques par job

```lua
local stats = User.query()
    :select("job, COUNT(*) as nb, AVG(money) as avg_money")
    :groupBy("job")
    :having("COUNT(*) >= ?", 2)
    :orderBy("avg_money", "DESC")
    :get()
```

### Joueurs avec profil (jointure)

```lua
local players = User.query()
    :select("users.*, profiles.bio, profiles.avatar")
    :leftJoin("profiles", "profiles.user_id", "users.identifier")
    :where({ job = OrvexORM.op("IN", { "police", "medic" }) })
    :where({ money = OrvexORM.op("BETWEEN", { 1000, 50000 }) })
    :orderBy("money", "DESC")
    :limit(20)
    :get()
```
