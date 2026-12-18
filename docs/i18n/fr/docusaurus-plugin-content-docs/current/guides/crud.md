---
sidebar_position: 2
title: "Opérations CRUD — ORM Lua pour FiveM"
sidebar_label: "CRUD (Créer, Lire, Modifier, Supprimer)"
description: "Créer, lire, modifier et supprimer des lignes avec OrvexORM sur FiveM : create, upsert, find, findAll, update, delete, soft delete et timestamps."
---

# CRUD (Créer, Lire, Modifier, Supprimer)

CRUD désigne les quatre opérations de base sur une base de données :

- **C**reate (Créer)
- **R**ead (Lire)
- **U**pdate (Modifier)
- **D**elete (Supprimer)

Tous les exemples de cette page s'appuient sur ce modèle :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })
```

:::info[Avant de commencer]
- Tous ces appels attendent la base : ils doivent tourner dans un thread, un event ou une commande ([Async et threads](/docs/getting-started#async-et-threads)).
- Les écritures (`update`, `delete`, `increment`...) retournent le **nombre de lignes touchées** (`0` = rien n'a changé).
- Le SQL montré ici est simplifié : en réalité, chaque nom de colonne et de table est entouré de backticks (`` `users`.`money` ``), ce qui permet de nommer une colonne avec un mot réservé comme `group` ou `key`.
:::

---

## Create — Créer

### `Model.create(data)`

Insère une nouvelle ligne dans la base de données et retourne une **instance**.

```lua
local player = User.create({
    identifier = "license:abc",
    money      = 500,
    job        = "unemployed",
})

-- "player" est une instance, tu peux l'utiliser directement
print(player.money)  -- 500
```

Ta table `data` n'est pas modifiée : l'ORM travaille sur une copie (tu peux réutiliser un même modèle de données pour plusieurs `create`). Avec une clé primaire auto-increment, l'instance reçoit l'id généré.

**SQL généré :**
```sql
INSERT INTO users (identifier, job, money) VALUES (?, ?, ?)
```

### `Model.upsert(data)`

Insère une ligne, **ou la met à jour** si elle existe déjà (d'après la clé primaire ou une clé unique).

Pratique pour enregistrer un joueur sans vérifier d'abord s'il est déjà en base :

```lua
-- Si "license:abc" n'existe pas → INSERT
-- Si "license:abc" existe déjà  → UPDATE money
User.upsert({
    identifier = "license:abc",
    money      = 2000,
})
```

**SQL généré** (ici, `identifier` est la clé primaire du modèle) :
```sql
-- MySQL / MariaDB
INSERT INTO users (identifier, money) VALUES (?, ?)
ON DUPLICATE KEY UPDATE money = VALUES(money)
-- PostgreSQL
INSERT INTO users (identifier, money) VALUES (?, ?)
ON CONFLICT (identifier) DO UPDATE SET money = EXCLUDED.money
```

Le conflit est cherché sur la clé primaire, dont les colonnes ne sont jamais mises à jour. Pour viser une autre clé unique, passe-la dans `conflict` :

```lua
User.upsert({ steam_id = "steam:110000", money = 2000 }, { conflict = { "steam_id" } })
```

:::info[MySQL et PostgreSQL ne réagissent pas pareil]
Sur MySQL et MariaDB, `ON DUPLICATE KEY UPDATE` réagit à **n'importe quelle** clé unique : `conflict` y retire seulement ses colonnes de la mise à jour, il ne choisit pas la ligne. Sur PostgreSQL, seule la cible compte, et ses colonnes doivent faire partie des données : sans la clé primaire dans `data` ni `conflict`, l'appel est refusé avec un message clair.
:::

:::caution[Données venues d'un client]
Sur MySQL et MariaDB, si `data` contient la clé primaire ou une autre colonne unique d'une ligne qui n'est pas celle visée, c'est **cette ligne-là** qui est mise à jour avec les valeurs reçues. Ne passe jamais à `upsert` une table reçue d'un client telle quelle : recopie seulement les champs attendus, et prends la clé (licence, identifiant) côté serveur. Avec un `conflict` qui ne contient pas la clé primaire, des données qui la contiennent sont refusées : `the data carries the primary key 'id' but the conflict target does not`. `conflict` doit être un tableau de noms de colonnes, par exemple `{ conflict = { "steam_id" } }` ; une chaîne seule est refusée.
:::

:::tip[Quand utiliser upsert ?]
Utilise `upsert` quand tu ne sais pas si la ligne existe déjà. C'est le cas typique d'une sauvegarde automatique.
:::

:::info[upsert et timestamps]
Avec `timestamps = true`, `created_at` n'est pas écrasé quand la ligne existe déjà : seuls les autres champs sont mis à jour.
:::

:::caution[upsert et soft delete]
Sur un modèle `softDelete`, `upsert` remet `deleted_at` à `NULL` : si la ligne qui a la même clé avait été supprimée en douceur, elle est **restaurée** avec les nouvelles valeurs. C'est voulu (enregistrer un joueur qui revient le réactive), mais vérifie avant qu'aucun `upsert` ne vise des lignes que tu veux garder supprimées.
:::

---

## Read — Lire

### `Model.find(where)`

Cherche **une seule** ligne correspondant aux conditions et retourne une instance (ou `nil`). La requête porte un `LIMIT 1`.

```lua
local player = User.find({ identifier = "license:abc" })

