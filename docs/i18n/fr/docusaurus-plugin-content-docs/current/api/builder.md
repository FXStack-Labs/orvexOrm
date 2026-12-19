---
sidebar_position: 4
title: "Query Builder : méthodes et SQL — ORM Lua FiveM"
sidebar_label: "Builder (Query Builder)"
description: "Référence du Query Builder d'OrvexORM pour FiveM : conditions where, tris, jointures, agrégats, pagination et chunks, avec le SQL généré en Lua."
---

# Builder (Query Builder)

Le Query Builder construit une requête pas à pas, en chaînant des méthodes. Tu l'obtiens avec `Model.query()`.

```lua
local builder = User.query()
```

:::info[Identifiants et valeurs]
- Les **valeurs** passent toujours par des paramètres `?` : jamais concaténées au SQL. Une valeur de condition (y compris les éléments de `IN` / `BETWEEN` et les curseurs `after` / `before`) doit être une chaîne, un booléen ou un nombre fini : une table, `NaN` ou l'infini lèvent une erreur. Voir [Valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client).
- Les **noms** de colonnes et de tables sont validés (lettres, chiffres, `_` et `.` uniquement, sans segment vide : `a..b`, `.a` ou `a.` sont refusés ; sinon `Invalid SQL identifier`) puis entourés de backticks : `` `group` ``, `` `users`.`money` ``. Les mots réservés de MySQL (`group`, `key`, `order`, `rank`...) sont donc utilisables comme noms de colonnes.
- Les opérateurs sont limités à `=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`, `LIKE`, `NOT LIKE`, `IN`, `NOT IN`, `BETWEEN`, `IS`, `IS NOT`.
- `:whereRaw()`, `:having()`, `:orderByRaw()`, `:whereExists()`, `:whereInSub()` et `:whereNotInSub()` sont insérés **tels quels** : n'y mets jamais de données du joueur, passe-les en paramètres. Leurs paramètres sont contrôlés : chaque valeur doit être une chaîne, un booléen ou un nombre fini (une table, une fonction ou `nil` lèvent `[OrvexORM] <méthode> param <n>: the value must be a string, number or boolean, got <type>` ; `OrvexORM.NULL` lève `... ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL`), et un tableau avec un trou (`{ 1, nil, 3 }`) est refusé. `:groupBy()` et `:select()` gardent aussi telles quelles les entrées qui ne sont pas de simples noms de colonnes (expressions, fonctions) : ne leur passe jamais une valeur venue du client. `:whereIn()` / `:whereNotIn()` n'acceptent qu'un tableau, toujours lié en paramètres : une chaîne (par exemple un payload d'event client mal formé) lève une erreur au lieu d'être insérée comme sous-requête.

