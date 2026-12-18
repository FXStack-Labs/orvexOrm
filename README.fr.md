<div align="center">

[English](README.md) | **Français**

# OrvexORM

**Un ORM Lua pour FiveM et RedM, simple à prendre en main et léger à l'exécution.**

Zéro SQL. Zéro galère. Juste du Lua propre.

[![Lua](https://img.shields.io/badge/Lua-5.4-blue?logo=lua&logoColor=white)](https://www.lua.org/)
[![FiveM](https://img.shields.io/badge/FiveM-Compatible-orange)](https://fivem.net/)
[![RedM](https://img.shields.io/badge/RedM-Compatible-red)](https://redm.net/)
[![License](https://img.shields.io/badge/License-MIT-green)](LICENSE)
[![MySQL](https://img.shields.io/badge/MySQL-8.0%2B-purple)](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/databases)
[![MariaDB](https://img.shields.io/badge/MariaDB-10.4%2B-purple)](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/databases)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-14%2B-purple)](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/databases)

[Documentation](https://fxstack-labs.github.io/orvexOrm/fr/) | [GitHub](https://github.com/FXStack-Labs/orvexOrm) | [Installation](#installation) | [Exemples](#exemples-rapides)

---

</div>

## Pourquoi OrvexORM ?

```lua
-- Sans ORM
MySQL.prepare("SELECT * FROM users WHERE identifier = ?", { id }, function(result)
    if result[1] then
        MySQL.prepare("UPDATE users SET money = ? WHERE identifier = ?", { 1000, id }, function() end)
    end
end)

-- Avec OrvexORM (dans un thread : event, commande ou Citizen.CreateThread)
local player = User.find({ identifier = id })
player:update({ money = 1000 })
```

| | Sans ORM | Avec OrvexORM |
|---|---|---|
| SQL écrit à la main | Oui | Non |
| Risque d'erreurs SQL | Élevé | Réduit par les requêtes paramétrées |
| Validation des types | Non | Automatique |
| Relations entre tables | Complexe | 1 ligne |
| Performance | Dépend de toi | Requêtes et chargements groupés |

---

## Installation

Sur un serveur FiveM comme sur un serveur RedM, il te faut **FXServer 12913 ou plus récent**
(runtime Node 22) et une base **MySQL 8.0+**, **MariaDB 10.4+** ou **PostgreSQL 14+**.
OrvexORM a son propre pilote : oxmysql et mysql-async ne sont plus nécessaires.

1. Télécharge le fichier `orvexorm-2.x.y.zip` d'une release 2.x sur [GitHub Releases](https://github.com/FXStack-Labs/orvexOrm/releases). Pendant la bêta, c'est la préversion `2.0.0-rc.N` (étiquette « Pre-release ») : GitHub marque encore la 1.3.0 comme « Latest », et la 1.3.0 ne lit pas `orvex_connection_string`.
2. Extrais le dossier `orvexorm` dans le dossier `resources/` de ton serveur.
3. Ajoute dans ton `server.cfg` :

```cfg
set orvex_connection_string "mysql://user:motdepasse@127.0.0.1/fivem"   # ou postgres://...
ensure orvexorm
```

> Le début de l'URL choisit la base (`mysql://`, `mariadb://`, `postgres://`). Sans
> `orvex_connection_string`, OrvexORM lit la `mysql_connection_string` que tu as peut-être déjà pour
> oxmysql. Écris-la avec `set`, jamais `setr` ni `sets`, qui la rendraient publique. Une base qui
> n'est pas sur la machine (autre conteneur, réseau local, hébergeur) doit accepter TLS.
> Détails : [Connexion et TLS](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/connection).
>
> Tu passes de la 1.x à la 2.0 ? Lis d'abord le
> [guide de migration](https://fxstack-labs.github.io/orvexOrm/fr/docs/migration-2.0). Les serveurs qui
> ne peuvent pas passer à FXServer 12913 restent sur le tag `v1.3.0`, documenté à part :
> [documentation 1.3.0](https://fxstack-labs.github.io/orvexOrm/fr/docs/1.3.0/introduction/).

4. Dans chaque ressource qui utilise l'ORM, charge OrvexORM avant tes scripts serveur :

```lua
dependency 'orvexorm'
server_script '@orvexorm/lib/import.lua'

server_script 'server/**/*.lua'
```

`lib/import.lua` charge l'ORM **dans ta ressource** : `OrvexORM` y est une vraie table Lua, et les
instances, les query builders et les `tx` gardent leurs méthodes. Chaque ressource a donc sa propre
instance de l'ORM, avec son cache, son `debug` et son adaptateur ; le pilote et son pool de
connexions, eux, restent dans `orvexorm` et servent toutes les ressources. L'ancien
`exports.orvexorm:lib()` existe toujours mais **ne transmet pas les méthodes**, car les exports FiveM
perdent les métatables : ne t'en sers plus.

### À savoir : les appels attendent la base

Chaque appel à l'ORM attend la réponse de la base (il *yield* la coroutine courante). Appelle-le
depuis un handler d'event, une commande ou un `Citizen.CreateThread`, jamais au niveau supérieur
d'un script :

```lua
-- server/main.lua
local User = OrvexORM.model("users", { identifier = "string", money = "number" },
    { primaryKey = "identifier" })  -- OK : définir un modèle ne touche pas la base

CreateThread(function()
    OrvexORM.ready()                 -- attend que la base réponde
    OrvexORM.migrate()               -- une fois, au démarrage
    print(User.count() .. " joueurs")
end)
```

Une requête qui échoue lève une erreur avec un code stable, le même sur les trois bases
(`UNIQUE_VIOLATION`, `QUERY_TIMEOUT`...). Rattrape-la avec `pcall` et compare
`OrvexDriver.errorCode(err)`, jamais le texte. Voir
[Codes d'erreur](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/errors).

Hors thread, l'ORM lève une erreur explicite (`database calls yield and must run inside
Citizen.CreateThread...`). Voir [Async et threads](https://fxstack-labs.github.io/orvexOrm/fr/docs/getting-started#async-et-threads).

---

## Exemples rapides

### Définir un modèle

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
    position   = "json",
    created_at = "datetime",
}, {
    primaryKey = "identifier",
    timestamps = true,
    softDelete = true,
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        cops = function(b) b:where("job", "police") end,
    },
})
```

### CRUD

```lua
-- Créer
local player = User.create({ identifier = "license:abc", money = 500, job = "police" })

-- Lire
local player = User.find({ identifier = "license:abc" })
local player = User.findOrFail({ identifier = "license:abc" })  -- erreur si non trouvé
local cops   = User.findAll({ job = "police" })
local tous   = User.all()
local first  = User.first({ job = "police" })

-- Recharger depuis la base
player:refresh()

-- Envoyer au client (table propre, sans champs internes)
TriggerClientEvent("monScript:player", src, player:toTable())

-- Vérifier
if User.exists({ identifier = "license:abc" }) then ... end

-- Modifier : les écritures retournent le nombre de lignes touchées
player:update({ money = 1000 })
player:increment("money", 500)
local n = User.update({ job = "medic" }, { identifier = "license:abc" })  -- data, puis where
if n == 0 then print("aucun joueur modifié") end

-- Supprimer
player:delete()
User.delete({ job = "unemployed" })
```

### Query Builder

```lua
-- Chaînable, lisible, puissant
local top10 = User.query()
    :where("job", "police")
    :where("money", ">", 1000)
    :whereNotIn("identifier", { "license:banned1", "license:banned2" })
    :orderByDesc("money")
    :limit(10)
    :get()

-- Opérateurs dans une table de conditions : OrvexORM.op(opérateur, valeur)
local riches = User.findAll({ job = "police", money = OrvexORM.op(">", 10000) })

-- Pagination automatique
local page = User.query():where("job", "police"):paginate(2, 10)
-- page.data, page.total, page.page, page.lastPage

-- Scopes comme méthodes
local riches = User.rich():orderByDesc("money"):get()

-- Agrégations
User.count({ job = "police" })
User.sum("money")
User.avg("money", { job = "medic" })

-- Extraire une colonne
local jobs = User.pluck("job")

-- Traiter par lots (keyset : coût constant, même sur une grosse table)
User.query():chunkById(100, function(players)
    for _, p in ipairs(players) do p:update({ money = 0 }) end
end, "identifier")

-- Clause SQL libre (toujours avec des paramètres, jamais de concaténation !)
User.query():whereRaw("JSON_EXTRACT(position, '$.x') > ?", { 100 }):get()
```

### Cache

```lua
OrvexORM.enableCache({ ttl = 60 })  -- cache lecture 60s (1000 entrées max, LRU)
-- invalidé à chaque écriture : modèles, transactions, OrvexORM.raw / rawExec

-- Surveiller l'efficacité du cache
local stats = OrvexORM.cacheStats()
print(("hits: %d, misses: %d, hit rate: %.0f%%"):format(stats.hits, stats.misses, stats.hitRate * 100))
```

### Relations

```lua
User.hasMany("vehicles", Vehicle, { foreignKey = "owner_id" })
User.hasOne("profile", Profile, { foreignKey = "user_id" })
Vehicle.belongsTo("owner", User, { foreignKey = "owner_id" })

local player   = User.find({ identifier = "license:abc" })
local vehicles = player:get("vehicles")
local profile  = player:get("profile")

-- Eager loading groupé : 1 seule requête par relation, même pour 1000 joueurs
local players = User.findAll({ job = "police" }, { include = { "vehicles", "profile" } })
for _, p in ipairs(players) do
    print(p.identifier, #p.vehicles)  -- déjà chargé, aucune requête en plus
end

-- Créer avec les relations
User.createWith({
    identifier = "license:new",
    money = 500,
    profile  = { bio = "Hello" },
    vehicles = {
        { plate = "ABC123", model = "sultan" },
        { plate = "XYZ789", model = "adder" },
    },
})
```

### Transactions

```lua
-- Toutes les requêtes partent ensemble, de façon atomique
local ok = OrvexORM.transaction(function(tx)
    tx:insert("vehicles", { owner = id, model = "sultan", plate = plate })
    tx:delete("vehicle_orders", { plate = plate })
end)
```

Seules les méthodes `tx:*` font partie de la transaction : un `User.create` dans la callback part
tout de suite, en dehors. Ces méthodes sautent aussi la validation, le JSON, les timestamps et les
hooks. Une transaction ne peut ni lire ni vérifier le nombre de lignes touchées entre deux requêtes.
Pour lire puis écrire dans la même transaction, passe par une transaction interactive :

```lua
local ok, nouveauSolde = OrvexORM.interactive(function(tx)
    local Accounts = tx:model(Account)
    local acc = Accounts.query():where("owner", id):lockForUpdate():first()  -- ligne verrouillée
    if acc.balance < prix then error("solde insuffisant", 0) end               -- rollback
    Accounts.update({ balance = acc.balance - prix }, { owner = id })
    return acc.balance - prix
end)
```

Elle tient une connexion réservée jusqu'au commit (30 s au plus par défaut) : garde-la courte. Voir le
[guide Transactions](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/transactions).

### Migrations

```lua
OrvexORM.migrations({
    {
        name = "maressource_001_create_users",  -- nom unique sur toute la base : préfixe-le
        up = function(schema)
            schema:create("users", function(t)
                t:primaryString("identifier", 60)
                t:integer("money")
                t:string("job")
                t:json("position")
                t:date("birth_date")
                t:timestamps()
                t:softDeletes()
            end)
        end,
        down = function(schema)
            schema:drop("users")
        end,
    },
})

CreateThread(function()
    OrvexORM.migrate()  -- lève une erreur à la première migration en échec
end)
```

---

## Types disponibles

| Type | MySQL / MariaDB | PostgreSQL | Lua |
|---|---|---|---|
| `"string"` | `VARCHAR(255)` | `VARCHAR(255)` | `"texte"`, comparé sans casse |
| `"exact_string"` | `VARCHAR(255)` en `utf8mb4_bin` | `VARCHAR(255)` | `"texte"`, comparé avec sa casse (jetons, licences) |
| `"number"` | `INT` | `INTEGER` | `42` |
| `"float"` | `DOUBLE` | `DOUBLE PRECISION` | `19.99` |
| `"boolean"` | `TINYINT(1)` | `BOOLEAN` | `true/false` |
| `"json"` | `JSON` | `JSONB` | `{ x = 1 }` (encodage et décodage automatiques) |
| `"date"` | `DATE` | `DATE` | `"2024-03-15"` |
| `"datetime"` | `DATETIME` | `TIMESTAMP` | `"2024-03-15 14:30:00"` |
| `"timestamp"` | `TIMESTAMP` | `TIMESTAMPTZ` | `"2024-03-15 14:30:00"` |
| `"auto"` | `TEXT` | `TEXT` | table encodée en JSON, chaîne JSON décodée à la lecture |

Pour écrire dans une colonne binaire (`BLOB`, `bytea`), enveloppe la valeur avec
`OrvexORM.binary(octets)` ; à la lecture, tu reçois une chaîne Lua.

Une clé absente du schéma est refusée (`Unknown field 'x'`). Seules exceptions, gérées par l'ORM :
`created_at` / `updated_at` (avec `timestamps = true`) et `deleted_at` (avec `softDelete = true`).

---

## Performance

Coût côté Lua (hors aller-retour vers la base), mesuré par `tests/benchmark.lua` sur Lua 5.4 avec une
base simulée, meilleur temps de cinq passages :

| Opération | 1.3.0 | 2.0 | Requêtes |
|---|---|---|---|
| `Model.find()` | 0,008 ms | 0,018 ms | 1 |
| `Model.create()` | 0,007 ms | 0,017 ms | 1 |
| `Model.update()` | 0,006 ms | 0,018 ms | 1 |
| `Model.delete()` | 0,004 ms | 0,013 ms | 1 |
| `Model.upsert()` | 0,006 ms | 0,020 ms | 1 |
| `Model.findAll()` 1000 lignes | 1,35 ms | 1,38 ms | 1 |
| `findAll()` 1000 lignes + `include` hasMany | 3,6 ms | 5,2 ms | 2 |
| Cache hit | 0,006 ms | 0,011 ms | 0 |
| Transaction (2 opérations) | 0,015 ms | 0,065 ms | 1 lot |

La 2.0 ajoute environ 0,01 ms par requête côté Lua : passage par le pont vers le pilote, contrôle des
paramètres, repérage des tables écrites pour le cache, dialecte. C'est peu devant un aller-retour réel
vers la base (0,3 à 1 ms en local). Le nombre d'allers-retours, lui, ne change pas : les requêtes sont
paramétrées et les relations se chargent en groupe (1 requête par relation). Mesure sur ta propre charge.

---

## API complète

<details>
<summary><strong>Model (classe)</strong></summary>

Les écritures (`update`, `delete`, `forceDelete`, `restore`, `increment`, `decrement`, et leurs
versions d'instance) retournent le **nombre de lignes touchées** (`0` = rien n'a changé).

| Méthode | Description |
|---|---|
| `Model.create(data)` | Insérer une ligne |
| `Model.createMany(rows)` | Insérer en masse |
| `Model.createWith(data)` | Insérer avec ses relations |
| `Model.find(where?, opts?)` | Trouver un enregistrement (`LIMIT 1`, `opts.include` pour les relations) |
| `Model.findOrFail(where, opts?)` | Trouver, ou lever une erreur |
| `Model.findAll(where?, opts?)` | Trouver tous les enregistrements (`opts.include` = eager loading groupé) |
| `Model.all(opts?)` | Toutes les lignes |
| `Model.first(where?)` | Premier résultat |
| `Model.exists(where)` | Existe ? |
| `Model.pluck(col, where?)` | Extraire une colonne |
| `Model.update(data, where)` | Modifier (**data d'abord**) |
| `Model.updateWhere(where, data)` | Modifier (alias, **where d'abord**) |
| `Model.upsert(data, opts?)` | Insert ou update (`opts.conflict` : colonnes de la cible) |
| `Model.delete(where)` | Supprimer |
| `Model.deleteWhere(where)` | Supprimer (alias) |
| `Model.forceDelete(where)` | Supprimer définitivement |
| `Model.restore(where)` | Restaurer (soft delete) |
| `Model.increment(col, n, where)` | Incrémenter (`n` obligatoire) |
| `Model.decrement(col, n, where)` | Décrémenter (`n` obligatoire) |
| `Model.findOrCreate(where, defaults)` | Trouver ou créer |
| `Model.updateOrCreate(where, data)` | Mettre à jour ou créer |
| `Model.count(where?)` | Compter (**where d'abord**) |
| `Model.sum/avg/min/max(col, where?)` | Agrégations (**colonne d'abord**) |
| `Model.query()` | Query builder |
| `Model.whereHas(rel, fn?)` | Filtrer par relation (`EXISTS`) |
| `Model.countByRelation(rel, where?)` | Compter les relations (1 requête) |
| `Model.scope(name, fn)` | Définir un scope |
| `Model.hook(event, fn)` | Ajouter un hook (instance ou bulk) |
| `Model.sync()` | Créer la table |

</details>

<details>
<summary><strong>Instance</strong></summary>

| Méthode | Description |
|---|---|
| `instance:update(data)` | Modifier cette ligne |
| `instance:delete()` | Supprimer cette ligne |
| `instance:forceDelete()` | Supprimer définitivement |
| `instance:restore()` | Restaurer |
| `instance:increment(col, n?)` | Incrémenter (`n` = 1 par défaut) |
| `instance:decrement(col, n?)` | Décrémenter (`n` = 1 par défaut) |
| `instance:get(relation)` | Charger une relation |
| `instance:attach(relation, inst)` | Lier (pivot) |
| `instance:detach(relation, inst)` | Délier (pivot) |
| `instance:toTable()` | Table propre (sans risque pour `TriggerClientEvent` / `json.encode`) |
| `instance:refresh()` | Recharger depuis la base |
| `instance:getAttribute(col)` | Lire une colonne qui porte le nom d'une méthode (`update`, `get`...) |

</details>

<details>
<summary><strong>Query Builder</strong></summary>

| Méthode | Description |
|---|---|
| `:where(field, value)` | Égalité (raccourci) |
| `:where(field, op, value)` | Avec opérateur |
| `:where({ field = value })` | Table (égalités) |
| `:where({ field = OrvexORM.op(op, value) })` | Table avec opérateur (une table ordinaire lève une erreur) |
| `:orWhere(...)` | OR (groupé entre parenthèses après les contraintes du modèle) |
| `:whereColumn(a, op?, b)` | Comparer deux colonnes |
| `:whereIn(col, values)` | IN |
| `:whereNotIn(col, values)` | NOT IN |
| `:whereInSub(col, subSQL, params?)` / `:whereNotInSub(...)` | IN / NOT IN sur une sous-requête |
| `:whereBetween(col, min, max)` | BETWEEN |
| `:whereNotBetween(col, min, max)` | NOT BETWEEN |
| `:whereLike(col, pattern)` | LIKE |
| `:whereNull(col)` | IS NULL |
| `:whereNotNull(col)` | IS NOT NULL |
| `:whereExists(subSQL, params?)` | EXISTS (sous-requête paramétrée) |
| `:whereRaw(clause, params?)` | Clause SQL libre (paramétrée) |
| `:orderBy(col, dir?)` | Trier |
| `:orderByDesc(col)` | Trier DESC |
| `:orderByAsc(col)` | Trier ASC |
| `:latest(col?)` | Plus récent d'abord |
| `:oldest(col?)` | Plus ancien d'abord |
| `:limit(n)` | Limiter |
| `:offset(n)` | Décaler |
| `:select(cols)` | Colonnes |
| `:distinct()` | Distinct |
| `:leftJoin/innerJoin/rightJoin` | Jointures |
| `:groupBy(cols)` | Grouper |
| `:having(clause, ...)` | Filtrer les groupes |
| `:get()` | Exécuter |
| `:first()` | Premier résultat |
| `:count()` | Compter |
| `:sum/avg/min/max(col)` | Agrégations |
| `:pluck(col)` | Extraire une colonne |
| `:exists()` | Existe ? |
| `:paginate(page, perPage?)` | Pagination |
| `:chunk(size, fn)` | Traiter par lots (OFFSET) |
| `:chunkById(size, fn, col?)` | Traiter par lots (keyset, recommandé) |
| `:toSQL()` | Voir le SQL |

</details>

---

## OrvexORM Studio

Une interface web intégrée pour consulter et gérer ta base de données. **Aucune dépendance, 100 % Lua.**

Dans la console txAdmin :
```
orvexstudio
```

Le Studio génère un token secret, ou reprend `orvex_studio_token` (obligatoire sur Windows). Un token trop faible bloque le démarrage : génère-le avec `openssl rand -hex 32`. L'URL d'accès s'affiche ensuite :
```
http://localhost:30120/orvexorm/?token=a1b2c3d4...
```

- Liste de toutes les tables avec leur schéma
- Parcours, filtres et tri des données
- Ajout, modification et suppression de lignes
- **Loopback uniquement par défaut** (`127.0.0.1`, `::1`) : les autres adresses reçoivent un `404`
- Token dans l'URL accepté seulement au premier chargement, puis envoyé dans l'en-tête `X-Studio-Token`
- Verrouillage anti-bruteforce (5 échecs = IP bloquée 5 min), 120 requêtes/min par adresse, corps limité à 1 Mio
- Filtrage et verrouillage portent sur l'adresse TCP : derrière un reverse proxy sur la même machine, tout le monde est `127.0.0.1`
- Session en mémoire limitée à 30 minutes, sans cookie persistant
- Fonctionne sur MySQL, MariaDB et PostgreSQL, par le même pilote que l'ORM

Depuis ton PC, passe par un **tunnel SSH** plutôt que d'ouvrir le Studio au réseau : le trafic circule en HTTP clair.

```bash
ssh -L 30120:127.0.0.1:30120 user@ton-serveur
# puis ouvre l'URL affichée : http://localhost:30120/orvexorm/?token=...
```

Pour autoriser d'autres adresses (déconseillé), ajoute avant `orvexstudio` :

```cfg
set orvex_studio_allow "127.0.0.1, ::1, 10.0.0.0/24"   # IP, plages IPv4 CIDR, ou "*"
```

> Arrête le Studio (`orvexstudio stop`) dès que tu as fini. Ne partage jamais l'URL.
>
> Documentation complète : [Studio](https://fxstack-labs.github.io/orvexOrm/fr/docs/guides/studio)

---

## Compatibilité

| | Supporté |
|---|---|
| FXServer (FiveM et RedM) | 12913 ou plus récent (Node 22), Lua 5.4 |
| MySQL | 8.0+ |
| MariaDB | 10.4+ (XAMPP compris) |
| PostgreSQL | 14+ |
| oxmysql, mysql-async | Plus utilisés par OrvexORM ; d'autres ressources peuvent les garder |

Les serveurs plus anciens restent sur la 1.x (tag `v1.3.0`, MySQL 5.7+ et MariaDB 10.2+ par oxmysql
ou mysql-async).

---

## Nouveautés 2.0

La 2.0 se connecte elle-même à la base. La liste complète est dans le [CHANGELOG](https://github.com/FXStack-Labs/orvexOrm/blob/main/CHANGELOG.md) et
les ruptures dans le [guide de migration](https://fxstack-labs.github.io/orvexOrm/fr/docs/migration-2.0).

- **Pilote intégré** : plus d'oxmysql ni de mysql-async, `ensure orvexorm` et une convar suffisent.
- **Trois bases** : MySQL, MariaDB et PostgreSQL, avec le même code Lua.
- **TLS** obligatoire vers une base distante, certificat vérifié par défaut.
- **Transactions interactives** (`OrvexORM.interactive`) : lire, décider puis écrire sur une même
  connexion, avec `lockForUpdate()`.
- **Erreurs typées** avec un code stable, levées au lieu de renvoyer `nil`.
- **Upsert avec cible** (`conflict`), type `exact_string`, `OrvexORM.binary`, journal des requêtes
  lentes (`orvex_slow_query_ms`).
- **À vérifier avant de mettre à jour** : `update`/`delete` comptent les lignes trouvées, les BLOB
  reviennent en chaîne, les paramètres `@nom` et les requêtes multiples sont refusés.

## Nouveautés v1.3.0

Une version de corrections et de durcissement. La liste complète et les changements de comportement
sont dans le [CHANGELOG](https://github.com/FXStack-Labs/orvexOrm/blob/main/CHANGELOG.md). Avant de mettre à jour, vérifie ces points :

- **Import** : `server_script '@orvexorm/lib/import.lua'` charge l'ORM dans ta ressource. Les
  méthodes des instances et des builders fonctionnent enfin d'une ressource à l'autre.
- **Valeurs de retour** : `update`, `delete`, `increment`... retournent le nombre de lignes touchées.
- **Conditions** : les opérateurs en table s'écrivent `{ money = OrvexORM.op(">", 100) }` ; l'ancienne forme
  `{ money = { ">", 100 } }` lève une erreur. Les valeurs doivent être des chaînes, des booléens ou des nombres finis :
  ne passe jamais un argument d'event client sans le convertir. Les écritures de classe n'acceptent que des égalités.
- **Migrations** : `migrate()` / `rollback()` lèvent une erreur à la première migration en échec. Les noms
  sont uniques sur toute la base (préfixe-les avec le nom de ta ressource) et `rollback()` n'annule que les migrations
  de la ressource qui l'appelle.
- **Studio** : loopback uniquement par défaut (`orvex_studio_allow`), token en en-tête pour l'API,
  `orvex_studio_token` refusé s'il est trop faible. Les écritures du Studio fonctionnent enfin sur un vrai FXServer.
- **Drivers** : un driver personnalisé sans `:transaction()` est refusé pour les transactions, sauf avec
  `OrvexAdapter.new(driver, { allowNonAtomicTransactions = true })`.
- **Requêtes** : une jointure sur un modèle sélectionne `table.*` par défaut ; un type de champ inconnu lève
  une erreur.
- **Hooks** : les écritures de classe déclenchent les nouveaux hooks `before/afterBulkUpdate`,
  `before/afterBulkDelete`, `before/afterUpsert` et `afterBulkCreate`.
- **SQL** : identifiants entre backticks (`group`, `key`, `order` utilisables comme noms de colonnes),
  `orWhere` ne contourne plus le soft delete, `limit`/`offset` sont validés.

## Nouveautés v1.2.0

- **Correctif important** : les lectures via l'API globale oxmysql (`MySQL.prepare`) pouvaient
  renvoyer une ligne « aplatie » au lieu d'un tableau de lignes. `find()`/`findAll()`
  passent maintenant par `MySQL.query`. Sous mysql-async, `create()` récupère désormais
  le vrai `insertId`.
- **Eager loading groupé** : `findAll(where, { include = {...} })` charge chaque relation
  en une seule requête `IN (...)` au lieu d'une requête par ligne.
- **`countByRelation`** : une seule requête `GROUP BY` au lieu de N requêtes COUNT.
- **`instance:toTable()`** : copie propre sans champs internes, utilisable telle quelle avec
  `TriggerClientEvent` et `json.encode`.
- **`instance:refresh()`**, **`Model.all()`**, **`Builder:whereRaw()`**,
  **`OrvexORM.cacheStats()`**.
- **Cache** : le décodage JSON ne modifie plus les lignes en cache (des hits répétés pouvaient
  les corrompre) ; ajout des compteurs hits/misses.
- **`upsert`** avec `timestamps = true` n'écrase plus `created_at` sur les doublons.
- **Studio** : anti-bruteforce par IP, compatibilité mysql-async, garde-fous supplémentaires.

### Correctif v1.2.1

- Mutualisation de l'exécution et de la gestion des erreurs SQL du Studio.
- Centralisation des conventions de clés et de tables pour les relations.
- Suppression de traitements en double lors du comptage des relations.

---

## Contribuer

Les contributions sont les bienvenues ! N'hésite pas à ouvrir une [issue](https://github.com/FXStack-Labs/orvexOrm/issues) ou une [pull request](https://github.com/FXStack-Labs/orvexOrm/pulls).

Avant de proposer une modification, lis le [guide de contribution](https://github.com/FXStack-Labs/orvexOrm/blob/main/CONTRIBUTING.md) : prérequis
(Lua 5.4, luacheck 1.2.0), commandes des tests et du lint, conventions du code, documentation FR
puis EN, et procédure de release.

---

## Licence

[MIT](LICENSE) — open source, libre d'utilisation.
