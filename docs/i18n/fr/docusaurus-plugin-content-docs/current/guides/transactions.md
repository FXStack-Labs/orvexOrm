---
sidebar_position: 7
title: "Transactions atomiques et interactives — ORM Lua FiveM"
sidebar_label: "Transactions"
description: "Regroupe des écritures atomiques avec OrvexORM sur FiveM (MySQL, MariaDB, PostgreSQL) : syntaxes callback et builder, méthodes tx:*, transactions interactives et un transfert d'argent sûr."
---

# Transactions

Une **transaction** exécute plusieurs requêtes de manière **atomique** : soit elles réussissent toutes, soit aucune n'est appliquée. C'est indispensable quand plusieurs écritures doivent rester cohérentes entre elles.

## Comment ça marche

Une transaction OrvexORM est une **liste de requêtes** : tu les ajoutes avec les méthodes `tx:*`, puis elles partent ensemble au pilote au moment du `commit()`, sur une seule connexion, entre un `BEGIN` et un `COMMIT`. Si l'une d'elles **échoue** (erreur SQL), la base annule toutes les autres.

Ce fonctionnement a deux conséquences :

1. **Rien n'est exécuté avant le commit.** Tu ne peux donc pas lire une valeur ni vérifier le résultat d'une requête au milieu d'une transaction. Pour lire puis écrire, utilise une [transaction interactive](#transactions-interactives).
2. **Une requête qui ne touche aucune ligne n'est pas un échec.** Un `UPDATE ... WHERE money >= ?` qui ne trouve rien réussit (0 ligne modifiée) : les requêtes suivantes s'exécutent quand même et `commit()` retourne `true`. Voir [Transfert d'argent](#transfert-dargent) pour la bonne façon de faire.

### Syntaxe callback (recommandée)

Passe une fonction : le commit est automatique à la fin.

```lua
local success = OrvexORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:abc", money = 500 })
    tx:update("users", { money = 1000 }, { identifier = "license:def" })
    tx:delete("logs", { identifier = "license:old" })
end)
-- Auto-commit à la fin de la fonction !

if success then
    print("Transaction réussie !")
else
    print("Transaction échouée, rien n'a été appliqué")
end
```

Si la fonction **lève une erreur**, rien n'est envoyé : la transaction n'est pas commitée et l'erreur remonte à l'appelant.

La fonction n'a pas besoin d'appeler `tx:commit()` : la transaction est commitée quand elle se termine. Si elle l'appelle quand même, les requêtes ne partent qu'une fois : un `commit()` réussi vide la liste, et le commit automatique n'envoie ensuite que les requêtes ajoutées depuis.

### Syntaxe builder (manuelle)

```lua
local tx = OrvexORM.transaction()

-- Ajoute des opérations (rien n'est exécuté pour l'instant)
tx:insert("users", { identifier = "license:abc", money = 500 })
tx:update("users", { money = 1000 }, { identifier = "license:def" })
tx:delete("logs", { identifier = "license:old" })

-- Tout est exécuté d'un coup, de manière atomique
local success = tx:commit()
```

:::tip[Quelle syntaxe choisir ?]
La **syntaxe callback** est recommandée : tu n'oublies jamais le `commit()`. La syntaxe builder est utile pour construire la transaction dynamiquement (boucles, conditions...).
:::

## Ce qui fait partie de la transaction (et ce qui n'en fait pas partie)

:::danger[Seules les méthodes `tx:*` sont transactionnelles]
Dans la callback, un appel de modèle (`User.create`, `User.update`, `player:update`, `player:delete`...) est **exécuté tout de suite, hors transaction**. Il n'est pas annulé si la transaction échoue.

```lua
OrvexORM.transaction(function(tx)
    tx:delete("vehicles", { owner = id })      -- dans la transaction
    User.update({ money = 0 }, { identifier = id })  -- PAS dans la transaction : déjà exécuté
end)
```
:::

Les méthodes `tx:insert`, `tx:update`, `tx:upsert` et `tx:delete` génèrent le SQL directement à partir de la table et des données. Elles **ne passent pas** par le modèle, donc :

| Fonctionnalité du modèle | Avec `tx:*` |
|---|---|
| Validation des types et refus des colonnes inconnues | Non |
| Encodage JSON des colonnes `json` / `auto` | Non : encode toi-même avec `json.encode` |
| `created_at` / `updated_at` (timestamps) | Non : renseigne-les toi-même |
| Soft delete (`tx:delete` fait un vrai `DELETE`) | Non |
| Hooks (`beforeCreate`, `afterUpdate`...) | Non |
| Invalidation du cache | Oui, après un commit réussi (cache global) |

Le cache partagé par les modèles (`OrvexORM.enableCache`) est invalidé pour chaque table écrite, **une fois le commit réussi** (et vidé entièrement pour un `addRaw` dont la table ne peut pas être déterminée). Un modèle créé avec son propre `opts.cache` n'est pas couvert : appelle `Model.flushCache()` après la transaction.

## Les méthodes disponibles

Les valeurs de `data` passées à `tx:insert`, `tx:update` et `tx:upsert` doivent être des chaînes, des booléens ou des nombres finis. `OrvexORM.NULL` écrit un `NULL` SQL (voir [`ORM.NULL`](/docs/api/orm#ormnull)). Une table, une fonction, `NaN` ou l'infini lèvent `[OrvexORM] <méthode>('<table>') column '<colonne>': the value must be ...` dès l'appel, avant le commit.

### `tx:insert(table, data)`

```lua
tx:insert("users", { identifier = "license:abc", money = 500, job = "police" })
```

### `tx:update(table, data, where)`

```lua
tx:update("users", { money = 0 }, { identifier = "license:abc" })
```

### `tx:delete(table, where)`

```lua
tx:delete("users", { identifier = "license:abc" })
```

### `tx:upsert(table, data)`

```lua
tx:upsert("users", { identifier = "license:abc", money = 2000 })
```

Sans modèle, il n'y a pas de clé primaire à viser. Sur PostgreSQL, `conflict` est donc obligatoire et nomme la cible du conflit ; sur MySQL et MariaDB, n'importe quelle clé unique déclenche la mise à jour, et `conflict` retire seulement ses colonnes de la mise à jour :

```lua
tx:upsert("users", { identifier = "license:abc", money = 2000 }, { conflict = { "identifier" } })
```

`conflict` doit être un tableau de noms de colonnes : une chaîne seule (`{ conflict = "identifier" }`) est refusée sur toutes les bases. Sur MySQL et MariaDB, la cible n'est pas imposée : si `data` porte la clé primaire ou une autre colonne unique d'une autre ligne, c'est cette ligne qui est mise à jour. Ne mets dans `data` aucune clé venue d'un client.

### `tx:addRaw(sql, params)`

Pour les requêtes SQL personnalisées (toujours avec des `?`, jamais de concaténation) :

```lua
tx:addRaw("UPDATE users SET money = money + ? WHERE job = ?", { 100, "police" })
```

Les paramètres sont contrôlés comme ceux d'`ORM.raw` : chaque valeur doit être une chaîne, un booléen ou un nombre fini, sinon l'appel lève `[OrvexORM] tx:addRaw() param <n>: the value must be a string, number or boolean, got table`. Un tableau avec un trou (`{ 1, nil, 3 }`) est refusé lui aussi. `OrvexORM.NULL` est refusé lui aussi (`ORM.NULL is only a write value`) : pour un `NULL`, écris-le directement dans le SQL.

Le contrôle de transaction et les verrous de table (`BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`, `LOCK TABLES`...) sont refusés dans un lot : avec le pilote intégré, `commit()` renvoie `false` avec la cause `query N failed: STATEMENT_UNSUPPORTED: ...`, et aucune requête du lot ne part.

### `tx:commit()` → `boolean`

Exécute toutes les requêtes d'un coup et retourne quatre valeurs :

1. `success` (`boolean`) : `true` si le driver a tout appliqué, `false` sinon ;
2. `partiallyCommitted` (`boolean`) : `true` quand un commit en échec a quand même appliqué une partie des requêtes. Cela n'arrive qu'en mode non atomique (adaptateur créé avec `allowNonAtomicTransactions`) ;
3. `cause` (`string?`) : la raison de l'échec quand l'adaptateur la connaît, par exemple `query 2 failed: UNIQUE_VIOLATION: duplicate value on constraint users_pkey` ;
4. `err` (`OrvexDbError?`) : avec le pilote intégré, l'erreur typée de la requête qui a échoué, pour comparer `err.code` (et lire `err.index`) plutôt que le texte de `cause`.

Un `commit()` réussi vide la liste : un second appel n'envoie rien et retourne `true, false`. Un commit en échec garde ses requêtes : rappeler `commit()` les retente (en mode non atomique, cela renvoie aussi les requêtes déjà appliquées). Une transaction vide retourne `true, false` sans rien envoyer. Un échec dont la cause est connue est aussi écrit dans les logs, en avertissement (`[OrvexORM] transaction commit failed`). La première valeur ne change pas : un code qui ne lit que `success` continue de fonctionner. `OrvexORM.transaction(fn)` renvoie les mêmes quatre valeurs.

```lua
local success, partial, cause = OrvexORM.transaction(function(tx) ... end)
if not success and partial then
    print("^1Commit partiel : " .. tostring(cause) .. "^0")
end
```

:::caution[Un échec peut aussi lever une erreur]
Une requête du lot qui échoue donne `false`, avec la cause `query N failed: CODE: message`. Un délai dépassé ou une connexion perdue pendant une requête du lot donne aussi `false`, avec `query N failed: QUERY_TIMEOUT: ...` ou `query N failed: CONNECTION_LOST: ...`. Seule une panne qui empêche la transaction elle-même lève une [erreur typée](/docs/guides/errors) : base injoignable ou disjoncteur ouvert (`CONNECT_FAILED`), pool saturé avant le début du lot (`POOL_TIMEOUT`, `POOL_BUSY`), pas de réponse au `COMMIT` (`COMMIT_UNKNOWN` : on ne sait pas si les données sont écrites) ou pilote qui ne répond plus (`DRIVER_UNRESPONSIVE`). Une requête du lot qui valide la transaction d'elle-même (un DDL comme `ALTER TABLE` sur MySQL et MariaDB) lève aussi `COMMIT_UNKNOWN`, même quand elle échoue, car MySQL et MariaDB valident avant d'exécuter un DDL : les requêtes d'avant sont écrites, les suivantes n'ont pas tourné. Si tu dois toujours obtenir un booléen, entoure l'appel d'un `pcall` :

```lua
local ok, result = pcall(OrvexORM.transaction, function(tx) ... end)
local success = ok and result == true
```
:::

### `tx:getQueries()` → `table`

Retourne la liste des requêtes en attente (`{ query = "...", values = {...} }`), utile pour le debug.

### Adaptateur personnalisé

`OrvexORM.transaction(fn, adapter)` et `OrvexORM.transaction(adapter)` utilisent l'adaptateur donné au lieu de celui par défaut. Si son driver n'implémente pas `transaction`, `commit()` **lève une erreur**, sauf si l'adaptateur a été créé avec `OrvexAdapter.new(driver, { allowNonAtomicTransactions = true })` : les requêtes partent alors **une par une, sans atomicité** ; si l'une échoue après d'autres déjà appliquées, `commit()` retourne `false` mais invalide le cache des tables touchées. Voir [setAdapter](/docs/api/orm#ormsetadapteradapter).

## Transactions interactives

Depuis la 2.0, `OrvexORM.interactive` ouvre une transaction sur **une connexion réservée** : tu lis une valeur, tu décides, puis tu écris, et tout part au `COMMIT` à la fin de la fonction. Les lignes lues avec `lockForUpdate()` restent verrouillées jusqu'au commit ou au rollback : aucun autre achat ne peut modifier le solde entre ta lecture et ton écriture.

```lua
local ok, result = OrvexORM.interactive(function(tx)
    local Accounts = tx:model(Account)
    local buyer = Accounts.query():where("owner", identifier):lockForUpdate():first()
    if buyer.balance < price then
        error("solde insuffisant", 0)  -- rollback, rien n'est écrit
    end
    Accounts.update({ balance = buyer.balance - price }, { owner = identifier })
    tx:query("INSERT INTO vehicles (owner, model) VALUES (?, ?)", { identifier, model })
    return buyer.balance - price
end)

if ok then
    print("Nouveau solde : " .. result)
else
    print("Achat annulé : " .. tostring(result))
end
```

Comme toute requête, `OrvexORM.interactive` doit tourner dans un thread (`CreateThread`, un handler d'événement ou de commande).

### Ce que renvoie `OrvexORM.interactive(fn, opts)`

| Situation | Retour |
|---|---|
| `fn` se termine et le commit réussit | `true`, puis la valeur renvoyée par `fn` |
| `fn` lève une erreur | `false`, puis l'erreur ; la transaction est annulée |
| Une requête échoue (doublon, deadlock...) | `false`, puis l'erreur typée (`err.code`) ; la transaction est annulée |
| Pas de place pour une session (quota) | `false`, puis l'erreur `POOL_TIMEOUT` |
| La base refuse le `COMMIT` (`SERIALIZATION_FAILURE`...) | `false`, puis l'erreur ; rien n'est écrit |
| Connexion perdue pendant le `COMMIT` | erreur **levée** `COMMIT_UNKNOWN` : on ne sait pas si les données sont écrites |
| Une requête valide la transaction d'elle-même (DDL comme `ALTER TABLE` sur MySQL et MariaDB, même en échec) | erreur **levée** `COMMIT_UNKNOWN` : ce qui précède est écrit, même si `fn` a intercepté l'erreur ; la suite de la session est refusée |

Dans les cas `false`, rien n'a été écrit par `tx`. Avec [`opts.retries`](#options), un `DEADLOCK` ou un `SERIALIZATION_FAILURE` relance `fn` avant tout retour. `COMMIT_UNKNOWN` est levé exprès : avant de recommencer, vérifie en base si l'écriture a eu lieu.

:::caution[Tout passe par `tx`]
Dans `fn`, seules les requêtes de `tx:query` et des modèles obtenus par `tx:model` font partie de la transaction. Un modèle non lié (`Account.update(...)`), `OrvexORM.raw` ou `OrvexORM.transaction` partent sur une autre connexion du pool : ils sont validés tout de suite et ne sont pas annulés si la transaction échoue. Pire, s'ils touchent une ligne que la transaction a verrouillée (`lockForUpdate`), ils attendent ce verrou jusqu'à `orvex_transaction_timeout` (30 s par défaut), puis la session est annulée et `OrvexORM.interactive` renvoie `false`, alors que leur écriture est faite.

En mode debug (`OrvexORM.debug(true)`), l'ORM signale chacune de ces requêtes par un avertissement « statement sent on the pool from inside ORM.interactive ».
:::

### Les méthodes de `tx`

- `tx:query(sql, params, opts)` exécute une requête dans la transaction et renvoie le résultat complet (`rows`, `affectedRows`, `insertId`). Les valeurs passent **toujours** par les paramètres `?`, jamais dans le texte SQL.
- `tx:model(Model)` renvoie le modèle lié à la transaction : mêmes champs, hooks, scopes et relations (y compris ceux ajoutés après `ORM.model`, avec `Model.beforeCreate(...)`, `Model.scope(...)` ou `Model.hasMany(...)`), mais ses requêtes partent sur la connexion réservée et ne lisent jamais le cache. Ses requêtes acceptent `lockForUpdate()`. Un hook ou un scope ajouté sur le modèle lié reste sur lui : le modèle d'origine ne change pas.
- `tx:isOpen()` indique si la transaction est encore en cours.

`tx:model` refuse un modèle déclaré sur un autre adaptateur (`opts.adapter`), ou avant un `OrvexORM.setAdapter` : ses requêtes partiraient dans la base de la transaction et non dans la sienne. Une relation vers un tel modèle reste déclarée, mais l'utiliser dans la transaction (`include`, `whereHas`) lève la même erreur.

`lockForUpdate()` ajoute `FOR UPDATE` à la requête. Il n'est accepté que sur un modèle obtenu par `tx:model` : hors transaction, le verrou serait relâché à la fin de la requête, et l'appel lève une erreur. Il est refusé avec `distinct`, `groupBy` et `having`, et avec une jointure externe (`leftJoin`, `rightJoin`) : PostgreSQL ne verrouille pas le côté facultatif d'une jointure externe, MySQL si, et le même appel doit se comporter pareil sur les trois bases. `count`, `sum`, `avg`, `min` et `max` d'une requête verrouillée lèvent aussi une erreur, car un agrégat ne verrouille aucune ligne : verrouille les lignes avec `get` ou `first`, puis compte-les.

Les relations chargées par `include` passent elles aussi par la transaction : le modèle lié est lié à son tour, et ses lectures voient les écritures de la transaction.

### Options

```lua
OrvexORM.interactive(fn, {
    isolation = "SERIALIZABLE",  -- READ UNCOMMITTED, READ COMMITTED, REPEATABLE READ ou SERIALIZABLE
    readOnly = true,             -- refuse toute écriture
    timeoutMs = 10000,           -- délai maximal de la transaction
    retries = 3,                 -- relance fn après un deadlock (0 par défaut)
})
```

Sans `isolation`, la transaction prend le niveau de `orvex_transaction_isolation_level` (`READ COMMITTED` par défaut).

`retries` (de 0 à 10, 0 par défaut) relance `fn` en entier quand la transaction a échoué sur `DEADLOCK` ou `SERIALIZATION_FAILURE`, renvoyé par une requête de `tx` ou par le `COMMIT`. Sur ces deux erreurs, la base a défait toute la transaction : rien de ce que la tentative ratée a écrit par `tx` n'est gardé. Chaque nouvelle tentative ouvre une nouvelle session, avec son propre délai maximal, après une courte pause aléatoire : entre la moitié d'un plafond et ce plafond, qui vaut 25 ms avant la première relance, double à chaque relance et s'arrête à 1 s. Si toutes les tentatives échouent, `OrvexORM.interactive` renvoie `false` et la dernière erreur. Chaque relance écrit un avertissement dans le log, avec le code et le numéro de la tentative, jamais le SQL ni un paramètre.

Aucune autre erreur n'est relancée : ni `LOCK_TIMEOUT` (MySQL ne défait que l'instruction qui attendait, pas la transaction), ni une erreur Lua de `fn`, ni un rollback que le pilote n'a pas confirmé, ni `COMMIT_UNKNOWN`, qui est toujours levé. Un deadlock n'est relancé que s'il remonte jusqu'à `OrvexORM.interactive` : si `fn` l'attrape avec `pcall` et continue, le commit échoue en `TX_ABORTED`, qui n'est pas relancé. Un `DEADLOCK` levé par une requête que `fn` lance hors de `tx` (un modèle non lié, `OrvexORM.raw`, `OrvexORM.transaction`) n'est pas relancé non plus : la session de la transaction n'a pas échoué, elle est annulée et l'erreur te revient.

:::danger[`fn` repart du début]
**Tout ce que `fn` fait hors de `tx` est refait à chaque tentative** : un `TriggerClientEvent`, un `print`, une variable modifiée hors de `fn`, l'appel d'une autre ressource. Ça vaut aussi pour les écritures que `fn` fait hors de la transaction (un modèle non lié, `OrvexORM.raw`, `OrvexORM.transaction`) : elles ne sont pas annulées, et chaque tentative les écrit de nouveau. Garde ces effets pour après `OrvexORM.interactive`, une fois `ok` à `true`, et écris par `tx` ou `tx:model(Model)`.
:::

### Limites et sécurité

- **Délai maximal** : `orvex_transaction_timeout`, 30 s par défaut et 300 s au plus. Au-delà, le pilote interrompt la requête en cours et annule la transaction ; l'appel suivant reçoit `SESSION_EXPIRED`. `opts.timeoutMs` peut seulement raccourcir ce délai. Le `COMMIT` et le `ROLLBACK` reçoivent le temps qui reste, plus 5 s de grâce au plus.
- **Après une erreur**, la transaction est avortée sur les trois bases : toute requête suivante échoue avec `TX_ABORTED`, même si tu as rattrapé l'erreur avec `pcall`. Il n'y a pas de savepoint.
- **Une requête à la fois** : deux threads qui utilisent le même `tx` en même temps reçoivent `SESSION_BUSY`. Un `OrvexORM.interactive` imbriqué dans un autre est refusé.
- **Quota** : 2 transactions interactives ouvertes à la fois par ressource, et au plus `poolSize - 2` en tout. Une troisième attend qu'une place se libère, jusqu'au délai d'attente du pool (`acquireTimeout`, 10 s par défaut), puis renvoie `POOL_TIMEOUT` avec les sessions ouvertes par ta ressource et le nombre total de sessions. Une ressource qui attend sur son propre quota ne bloque jamais les autres, et elle ne peut pas avoir plus de `maxWaiting` transactions en attente : au-delà, `POOL_BUSY` tout de suite.
- **Arrêt d'une ressource** : ses transactions ouvertes sont annulées tout de suite et leurs verrous libérés, que l'arrêt vienne de la console ou d'un script (`StopResource`, `ExecuteCommand("stop ...")`, un menu d'administration). Un arrêt demandé par un script est confirmé au tick suivant, quelques millisecondes plus tard ; un faux `onResourceStop` envoyé par `TriggerEvent` ne change rien. Une autre ressource ne peut pas utiliser la transaction d'une ressource (`SESSION_FOREIGN`).
- **`COMMIT`, `ROLLBACK`, `SAVEPOINT` et `LOCK TABLES`** sont refusés dans `tx:query` : la fin de la transaction appartient à `OrvexORM.interactive`.
- **Cache** : les tables écrites par `tx:query` et par les modèles liés sont invalidées après le commit, et aussi après un `COMMIT_UNKNOWN`. Une transaction annulée laisse le cache tel quel.

Garde la fonction courte : tant qu'elle tourne, elle occupe une connexion du pool et ses verrous bloquent les autres requêtes sur les mêmes lignes. N'attends pas un joueur (`Wait`, événement réseau) au milieu d'une transaction.

## Exemples concrets

### Transfert d'argent

Le piège classique : un débit conditionnel (`AND money >= ?`) suivi d'un crédit. Si le joueur A n'a pas assez d'argent, le débit touche 0 ligne **sans erreur**, le crédit s'exécute quand même et de l'argent apparaît de nulle part. Une transaction ne peut pas l'empêcher, puisqu'elle ne lit pas le nombre de lignes touchées entre deux requêtes.

La solution sûre : **une seule requête conditionnelle** qui débite et crédite en même temps, dont on vérifie ensuite le résultat. Une requête unique est atomique par nature (InnoDB) : soit les deux lignes changent, soit aucune.

```lua
--- Retourne true si le transfert a eu lieu.
local function transferMoney(fromId, toId, amount)
    if fromId == toId or type(amount) ~= "number" or amount <= 0 then
        return false
    end

    local affected = OrvexORM.rawExec([[
        UPDATE users AS sender
        JOIN users AS receiver ON receiver.identifier = ?
        SET sender.money = sender.money - ?,
            receiver.money = receiver.money + ?
        WHERE sender.identifier = ? AND sender.money >= ?
    ]], { toId, amount, amount, fromId, amount })

    -- 2 lignes modifiées (débiteur + créditeur) : transfert fait.
    -- 0 : solde insuffisant ou joueur introuvable, rien n'a changé.
    return affected == 2
end
```

`OrvexORM.rawExec` retourne pour un `UPDATE` le nombre de lignes trouvées par la condition, sur les trois bases. Il invalide aussi le cache partagé : ici tout le cache, car OrvexORM ne sait pas lire la table d'un `UPDATE ... JOIN` (une requête simple n'invalide que sa table).

`UPDATE ... JOIN` n'existe que sur MySQL et MariaDB. Sur PostgreSQL, ou si tu préfères une version lisible sur les trois bases, fais le transfert dans une [transaction interactive](#transactions-interactives) qui verrouille les deux lignes :

```lua
local function transferMoney(fromId, toId, amount)
    if fromId == toId or type(amount) ~= "number" or amount <= 0 then
        return false
    end
    local ok, done = OrvexORM.interactive(function(tx)
        local Users = tx:model(User)
        local rows = Users.query():whereIn("identifier", { fromId, toId })
            :orderBy("identifier"):lockForUpdate():get()  -- même ordre partout : pas d'interblocage
        local sender, receiver
        for _, row in ipairs(rows) do
            if row.identifier == fromId then sender = row else receiver = row end
        end
        if not sender or not receiver or sender.money < amount then return false end
        Users.update({ money = sender.money - amount }, { identifier = fromId })
        Users.update({ money = receiver.money + amount }, { identifier = toId })
        return true
    end)
    return ok and done
end
```

### Achat d'un véhicule

Cette fois, il faut deux requêtes (un `INSERT` et un `UPDATE`) : impossible de tout faire en une seule. On rend donc **chaque requête conditionnelle à la même vérification**, et on **verrouille** la ligne du joueur avec `FOR UPDATE` pour qu'aucun autre achat ne modifie son solde entre les deux :

```lua
--- Retourne true si le véhicule a été acheté.
local function buyVehicle(playerId, vehicleModel, price)
    local plate = GeneratePlate()  -- ta fonction, plaques uniques

    local committed = OrvexORM.transaction(function(tx)
        -- 1. Crée le véhicule seulement si le joueur peut payer, et verrouille sa ligne
        tx:addRaw([[
            INSERT INTO vehicles (owner, model, plate, fuel)
            SELECT identifier, ?, ?, 100 FROM users
            WHERE identifier = ? AND money >= ?
            FOR UPDATE
        ]], { vehicleModel, plate, playerId, price })

        -- 2. Débite avec la même condition (la ligne est verrouillée depuis l'étape 1)
        tx:addRaw(
            "UPDATE users SET money = money - ? WHERE identifier = ? AND money >= ?",
            { price, playerId, price }
        )
    end)

    -- Solde insuffisant : les deux requêtes ont touché 0 ligne, rien n'a changé.
    -- On vérifie donc que le véhicule existe bien.
    return committed and Vehicle.exists({ plate = plate })
end
```

Si le solde est insuffisant, aucune des deux requêtes ne trouve de ligne : rien n'est créé ni débité, et `Vehicle.exists` retourne `false`. Si deux achats arrivent en même temps, le second attend le verrou du premier puis voit le nouveau solde. Si MySQL détecte un interblocage, la transaction échoue en entier.

:::tip[Alternative sans verrou]
Quand l'ordre le permet, débite d'abord avec une requête conditionnelle **hors transaction**, vérifie le nombre de lignes touchées, puis crée le véhicule ; en cas d'échec de la création, rembourse. C'est plus simple à lire, mais ce n'est pas atomique : préfère la version ci-dessus.
:::

### Suppression d'un joueur et de ses données

Aucune requête n'est conditionnelle ici : la transaction suffit.

```lua
local function deletePlayer(identifier)
    local tx = OrvexORM.transaction()

    tx:delete("vehicles", { owner = identifier })
    tx:delete("inventories", { owner = identifier })
    tx:delete("user_roles", { user_id = identifier })
    tx:delete("users", { identifier = identifier })

    return tx:commit()
end
```

:::tip[Quand utiliser une transaction ?]
Utilise une transaction quand plusieurs écritures doivent réussir ou échouer **ensemble** et qu'aucune ne dépend du résultat d'une autre. Quand une écriture dépend d'une condition (solde suffisant, stock disponible...), mets la condition **dans chaque requête** et vérifie le résultat, comme dans les exemples ci-dessus.
:::

:::info[Async]
`commit()` attend la réponse de la base : appelle-le depuis un thread, un event ou une commande. Voir [Async et threads](/docs/getting-started#async-et-threads).
:::
