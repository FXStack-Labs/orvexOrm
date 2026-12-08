---
sidebar_position: 3
title: "Instance de modèle — API de l'ORM Lua FiveM"
sidebar_label: "Instance"
description: "Référence des méthodes d'instance d'OrvexORM pour FiveM : update, delete, relations, attach, increment, restore, toTable et refresh, avec le SQL généré."
---

# Instance

Une **instance** représente une ligne de ta base de données. Tu en obtiens une avec `create()`, `find()` ou `query():get()`.

```lua
local player = User.find({ identifier = "license:abc" })
-- "player" est une OrvexInstance
```

Les colonnes se lisent comme des propriétés ordinaires :

```lua
print(player.identifier)  -- "license:abc"
print(player.money)        -- 500
print(player.job)          -- "police"
```

Une instance ne contient que les colonnes de la ligne (plus les relations chargées et les `_count_*`) : `pairs(player)` ne parcourt que tes données. Les méthodes et le contexte du modèle sont partagés par toutes les instances via une métatable unique.

:::caution[Colonnes nommées comme une méthode]
Une colonne qui porte le nom d'une méthode d'instance (`update`, `delete`, `get`, `refresh`, `restore`, `increment`, `toTable`...) ne masque plus la méthode : `player:update()` appelle toujours la méthode. Lis la valeur de la colonne avec `player:getAttribute("update")` ; `toTable()` l'inclut.
:::

