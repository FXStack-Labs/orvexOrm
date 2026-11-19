---
title: "Agrégations count, sum, avg — ORM Lua FiveM"
sidebar_label: "Agrégations"
description: "Calcule count, sum, avg, min et max avec OrvexORM sur FiveM : raccourcis du modèle, Query Builder avec groupBy et having, et SQL généré en Lua."
sidebar_position: 5
---

# Agrégations

Les **agrégations** calculent une valeur à partir de plusieurs lignes : un nombre de joueurs, une somme d'argent, une moyenne, un minimum ou un maximum.

## Les méthodes rapides

Pour les cas courants, OrvexORM propose des raccourcis à appeler directement sur le modèle.

:::caution[Ordre des arguments]
`count(where?)` prend le filtre en premier, alors que `sum`, `avg`, `min` et `max` prennent **la colonne d'abord** : `User.sum("money", { job = "police" })`. Les lignes supprimées en douceur (`softDelete`) ne sont pas prises en compte.
:::

### `count` — Compter

```lua
-- Compter tous les joueurs
local total = User.count()
print(total)  -- 150

-- Compter les policiers
local cops = User.count({ job = "police" })
print(cops)  -- 12
```

**SQL généré :**
```sql
SELECT COUNT(*) as cnt FROM users
SELECT COUNT(*) as cnt FROM users WHERE job = ?
```

### `sum` — Additionner

```lua
-- Argent total de tous les joueurs
local totalMoney = User.sum("money")
print(totalMoney)  -- 1500000

-- Argent total des policiers
local copMoney = User.sum("money", { job = "police" })
print(copMoney)  -- 250000
```

### `avg` — Moyenne

```lua
-- Argent moyen par joueur
local average = User.avg("money")
print(average)  -- 10000

-- Argent moyen des médecins
local medicAvg = User.avg("money", { job = "medic" })
```

### `min` — Minimum

```lua
-- Le joueur le plus pauvre
local poorest = User.min("money")
print(poorest)  -- 0
```

### `max` — Maximum

```lua
-- Le joueur le plus riche
local richest = User.max("money")
print(richest)  -- 999999
```

`min` et `max` ne convertissent en nombre qu'une chaîne décimale canonique (`"42"`, `"-3.25"`). Sur une colonne texte, `"0612345678"`, `"0x1F"` ou `"1e5"` sont retournés tels quels, sans perdre le zéro de tête ni être lus comme de l'hexadécimal.

---

## Via le Query Builder

Quand il te faut plusieurs filtres, un regroupement ou un tri, passe par le Query Builder :

```lua
-- Compter les joueurs riches non bannis
local count = User.query()
    :where("money", ">", 10000)
    :where({ status = OrvexORM.op("!=", "banned") })
    :count()

-- Somme de l'argent des travailleurs d'urgence
local total = User.query()
    :where({ job = OrvexORM.op("IN", { "police", "medic", "firefighter" }) })
    :sum("money")

-- Moyenne d'argent par job (avec groupBy)
local stats = User.query()
    :select("job, AVG(money) as avg_money, COUNT(*) as nb")
    :groupBy("job")
    :having("COUNT(*) > ?", 2)
    :orderBy("avg_money", "DESC")
    :get()

for _, stat in ipairs(stats) do
    print(stat.job .. " : " .. stat.avg_money .. "$ en moyenne (" .. stat.nb .. " joueurs)")
end
-- police : 15000$ en moyenne (12 joueurs)
-- medic : 12000$ en moyenne (8 joueurs)
```

Sur une requête avec `groupBy`, `having` ou `distinct`, `count`, `sum`, `avg`, `min` et `max` portent sur les lignes que la requête retourne (les groupes), à travers une table dérivée :

```lua
-- Nombre de jobs qui comptent plus de 2 joueurs
local jobs = User.query():groupBy("job"):having("COUNT(*) > ?", 2):count()

-- Plus grosse masse d'argent d'un job
local top = User.query()
    :select("job, SUM(money) AS money")
    :groupBy("job")
    :max("money")
-- SELECT MAX(`t`.`money`) AS val FROM (SELECT `job`, SUM(money) AS money FROM `users` GROUP BY `job`) AS t
```

La colonne agrégée doit faire partie de la sélection : sans `select`, seules les colonnes du `groupBy` sont visibles, et `:groupBy("job"):sum("money")` fait lever par MySQL `Unknown column 't.money'`.

---

## Récapitulatif

| Méthode | Raccourci | Via Builder | Retourne |
|---|---|---|---|
| Compter | `User.count(where?)` | `:count()` | `integer` |
| Additionner | `User.sum("col", where?)` | `:sum("col")` | `number` |
| Moyenne | `User.avg("col", where?)` | `:avg("col")` | `number` |
| Minimum | `User.min("col", where?)` | `:min("col")` | `any` |
| Maximum | `User.max("col", where?)` | `:max("col")` | `any` |