Un modèle avec `softDelete` ajoute le filtre `<table>.deleted_at IS NULL` (qualifié par sa table, pour qu'une table jointe qui a son propre `deleted_at` ne le rende pas ambigu) comme une **contrainte** : elle est toujours combinée en `AND` devant tes conditions, qu'un `orWhere` ne peut pas contourner.
:::

---

## Méthodes chaînables

Chacune de ces méthodes renvoie le builder : tu peux donc les enchaîner.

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
`:where("job", "police")` est équivalent à `:where({ job = "police" })`. Pratique quand tu n'as qu'une condition.
:::

:::caution[Valeur `nil`]
`:where("job", nil)` ou `:where("job", "=", nil)` lève une erreur (`value is nil, use whereNull() / whereNotNull()`) au lieu de générer une condition silencieusement fausse. Utilise `:whereNull("job")`. Dans la forme table, une clé à `nil` n'existe pas en Lua et est donc ignorée.
:::

---

### `:orWhere(conditions)`

Ajoute une condition reliée par OR. Mêmes formes que `:where()`. Dans la forme table, **chaque clé** est reliée par OR, dans l'ordre des clés : `:where("x", 1):orWhere({ a = 1, b = 2 })` donne `x = ? OR a = ? OR b = ?`, et non `x = ? OR (a = ? AND b = ?)`.

```lua
:where({ job = "police" })
:orWhere({ job = "medic" })
-- SQL: WHERE `job` = ? OR `job` = ?

-- Sur un modèle avec softDelete, tes conditions sont groupées après le filtre :
-- WHERE `users`.`deleted_at` IS NULL AND (`job` = ? OR `job` = ?)
```

:::caution[Priorité de AND / OR]
Tes conditions sont jointes dans l'ordre où tu les ajoutes, et MySQL évalue `AND` avant `OR` : `:where(a):where(b):orWhere(c)` donne `a AND b OR c`, c'est-à-dire `(a AND b) OR c`. Pour un autre groupement, écris-le avec `:whereRaw("(job = ? OR job = ?)", { "police", "medic" })`.
:::

---

### `:whereColumn(first, operator?, second)`

Compare deux colonnes entre elles, sans paramètre lié. Seuls les opérateurs de comparaison sont acceptés : `=`, `!=`, `<>`, `>`, `<`, `>=`, `<=`. `IN`, `BETWEEN`, `LIKE` ou `IS` lèvent une erreur.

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

### `:orderByRaw(sql, params?)`

Trie selon une expression que les autres méthodes de tri ne savent pas écrire : `FIELD()`, `CASE ... END`, plusieurs colonnes d'un coup. Les `?` de `sql` sont liés à `params`, après les paramètres du `WHERE` et du `HAVING`.

| Paramètre | Type | Défaut | Description |
|---|---|---|---|
| `sql` | `string` | — | Contenu du `ORDER BY`, envoyé tel quel |
| `params` | `any[]` | `{}` | Valeurs des `?`, contrôlées comme celles de `:whereRaw()` |

```lua
:orderByRaw("FIELD(status, ?, ?, ?)", { "open", "pending", "closed" })
:orderByRaw("money DESC, name ASC")
```

Comme les autres méthodes de tri, elle remplace le tri précédent, et un `:orderBy()` posé après la remplace. `:paginate()` et `:chunk()` la gardent et ajoutent la clé primaire derrière pour départager les égalités, sauf sur une requête groupée, `DISTINCT` ou avec `HAVING`, où elle reste seule. `:chunkById()`, `:after()` et `:before()` trient sur leur propre colonne et la remplacent. `:count()` et les agrégats l'ignorent, paramètres compris. `:exists()` l'ignore aussi, sauf si les lignes sont verrouillées par `:lockForUpdate()` : il garde alors le tri.

Le texte est inséré tel quel, sans traduction entre MySQL et PostgreSQL (`FIELD()` n'existe que sur MySQL et MariaDB) : ne le construis jamais à partir d'une saisie du joueur. Pour laisser un joueur choisir le tri, garde côté serveur une liste fixe de colonnes et appelle `:orderBy()`.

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

Saute les N premiers résultats, ce qui sert à paginer. Mêmes règles que `:limit()`. Fonctionne aussi sans `:limit()`.

```lua
:offset(20)
```

---

### `:select(columns)`

Choisit les colonnes à sélectionner (défaut : `"*"`), sous forme de **chaîne** séparée par des virgules (alors que `opts.select` de `find` prend un tableau). Les noms simples (`money`, `users.money`, `users.*`) sont échappés ; les expressions (`COUNT(*) AS nb`, `SUM(money) AS total`) sont gardées telles quelles : ne construis jamais cette chaîne avec une saisie du joueur.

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

Regroupe les résultats. Les noms de colonnes simples sont entourés de backticks ; toute autre entrée (expression, fonction comme `DATE(created_at)`) est insérée **telle quelle**, sans validation.

```lua
:groupBy("job")
:groupBy("job, department")
:groupBy("DATE(created_at)")
```

:::danger[Jamais de données du client]
Comme `:select()`, `:groupBy()` accepte des expressions SQL. Une chaîne venue d'un event client (`:groupBy(data.group)`) permet d'injecter une sous-requête. Si le regroupement dépend du joueur, choisis la colonne dans une liste fixe côté serveur.
:::

---

### `:having(clause, ...params)`

Filtre les groupes ; s'utilise avec `groupBy`. `clause` est insérée telle quelle et doit être une chaîne (sinon `[OrvexORM] having() requires a SQL string, got <type>`) ; les valeurs passent en paramètres. Chaque paramètre doit être une chaîne, un booléen ou un nombre fini : un `nil`, même en dernière position, lève `[OrvexORM] having() param <n>: the value must be a string, number or boolean, got nil`.

```lua
:having("COUNT(*) > ?", 5)
:having("SUM(money) > ?", 10000)
```

Plusieurs appels se combinent en `AND`, chaque clause entre parenthèses, avec leurs paramètres dans l'ordre des appels. Un seul `having` reste sans parenthèses.

```lua
:having("COUNT(*) > ?", 5):having("SUM(money) > ?", 10000)
-- SQL: HAVING (COUNT(*) > ?) AND (SUM(money) > ?)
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

Filtre avec une liste de valeurs, liées en paramètres. Une liste vide lève une erreur (`whereIn requires a non-empty array`) : teste `#values > 0` avant d'appeler. Une liste avec un trou (`{ "police", nil, "medic" }`) lève `[OrvexORM] IN('job'): the array has a nil hole`. Tout autre type qu'un tableau lève une erreur : pour une sous-requête, utilise `:whereInSub()`. La liste est limitée à `OrvexBuilder.MAX_IN_VALUES` valeurs (10 000 par défaut) : au-delà, une erreur est levée avant tout envoi.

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

`%` et `_` gardent leur sens de joker. Pour chercher un texte saisi par un joueur tel quel, échappe-le avec [`OrvexORM.escapeLike`](/docs/api/orm#ormescapeliketext) :

```lua
:whereLike("name", "%" .. OrvexORM.escapeLike(search) .. "%")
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

La clause est envoyée telle quelle : écris-la pour ta base (voir [Bases de données](/docs/guides/databases#sql-brut)). Sur PostgreSQL, `??` donne un `?` littéral, pour les opérateurs `jsonb` : `:whereRaw("data ?? ?", { "vip" })` produit `data ? $1`.

---

### `:after(column, value, direction?)`

Pagination par curseur : récupère les lignes après une valeur donnée, et trie sur la colonne. `direction` vaut `"ASC"` (défaut) ou `"DESC"` ; en `DESC`, « après » signifie « plus petit ».

```lua
-- Récupérer les 10 joueurs après l'ID 50
User.query():after("id", 50):limit(10):get()
-- SQL: WHERE `id` > ? ORDER BY `id` ASC LIMIT 10

User.query():after("id", 50, "DESC"):limit(10):get()
-- SQL: WHERE `id` < ? ORDER BY `id` DESC LIMIT 10
```

Le curseur est une **contrainte**, comme le filtre `softDelete` : il est placé en `AND` devant tes conditions, qui sont mises entre parenthèses. Un `orWhere` ne peut donc pas le contourner, quel que soit l'ordre des appels. Son paramètre vient en premier.

```lua
User.query():where({ job = "police" }):orWhere({ job = "medic" }):after("id", 100):get()
-- SQL: WHERE `id` > ? AND (`job` = ? OR `job` = ?) ORDER BY `id` ASC
```

---

### `:before(column, value, direction?)`

Pagination par curseur : récupère les lignes avant une valeur donnée.

```lua
User.query():before("id", 50):limit(10):get()
-- SQL: WHERE `id` < ? ORDER BY `id` ASC LIMIT 10
```

---

### `:lockForUpdate()`

Ajoute `FOR UPDATE` : les lignes lues restent verrouillées jusqu'à la fin de la transaction. Accepté seulement sur un modèle lié à une [transaction interactive](/docs/guides/transactions#transactions-interactives) (`tx:model(Model)`) ; ailleurs, l'appel lève une erreur. Refusé avec `distinct`, `groupBy`, `having`, une jointure externe et les agrégats (`count`, `sum`, `avg`, `min`, `max`).

```lua
OrvexORM.interactive(function(tx)
    local acc = tx:model(Account).query():where("owner", id):lockForUpdate():first()
end)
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

Avec `:groupBy()`, `:having()` ou `:distinct()`, `sum`, `avg`, `min` et `max` portent, comme `count()`, sur les lignes que la requête retourne, à travers une table dérivée : `` SELECT SUM(`t`.`money`) AS val FROM (SELECT ...) AS t ``. La colonne agrégée doit donc faire partie de la sélection de la requête. Avec la sélection par défaut et un `groupBy`, seules les colonnes du `groupBy` sont exposées : agréger une autre colonne fait lever par MySQL `Unknown column 't.x'`. Ajoute-la au `:select()` (par exemple `:select("job, SUM(money) AS money")`). Sans regroupement, le SQL est direct, comme avant.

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

`min` et `max` ne convertissent en nombre qu'une chaîne décimale canonique (`"42"`, `"-3.25"`, `"0.5"`, `"0"`). Toute autre valeur est retournée telle quelle : `"0612345678"`, `"0x1F"`, `" 12 "` ou `"1e5"` restent des chaînes, ce qui garde intacts les numéros de téléphone, plaques et codes. Un nombre de plus de 19 chiffres est converti en flottant. `sum` et `avg` retournent toujours un nombre (`0` si aucune ligne).

`min`, `max` et `pluck` rendent la valeur du pilote, sans le décodage d'une instance : avec le pilote intégré, une colonne `date`, `datetime` ou `timestamp` donne un nombre de millisecondes (`1700000000000`), là où une instance lit une chaîne `"AAAA-MM-JJ HH:MM:SS"`, et une colonne `json` donne son texte.

---

### `:max(column)` → `any`

Retourne la valeur maximale.

```lua
local max = User.query():max("money")
```

---

### `:pluck(column)` → `any[]`

Retourne un tableau des valeurs d'une seule colonne. Une colonne qualifiée (`"users.job"`) fonctionne aussi. Le nom est toujours entouré de backticks : `pluck("CURRENT_USER")` lit une colonne nommée `CURRENT_USER`, jamais la fonction SQL. Les valeurs sont celles du pilote, comme pour `min` et `max` (une date en millisecondes).

```lua
local jobs = User.query():pluck("job")
-- { "police", "medic", "firefighter" }
```

---

### `:keyBy(column)` → `table<any, OrvexInstance>`

Retourne les lignes dans une table indexée par la valeur de `column`, au lieu d'une liste : `byId[row.identifier] = row`, sans la boucle. Sur une requête de modèle, les lignes sont des instances, comme avec `get()`. Une colonne qualifiée (`"users.identifier"`) se lit sous son nom nu.

```lua
local players = User.query():where("job", "police"):keyBy("identifier")
local cop = players["license:abc"] -- l'instance, ou nil
```

Si deux lignes ont la même clé, la dernière l'emporte : ajoute un `orderBy` si le choix compte. Une ligne dont la clé vaut `NULL`, ou une colonne de clé que la requête ne sélectionne pas, lève une erreur plutôt que de perdre la ligne. Les clés sont lues sur l'instance et passent donc par le même décodage (une colonne `datetime` donne sa chaîne `"AAAA-MM-JJ HH:MM:SS"`).

---

### `:pluckKeyed(valueColumn, keyColumn)` → `table<any, any>`

Retourne `valueColumn` indexé par `keyColumn`. La requête ne sélectionne que ces deux colonnes et ne crée aucune instance.

```lua
local moneyById = User.query():where("job", "police"):pluckKeyed("money", "identifier")
-- { ["license:abc"] = 1500, ["license:def"] = 3000 }
```

Mêmes règles que `keyBy` : la dernière ligne l'emporte sur une clé en double, et une clé `NULL` lève une erreur. Une valeur `NULL` laisse sa clé absente de la table. Les deux colonnes reviennent sous leur nom nu : deux colonnes qui le partagent (`pluckKeyed("jobs.id", "users.id")`) sont donc refusées. Dans ce cas, sélectionne-les sous des alias et passe par `keyBy`. Clés et valeurs sont celles du pilote, comme pour `pluck` : une date devient un nombre de millisecondes, un `BIGINT` au-delà de 2^53 une chaîne.

---

### `:exists()` → `boolean`

Indique si au moins une ligne correspond, sans charger les données.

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

Traite par lots en pagination **keyset** : `WHERE column > dernierCle ORDER BY column LIMIT size`. Chaque lot coûte le même prix quelle que soit la taille de la table, et aucune ligne n'est sautée si la callback modifie ou supprime celles du lot.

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

Pagine les résultats en deux requêtes : un `count()`, puis la page. Retourne un objet avec les données et les métadonnées de pagination. Le total reste exact avec `distinct`, `groupBy` et `having`. `page` et `perPage` doivent être des entiers >= 1 ; une page si grande que l'`OFFSET` déborderait lève une erreur. `perPage` est limité à `OrvexBuilder.MAX_PER_PAGE` (1000 par défaut) : une valeur venue d'un joueur ne peut pas faire charger une table entière.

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
