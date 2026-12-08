---
sidebar_position: 4
title: "Relations entre modèles — ORM Lua FiveM"
sidebar_label: "Relations"
description: "Lier tes tables avec OrvexORM sur FiveM : hasOne, hasMany, belongsTo, belongsToMany, table pivot, eager loading, whereHas et écritures imbriquées en Lua."
---

# Relations

Les **relations** lient des tables entre elles : un joueur possède plusieurs véhicules, un véhicule appartient à un joueur, et ainsi de suite.

## Les 4 types de relations

Avant de passer au code, voici les 4 types, chacun illustré par un cas concret :

| Type | Exemple | Explication |
|---|---|---|
| **hasOne** | Un joueur a **un** profil | 1 → 1 |
| **hasMany** | Un joueur a **plusieurs** véhicules | 1 → N |
| **belongsTo** | Un véhicule appartient à **un** joueur | N → 1 (l'inverse de hasMany) |
| **belongsToMany** | Un joueur a **plusieurs** rôles, et un rôle a **plusieurs** joueurs | N → N |

---

## Préparation

Tous les exemples de cette page s'appuient sur ces modèles et leurs tables :

```lua
local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

local Profile = ORM.model("profiles", {
    id      = "number",
    user_id = "string",
    bio     = "string",
    avatar  = "string",
}, { primaryKey = "id" })

local Vehicle = ORM.model("vehicles", {
    id       = "number",
    owner_id = "string",
    plate    = "string",
    model    = "string",
}, { primaryKey = "id" })

local Role = ORM.model("roles", {
    id   = "number",
    name = "string",
}, { primaryKey = "id" })
```

:::info[C'est quoi une foreignKey ?]
Une **foreignKey** (clé étrangère), c'est une colonne qui fait le lien entre deux tables.

Dans la table `vehicles`, par exemple, la colonne `owner_id` contient l'identifiant du joueur : c'est elle qui rattache un véhicule à son propriétaire.
:::

:::info[Règles communes à toutes les relations]
- Déclarer une relation (`User.hasMany(...)`) ne fait aucune requête : tu peux le faire au niveau supérieur du script. La charger (`:get()`, `include`, `whereHas`) attend la base : dans un thread, un event ou une commande.
- Si la clé de liaison vaut `nil` (par exemple un véhicule sans `owner_id`), aucune requête n'est faite : `nil` pour `hasOne` / `belongsTo`, `{}` pour `hasMany` / `belongsToMany`.
- Si le modèle lié a `softDelete = true`, ses lignes supprimées en douceur sont exclues partout : `:get()`, `include`, `whereHas` et `countByRelation`.
:::

---

## hasOne (Un à un)

**Un joueur a un seul profil.**

La foreignKey (`user_id`) se trouve dans la **table liée** (profiles).

```lua
-- Définir la relation
User.hasOne("profile", Profile, { foreignKey = "user_id" })
```

```lua
-- Utiliser la relation
local player = User.find({ identifier = "license:abc" })
local profile = player:get("profile")

if profile then
    print(profile.bio)     -- "Salut, je suis nouveau !"
    print(profile.avatar)  -- "avatar.png"
end
```

**SQL généré en arrière-plan :**
```sql
SELECT * FROM profiles WHERE user_id = 'license:abc'
```

**Schéma visuel :**
```
users                      profiles
┌──────────────┐           ┌──────────────┐
│ identifier ◄─┼───────────┼─ user_id     │
│ money        │           │ bio          │
│ job          │           │ avatar       │
└──────────────┘           └──────────────┘
```

---

## hasMany (Un à plusieurs)

**Un joueur a plusieurs véhicules.**

La foreignKey (`owner_id`) se trouve dans la **table liée** (vehicles).

```lua
-- Définir la relation
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
```

```lua
-- Utiliser la relation
local player = User.find({ identifier = "license:abc" })
local vehicles = player:get("vehicles")

print(#vehicles .. " véhicule(s) trouvé(s)")

for _, v in ipairs(vehicles) do
    print(v.plate .. " — " .. v.model)
end
-- ABC123 — sultan
-- XYZ789 — adder
```

**SQL généré :**
```sql
SELECT * FROM vehicles WHERE owner_id = 'license:abc'
```

**Schéma visuel :**
```
users                      vehicles
┌──────────────┐           ┌──────────────┐
│ identifier ◄─┼───┬───────┼─ owner_id    │
│ money        │   │       │ plate        │
│ job          │   │       │ model        │
└──────────────┘   │       └──────────────┘
                   │       ┌──────────────┐
                   └───────┼─ owner_id    │
                           │ plate        │
                           │ model        │
                           └──────────────┘
```

---

## belongsTo (Plusieurs à un)

**Un véhicule appartient à un joueur.** C'est l'inverse de hasMany.

La foreignKey (`owner_id`) se trouve dans **cette table** (vehicles).

```lua
-- Définir la relation
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })
```

```lua
-- Utiliser la relation
local car = Vehicle.find({ plate = "ABC123" })
local owner = car:get("owner")

print(owner.identifier)  -- "license:abc"
print(owner.money)        -- 500
```

**SQL généré :**
```sql
SELECT * FROM users WHERE identifier = 'license:abc'
```

:::tip[hasMany et belongsTo vont ensemble]
Si `User` **hasMany** `Vehicle`, alors `Vehicle` **belongsTo** `User`. C'est la même relation vue des deux côtés.
:::

---

## belongsToMany (Plusieurs à plusieurs)

**Un joueur peut avoir plusieurs rôles, et un rôle peut être attribué à plusieurs joueurs.**

Ce type de relation passe par une **table pivot** (ou table de jonction) qui relie les deux tables.

### La table pivot

```sql
CREATE TABLE `user_roles` (
    `user_id` VARCHAR(60) NOT NULL,
    `role_id` INT NOT NULL,
    PRIMARY KEY (`user_id`, `role_id`)
);
```

Elle se résume à deux colonnes : l'une pointe vers `users`, l'autre vers `roles`.

### Définir la relation

```lua
User.belongsToMany("roles", Role, {
    pivot      = "user_roles",    -- nom de la table pivot
    foreignKey = "user_id",       -- colonne pivot → users
    otherKey   = "role_id",       -- colonne pivot → roles
})
```

`pivot`, `foreignKey` et `otherKey` sont obligatoires : sans l'un d'eux, la définition lève une erreur. Les clés d'une relation (et celles passées à `attach` / `detach`) doivent être des chaînes, des booléens ou des nombres finis ; une autre valeur lève une erreur au lieu de changer la condition de la requête.

### Lire les rôles d'un joueur

```lua
local player = User.find({ identifier = "license:abc" })
local roles = player:get("roles")

for _, role in ipairs(roles) do
    print(role.name)  -- "admin", "moderator"
end
```

**SQL généré :**
```sql
SELECT roles.* FROM roles
INNER JOIN user_roles ON user_roles.role_id = roles.id
WHERE user_roles.user_id = 'license:abc'
```

### Attribuer un rôle (attach)

```lua
local admin = Role.find({ name = "admin" })
player:attach("roles", admin)
```

**SQL généré :**
```sql
INSERT INTO user_roles (role_id, user_id) VALUES (?, ?)
```

### Retirer un rôle (detach)

```lua
player:detach("roles", admin)
```

**SQL généré :**
```sql
DELETE FROM user_roles WHERE role_id = ? AND user_id = ?
```

**Schéma visuel :**
```
users               user_roles          roles
┌──────────────┐    ┌────────────┐    ┌──────────────┐
│ identifier ◄─┼────┼─ user_id   │    │ id ◄─────────┤
│ money        │    │ role_id ───┼────┼──────────────┤
│ job          │    └────────────┘    │ name         │
└──────────────┘                      └──────────────┘
```

---

## Définir les relations des deux côtés

Le plus souvent, tu déclareras la relation dans les **deux sens** :

```lua
-- Un joueur a plusieurs véhicules
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })

-- Un véhicule appartient à un joueur
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })
```

Tu peux alors passer de l'un à l'autre :

```lua
-- Joueur → Véhicules
local player = User.find({ identifier = "license:abc" })
local vehicles = player:get("vehicles")

-- Véhicule → Joueur
local car = Vehicle.find({ plate = "ABC123" })
local owner = car:get("owner")
```

---

## Eager Loading (Chargement avancé)

Plutôt que d'appeler `:get("relation")` à chaque fois, tu peux charger les relations en même temps que les enregistrements avec `include` :

```lua
local player = User.find({ identifier = "license:abc" }, {
    include = { "profile", "vehicles" }
})

-- Les relations sont déjà chargées
print(player.profile.bio)
print(#player.vehicles)
```

### Eager loading sur plusieurs résultats

`findAll` (et son raccourci `all`) accepte aussi `include`. Le chargement est **batché** : une requête `WHERE fk IN (...)` par relation, quel que soit le nombre de résultats. Tu évites ainsi le problème **N+1** (une requête par joueur). Au-delà de `OrvexBuilder.MAX_IN_VALUES` clés (10 000 par défaut), les clés sont découpées en lots : une requête par lot et par relation, au lieu de l'erreur `IN(...) accepts at most N values`.

```lua
local cops = User.findAll({ job = "police" }, {
    include = { "profile", "vehicles" }
})

for _, cop in ipairs(cops) do
    print(cop.profile.bio)   -- déjà chargé, aucune requête
    print(#cop.vehicles)     -- déjà chargé, aucune requête
end
```

**SQL généré (3 requêtes au total, peu importe le nombre de policiers) :**
```sql
SELECT * FROM users WHERE job = ?
SELECT * FROM profiles WHERE user_id IN (?, ?, ?)
SELECT * FROM vehicles WHERE owner_id IN (?, ?, ?)
```

Les clés sont appariées sans tenir compte de leur type, comme le fait MySQL : une clé étrangère `"1"` (chaîne) retrouve bien le parent d'id `1`. Une chaîne non canonique comme `"01"` n'est pas ramenée au nombre. Les clés texte, elles, sont comparées en respectant la casse : un enfant dont la clé ne diffère de celle du parent que par la casse (`"license:abc"` pour `"License:ABC"`) peut être renvoyé par la requête `IN` (collation insensible à la casse sur MySQL et MariaDB, `LOWER()` sur une colonne `string` sous PostgreSQL), mais `include` ne le rattache pas et `countByRelation` ne le compte pas, alors que `:get()` le renvoie. Garde une seule casse pour ces clés.

Avec `select`, les colonnes nécessaires au chargement (clé étrangère d'un `belongsTo`, clé locale des autres relations) sont ajoutées d'office : `Vehicle.findAll({}, { select = { "plate" }, include = { "owner" } })` lit `plate`, `id` et `owner_id`, et `owner` est bien chargé.

:::info[belongsToMany]
Le chargement batché fonctionne pour les 4 types de relations. Pour `belongsToMany`, une seule jointure sur la table pivot charge les lignes liées de tous les parents :

```sql
SELECT roles.*, user_roles.user_id FROM roles
INNER JOIN user_roles ON user_roles.role_id = roles.id
WHERE user_roles.user_id IN (?, ?, ?)
```
:::

---

## whereHas — Filtrer par relation

Ne garde que les enregistrements qui ont au moins une ligne liée.

```lua
-- Joueurs qui ont au moins un véhicule
local players = User.whereHas("vehicles"):get()
```

Tu peux aussi ajouter des conditions sur la relation :

```lua
-- Joueurs qui ont un véhicule de luxe
local players = User.whereHas("vehicles", function(b)
    b:where({ model = "adder" })
end):get()
```

**SQL généré :**
```sql
SELECT * FROM users WHERE EXISTS (
    SELECT 1 FROM vehicles WHERE vehicles.owner_id = users.identifier
    AND model = ?
)
```

La condition de liaison est une contrainte : un `orWhere` dans la callback reste groupé avec elle (`liaison AND (cond1 OR cond2)`) et ne peut pas faire correspondre des véhicules d'autres joueurs. Pour `belongsToMany`, la callback filtre la table **liée** (jointe à la table pivot) : qualifie les colonnes ambiguës (`b:where("roles.name", "admin")`).

La callback connaît les champs déclarés du modèle lié : une valeur y est contrôlée contre leur type, comme dans `Model.query()`. `b:where("user_id", "5")` sur un champ `number` lève donc une erreur (passe `5`) ; sur PostgreSQL, une égalité sur un champ `string` y passe par `LOWER()`.

Une relation peut viser **la même table** que son modèle, par exemple les filleuls d'un joueur :

```lua
User.hasMany("referrals", User, { foreignKey = "referrer_id" })

local sponsors = User.whereHas("referrals", function(b)
    b:where({ job = "police" })             -- colonne de la table liée
    -- b:where("orvex_rel.job", "police")   -- forme qualifiée équivalente
end):get()
```

```sql
SELECT * FROM `users` WHERE EXISTS (
    SELECT 1 FROM `users` AS `orvex_rel`
    WHERE `orvex_rel`.`referrer_id` = `users`.`identifier` AND `job` = ?
)
```

Dans ce cas, la table liée est aliasée `orvex_rel` (`OrvexRelations.SUBQUERY_ALIAS`) pour que la sous-requête soit bien corrélée à la ligne parente. Dans la callback, une colonne qualifiée doit s'écrire `orvex_rel.colonne` : `users.job` désignerait le parent. Entre deux tables différentes, le SQL ne change pas.

---

## countByRelation — Compter les relations

Compte les enregistrements liés à chaque parent avec une requête `GROUP BY` (une par lot de `OrvexBuilder.MAX_IN_VALUES` parents) plutôt qu'avec un `COUNT` par parent. Les lignes liées supprimées en soft delete ne sont pas comptées.

```lua
local results = User.countByRelation("vehicles")

for _, entry in ipairs(results) do
    print(entry.instance.identifier .. " a " .. entry.count .. " véhicule(s)")
    -- Aussi disponible sur l'instance :
    print(entry.instance._count_vehicles)
end
```

---

## Nested Writes — Écriture imbriquée

Crée un enregistrement avec ses relations en un seul appel.

```lua
local player = User.createWith({
    identifier = "license:abc",
    money      = 500,
    job        = "police",
    -- Crée automatiquement le profil lié
    profile = { bio = "Nouveau joueur", avatar = "default.png" },
    -- Crée automatiquement les véhicules liés
    vehicles = {
        { plate = "ABC123", model = "sultan" },
        { plate = "XYZ789", model = "adder" },
    },
})
```

La foreignKey est remplie automatiquement. On obtient le même résultat qu'avec :

```lua
local player = User.create({ identifier = "license:abc", money = 500, job = "police" })
Profile.create({ user_id = "license:abc", bio = "Nouveau joueur", avatar = "default.png" })
Vehicle.create({ owner_id = "license:abc", plate = "ABC123", model = "sultan" })
Vehicle.create({ owner_id = "license:abc", plate = "XYZ789", model = "adder" })
```

mais en mieux :

- toutes les lignes (parent et enfants) sont **validées avant** la première écriture ;
- les enfants sont insérés en **une requête multi-lignes par table**, dans **une seule transaction** ;
- si cette transaction échoue, les lignes déjà créées (le parent, et les lignes liées d'un `belongsToMany`) sont **supprimées**, puis une erreur est levée.

Le parent et les lignes liées d'un `belongsToMany` (créées avec `create`) déclenchent tous leurs hooks. Les enfants `hasOne` / `hasMany` insérés en lot déclenchent `beforeCreate` (une fois par ligne, clé étrangère déjà remplie) puis `afterBulkCreate` (une fois par relation, après la transaction), mais pas `afterCreate`. Les clés `belongsTo` dans les données sont ignorées.

Le parent et les lignes `belongsToMany` sont écrits **avant** la transaction : ce n'est pas une écriture entièrement atomique (voir [`Model.createWith`](/docs/api/model#modelcreatewithdata--orvexinstance)).

:::danger[Filtre les données client]
Toute clé qui porte le nom d'une relation est une écriture imbriquée. Ne passe jamais une table reçue d'un client à `createWith` telle quelle : un champ `roles` ajouté par le client créerait des lignes liées. Construis `data` avec les seuls champs attendus.
:::

---

## Récapitulatif

| Relation | Méthode | ForeignKey sur... | Retourne |
|---|---|---|---|
| hasOne | `Model.hasOne(name, Related, opts)` | Table liée | Instance ou nil |
| hasMany | `Model.hasMany(name, Related, opts)` | Table liée | Liste d'instances |
| belongsTo | `Model.belongsTo(name, Related, opts)` | Cette table | Instance ou nil |
| belongsToMany | `Model.belongsToMany(name, Related, opts)` | Table pivot | Liste d'instances |

| Action pivot | Méthode | Description |
|---|---|---|
| Attribuer | `instance:attach("name", related)` | Insère dans la table pivot |
| Retirer | `instance:detach("name", related)` | Supprime de la table pivot |

| Fonctionnalité avancée | Méthode | Description |
|---|---|---|
| Eager Loading | `Model.find(where, { include = {...} })` | Charge les relations automatiquement |
| Eager Loading (liste) | `Model.findAll(where, { include = {...} })` | Chargement batché, 1 requête par relation |
| Filtrer par relation | `Model.whereHas("relation")` | WHERE EXISTS |
| Compter les relations | `Model.countByRelation("relation")` | Compte les liens |
| Écriture imbriquée | `Model.createWith(data)` | Crée parent + enfants |
