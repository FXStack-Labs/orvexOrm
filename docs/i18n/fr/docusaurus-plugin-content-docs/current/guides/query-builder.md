---
sidebar_position: 3
title: "Query Builder : requêtes chaînées en Lua pour FiveM"
sidebar_label: "Query Builder"
description: "Construis des requêtes SQL avec le Query Builder d'OrvexORM pour FiveM : where, opérateurs, orWhere, tri, pagination, jointures, GROUP BY et lots."
---

# Query Builder

Le **Query Builder** sert à construire des requêtes avancées en chaînant des méthodes, un peu comme on assemble une phrase mot après mot.

## Le principe

Au lieu d'écrire du SQL à la main, tu chaînes des méthodes :

```lua
-- Au lieu de :
-- SELECT * FROM users WHERE job = 'police' AND money > 1000 ORDER BY money DESC LIMIT 10

-- Tu écris :
local results = User.query()
    :where({ job = "police" })
    :where("money", ">", 1000)
    :orderBy("money", "DESC")
    :limit(10)
    :get()
```

Chaque méthode ajoute un morceau à la requête ; à la fin, `:get()` l'exécute et retourne les résultats.

---

## Filtrer avec `:where()`

### Égalité simple

```lua
-- Tous les policiers (table)
User.query()
    :where({ job = "police" })
    :get()
-- SQL: WHERE job = ?

-- Ou en raccourci (2 arguments, = implicite)
User.query()
    :where("job", "police")
    :get()
-- SQL: WHERE job = ?
```

### Avec un opérateur

```lua
-- Joueurs avec plus de 1000$
User.query()
    :where("money", ">", 1000)
    :get()
-- SQL: WHERE money > ?
```

### Combiner plusieurs conditions

```lua
-- Policiers avec plus de 1000$
User.query()
    :where({ job = "police" })
    :where("money", ">", 1000)
    :get()
-- SQL: WHERE job = ? AND money > ?
```

Plusieurs `:where()` à la suite sont reliés par **AND** : toutes les conditions doivent être vraies.

---

## Tous les opérateurs

Un opérateur s'écrit de deux façons : en 3 arguments (`:where("money", ">", 1000)`), ou dans une table de conditions avec `OrvexORM.op(operateur, valeur)` :

```lua
User.query():where({ job = "police", money = OrvexORM.op(">", 1000) }):get()
-- SQL: WHERE `job` = ? AND `money` > ?
```

