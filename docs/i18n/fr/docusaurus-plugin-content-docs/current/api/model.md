---
sidebar_position: 2
title: "Référence de l'API Model — ORM Lua FiveM"
sidebar_label: "Model"
description: "Référence des méthodes d'un modèle OrvexORM pour FiveM : CRUD, conditions where, agrégations, relations, soft delete, hooks et scopes en Lua."
---

# Model

Toutes les méthodes disponibles sur un modèle créé avec `ORM.model()`.

```lua
local User = ORM.model("users", { ... })
-- User est un OrvexModel
```

---

## Conventions

Ces règles valent pour toutes les méthodes de cette page.

### Valeurs de retour

| Famille | Retour |
|---|---|
| `update`, `updateWhere`, `delete`, `deleteWhere`, `forceDelete`, `restore`, `increment`, `decrement` | `integer` : le nombre de lignes que le driver déclare touchées. `0` = rien n'a changé (aucune ligne ne correspondait). Un nombre est toujours « vrai » en Lua : teste `n > 0`, pas `if n then`. |
| `create`, `createWith` | L'instance créée |
| `createMany`, `upsert` | `true` (un `INSERT` renvoie un id, pas un nombre de lignes) |
| `find`, `first`, `findOrFail` | Une instance, ou `nil` (`findOrFail` lève une erreur) |
| `findAll`, `all` | Une liste, éventuellement vide `{}` |

### Erreurs