Les méthodes d'écriture retournent le **nombre de lignes touchées** (`0` si la ligne n'existe plus), comme les méthodes de classe. Voir les [conventions](/docs/api/model#conventions).

---

## Méthodes

### `instance:update(data)` → `integer`

Met à jour cette ligne en base et retourne le nombre de lignes touchées. L'objet local suit le changement. Les données sont validées, et `updated_at` est mis à jour si `timestamps = true`. Déclenche `beforeUpdate(instance, data)` puis `afterUpdate(instance)`. Si `data` change la clé primaire, l'instance suit : les écritures suivantes ciblent la nouvelle valeur.

```lua
player:update({ money = 1000, job = "medic" })
print(player.money)  -- 1000 (mis à jour localement aussi)

player:update({ gang = OrvexORM.NULL })  -- SET `gang` = NULL
print(player.gang)   -- nil
```

**SQL généré :**
```sql
UPDATE `users` SET `job` = ?, `money` = ? WHERE `identifier` = ?
```

---

### `instance:delete()` → `integer`

Supprime cette ligne de la base de données (ou remplit `deleted_at` si le modèle a `softDelete`). Déclenche `beforeDelete` / `afterDelete`. En soft delete, seule une ligne encore active est marquée (`AND deleted_at IS NULL`) : sur une instance déjà supprimée (chargée avec `withTrashed()`), `delete()` renvoie `0` et l'instance garde sa date de suppression d'origine.

```lua
player:delete()
```

**SQL généré :**
```sql
DELETE FROM `users` WHERE `identifier` = ?
```

---

### `instance:get(relationName)` → `OrvexInstance | OrvexInstance[] | nil`

Récupère les données liées par une relation.

Chaque appel lance une requête (utilise `include` pour charger d'avance). Si la clé de liaison de l'instance vaut `nil`, aucune requête n'est faite : `nil` pour `hasOne`/`belongsTo`, `{}` pour les relations multiples. Les lignes liées supprimées en douceur sont exclues.

Le type de retour dépend de la relation :

| Type de relation | Retour |
|---|---|
| `hasOne` | `OrvexInstance` ou `nil` |
| `hasMany` | `OrvexInstance[]` (liste) |
| `belongsTo` | `OrvexInstance` ou `nil` |
| `belongsToMany` | `OrvexInstance[]` (liste) |

```lua
-- hasOne → une instance
local profile = player:get("profile")

-- hasMany → une liste
local vehicles = player:get("vehicles")

-- belongsTo → une instance
local owner = car:get("owner")

-- belongsToMany → une liste
local roles = player:get("roles")
```

:::caution
Le nom passé à `:get()` doit être exactement celui donné à la relation lors de sa définition (`hasOne("profile", ...)` → `:get("profile")`).
:::

---

### `instance:attach(relationName, relatedInstance)` → `boolean`

Ajoute un lien dans la table pivot d'une relation `belongsToMany` et invalide le cache de la table pivot. Retourne `true`.

```lua
local adminRole = Role.find({ name = "admin" })
player:attach("roles", adminRole)
```

**SQL généré :**
```sql
INSERT INTO user_roles (role_id, user_id) VALUES (?, ?)
```

:::caution
`attach` ne fonctionne **que** sur les relations `belongsToMany`. Sur une autre relation, il lève une erreur.
:::

---

### `instance:detach(relationName, relatedInstance)` → `boolean`

Retire un lien de la table pivot d'une relation `belongsToMany`.

```lua
player:detach("roles", adminRole)
```

**SQL généré :**
```sql
DELETE FROM user_roles WHERE role_id = ? AND user_id = ?
```

---

### `instance:increment(column, amount?)` → `integer`

Incrémente une colonne numérique côté MySQL (`money = money + ?`). `amount` est optionnel (défaut : 1), alors qu'il est obligatoire sur `Model.increment`. Aucun hook n'est déclenché et la validation ne s'applique pas. Avec `timestamps = true`, `updated_at` est aussi posé, et l'instance reçoit sa nouvelle valeur. Avant l'`UPDATE`, la valeur locale doit être un nombre (une chaîne numérique est acceptée) : sinon `[OrvexORM] increment('money'): the local value is not a number (string), refresh() or select the column again`, et rien n'est envoyé. Si aucune ligne n'est touchée (ligne supprimée entre-temps), la méthode renvoie `0` et l'instance garde sa valeur et son `updated_at`. Une colonne qui n'a pas été lue (`nil`) n'est modifiée qu'en base.

```lua
player:increment("money", 100)
print(player.money)  -- mis à jour localement aussi

player:increment("kills")  -- +1 par défaut
```

**SQL généré :**
```sql
UPDATE `users` SET `money` = `money` + ? WHERE `identifier` = ?
```

---

### `instance:decrement(column, amount?)` → `integer`

Décrémente une colonne numérique, avec les mêmes règles qu'`increment` (`updated_at` posé avec `timestamps = true`).

```lua
player:decrement("money", 50)
```

---

### `instance:forceDelete()` → `integer`

Supprime la ligne pour de bon, même si le soft delete est activé. Déclenche `beforeDelete` / `afterDelete`.

```lua
player:forceDelete()
```

---

### `instance:restore()` → `integer`

Restaure une ligne supprimée en douceur. Nécessite `softDelete = true`. Aucun hook n'est déclenché. Seule une ligne supprimée est touchée (`AND deleted_at IS NOT NULL`) : sur une ligne active, `restore()` renvoie `0` et l'instance garde ses valeurs (`updated_at` et `deleted_at` inchangés).

```lua
player:restore()
print(player.deleted_at)  -- nil
```

---

### `instance:toTable()` → `table`

Retourne une copie « plate » de l'instance : une simple table Lua avec toutes les colonnes (y compris celles nommées comme une méthode), sans métatable. Les relations chargées en eager loading sont converties récursivement.

Usage typique : envoyer les données au client via `TriggerClientEvent` ou les sérialiser avec `json.encode`.

```lua
local player = User.find({ identifier = "license:abc" }, {
    include = { "vehicles" }
})

-- Envoyer au client (une instance ne passe pas telle quelle)
TriggerClientEvent("myresource:playerData", src, player:toTable())

-- Ou sérialiser en JSON
local jsonStr = json.encode(player:toTable())
```

:::tip[Pourquoi toTable ?]
Une instance a une métatable, qui ne survit pas au passage réseau (msgpack) : les méthodes seraient perdues, et une colonne nommée comme une méthode serait absente. `toTable()` te donne une table propre, prête à être envoyée.
:::

---

### `instance:refresh()` → `boolean`

Recharge les colonnes de l'instance depuis la base de données. Retourne `false` si la ligne n'existe plus, `true` sinon. Les champs JSON sont re-décodés.

```lua
local player = User.find({ identifier = "license:abc" })

-- Quelqu'un d'autre modifie la ligne...
User.update({ money = 9999 }, { identifier = "license:abc" })

-- Recharger les données fraîches
if player:refresh() then
    print(player.money)  -- 9999
else
    print("La ligne n'existe plus")
end
```

---

### `instance:getAttribute(name)` → `any`

Lit une colonne, y compris une colonne nommée comme une méthode d'instance (que `player[name]` résoudrait vers la méthode).

```lua
local Setting = ORM.model("settings", { id = "number", update = "string" })
local s = Setting.find({ id = 1 })
print(s:getAttribute("update"))  -- valeur de la colonne `update`
s:update({ update = "daily" })   -- appelle bien la méthode
```
