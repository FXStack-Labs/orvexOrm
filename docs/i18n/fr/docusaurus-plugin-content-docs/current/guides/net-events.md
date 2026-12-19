---
sidebar_position: 13
title: "Events réseau et base de données : des handlers FiveM sûrs"
sidebar_label: "Events réseau"
description: "Écrire des handlers RegisterNetEvent qui interrogent OrvexORM sans risque : copier source avant la première requête, identifier le joueur par sa licence, vérifier chaque argument, passer par une liste fixe pour les colonnes et le tri choisis par le client, choisir soi-même les champs écrits."
---

# Events réseau et base de données

Un handler `RegisterNetEvent` exécute du code sur le serveur avec des arguments envoyés par un client. Un joueur peut le déclencher quand il veut, avec les valeurs qu'il veut : un menu de triche envoie ce qui l'arrange, pas ce que ton interface envoie. Cette page rassemble les règles à suivre dès qu'un tel handler touche à la base. Elle renvoie aux exemples existants plutôt que de les répéter : [le schéma d'un script serveur](/docs/getting-started#le-schéma-dun-script-serveur), [les valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client) et [l'exemple complet](/docs/examples).

La doc FiveM couvre le côté général : [écouter des events](https://docs.fivem.net/docs/scripting-manual/working-with-events/listening-for-events/), [sécurité du serveur](https://docs.fivem.net/docs/developers/server-security/) et [identifiants des joueurs](https://docs.fivem.net/docs/scripting-manual/networking/ids/).

## Copier `source` avant la première requête

Chaque appel de l'ORM **cède la main** : le handler est suspendu jusqu'à la réponse de la base (voir [Async et threads](/docs/getting-started#async-et-threads)). Le global `source` n'est valable que jusqu'à cette première pause. Ensuite, un autre event a pu passer entre-temps, et `source` ne désigne plus ton joueur.

```lua
RegisterNetEvent("bank:balance", function()
    local src = source            -- première ligne, avant tout ce qui cède la main
    local license = GetPlayerIdentifierByType(src, "license")
    if not license then return end

    local account = Account.find({ owner = license })
    TriggerClientEvent("bank:balance", src, account and account.balance or 0)
end)
```

Utilise ensuite `src` partout, y compris dans `TriggerClientEvent`.

## Identifier le joueur par sa licence

Un ID serveur (`source`) ne vaut que pour une session : une fois le joueur parti, le même numéro peut être donné à quelqu'un d'autre. Ne le garde jamais dans une table et ne t'en sers jamais comme clé d'une ligne. Lis l'identifiant `license` avec `GetPlayerIdentifierByType(src, "license")` et mets-le dans tes `where`.

Lis la licence **avant** la première requête, tant que tu es sûr que `src` est le bon joueur. Si elle vaut `nil`, le joueur est déjà parti : arrête-toi là.

## Vérifier chaque argument

### Type et bornes

Un argument peut être de n'importe quel type : une table là où tu attends une chaîne, un nombre négatif ou énorme, une chaîne de 10 Mo. Vérifie d'abord son type et ses bornes, et refuse tout le reste :

```lua
RegisterNetEvent("bank:deposit", function(amount)
    local src = source
    if math.type(amount) ~= "integer" or amount <= 0 or amount > 1000000 then return end
    local license = GetPlayerIdentifierByType(src, "license")
    if not license then return end
    -- ...
end)
```

L'ORM refuse déjà une table, `nil`, `NaN` ou l'infini comme valeur de condition, ainsi qu'une valeur qui ne correspond pas au type déclaré de la colonne ([Valeurs venues du client](/docs/guides/query-builder#valeurs-venues-du-client)). Ce contrôle évite une erreur, pas un abus : `amount = -500` est un nombre valide. Les bornes, c'est à toi de les vérifier.

### Ne jamais passer une table du client telle quelle

`Model.find(payload)` ou `query():where(payload)` avec une table reçue du client laisse le client choisir les **colonnes** de la condition, pas seulement les valeurs. L'ORM vérifie seulement qu'un nom de colonne a la forme d'un identifiant ; il ne vérifie pas que la colonne est déclarée dans le modèle. Construis le `where` toi-même, clé par clé :

```lua
-- Jamais
local vehicle = Vehicle.find(filters)

-- Toujours
local vehicle = Vehicle.find({ plate = plate, owner = license })
```

Un client ne peut pas fabriquer un opérateur : seule une valeur créée par `OrvexORM.op` sur le serveur est lue comme tel.

## Colonnes, opérateurs et tri choisis par le client

Quand l'interface laisse le joueur choisir une colonne de tri, un filtre ou un sens, fais passer son choix par une liste fixe côté serveur. Le builder **ne refuse pas** une colonne non déclarée : `orderBy("password_hash")` passe tant que le nom a une forme valide. Seule la validation du modèle refuse un champ inconnu, et seulement à l'écriture.

```lua
local SORTABLE = { price = true, created_at = true }
local FILTERS  = { min = ">=", max = "<=" }

RegisterNetEvent("shop:list", function(sortColumn, descending, filter, price)
    local src = source
    if not SORTABLE[sortColumn] then sortColumn = "created_at" end
    local direction = descending == true and "DESC" or "ASC"

    local query = Item.query():orderBy(sortColumn, direction):limit(50)
    local operator = FILTERS[filter]
    if operator and math.type(price) == "integer" then
        query = query:where("price", operator, price)
    end
    local items = {}
    for i, item in ipairs(query:get()) do
        items[i] = { name = item.name, price = item.price }  -- seulement ce que l'interface affiche
    end
    TriggerClientEvent("shop:list", src, items)
end)
```

Borne aussi la taille d'une page : `limit(50)` ci-dessus, ou `paginate(page, perPage)` avec un `perPage` que tu choisis. Un `perPage` au-delà de `Builder.MAX_PER_PAGE` (1000) lève une erreur. Ne renvoie au client que les champs dont il a besoin, jamais des instances entières (voir [`toTable`](/docs/guides/crud#totable--envoyer-au-client)).

Pour une recherche de texte, échappe les jokers avec `OrvexORM.escapeLike` ([LIKE](/docs/guides/query-builder#like-recherche-de-texte)).

## Les méthodes qui ne prennent jamais d'entrée client

Ces méthodes insèrent leur texte dans le SQL **tel quel**. Leurs valeurs passent par des `?`, mais le texte lui-même doit être écrit par toi, jamais construit à partir d'un argument :

| Méthode | Ce qui est inséré tel quel |
|---|---|
| `whereRaw(clause, params)` | la clause |
| `orderByRaw(sql, params)` | l'expression |
| `having(clause, ...)` | la clause |
| `select(columns)` | la liste des colonnes |
| `groupBy(columns)` | la liste des colonnes |
| `whereInSub(column, sql, params)` / `whereNotInSub` | la sous-requête |
| `whereExists(sql, params)` | la sous-requête |
| `OrvexORM.raw`, `rawExec`, `rawSingle`, `rawScalar` | toute la requête |

Une valeur du client va toujours dans `params`, jamais dans le texte par concaténation.

## Choisir soi-même les champs écrits

La validation du modèle refuse un champ que le modèle ne déclare pas. Elle n'empêche pas un client d'écrire un champ que le modèle **déclare** : `User.update(payload, { identifier = license })` avec `payload = { money = 999999999 }` passe la validation. Recopie les champs autorisés un par un :

```lua
RegisterNetEvent("profile:save", function(input)
    local src = source
    if type(input) ~= "table" then return end
    local bio = input.bio
    if type(bio) ~= "string" or #bio > 500 then return end
    local license = GetPlayerIdentifierByType(src, "license")
    if not license then return end

    User.update({ bio = bio }, { identifier = license })
end)
```

Les méthodes `tx:insert`, `tx:update` et `tx:upsert` des [transactions](/docs/guides/transactions) ne passent pas par le modèle et ne valident rien : la même règle s'y applique, à plus forte raison ([Quand la validation se déclenche](/docs/guides/validation#quand-la-validation-se-déclenche)).

## Erreurs et appels répétés

### Ne jamais envoyer l'erreur au joueur

Une requête qui échoue lève une erreur. Rattrape-la avec `pcall` quand le handler doit quand même répondre au client, et renvoie une réponse générique, ou `err.code` au plus. Ne transmets jamais `err.message`, `tostring(err)` ni `err.dbMessage` : le texte de la base peut recopier des valeurs de lignes ([Codes d'erreur](/docs/guides/errors)).

```lua
local ok, err = pcall(User.update, { bio = bio }, { identifier = license })
if not ok then
    TriggerClientEvent("profile:saved", src, false)
    error(err, 0)  -- reste écrite dans le log du serveur
end
TriggerClientEvent("profile:saved", src, true)
```

### Limiter la fréquence des appels d'un joueur

Chaque déclenchement de l'event envoie au moins une requête. Un client qui le lance en boucle remplit le pool de connexions et ralentit toutes les autres ressources. Garde un délai minimal par joueur sur les events qui touchent à la base :

```lua
local lastCall = {}

RegisterNetEvent("shop:list", function()
    local src = source
    local now = GetGameTimer()
    if lastCall[src] and now - lastCall[src] < 1000 then return end
    lastCall[src] = now
    -- ...
end)

AddEventHandler("playerDropped", function()
    lastCall[source] = nil
end)
```

Ici, la clé est l'ID serveur, et c'est voulu : la table ne vit que le temps de la session et se vide quand le joueur part.