Une mauvaise utilisation **lève une erreur Lua** dont la position pointe vers **ta** ligne de code (pas vers l'intérieur de la librairie) :

- `update` / `delete` / `forceDelete` / `restore` / `increment` / `decrement` sans `where` (ou avec `{}`) : `update() requires a where clause`. C'est volontaire, pour ne jamais toucher toute la table par accident.
- Données invalides (mauvais type, colonne inconnue) : voir [Validation](/docs/guides/validation). Quand plusieurs champs sont invalides, c'est le premier dans l'ordre alphabétique qui est signalé, toujours le même.
- `restore` sur un modèle sans `softDelete` ; relation inconnue ; identifiant SQL invalide.

Une erreur SQL remontée par le driver est une erreur Lua elle aussi. Utilise `pcall` pour les capturer.

### Conditions (`where`)

- Dans une table `{ colonne = valeur }`, chaque valeur est une **égalité**. Un opérateur s'écrit `OrvexORM.op(operateur, valeur)` : `{ money = OrvexORM.op(">", 100) }`. Une table ordinaire (l'ancienne syntaxe `{ money = { ">", 100 } }`) lève une erreur.
- `OrvexORM.op` est accepté par `find`, `findAll`, `findOrFail`, `first`, `exists`, `count`, `pluck`, `keyBy`, `pluckKeyed`, `sum` / `avg` / `min` / `max`, `countByRelation` et le query builder (donc les scopes).
- `update` / `updateWhere`, `delete` / `deleteWhere`, `forceDelete`, `restore`, `increment` / `decrement`, `findOrCreate` et `updateOrCreate` n'acceptent que des égalités : un `OrvexORM.op` y lève une erreur.
- Une valeur doit être une chaîne, un booléen ou un nombre fini (pas de table, de `NaN` ni d'infini). Ne passe jamais un argument d'event client sans le convertir : voir [Valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client). `OrvexORM.NULL` est refusé dans un `where` : utilise `whereNull()`.
- La valeur doit aussi correspondre au type déclaré de la colonne (`Codes.find({ code = 0 })` sur une colonne `string` lève `expected string, got number`), et un `where` vide passé explicitement (`{}`, ou `{ discord = nil }`, qui est la même table en Lua) lève une erreur au lieu de viser toutes les lignes. Sans argument, `find`, `findAll`, `first`, `count`... restent sans filtre. Détails dans [Valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client).
- Dans les **données** d'écriture (`create`, `update`, `upsert`...), un champ `number` ou `float` refuse aussi `NaN` et l'infini (`[OrvexORM] Field 'x': expected a finite number, got nan`). Pour mettre une colonne à `NULL`, passe [`OrvexORM.NULL`](/docs/api/orm#ormnull) : une valeur `nil` est simplement absente de la table.

### Ordre des arguments

L'API a quelques irrégularités historiques, conservées pour la compatibilité :

| Méthodes | Ordre |
|---|---|
| `update(data, where)` | **data** puis where (comme `instance:update(data)`) |
| `updateWhere(where, data)` | **where** puis data (alias de `update`, ordre inverse) |
| `count(where?)` | **where** seulement |
| `sum / avg / min / max(column, where?)` | **colonne** puis where |
| `increment / decrement(column, amount, where)` | `amount` **obligatoire** (sur l'instance, `instance:increment(column, amount?)` vaut 1 par défaut) |
| `find(where?, opts?)` / `findAll(where?, opts?)` | `where` optionnel : `findAll()` = toute la table, `find()` = la première ligne |
| Sélection de colonnes | `opts.select` de `find`/`findAll` prend un **tableau** (`{ "identifier", "money" }`) ou une chaîne de noms séparés par des virgules (`"identifier, money"`) ; `:select()` du builder prend une **chaîne** |

### Async

Chaque méthode qui lit ou écrit attend la base : appelle-la depuis un thread, un event ou une commande ([Async et threads](/docs/getting-started#async-et-threads)). Définir un modèle, une relation, un scope ou un hook ne fait aucune requête.

### Les données de l'appelant ne sont pas modifiées

`create`, `createMany`, `upsert`, `update` et les hooks `before*` travaillent sur une **copie** de ta table : tu peux réutiliser un modèle de données sans qu'il reçoive `created_at` ou les modifications d'un hook.

---

## CRUD

### `Model.create(data)` → `OrvexInstance`

Insère une nouvelle ligne.

```lua
local player = User.create({ identifier = "license:abc", money = 500 })
```

---

### `Model.find(where?, opts?)` → `OrvexInstance | nil`

Retourne la première ligne correspondante, ou `nil`. La requête porte un `LIMIT 1`. `where` accepte les opérateurs (`{ money = OrvexORM.op(">", 100) }`) ; sans `where`, retourne la première ligne de la table.

| Option | Type | Description |
|---|---|---|
| `include` | `string[]` | Relations à charger en même temps (eager loading). Un tableau de noms sans trou : une chaîne, une table à clés ou un trou lèvent `[OrvexORM] findOpts.include must be an array of relation names, like { "cars", "profile" }` |
| `select` | `string[]` ou `string` | Colonnes à lire (noms simples, validés et échappés ; une chaîne est découpée sur les virgules) ; la clé primaire est toujours ajoutée, ainsi que les clés des relations de `include` |

```lua
local player = User.find({ identifier = "license:abc" })

-- Avec eager loading
local player = User.find({ identifier = "license:abc" }, {
    include = { "profile", "vehicles" }
})
```

Avec `select` et `include` ensemble, les colonnes dont les relations ont besoin pour se charger sont ajoutées au `SELECT`, sans doublon, après les colonnes demandées et la clé primaire : la clé étrangère pour un `belongsTo`, la clé locale (ou la clé primaire) pour les autres relations. Les instances portent donc ces colonnes en plus.

```lua
Vehicle.findAll({}, { select = { "plate" }, include = { "owner" } })
-- SELECT `plate`, `id`, `owner_id` FROM `vehicles`
```

Les colonnes `date`, `datetime` et `timestamp` (dont `created_at`, `updated_at` et `deleted_at`) sont toujours lues sous forme de chaîne `"AAAA-MM-JJ[ HH:MM:SS]"`, même quand le driver renvoie un nombre : voir [Types de champs](/docs/api/orm#types-de-champs-disponibles).

---

### `Model.findAll(where?, opts?)` → `OrvexInstance[]`

Retourne toutes les lignes correspondantes (`{}` si aucune). Sans `where`, retourne toute la table. Mêmes options que `find`.

```lua
local cops = User.findAll({ job = "police" })
```

Avec `opts.include`, les relations sont chargées en **eager loading batché** : une requête par relation et par lot de `OrvexBuilder.MAX_IN_VALUES` clés (10 000 par défaut), quel que soit le nombre de résultats (pas de problème N+1). `hasOne`, `hasMany` et `belongsTo` utilisent `WHERE fk IN (...)`, `belongsToMany` une jointure sur la table pivot pour tous les parents du lot. Les clés sont appariées sans tenir compte de leur type : `1`, `1.0` et `"1"` désignent la même ligne, comme en MySQL. Les clés texte, elles, sont comparées en respectant la casse : un enfant dont la clé ne diffère de celle du parent que par la casse (`"license:abc"` pour `"License:ABC"`) peut être renvoyé par la requête `IN` (collation insensible à la casse sur MySQL et MariaDB, `LOWER()` sur une colonne `string` sous PostgreSQL), mais `include` ne le rattache pas et `countByRelation` ne le compte pas, alors que `:get()` le renvoie. Garde une seule casse pour ces clés.

```lua
local cops = User.findAll({ job = "police" }, {
    include = { "profile", "vehicles" }
})

for _, cop in ipairs(cops) do
    print(cop.profile.bio)   -- déjà chargé
    print(#cop.vehicles)     -- déjà chargé
end
```

---

### `Model.all(opts?)` → `OrvexInstance[]`

Retourne toutes les lignes de la table. Raccourci pour `Model.findAll({}, opts)`.

```lua
local everyone = User.all()

-- Avec eager loading
local everyone = User.all({ include = { "vehicles" } })
```

---

### `Model.upsert(data, opts?)` → `boolean`

Insère ou met à jour si la clé primaire (ou une clé unique) existe déjà. Déclenche `beforeUpsert(data)` puis `afterUpsert(data)`. Avec `timestamps = true`, `created_at` n'est **pas** réécrasé sur les lignes existantes : seuls les autres champs sont mis à jour via `ON DUPLICATE KEY UPDATE`.

Sur un modèle `softDelete`, `upsert` remet aussi `deleted_at` à `NULL`, dans l'`INSERT` comme dans le `ON DUPLICATE KEY UPDATE` : une ligne supprimée en douceur qui a la même clé est **restaurée**. `afterUpsert` reçoit alors une ligne avec `deleted_at = OrvexORM.NULL`.

`opts.conflict` désigne la cible du conflit, la clé primaire par défaut, sous forme de tableau de colonnes ; ses colonnes ne sont jamais mises à jour. Sur MySQL et MariaDB, `ON DUPLICATE KEY UPDATE` réagit à toute clé unique, et `conflict` retire seulement ses colonnes de la mise à jour. Sur PostgreSQL (`ON CONFLICT ... DO UPDATE`), seule la cible compte, et ses colonnes doivent figurer dans `data`. Détails dans [CRUD](/docs/guides/crud#modelupsertdata).

```lua
User.upsert({ identifier = "license:abc", money = 2000 })
User.upsert({ steam_id = "steam:110000", money = 2000 }, { conflict = { "steam_id" } })
```

---

### `Model.update(data, where)` → `integer`

Met à jour les lignes correspondant à `where` et retourne le nombre de lignes touchées. Déclenche `beforeBulkUpdate(data, where)` puis `afterBulkUpdate(data, where, affected)`. Avec `softDelete`, les lignes supprimées en douceur ne sont pas touchées (`AND deleted_at IS NULL`), sauf si `where` contient lui-même `deleted_at`. `data` ne peut pas contenir `deleted_at`, ni `created_at` / `updated_at` sans `allowManagedColumns` (voir [Validation](/docs/guides/validation#les-colonnes-gérées-par-lorm)).

```lua
local n = User.update({ money = 0 }, { job = "unemployed" })
print(n .. " joueur(s) remis à zéro")
```

:::caution
Le paramètre `where` est **obligatoire** et ne doit pas être vide : sinon, toute la table serait modifiée.
:::

---

### `Model.delete(where)` → `integer`

Supprime les lignes correspondant à `where` et retourne le nombre de lignes touchées. Si le soft delete est activé, marque les lignes comme supprimées (met `deleted_at`) ; une ligne déjà supprimée garde sa date de suppression (`AND deleted_at IS NULL`). Déclenche `beforeBulkDelete(where)` puis `afterBulkDelete(where, affected)`.

```lua
User.delete({ job = "unemployed" })
```

---

### `Model.createMany(rows)` → `boolean`

Insère plusieurs lignes en une seule requête. Si les lignes n'ont pas toutes les mêmes clés, un `INSERT` est fait par jeu de clés, tous dans une même transaction (aucune colonne n'est perdue). Chaque ligne est validée ; `beforeCreate` est déclenché pour chaque ligne (sur une copie), puis `afterBulkCreate(rows)` une fois. Aucune instance n'est construite. Un tableau avec un trou (`{ row1, nil, row3 }`) lève `[OrvexORM] createMany: the rows array has a nil hole` avant toute écriture.

```lua
User.createMany({
    { identifier = "license:a", money = 100, job = "police" },
    { identifier = "license:b", money = 200, job = "medic" },
    { identifier = "license:c", money = 300, job = "mechanic" },
})
```

---

### `Model.findOrCreate(where, defaults?)` → `OrvexInstance, boolean`

Cherche un enregistrement, ou le crée s'il n'existe pas (avec `where` + `defaults`). Retourne l'instance et un booléen `created`. `where` n'accepte que des égalités, puisqu'il sert aussi de données à la ligne créée. Ce n'est pas atomique : deux appels simultanés peuvent tous les deux créer la ligne si aucune clé unique ne l'empêche. Avec `softDelete`, la recherche ne voit pas les lignes supprimées en douceur : une ligne « supprimée » qui correspond donne une **nouvelle** ligne. Pose un index unique sur les colonnes du `where` pour qu'un doublon lève une erreur au lieu d'être inséré (c'est vrai aussi pour `updateOrCreate`).

```lua
local player, created = User.findOrCreate(
    { identifier = "license:abc" },        -- condition de recherche
    { money = 500, job = "unemployed" }     -- valeurs par défaut si création
)

if created then
    print("Nouveau joueur créé !")
end
```

---

### `Model.updateOrCreate(where, data)` → `OrvexInstance, boolean`

Met à jour un enregistrement existant (via `instance:update`, donc `beforeUpdate`/`afterUpdate`), ou en crée un nouveau (`beforeCreate`/`afterCreate`). Comme `findOrCreate`, la recherche ignore les lignes supprimées en douceur : un index unique évite les doublons. Si la ligne trouvée a été supprimée entre-temps (lecture en cache, autre serveur), il cherche à nouveau dans la base, puis crée la ligne.

```lua
local player, created = User.updateOrCreate(
    { identifier = "license:abc" },   -- condition de recherche
    { money = 1000, job = "police" }  -- données à mettre à jour ou créer
)
```

---

### `Model.increment(column, amount, where)` → `integer`

Incrémente une colonne numérique, de façon atomique côté MySQL (`money = money + ?`). `amount` est obligatoire et doit être un nombre fini (une chaîne, `NaN` ou l'infini lèvent une erreur). Avec `softDelete`, les lignes supprimées en douceur ne sont pas touchées (comme `decrement`). Aucun hook n'est déclenché. Avec `timestamps = true`, `updated_at` est aussi posé.

```lua
User.increment("money", 100, { identifier = "license:abc" })
-- SQL: UPDATE `users` SET `money` = `money` + ? WHERE `identifier` = ?
```

---

### `Model.decrement(column, amount, where)` → `integer`

Décrémente une colonne numérique (`amount` obligatoire, aucun hook, `updated_at` posé avec `timestamps = true`).

```lua
User.decrement("money", 50, { identifier = "license:abc" })
```

---

### `Model.findOrFail(where, opts?)` → `OrvexInstance`

Comme `find()`, mais lève une erreur si aucun enregistrement n'est trouvé.

```lua
local player = User.findOrFail({ identifier = "license:abc" })
-- Erreur si non trouvé : "[OrvexORM] Record not found in 'users' where identifier=license:abc"
```

---

### `Model.first(where?)` → `OrvexInstance | nil`

Retourne le premier enregistrement correspondant. Raccourci pour `query():where(...):first()`.

```lua
local cop = User.first({ job = "police" })
local anyone = User.first()  -- premier de la table
```

---

### `Model.exists(where)` → `boolean`

Vérifie si un enregistrement existe sans charger les données.

```lua
if User.exists({ identifier = "license:abc" }) then
    print("Le joueur existe")
end
```

---

### `Model.pluck(column, where?)` → `any[]`

Retourne un tableau qui ne contient que les valeurs d'une colonne.

```lua
local jobs = User.pluck("job")                        -- tous les jobs
local moneys = User.pluck("money", { job = "police" }) -- argent des policiers
```

`pluck` rend la valeur du pilote, sans le décodage d'une instance : avec le pilote intégré, une colonne `date`, `datetime` ou `timestamp` donne un nombre de millisecondes (`1700000000000`), là où une instance lit une chaîne `"AAAA-MM-JJ HH:MM:SS"`, et une colonne `json` donne son texte. Il en va de même pour `min` et `max`.

---

### `Model.keyBy(column, where?)` → `table<any, OrvexInstance>`

Les instances qui correspondent à `where`, indexées par la valeur de `column`. Raccourci de `Model.query():where(where):keyBy(column)` : voir [`:keyBy`](./builder.md#keybycolumn--tableany-orvexinstance) pour les doublons et les clés `NULL`.

```lua
local cops = User.keyBy("identifier", { job = "police" })
```

---

### `Model.pluckKeyed(valueColumn, keyColumn, where?)` → `table<any, any>`

`valueColumn` indexé par `keyColumn`, sans créer d'instances. Raccourci de `Model.query():where(where):pluckKeyed(valueColumn, keyColumn)` : voir [`:pluckKeyed`](./builder.md#pluckkeyedvaluecolumn-keycolumn--tableany-any).

```lua
local moneyById = User.pluckKeyed("money", "identifier", { job = "police" })
-- { ["license:abc"] = 1500, ["license:def"] = 3000 }
```

---

### `Model.updateWhere(where, data)` → `integer`

Alias de `update(data, where)` avec les arguments **dans l'ordre inverse** (where d'abord). Mêmes hooks et même retour.

```lua
User.updateWhere({ identifier = "license:abc" }, { money = 9999 })
```

---

### `Model.deleteWhere(where)` → `integer`

Alias de `delete(where)`.

```lua
User.deleteWhere({ job = "unemployed" })
```

---

### `Model.forceDelete(where)` → `integer`

Supprime définitivement (ignore le soft delete). Déclenche les hooks `beforeBulkDelete` / `afterBulkDelete`.

```lua
User.forceDelete({ identifier = "license:old" })
```

---

### `Model.restore(where)` → `integer`

Restaure des lignes supprimées en douceur (remet `deleted_at` à `NULL`). Nécessite `softDelete = true` et un `where` non vide. Seules les lignes déjà supprimées sont touchées (`AND deleted_at IS NOT NULL`) : une ligne active qui correspond au `where` n'est pas modifiée (son `updated_at` reste le même) et n'est pas comptée. Aucun hook n'est déclenché.

```lua
User.restore({ identifier = "license:abc" })
```

---

### `Model.createWith(data)` → `OrvexInstance`

Crée un enregistrement avec des relations imbriquées (nested writes). Les clés de relation sont automatiquement détectées. Les lignes d'une relation `hasMany` ou `belongsToMany` forment un tableau sans trou : sinon `[OrvexORM] createWith: '<relation>' nested rows have a nil hole`, levé avant toute écriture.

:::danger[Jamais de données client brutes]
**Toute** clé de `data` qui porte le nom d'une relation est traitée comme une écriture imbriquée : un client qui ajoute `roles = { { name = "admin" } }` à sa table crée des lignes liées. Ne passe jamais une table reçue d'un client à `createWith` sans la filtrer : copie seulement les champs attendus.
:::

```lua
-- Définir les relations
User.hasOne("profile", Profile, { foreignKey = "user_id" })
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })

-- Créer avec des relations imbriquées
local player = User.createWith({
    identifier = "license:abc",
    money      = 500,
    -- Nested hasOne
    profile = { bio = "Salut !", avatar = "avatar.png" },
    -- Nested hasMany
    vehicles = {
        { plate = "ABC123", model = "sultan" },
        { plate = "XYZ789", model = "adder" },
    },
})
```

Déroulement :
1. Toutes les lignes imbriquées sont **validées d'abord** : une donnée invalide n'écrit rien.
2. `INSERT INTO users ...` (via `create`, donc avec ses hooks).
3. Les lignes `hasOne` / `hasMany` reçoivent la clé étrangère, passent par les hooks `beforeCreate` de leur modèle (sur une copie, une fois par ligne), puis partent dans **une seule transaction**, en `INSERT` multi-lignes (une requête par table) : ici `INSERT INTO profiles ...` et `INSERT INTO vehicles ... VALUES (...), (...)`.
4. Pour `belongsToMany`, chaque ligne liée est créée avec `create` (il faut son id, ses hooks sont donc déclenchés), puis les lignes pivot sont insérées dans la même transaction.
5. Une fois la transaction validée, `afterBulkCreate(rows)` est déclenché une fois par relation `hasOne` / `hasMany` sur le modèle enfant. `afterCreate` n'est **pas** déclenché pour ces lignes : aucune instance n'est construite (leur id n'est pas connu).

Si la transaction échoue, les lignes déjà créées (le parent et les lignes `belongsToMany`) sont **supprimées**, puis l'erreur est levée : `createWith('users'): nested rows were not written, created rows removed: ...`. Si une de ces suppressions échoue à son tour, le message le dit et liste les lignes restées en base (`these created rows could not be removed: users#12: ...`). Un hook `afterCreate` qui lève une erreur a le même effet. Les entrées `belongsTo` sont ignorées.

Les lignes imbriquées vont dans la base de leur modèle. Un `createWith` dont les lignes imbriquées appartiennent à **deux bases** est refusé avant toute écriture, car aucune transaction ne couvre les deux : écris une des relations à part.

:::warning[Pas entièrement atomique]
Seules les lignes `hasOne` / `hasMany` et les lignes pivot sont dans la transaction. Le parent et les lignes `belongsToMany` sont créés **avant**, chacun par sa propre requête : pendant ce court intervalle, d'autres requêtes peuvent les lire, et en cas d'échec ils sont retirés par des `DELETE` de compensation, pas par un rollback. Si tout doit être atomique, écris les lignes toi-même dans `OrvexORM.transaction(function(tx) ... end)`.
:::

---

### `Model.whereHas(relationName, callback?)` → `OrvexBuilder`

Filtre les enregistrements qui ont au moins un enregistrement lié. Utilise `WHERE EXISTS` en SQL. Les lignes liées supprimées en douceur (si le modèle lié a `softDelete`) ne comptent pas. Pour `belongsToMany`, la callback filtre la table **liée** (jointe à la table pivot). Un `orWhere` dans la callback reste lié à la ligne parente.

Pour une relation vers **la même table** (parrain et filleuls, catégorie parente), la table liée est aliasée `orvex_rel` dans la sous-requête (constante `OrvexRelations.SUBQUERY_ALIAS`) : `` EXISTS (SELECT 1 FROM `users` AS `orvex_rel` WHERE `orvex_rel`.`referrer_id` = `users`.`id`) ``. Dans la callback, une colonne non qualifiée vise toujours la table liée ; une colonne qualifiée doit s'écrire `orvex_rel.colonne`, car le nom de la table désigne la ligne parente.

```lua
-- Joueurs qui ont au moins un véhicule
local players = User.whereHas("vehicles"):get()

-- Joueurs qui ont un véhicule avec la plaque "ABC123"
local players = User.whereHas("vehicles", function(b)
    b:where({ plate = "ABC123" })
end):get()
```

**SQL généré (simplifié) :**
```sql
SELECT * FROM `users` WHERE EXISTS (
    SELECT 1 FROM `vehicles` WHERE `vehicles`.`owner_id` = `users`.`identifier`
)
```

---

### `Model.countByRelation(relationName, where?)` → `table`

Compte les enregistrements liés pour chaque enregistrement parent. Utilise une requête `GROUP BY` par lot de `OrvexBuilder.MAX_IN_VALUES` parents (une seule dans la plupart des cas) au lieu d'un `COUNT` par parent. Les lignes liées supprimées en douceur ne sont pas comptées. Ne fonctionne pas avec `belongsTo`.

```lua
local results = User.countByRelation("vehicles", { job = "police" })

for _, entry in ipairs(results) do
    print(entry.instance.identifier .. " a " .. entry.count .. " véhicule(s)")
end
-- Chaque instance a aussi un champ _count_vehicles
```

---

## Query Builder

### `Model.query()` → `OrvexBuilder`

Retourne un query builder chaînable.

```lua
local results = User.query()
    :where({ job = "police" })
    :orderBy("money", "DESC")
    :limit(10)
    :get()
```

Voir la [référence complète du Builder](/docs/api/builder).

---

## Agrégations

### `Model.count(where?)` → `integer`

Exclut les lignes supprimées en douceur. Attention à l'ordre : `count` prend le `where` en premier, les autres agrégations prennent la colonne en premier.

```lua
User.count()                    -- tous
User.count({ job = "police" }) -- avec filtre
```

### `Model.sum(column, where?)` → `number`

```lua
User.sum("money")
User.sum("money", { job = "police" })
```

### `Model.avg(column, where?)` → `number`

```lua
User.avg("money", { job = "police" })
```

### `Model.min(column, where?)` → `any`

```lua
User.min("money")
```

### `Model.max(column, where?)` → `any`

```lua
User.max("money")
```

---

## Table

### `Model.sync()`

Crée la table du modèle si elle n'existe pas. Génère automatiquement le SQL `CREATE TABLE IF NOT EXISTS` à partir du schéma. Avec `timestamps = true`, ajoute `created_at` / `updated_at` ; avec `softDelete = true`, ajoute `deleted_at`. Si la clé primaire n'est **pas déclarée** dans `fields`, une colonne `` `<primaryKey>` INT UNSIGNED NOT NULL AUTO_INCREMENT `` est ajoutée en premier (comme `t:id()`). Une table existante n'est jamais modifiée.

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

CreateThread(function()
    User.sync() -- Crée la table "users" si elle n'existe pas
end)
```

---

### `Model.flushCache()`

Vide les entrées du cache de ce modèle (sa table uniquement).

```lua
User.flushCache()
```

---

## Relations

### `Model.hasOne(name, relatedModel, opts)`

Définit une relation 1 → 1.

| Option | Type | Description |
|---|---|---|
| `foreignKey` | `string` | Colonne sur la table **liée** **(obligatoire)** |
| `localKey` | `string?` | Colonne sur cette table (défaut : primaryKey) |

Sans `foreignKey`, la définition lève `[OrvexORM] hasOne('<nom>') requires opts.foreignKey` (de même pour `hasMany` et `belongsTo`).

```lua
User.hasOne("profile", Profile, { foreignKey = "user_id" })
```

---

### `Model.hasMany(name, relatedModel, opts)`

Définit une relation 1 → N.

| Option | Type | Description |
|---|---|---|
| `foreignKey` | `string` | Colonne sur la table **liée** **(obligatoire)** |
| `localKey` | `string?` | Colonne sur cette table (défaut : primaryKey) |

```lua
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
```

---

### `Model.belongsTo(name, relatedModel, opts)`

Définit une relation N → 1.

| Option | Type | Description |
|---|---|---|
| `foreignKey` | `string` | Colonne sur **cette** table **(obligatoire)** |
| `ownerKey` | `string?` | Colonne sur la table liée (défaut : sa primaryKey) |

```lua
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })
```

---

### `Model.belongsToMany(name, relatedModel, opts)`

Définit une relation N → N via une table pivot.

| Option | Type | Description |
|---|---|---|
| `pivot` | `string` | Nom de la table pivot **(obligatoire)** |
| `foreignKey` | `string` | Colonne pivot → cette table **(obligatoire)** |
| `otherKey` | `string` | Colonne pivot → table liée **(obligatoire)** |
| `localKey` | `string?` | Colonne sur cette table (défaut : primaryKey) |

```lua
User.belongsToMany("roles", Role, {
    pivot      = "user_roles",
    foreignKey = "user_id",
    otherKey   = "role_id",
})
```

---

## Options du modèle

| Option | Type | Défaut | Description |
|---|---|---|---|
| `primaryKey` | `string` | `"id"` | Nom de la clé primaire |
| `softDelete` | `boolean` | `false` | Active le soft delete (colonne `deleted_at`) |
| `timestamps` | `boolean` | `false` | Gère automatiquement `created_at` et `updated_at` |
| `hooks` | `table` | `nil` | Hooks inline `{ beforeCreate = fn, ... }`, un par événement (voir [Hooks](#hooks-lifecycle)) |
| `scopes` | `table` | `nil` | Scopes inline `{ rich = fn, ... }` |
| `relations` | `function` | `nil` | Callback pour déclarer les relations `function(M) ... end` |
| `adapter` | `OrvexAdapter` | défaut | Adaptateur propre au modèle |
| `cache` | `OrvexCache` | cache global | Cache propre au modèle (voir [Cache](/docs/guides/cache#un-cache-par-modèle)) |
| `allowManagedColumns` | `boolean` | `false` | Autorise `created_at` / `updated_at` dans les données des écritures (imports) |

Avec `timestamps` ou `softDelete`, les colonnes `created_at`, `updated_at` et `deleted_at` sont acceptées par la validation même si tu ne les déclares pas dans `fields`. Tes données ne peuvent pas les écrire : `deleted_at` jamais, `created_at` / `updated_at` seulement avec `allowManagedColumns = true` ; les hooks `before*` le peuvent toujours.

```lua
local User = ORM.model("users", { ... }, {
    primaryKey = "identifier",
    softDelete = true,
    timestamps = true,
    hooks = {
        beforeCreate = function(data)
            data.money = data.money or 500
        end,
    },
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        cops = function(b) b:where({ job = "police" }) end,
    },
    relations = function(M)
        M.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
    end,
})

-- Appeler après création de tous les modèles
User.applyRelations()
```

---

## Soft Delete

Quand `softDelete = true`, les suppressions marquent la ligne avec `deleted_at` au lieu de la supprimer. Les écritures de classe `update` / `updateWhere`, `increment` / `decrement` et `delete` ajoutent `deleted_at IS NULL` : elles ne touchent pas les lignes déjà supprimées (sauf si le `where` contient `deleted_at`). `restore` ne vise que les lignes supprimées (`deleted_at IS NOT NULL`), `forceDelete` toutes les lignes du `where`. `upsert` restaure une ligne supprimée qui a la même clé. Sur une instance, `delete()` d'une ligne déjà supprimée renvoie `0` et garde la date de suppression d'origine ; `restore()` d'une ligne active renvoie `0` et ne change ni `updated_at` ni `deleted_at`.

```lua
local User = ORM.model("users", { ... }, { softDelete = true })

-- Supprime en douceur (met deleted_at)
User.delete({ identifier = "license:abc" })

-- Supprime définitivement
User.forceDelete({ identifier = "license:abc" })

-- Restaure un enregistrement supprimé
User.restore({ identifier = "license:abc" })

-- Query builder : inclure les supprimés
User.withTrashed():get()

-- Query builder : seulement les supprimés
User.onlyTrashed():get()
```

---

## Hooks (Lifecycle)

Les hooks exécutent ton code avant ou après les écritures. Les écritures **sur une instance** déclenchent les hooks d'instance ; les écritures **de classe** (`User.update(data, where)`...) agissent sur un `where`, sans charger les lignes, et déclenchent donc les hooks **bulk**, qui reçoivent les données et la clause au lieu d'une instance.

| Hook | Arguments | Déclenché par |
|---|---|---|
| `beforeCreate` | `data` | `create`, `createMany` et `createWith` (une fois par ligne), `findOrCreate`, `updateOrCreate` |
| `afterCreate` | `instance` | `create`, `findOrCreate`, `updateOrCreate` |
| `afterBulkCreate` | `rows` | `createMany`, `createWith` (lignes `hasOne` / `hasMany`, une fois par relation) |
| `beforeUpdate` | `instance, data` | `instance:update`, `updateOrCreate` |
| `afterUpdate` | `instance` | `instance:update`, `updateOrCreate` |
| `beforeDelete` | `instance` | `instance:delete`, `instance:forceDelete` |
| `afterDelete` | `instance` | `instance:delete`, `instance:forceDelete` |
| `beforeBulkUpdate` | `data, where` | `update`, `updateWhere` |
| `afterBulkUpdate` | `data, where, affected` | `update`, `updateWhere` |
| `beforeBulkDelete` | `where` | `delete`, `deleteWhere`, `forceDelete` |
| `afterBulkDelete` | `where, affected` | `delete`, `deleteWhere`, `forceDelete` |
| `beforeUpsert` | `data` | `upsert` |
| `afterUpsert` | `data` | `upsert` |

Les hooks `before*` reçoivent une **copie** des données et peuvent la modifier (ajouter un champ, changer une valeur) : c'est elle qui est validée puis écrite. Une colonne ajoutée par un hook doit exister dans le schéma (ou être une colonne gérée, voir [Validation](/docs/guides/validation#colonnes-inconnues)). **Aucun hook** n'est déclenché par `increment` / `decrement`, `restore`, les méthodes `tx:*` des transactions, `OrvexORM.raw` / `rawExec`. Les lignes imbriquées insérées en lot par `createWith` déclenchent `beforeCreate` et `afterBulkCreate`, pas `afterCreate`. La liste des événements est exposée dans `OrvexModelFactory.HOOK_EVENTS`.

Chaque événement a un raccourci (`User.beforeCreate(fn)`), et `User.hook(event, fn)` fonctionne pour tous. Un événement inconnu lève `[OrvexORM] hook('<event>'): unknown event (valid events: ...)`, et un `fn` qu'on ne peut pas appeler lève `[OrvexORM] hook('<event>'): fn must be a function, got <type>`, dans `opts.hooks` aussi. Plusieurs hooks par événement s'exécutent dans l'ordre d'enregistrement.

```lua
User.beforeCreate(function(data)
    data.money = data.money or 500  -- valeur par défaut
end)

User.afterCreate(function(instance)
    print("Joueur créé : " .. instance.identifier)
end)

User.beforeUpdate(function(instance, data)
    print("Mise à jour de " .. instance.identifier)
end)

User.afterUpdate(function(instance)
    print("Après mise à jour")
end)

User.beforeDelete(function(instance)
    print("Suppression de " .. instance.identifier)
end)

User.afterDelete(function(instance)
    print("Supprimé !")
end)

-- Écritures de classe
User.beforeBulkUpdate(function(data, where)
    data.updated_by = "admin"  -- colonne déclarée dans le schéma
end)

User.afterBulkDelete(function(where, affected)
    print(("%d ligne(s) supprimée(s)"):format(affected))
end)
```

---

## Scopes

Les scopes sont des filtres réutilisables pour le query builder. Quand tu définis un scope, il devient **directement accessible comme méthode** du modèle. Son nom ne peut donc pas être celui d'une méthode intégrée ou d'un champ du modèle (`find`, `query`, `all`...) : `User.scope` et `opts.scopes` lèvent `[OrvexORM] scope('find'): 'find' is a built-in method or field of the model, choose another scope name`. Un scope peut être redéclaré sous le même nom.

```lua
-- Définir un scope
User.scope("rich", function(b)
    b:where("money", ">", 10000)
end)

User.scope("cops", function(b)
    b:where({ job = "police" })
end)

-- Utiliser un scope comme méthode directe
local richPlayers = User.rich():get()
local copPlayers  = User.cops():get()

-- Chaînable avec d'autres conditions
local richCops = User.rich():where({ job = "police" }):get()

-- Ou via scoped() (ancienne syntaxe, toujours supportée)
local richPlayers = User.scoped("rich"):get()
```

Tu peux aussi déclarer les scopes inline dans la définition du modèle :

```lua
local User = ORM.model("users", { ... }, {
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        cops = function(b) b:where({ job = "police" }) end,
    },
})

-- Directement utilisable !
User.rich():limit(10):get()
```