Dans une table, une valeur simple est une égalité ; seule une valeur construite par `OrvexORM.op` est lue comme un opérateur. Une table ordinaire (`{ money = { ">", 1000 } }`, l'ancienne syntaxe) **lève une erreur**. La même règle vaut pour `orWhere`, et pour les `where` en table de `find`, `findAll`, `findOrFail`, `first`, `exists`, `count`, `pluck`, `keyBy`, `pluckKeyed`, des agrégations, de `countByRelation` et des scopes.

### Plus grand / plus petit

```lua
:where("money", ">", 1000)    -- plus grand que 1000
:where("money", ">=", 1000)   -- plus grand ou égal à 1000
:where("money", "<", 500)     -- plus petit que 500
:where("money", "<=", 500)    -- plus petit ou égal à 500
```

### Différent de

```lua
:where("status", "!=", "banned")
:where({ status = OrvexORM.op("!=", "banned") })  -- même condition, forme table
-- SQL: WHERE status != ?
```

### LIKE (recherche de texte)

```lua
-- Tous les jobs qui contiennent "poli"
:where({ job = OrvexORM.op("LIKE", "%poli%") })
-- SQL: WHERE job LIKE ? ESCAPE '!'
```

Le `%` est un joker qui remplace n'importe quel texte :
- `"%poli%"` → contient "poli" n'importe où
- `"poli%"` → commence par "poli"
- `"%poli"` → finit par "poli"

`_` est aussi un joker (un seul caractère). Si le texte cherché vient d'un joueur, échappe ces jokers avec `OrvexORM.escapeLike` pour qu'il soit cherché tel quel : `OrvexORM.op("LIKE", "%" .. OrvexORM.escapeLike(search) .. "%")`.

`LIKE` et `NOT LIKE` (avec `OrvexORM.op` comme avec `whereLike`) précisent toujours leur caractère d'échappement, `!` (`ESCAPE '!'`). Ce caractère se lit de la même façon quel que soit le mode SQL, donc l'échappement de `escapeLike` tient aussi quand MySQL tourne avec `NO_BACKSLASH_ESCAPES`.

Sur PostgreSQL, `LIKE` devient `ILIKE` (insensible à la casse, comme MySQL) sur une colonne `string`, reste `LIKE` sur une colonne `exact_string`, et compare le texte de la colonne (`CAST(col AS TEXT) ILIKE ?`) sur toute autre colonne, déclarée ou non : `where("money", "LIKE", "1%")` donne le même résultat sur les trois bases.

### IN (parmi une liste)

```lua
-- Policiers, médecins ou pompiers
:where({ job = OrvexORM.op("IN", { "police", "medic", "firefighter" }) })
-- SQL: WHERE job IN (?, ?, ?)
```

### BETWEEN (entre deux valeurs)

```lua
-- Joueurs qui ont entre 500$ et 5000$
:where({ money = OrvexORM.op("BETWEEN", { 500, 5000 }) })
-- SQL: WHERE money BETWEEN ? AND ?
```

### IS NULL / IS NOT NULL

```lua
-- Joueurs sans job
:where({ job = OrvexORM.op("IS", "NULL") })   -- ou :whereNull("job")
-- SQL: WHERE job IS NULL

-- Joueurs avec un job
:where({ job = OrvexORM.op("IS NOT", "NULL") })   -- ou :whereNotNull("job")
-- SQL: WHERE job IS NOT NULL
```

---

### Raccourcis pour les filtres courants

Plutôt que d'écrire `{ col = OrvexORM.op("OP", val) }`, tu peux passer par des méthodes dédiées :

```lua
-- whereIn : parmi une liste de valeurs
User.query():whereIn("job", { "police", "medic", "fire" }):get()

-- whereNotIn : pas dans la liste
User.query():whereNotIn("id", { 1, 2, 3 }):get()

-- whereBetween : entre deux valeurs
User.query():whereBetween("money", 500, 5000):get()

-- whereNotBetween : en dehors de la plage
User.query():whereNotBetween("money", 0, 100):get()

-- whereLike : recherche de texte
User.query():whereLike("name", "%john%"):get()
```

---

## Valeurs venues du client

Une valeur de condition (`where`, `orWhere`, éléments de `IN` / `BETWEEN`, curseurs `after` / `before`) doit être une **chaîne, un booléen ou un nombre fini**. Une table, `nil`, `NaN` ou l'infini lèvent une erreur avant que la requête parte.

La valeur doit aussi correspondre au **type déclaré** de la colonne : une colonne `string`, `date`, `datetime` ou `timestamp` attend une chaîne, une colonne `number` ou `float` un nombre (ou une chaîne décimale comme `"42"`), une colonne `boolean` un booléen (ou `0` / `1`). Sans ce contrôle, MySQL convertirait la colonne au lieu de comparer : `code = 0` est vrai pour toutes les chaînes non numériques. `Codes.find({ code = 0 })` lève donc `[OrvexORM] find where 'code': Field 'code': expected string, got number`. Les colonnes `auto` et `json`, les colonnes non déclarées, `LIKE` et `IS` ne sont pas contrôlés.

En Lua, `{ discord = nil }` est une table **vide** : la clé disparaît. Un `where` vide passé explicitement lève donc une erreur au lieu de viser toutes les lignes, dans `find`, `findAll`, `findOrFail`, `first`, `exists`, `count`, `pluck`, `keyBy`, `pluckKeyed`, `sum` / `avg` / `min` / `max`, `countByRelation` et `query():where({})` :

```
[OrvexORM] exists(): empty where (a nil value removes its key); use Model.all() / Model.first() for no filter
```

Un `where` omis (`User.count()`, `User.find()`) reste « sans filtre ». Une valeur qui n'est pas une table (`false`, une chaîne) lève `<méthode>(): where must be a table, got <type>`. `findOrCreate` et `updateOrCreate` exigent un `where` non vide.

N'envoie jamais un argument d'event réseau tel quel dans un `where` : un client peut envoyer une table à la place de la chaîne attendue. Convertis et vérifie d'abord :

```lua
RegisterNetEvent("garage:spawn", function(plate)
    local src = source
    if type(plate) ~= "string" or #plate > 8 then return end  -- refuse tout le reste
    local vehicle = Vehicle.find({ plate = plate, owner = GetPlayerIdentifier(src, 0) })
    -- ...
end)
```

Un client ne peut pas non plus fabriquer un opérateur : un argument décodé depuis le réseau peut avoir la forme `{ "LIKE", "%" }`, mais seule une valeur créée par `OrvexORM.op` côté serveur est lue comme un opérateur. `User.find({ identifier = payload })` avec une table lève donc une erreur au lieu de devenir `identifier LIKE '%'`. Il en va de même pour `OrvexORM.binary` : une table `{ __orvex_b64 = "..." }` venue du réseau n'est pas une valeur binaire, et un champ `string` la refuse comme toute autre table.

Le guide [Events réseau](/docs/guides/net-events) rassemble les autres règles pour un handler qui interroge la base : `source`, identifiants, listes fixes pour les colonnes et le tri, champs écrits.

---

## SQL libre avec `:whereRaw()`

Quand aucune méthode ne couvre ton besoin, `:whereRaw(clause, params?)` te permet d'écrire une clause SQL libre. Elle est entourée de parenthèses et combinée en **AND** avec les autres conditions.

```lua
-- Fonction SQL dans la condition
User.query()
    :whereRaw("LOWER(job) = ?", { "police" })
    :get()
-- SQL: WHERE (LOWER(job) = ?)

-- OR imbriqué dans un groupe
User.query()
    :where({ status = "active" })
    :whereRaw("money > ? OR job = ?", { 10000, "police" })
    :get()
-- SQL: WHERE status = ? AND (money > ? OR job = ?)
```

:::caution[Injection SQL]
Passe **toujours** les valeurs via `params`, jamais par concaténation de chaîne. `:whereRaw("name = '" .. input .. "'")` est une porte ouverte à l'injection SQL.
:::

Les `params` sont contrôlés comme les valeurs d'un `where` : une table, une fonction ou `OrvexORM.NULL` lèvent une erreur, de même qu'un tableau avec un trou (`{ 1, nil, 3 }`), qui décalerait tous les paramètres suivants.

La clause part telle quelle, sans traduction d'une base à l'autre : `JSON_EXTRACT` n'existe pas sur PostgreSQL, par exemple. Sur PostgreSQL, le pilote numérote les `?` en `$1…$n` et `??` donne un `?` littéral, pour les opérateurs `jsonb` (`whereRaw("data ?? ?", { "vip" })`). Voir [Bases de données](/docs/guides/databases#sql-brut).

---

## OR WHERE (ou)

Par défaut, les conditions sont reliées par **AND**. Pour utiliser **OR** :

```lua
-- Policiers OU médecins
User.query()
    :where({ job = "police" })
    :orWhere({ job = "medic" })
    :get()
-- SQL: WHERE job = ? OR job = ?
```

```lua
-- Policiers OU médecins OU pompiers
User.query()
    :where({ job = "police" })
    :orWhere({ job = "medic" })
    :orWhere({ job = "firefighter" })
    :get()
-- SQL: WHERE job = ? OR job = ? OR job = ?
```

Dans une table passée à `orWhere`, **chaque clé** est reliée par OR : `:orWhere({ job = "medic", grade = 2 })` donne `OR grade = ? OR job = ?`, et non un groupe `OR (grade = ? AND job = ?)`. Dans un filtre de droits, cela élargit le résultat : le builder n'a pas de groupe OR, écris donc une telle condition en entier avec `whereRaw`.

Sur un modèle avec `softDelete`, tes conditions sont **groupées entre parenthèses** derrière le filtre du soft delete : un `orWhere` ne peut pas faire revenir les lignes supprimées.

```sql
WHERE users.deleted_at IS NULL AND (job = ? OR job = ? OR job = ?)
```

:::caution[AND passe avant OR]
Les conditions sont jointes dans l'ordre d'appel et MySQL évalue `AND` avant `OR` :

```lua
User.query():where("money", ">", 1000):where("job", "police"):orWhere("job", "medic")
-- WHERE money > ? AND job = ? OR job = ?
-- = (money > 1000 ET policier) OU médecin (quel que soit son argent)
```

Pour « plus de 1000$ ET (policier OU médecin) », groupe toi-même :

```lua
User.query()
    :where("money", ">", 1000)
    :whereRaw("(job = ? OR job = ?)", { "police", "medic" })
-- ou plus simple ici : :whereIn("job", { "police", "medic" })
```
:::

---

## Trier avec `:orderBy()`

```lua
-- Du plus riche au plus pauvre
User.query()
    :orderBy("money", "DESC")
    :get()
-- SQL: ORDER BY money DESC

-- Par ordre alphabétique de job
User.query()
    :orderBy("job")  -- ASC par défaut
    :get()
-- SQL: ORDER BY job ASC
```

| Direction | Signification |
|---|---|
| `"ASC"` | Croissant (A → Z, 0 → 9). C'est le défaut. |
| `"DESC"` | Décroissant (Z → A, 9 → 0) |

### Raccourcis de tri

```lua
-- Raccourcis sans préciser la direction
User.query():orderByDesc("money"):get()   -- ORDER BY money DESC
User.query():orderByAsc("name"):get()     -- ORDER BY name ASC

-- Les plus récents / les plus anciens (utilise created_at par défaut)
User.query():latest():get()               -- ORDER BY created_at DESC
User.query():oldest():get()               -- ORDER BY created_at ASC

-- Avec une autre colonne
User.query():latest("updated_at"):get()   -- ORDER BY updated_at DESC
```

### Trier selon une expression avec `:orderByRaw()`

Quand une colonne ne suffit pas, `:orderByRaw(sql, params?)` prend le contenu du `ORDER BY` tel quel, avec des `?` liés à `params` :

```lua
-- Les tickets ouverts d'abord, puis ceux en attente, puis les fermés
Ticket.query()
    :orderByRaw("FIELD(status, ?, ?, ?)", { "open", "pending", "closed" })
    :get()
-- SQL : ORDER BY FIELD(status, ?, ?, ?)
```

`FIELD()` n'existe que sur MySQL et MariaDB ; sur PostgreSQL, écris `CASE status WHEN ? THEN 1 WHEN ? THEN 2 ELSE 3 END`. Comme avec `:whereRaw()`, ne mets jamais de données du joueur dans le texte : passe-les dans `params`. Si le joueur choisit le tri, passe par une liste fixe de colonnes côté serveur et par `:orderBy()`.

`:select()` et `:groupBy()` gardent déjà les expressions telles quelles (`COUNT(*) AS nb`, `DATE(created_at)`), sans paramètres : il n'y a ni `selectRaw` ni `groupByRaw`.

---

## Paginer avec `:limit()` et `:offset()`

La pagination sert à afficher les résultats par « pages ».

```lua
-- Page 1 : les 10 premiers résultats
User.query()
    :limit(10)
    :offset(0)
    :get()

-- Page 2 : les 10 suivants
User.query()
    :limit(10)
    :offset(10)
    :get()

-- Page 3
User.query()
    :limit(10)
    :offset(20)
    :get()
```

:::tip[Formule de pagination]
Pour une page donnée :
- `limit` = nombre de résultats par page
- `offset` = (numéro de page - 1) * limit

Exemple : page 3, 10 résultats par page → `offset = (3-1) * 10 = 20`

`limit` et `offset` n'acceptent que des entiers positifs (ou des chaînes numériques comme `"20"`). Toute autre valeur lève une erreur : tu peux leur passer un numéro de page venu du client sans risque d'injection, mais convertis-le et borne-le quand même (`math.min(tonumber(x) or 1, 100)`).
:::

### Raccourci : `:paginate(page, perPage)`

Au lieu de calculer limit/offset toi-même, utilise `:paginate()` :

```lua
local page = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :paginate(2, 10)

print(page.total)     -- nombre total de résultats (ex: 25)
print(page.page)      -- 2
print(page.perPage)   -- 10
print(page.lastPage)  -- 3 (ceil(25/10))
print(#page.data)     -- 10 (les résultats de la page 2)

for _, player in ipairs(page.data) do
    print(player.identifier .. " — " .. player.money .. "$")
end
```

| Champ | Type | Description |
|---|---|---|
| `data` | `OrvexInstance[]` | Les résultats de la page |
| `total` | `integer` | Nombre total d'enregistrements |
| `page` | `integer` | Numéro de la page actuelle |
| `perPage` | `integer` | Nombre d'éléments par page (défaut : 15) |
| `lastPage` | `integer` | Numéro de la dernière page |

`page` et `perPage` doivent être des entiers positifs ; une page si grande que l'`OFFSET` déborderait lève une erreur.

### Raccourci : `:first()`

Pour ne récupérer que le **premier** résultat :

```lua
local richest = User.query()
    :orderBy("money", "DESC")
    :first()
-- Ajoute automatiquement LIMIT 1

if richest then
    print(richest.identifier .. " est le plus riche avec " .. richest.money .. "$")
end
```

---

## Jointures

Une jointure **combine des données de plusieurs tables** dans une seule requête.

### LEFT JOIN

Retourne toutes les lignes de la table principale, même si elles n'ont pas de correspondance dans la table jointe.

```lua
-- Tous les joueurs, avec leur profil (s'ils en ont un)
User.query()
    :select("users.*, profiles.bio")
    :leftJoin("profiles", "profiles.user_id", "users.identifier")
    :get()
-- SQL: SELECT users.*, profiles.bio FROM users
--      LEFT JOIN profiles ON profiles.user_id = users.identifier
```

### INNER JOIN

Retourne **uniquement** les lignes qui ont une correspondance dans les deux tables.

```lua
-- Seulement les joueurs qui ont au moins un véhicule
User.query()
    :select("users.identifier, vehicles.plate")
    :innerJoin("vehicles", "vehicles.owner_id", "users.identifier")
    :get()
```

### RIGHT JOIN

L'inverse du LEFT JOIN : il retourne toutes les lignes de la table jointe.

```lua
Vehicle.query()
    :select("vehicles.*, users.identifier as owner_name")
    :rightJoin("users", "users.identifier", "vehicles.owner_id")
    :get()
```

:::info[Quelle jointure choisir ?]
- **LEFT JOIN** : « Je veux tous les joueurs, avec ou sans véhicule »
- **INNER JOIN** : « Je veux seulement les joueurs qui ont un véhicule »
- **RIGHT JOIN** : rarement utilisé ; préfère un LEFT JOIN en inversant les tables
:::

:::caution[Colonnes des tables jointes]
Sur une requête de modèle avec une jointure, la sélection par défaut est `users.*` (la table du modèle), pas `*` : une colonne de même nom (`id`...) de la table jointe ne peut pas écraser la clé primaire de l'instance. Pour lire des colonnes de la table jointe, liste-les avec `:select()`, comme dans les exemples ci-dessus.
:::

---

## GROUP BY et HAVING

### GROUP BY

Regroupe les résultats selon une colonne. Surtout utile avec les fonctions d'agrégation. Comme `:select()`, `:groupBy()` garde telle quelle une expression (`DATE(created_at)`) : n'y mets jamais une valeur venue d'un client.

```lua
-- Compter le nombre de joueurs par job
User.query()
    :select("job, COUNT(*) as nb_joueurs")
    :groupBy("job")
    :get()
-- Résultat : { { job = "police", nb_joueurs = 5 }, { job = "medic", nb_joueurs = 3 } }
```

### HAVING

Filtre les groupes, comme WHERE filtre les lignes.

```lua
-- Seulement les jobs avec plus de 5 joueurs
User.query()
    :select("job, COUNT(*) as nb_joueurs")
    :groupBy("job")
    :having("COUNT(*) > ?", 5)
    :get()
```

Deux appels à `:having()` se combinent en `AND` : `:having("COUNT(*) > ?", 5):having("SUM(money) > ?", 10000)` produit `HAVING (COUNT(*) > ?) AND (SUM(money) > ?)`.

---

## Sélectionner des colonnes spécifiques

Par défaut, OrvexORM sélectionne toutes les colonnes (`*`). Tu peux choisir lesquelles :

```lua
-- Seulement identifier et money
User.query()
    :select("identifier, money")
    :where({ job = "police" })
    :get()
-- SQL: SELECT `identifier`, `money` FROM `users` WHERE `job` = ?
```

Les noms simples sont échappés, les expressions (`COUNT(*) AS nb`) restent telles quelles. Ne construis jamais cette chaîne à partir d'une saisie du joueur. Note : `:select()` prend une **chaîne**, alors que l'option `select` de `find` / `findAll` prend un **tableau** (`{ "identifier", "money" }`).

---

## Debugger avec `:toSQL()`

`:toSQL()` affiche le SQL généré sans exécuter la requête :

```lua
local sql, params = User.query()
    :where({ job = "police" })
    :where("money", ">", 500)
    :orderBy("money", "DESC")
    :limit(5)
    :toSQL()

print(sql)
-- SELECT * FROM `users` WHERE `job` = ? AND `money` > ? ORDER BY `money` DESC LIMIT 5

print(params[1], params[2])
-- police    500
```

:::tip[Utile pour le debug]
Quand une requête ne se comporte pas comme prévu, commence par `:toSQL()` : tu vois exactement le SQL qui partirait vers MySQL.
:::

---

## Méthodes utilitaires

### `:pluck(column)` — Extraire une colonne

Retourne un tableau avec uniquement les valeurs d'une colonne, sans créer d'instances.

```lua
local jobs = User.query():pluck("job")
-- { "police", "medic", "firefighter" }

local richJobs = User.query():where("money", ">", 10000):pluck("job")
```

### `:keyBy(column)` et `:pluckKeyed(value, key)` — Indexer par une colonne

`keyBy` retourne les lignes indexées par une colonne ; `pluckKeyed` retourne une colonne indexée par une autre, sans créer d'instances. Sur une clé en double, la dernière ligne l'emporte, et une clé `NULL` lève une erreur.

```lua
local players = User.query():where("job", "police"):keyBy("identifier")
local cop = players["license:abc"]

local moneyById = User.query():pluckKeyed("money", "identifier")
-- { ["license:abc"] = 1500, ["license:def"] = 3000 }
```

### `:exists()` — Vérifier l'existence

Retourne `true` ou `false` sans charger les données, ce qui coûte moins cher qu'un `:get()`.

```lua
local hasCops = User.query():where("job", "police"):exists()
if hasCops then
    print("Il y a des policiers !")
end
```

### `:chunkById(size, callback, column?)` — Traiter par lots (recommandé)

Traite les résultats par paquets, sans tout charger en mémoire. Chaque lot reprend après la dernière clé vue (`WHERE id > ? ORDER BY id LIMIT 100`) : le coût est le même pour le premier et le millième lot, et modifier ou supprimer les lignes dans la callback ne fait sauter aucune ligne.

```lua
-- Traiter tous les joueurs par lots de 100, sur leur clé primaire
User.query():chunkById(100, function(players, chunkIndex)
    print("Lot " .. chunkIndex .. " : " .. #players .. " joueurs")
    for _, player in ipairs(players) do
        player:update({ money = 0 })
    end
    -- Retourner false pour arrêter
end, "identifier")  -- colonne unique ; "id" par défaut
```

Un `:limit(n)` posé sur le builder borne le nombre total de lignes parcourues. `chunkById` refuse `:offset()` (une page keyset ne saute pas de lignes) : filtre plutôt avec `:where(colonne, ">", cle)`.

### `:chunk(size, callback)` — Traiter par lots (OFFSET)

Même principe, mais avec `LIMIT` / `OFFSET`. C'est plus simple, sauf que MySQL relit toutes les lignes précédentes à chaque lot (lent sur une grosse table), et si la callback modifie les lignes de façon qu'elles ne correspondent plus au filtre, des lignes sont **sautées**. Réserve-le aux petites tables en lecture seule.

```lua
User.query():chunk(100, function(players, chunkIndex)
    for _, player in ipairs(players) do
        print(player.identifier)
    end
end)
```

Ici aussi, un `:limit(n)` borne le nombre total de lignes parcourues, et le parcours commence à l'`:offset()` du builder.

---

## Exemple complet

Un cas concret : un classement des joueurs les plus riches.

```lua
-- Top 10 des joueurs les plus riches qui ne sont pas bannis
local top10 = User.query()
    :where({ status = OrvexORM.op("!=", "banned") })
    :where("money", ">", 0)
    :orderBy("money", "DESC")
    :limit(10)
    :get()

for i, player in ipairs(top10) do
    print(("#%d — %s : %d$"):format(i, player.identifier, player.money))
end
-- #1 — license:xyz : 50000$
-- #2 — license:abc : 35000$
-- ...
```
