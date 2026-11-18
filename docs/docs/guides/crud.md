---
sidebar_position: 2
title: "Opérations CRUD — ORM Lua pour FiveM"
sidebar_label: "CRUD (Créer, Lire, Modifier, Supprimer)"
description: "Créer, lire, modifier et supprimer des lignes avec OrvexORM sur FiveM : create, upsert, find, findAll, update, delete, soft delete et timestamps."
---

# CRUD (Créer, Lire, Modifier, Supprimer)

CRUD est un acronyme pour les 4 opérations de base qu'on fait avec une base de données :

- **C**reate (Créer)
- **R**ead (Lire)
- **U**pdate (Modifier)
- **D**elete (Supprimer)

Tout le long de cette page, on utilisera ce modèle :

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
- Le SQL montré ici est simplifié : en vrai, chaque nom de colonne et de table est entre backticks (`` `users`.`money` ``), ce qui permet d'utiliser des mots réservés comme `group` ou `key` comme noms de colonnes.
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

Insère une ligne, **ou met à jour** si elle existe déjà (basée sur la clé primaire ou unique).

C'est très utile pour sauvegarder des données sans se soucier de savoir si le joueur existe déjà :

```lua
-- Si "license:abc" n'existe pas → INSERT
-- Si "license:abc" existe déjà  → UPDATE money
User.upsert({
    identifier = "license:abc",
    money      = 2000,
})
```

**SQL généré :**
```sql
INSERT INTO users (identifier, money) VALUES (?, ?)
ON DUPLICATE KEY UPDATE identifier = VALUES(identifier), money = VALUES(money)
```

:::tip[Quand utiliser upsert ?]
Utilise `upsert` quand tu veux sauvegarder des données sans savoir si la ligne existe déjà. C'est parfait pour les systèmes de sauvegarde automatique.
:::

:::info[upsert et timestamps]
Avec `timestamps = true`, `created_at` n'est pas réécrasé quand la ligne existe déjà : seuls les autres champs sont mis à jour.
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

print(#cops .. " policiers trouves")  -- "3 policiers trouvés"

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

Modifie **un joueur spécifique** qu'on a déjà récupéré avec `find()`.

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

### Classe : `User.update(data, where)`

Modifie des lignes **sans les chercher d'abord**. Plus rapide si tu n'as pas besoin de lire les données. Attention à l'ordre : **les données d'abord, le `where` ensuite** (`updateWhere` prend l'ordre inverse).

```lua
-- Mettre tous les chômeurs à 0$
local n = User.update({ money = 0 }, { job = "unemployed" })
print(n .. " joueur(s) modifie(s)")

-- Changer le job d'un joueur spécifique
if User.update({ job = "medic" }, { identifier = "license:abc" }) == 0 then
    print("Joueur introuvable")
end
```

Le `where` est obligatoire et ne doit pas être vide : `User.update({ money = 0 }, {})` lève une erreur, pour ne jamais modifier toute la table par accident. Il n'accepte que des **égalités** (chaîne, booléen ou nombre fini) : un `OrvexORM.op` ou une table y lèvent une erreur. C'est vrai aussi pour `delete`, `forceDelete`, `restore`, `increment` / `decrement` de classe et pour `tx:update` / `tx:delete` des transactions. Pour une condition avec opérateur, utilise `User.query():where(...)` puis écris chaque instance, ou une requête paramétrée `OrvexORM.rawExec`. Les hooks `beforeBulkUpdate` / `afterBulkUpdate` sont déclenchés (pas `beforeUpdate`, qui reçoit une instance). Sur un modèle `softDelete`, `update`, `increment` / `decrement` et `delete` de classe ne touchent pas les lignes déjà supprimées (`deleted_at IS NULL` est ajouté).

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

Supprime **un joueur spécifique**.

```lua
local player = User.find({ identifier = "license:abc" })

if player then
    player:delete()
    print("Joueur supprime !")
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

Comme `find()`, mais lance une erreur si le joueur n'est pas trouvé. Utile quand tu es **sûr** que la ligne doit exister.

```lua
local player = User.findOrFail({ identifier = "license:abc" })
-- Si le joueur n'existe pas → erreur : "Record not found in 'users' where identifier=license:abc"

-- Plus besoin de vérifier nil !
print(player.money)
```

### `first` — Premier résultat

Raccourci pour trouver le premier enregistrement correspondant.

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

### `toTable` — Envoyer au client

Une instance contient des champs internes et une métatable : elle ne passe pas telle quelle dans `TriggerClientEvent` ou `json.encode`. Utilise `:toTable()` pour obtenir une copie plate, prête à être envoyée.

```lua
local player = User.find({ identifier = "license:abc" })
TriggerClientEvent("myresource:playerData", src, player:toTable())
```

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

Le `where` de `findOrCreate` et `updateOrCreate` sert aussi de données à la ligne créée : il n'accepte que des égalités (un `OrvexORM.op` lève une erreur). Avec `softDelete`, la recherche ne voit pas les lignes supprimées en douceur : une ligne supprimée qui correspond donne une nouvelle ligne. Pose un **index unique** sur les colonnes du `where` (par exemple `identifier`) pour empêcher les doublons.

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

Si ton modèle a `softDelete = true`, les suppressions mettent `deleted_at` au lieu de supprimer la ligne.

```lua
local User = ORM.model("users", { ... }, { softDelete = true })

player:delete()          -- Met deleted_at
player:forceDelete()     -- Supprime vraiment
player:restore()         -- Restaure (remet deleted_at à NULL)
```

Les queries `find`, `findAll`, `first`, `count` et `query()` excluent automatiquement les lignes supprimées, y compris quand tu combines des `orWhere` (le filtre reste toujours appliqué). Pour lire une ligne supprimée avec `find`, mets une condition explicite sur `deleted_at`, ou utilise `withTrashed()`.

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

Tu n'as pas besoin de déclarer `created_at` / `updated_at` (ni `deleted_at` avec `softDelete`) dans les champs du modèle : la validation les accepte quand l'option est active. Les dates sont écrites en UTC, au format `AAAA-MM-JJ HH:MM:SS`.

---

## Récapitulatif

| Opération | Méthode classe (`.`) | Méthode instance (`:`) |
|---|---|---|
| Créer | `User.create(data)` | — |
| Créer avec relations | `User.createWith(data)` | — |
| Créer en masse | `User.createMany(rows)` | — |
| Upsert | `User.upsert(data)` | — |
| Trouver ou créer | `User.findOrCreate(where, defaults)` | — |
| MAJ ou créer | `User.updateOrCreate(where, data)` | — |
| Lire un | `User.find(where)` | — |
| Lire un (ou erreur) | `User.findOrFail(where)` | — |
| Premier résultat | `User.first(where?)` | — |
| Lire plusieurs | `User.findAll(where, opts?)` | — |
| Lire tout | `User.all(opts?)` | — |
| Existe ? | `User.exists(where)` | — |
| Extraire colonne | `User.pluck(col, where?)` | — |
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