if player then
    print(player.money)  -- 500
    print(player.job)    -- "unemployed"
else
    print("Joueur introuvable")
end
```

**SQL généré :**
```sql
SELECT * FROM users WHERE identifier = ? LIMIT 1
```

### `Model.findAll(where?)`

Cherche **toutes les lignes** correspondant aux conditions et retourne une liste. Sans argument, `User.findAll()` retourne toute la table (comme `User.all()`).

```lua
local cops = User.findAll({ job = "police" })

print(#cops .. " policiers trouvés")  -- "3 policiers trouvés"

for _, cop in ipairs(cops) do
    print(cop.identifier .. " a " .. cop.money .. "$")
end
```

**SQL généré :**
```sql
SELECT * FROM users WHERE job = ?
```

### `Model.findAll` avec des opérateurs

Tu peux utiliser des opérateurs directement dans `find()` et `findAll()`, comme dans le query builder, avec `OrvexORM.op(operateur, valeur)` :

```lua
-- Policiers avec plus de 1000$
local richCops = User.findAll({
    job   = "police",
    money = OrvexORM.op(">", 1000),
})

-- Joueurs actifs avec un job spécifique
local players = User.findAll({
    job    = OrvexORM.op("IN", { "police", "medic", "firefighter" }),
    money  = OrvexORM.op("BETWEEN", { 500, 50000 }),
    status = OrvexORM.op("!=", "banned"),
})
```

Une table ordinaire comme valeur (l'ancienne syntaxe `{ money = { ">", 1000 } }`) lève une erreur : seule une valeur créée par `OrvexORM.op` est lue comme un opérateur, si bien qu'un argument d'event client ne peut pas changer la condition. Voir [Valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client).

:::info[Différence entre find et findAll]
- `find()` retourne **un seul** résultat (le premier) ou `nil`
- `findAll()` retourne **une liste** (qui peut être vide `{}`)
:::

### `Model.all(opts?)`

Retourne **toutes les lignes** de la table. C'est un raccourci pour `findAll({}, opts)`.

```lua
local everyone = User.all()
print(#everyone .. " joueurs dans la base")
```

**SQL généré :**
```sql
SELECT * FROM users
```

---

## Update — Modifier

Il y a deux façons de modifier des données.

### Instance : `player:update(data)`

Modifie **un joueur précis**, déjà récupéré avec `find()`.

```lua
local player = User.find({ identifier = "license:abc" })

if player then
    player:update({ money = 1000, job = "police" })

    -- L'objet local est aussi mis à jour
    print(player.money)  -- 1000
    print(player.job)    -- "police"
end
```

**SQL généré :**
```sql
UPDATE users SET job = ?, money = ? WHERE identifier = ?
```

Pour vider une colonne (la mettre à `NULL`), passe `OrvexORM.NULL` : une valeur `nil` disparaît de la table Lua et ne serait jamais envoyée.

```lua
player:update({ gang = OrvexORM.NULL })
-- UPDATE users SET gang = NULL WHERE identifier = ?
```

### Classe : `User.update(data, where)`

Modifie des lignes **sans les chercher d'abord**. C'est plus rapide quand tu n'as pas besoin de lire les données. Attention à l'ordre : **les données d'abord, le `where` ensuite** (`updateWhere` prend l'ordre inverse).

```lua
-- Mettre tous les chômeurs à 0$
local n = User.update({ money = 0 }, { job = "unemployed" })
print(n .. " joueur(s) modifié(s)")

-- Changer le job d'un joueur spécifique
if User.update({ job = "medic" }, { identifier = "license:abc" }) == 0 then
    print("Joueur introuvable")
end
```

Le `where` est obligatoire et ne doit pas être vide : `User.update({ money = 0 }, {})` lève une erreur, pour ne jamais modifier toute la table par accident.

Ce `where` n'accepte que des **égalités** (chaîne, booléen ou nombre fini) : un `OrvexORM.op` ou une table y lèvent une erreur. C'est vrai aussi pour `delete`, `forceDelete`, `restore`, `increment` / `decrement` de classe et pour `tx:update` / `tx:delete` des transactions. Pour une condition avec opérateur, utilise `User.query():where(...)` puis écris chaque instance, ou une requête paramétrée `OrvexORM.rawExec`.

Les hooks `beforeBulkUpdate` / `afterBulkUpdate` sont déclenchés (pas `beforeUpdate`, qui reçoit une instance). Sur un modèle `softDelete`, `update`, `increment` / `decrement` et `delete` de classe ne touchent pas les lignes déjà supprimées (`deleted_at IS NULL` est ajouté).

**SQL généré :**
```sql
UPDATE users SET money = ? WHERE job = ?
```

### Quelle méthode choisir ?

| Situation | Méthode |
|---|---|
| Tu as déjà l'objet joueur | `player:update()` |
| Tu veux modifier sans lire d'abord | `User.update()` |
| Tu veux modifier plusieurs lignes d'un coup | `User.update()` |

---

## Delete — Supprimer

### Instance : `player:delete()`

Supprime **un joueur précis**.

```lua
local player = User.find({ identifier = "license:abc" })

if player then
    player:delete()
    print("Joueur supprimé !")
end
```

**SQL généré :**
```sql
DELETE FROM users WHERE identifier = ?
```

### Classe : `User.delete(where)`

Supprime des lignes **par condition**, sans les chercher d'abord. Retourne le nombre de lignes supprimées et déclenche `beforeBulkDelete` / `afterBulkDelete`.

```lua
-- Supprimer tous les chômeurs
local n = User.delete({ job = "unemployed" })
```

**SQL généré :**
```sql
DELETE FROM users WHERE job = ?
```

:::caution[Attention aux suppressions en masse]
`User.delete({ job = "unemployed" })` supprime **toutes** les lignes qui correspondent. Vérifie bien ta condition avant de lancer une suppression en masse.
:::

---

## Méthodes avancées

### `findOrFail` — Trouver ou erreur

Comme `find()`, mais lève une erreur si aucune ligne ne correspond. Utile quand tu es **sûr** que la ligne existe.

```lua
local player = User.findOrFail({ identifier = "license:abc" })
-- Si le joueur n'existe pas → erreur : "[OrvexORM] Record not found in 'users' where identifier=license:abc"

-- Plus besoin de vérifier nil !
print(player.money)
```

### `first` — Premier résultat

Raccourci qui renvoie la première ligne correspondante.

```lua
-- Avec un filtre
local cop = User.first({ job = "police" })

-- Sans filtre (premier de la table)
local anyone = User.first()
```

### `exists` — Vérifier l'existence

Retourne `true` ou `false` sans charger les données. Plus rapide que `find()`.

```lua
if User.exists({ identifier = "license:abc" }) then
    print("Le joueur existe !")
end
```

### `pluck` — Extraire une colonne

Retourne un tableau avec uniquement les valeurs d'une colonne.

```lua
local jobs = User.pluck("job")
-- { "police", "medic", "firefighter", "unemployed" }

local moneys = User.pluck("money", { job = "police" })
-- { 1500, 3000, 800 }
```

### `keyBy` et `pluckKeyed` — Indexer par une colonne

`keyBy` retourne les instances indexées par une colonne, `pluckKeyed` une colonne indexée par une autre. Sur une clé en double, la dernière ligne l'emporte ; une clé `NULL` lève une erreur.

```lua
local cops = User.keyBy("identifier", { job = "police" })
local cop = cops["license:abc"]

local moneyById = User.pluckKeyed("money", "identifier", { job = "police" })
-- { ["license:abc"] = 1500, ["license:def"] = 3000 }
```

### `toTable` — Envoyer au client

Une instance contient des champs internes et une métatable : elle ne passe pas telle quelle dans `TriggerClientEvent` ou `json.encode`. Utilise `:toTable()` pour obtenir une copie plate de l'instance.

`toTable()` copie **toutes** les colonnes lues, ainsi que les relations chargées avec `include`. Ne lis donc que les colonnes que le client doit voir, avec `select` :

```lua
local player = User.find({ identifier = "license:abc" }, { select = { "identifier", "money", "job" } })
TriggerClientEvent("myresource:playerData", src, player:toTable())
```

:::caution[Ce que le client reçoit]
Tout ce que tu envoies avec `TriggerClientEvent` est lisible par le joueur. Une colonne réservée au serveur (adresse IP, jetons, identifiants d'autres joueurs, colonnes d'une relation incluse) ne doit jamais partir au client : lis-la sans `toTable()`, ou construis une table avec les seuls champs utiles.
:::

### `refresh` — Recharger depuis la base

Recharge les colonnes d'une instance depuis la base de données. Retourne `false` si la ligne n'existe plus. Comme `update`, `delete`, `forceDelete`, `restore`, `increment` et `decrement` d'instance, il a besoin de la valeur de la clé primaire : une instance chargée par un `:select()` du query builder qui ne la contient pas lève une erreur au lieu de viser une autre ligne.

```lua
if player:refresh() then
    print(player.money)  -- données fraîches
end
```

### `updateWhere` / `deleteWhere` — Alias lisibles

```lua
-- Même chose que User.update(data, where), mais le where d'abord
User.updateWhere({ identifier = "license:abc" }, { money = 9999 })

-- Plus lisible que User.delete(where)
User.deleteWhere({ job = "unemployed" })
```

---

### `findOrCreate` — Trouver ou créer

```lua
local player, created = User.findOrCreate(
    { identifier = "license:abc" },        -- cherche avec ces conditions
    { money = 500, job = "unemployed" }     -- valeurs par défaut si création
)

if created then
    print("Nouveau joueur !")
else
    print("Joueur existant : " .. player.money .. "$")
end
```

### `updateOrCreate` — Mettre à jour ou créer

```lua
local player, created = User.updateOrCreate(
    { identifier = "license:abc" },
    { money = 1000, job = "police" }
)
```

Le `where` de `findOrCreate` et `updateOrCreate` sert aussi de données à la ligne créée : il n'accepte que des égalités (un `OrvexORM.op` lève une erreur). Avec `softDelete`, la recherche ignore les lignes supprimées en douceur : si la ligne correspondante a été supprimée, une nouvelle ligne est créée. Pose un **index unique** sur les colonnes du `where` (par exemple `identifier`) pour empêcher les doublons.

### `createMany` — Insérer en masse

```lua
User.createMany({
    { identifier = "license:a", money = 100, job = "police" },
    { identifier = "license:b", money = 200, job = "medic" },
    { identifier = "license:c", money = 300, job = "mechanic" },
})
-- SQL: INSERT INTO users (...) VALUES (...), (...), (...)
```

Si les lignes n'ont pas toutes les mêmes clés, `createMany` fait un `INSERT` par jeu de clés, tous dans une même transaction : aucune colonne n'est perdue.

### `increment` / `decrement` — Incrémenter / Décrémenter

```lua
-- Sur la classe : modifier sans chercher d'abord
User.increment("money", 100, { identifier = "license:abc" })
User.decrement("money", 50, { identifier = "license:abc" })

-- Sur l'instance : modifier un joueur qu'on a déjà (amount = 1 par défaut)
player:increment("money", 100)
player:decrement("money", 50)
player:increment("kills")
-- SQL: UPDATE users SET money = money + ? WHERE identifier = ?
```

:::tip[Préfère increment à update pour les compteurs]
`player:update({ money = player.money + 100 })` écrit une valeur calculée à partir d'une lecture : si une autre écriture a eu lieu entre-temps, elle est écrasée. `increment` fait le calcul dans MySQL (`money = money + ?`) et ne perd rien. Sur la classe, `amount` est **obligatoire** : `User.increment("money", 100, where)`. Il doit être un nombre fini : une chaîne, `NaN` ou l'infini lèvent une erreur (convertis un montant venu du client avec `tonumber` et borne-le).
:::

---

## Soft Delete (Suppression douce)

Si ton modèle a `softDelete = true`, les suppressions remplissent `deleted_at` au lieu d'effacer la ligne.

```lua
local User = ORM.model("users", { ... }, { softDelete = true })

player:delete()          -- Met deleted_at
player:forceDelete()     -- Supprime vraiment
player:restore()         -- Restaure (remet deleted_at à NULL)
```

`restore` ne touche que les lignes déjà supprimées : sur une ligne active, il renvoie `0` sans modifier `updated_at`. De même, `delete()` sur une ligne déjà supprimée renvoie `0` et garde sa date de suppression d'origine.

Les requêtes `find`, `findAll`, `first`, `count` et `query()` excluent automatiquement les lignes supprimées, y compris quand tu combines des `orWhere` (le filtre reste toujours appliqué). Pour lire une ligne supprimée avec `find`, mets une condition explicite sur `deleted_at`, ou utilise `withTrashed()`.

```lua
User.withTrashed():get()    -- Inclure les supprimés
User.onlyTrashed():get()    -- Seulement les supprimés
```

---

## Timestamps automatiques

Si ton modèle a `timestamps = true`, `created_at` et `updated_at` sont gérés automatiquement.

```lua
local User = ORM.model("users", { ... }, { timestamps = true })

local p = User.create({ identifier = "license:abc", money = 500 })
-- created_at et updated_at sont remplis automatiquement

p:update({ money = 1000 })
-- updated_at est mis à jour automatiquement
```

Tu n'as pas besoin de déclarer `created_at` / `updated_at` (ni `deleted_at` avec `softDelete`) dans les champs du modèle : la validation les accepte quand l'option est active. Les dates sont écrites en UTC, au format `AAAA-MM-JJ HH:MM:SS`. À la lecture, ces colonnes (et tous les champs `date`, `datetime` ou `timestamp`) reviennent toujours sous forme de chaîne au même format, même si le pilote les renvoie en nombre (des millisecondes) : `p.created_at` vaut par exemple `"2026-11-19 10:00:00"`. Une ligne insérée en SQL brut doit fournir `created_at` et `updated_at` elle-même : les colonnes n'ont pas de valeur par défaut dans la base.

---

## Récapitulatif

| Opération | Méthode classe (`.`) | Méthode instance (`:`) |
|---|---|---|
| Créer | `User.create(data)` | — |
| Créer avec relations | `User.createWith(data)` | — |
| Créer en masse | `User.createMany(rows)` | — |
| Upsert | `User.upsert(data)` | — |
| Trouver ou créer | `User.findOrCreate(where, defaults)` | — |
| Mettre à jour ou créer | `User.updateOrCreate(where, data)` | — |
| Lire une ligne | `User.find(where)` | — |
| Lire une ligne (ou erreur) | `User.findOrFail(where)` | — |
| Premier résultat | `User.first(where?)` | — |
| Lire plusieurs | `User.findAll(where, opts?)` | — |
| Lire tout | `User.all(opts?)` | — |
| Existe ? | `User.exists(where)` | — |
| Extraire une colonne | `User.pluck(col, where?)` | — |
| Indexer par une colonne | `User.keyBy(col, where?)`, `User.pluckKeyed(value, key, where?)` | — |
| Modifier | `User.update(data, where)` → lignes touchées | `player:update(data)` |
| Modifier (alias, where d'abord) | `User.updateWhere(where, data)` | — |
| Supprimer | `User.delete(where)` | `player:delete()` |
| Supprimer (alias) | `User.deleteWhere(where)` | — |
| Supprimer (force) | `User.forceDelete(where)` | `player:forceDelete()` |
| Restaurer | `User.restore(where)` | `player:restore()` |
| Incrémenter | `User.increment(col, n, where)` | `player:increment(col, n)` |
| Décrémenter | `User.decrement(col, n, where)` | `player:decrement(col, n)` |
| Recharger | — | `player:refresh()` |
| Convertir en table | — | `player:toTable()` |
| Lire une colonne nommée comme une méthode | — | `player:getAttribute(col)` |
