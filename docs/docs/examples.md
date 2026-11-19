---
title: "Exemples concrets — ORM Lua pour FiveM"
sidebar_label: "Exemples concrets"
description: "Exemples OrvexORM prêts à l'emploi pour un serveur FiveM : joueurs, véhicules, rôles, classement, pagination, transfert d'argent et transactions en Lua."
sidebar_position: 10
slug: /examples
---

# Exemples concrets

Des exemples prêts à l'emploi pour les besoins les plus courants d'un serveur FiveM. Les modèles se déclarent au niveau supérieur du script, ce qui ne lance aucune requête. Les appels à la base, eux, se font dans des handlers d'event, des commandes ou des threads, là où l'on peut attendre MySQL ([Async et threads](/docs/getting-started#async-et-threads)).

---

## Système de joueurs

### Tables SQL

```sql
CREATE TABLE `users` (
    `identifier` VARCHAR(60) NOT NULL,
    `money` INT NOT NULL DEFAULT 0,
    `bank` INT NOT NULL DEFAULT 0,
    `job` VARCHAR(50) NOT NULL DEFAULT 'unemployed',
    `group` VARCHAR(50) NOT NULL DEFAULT 'user',
    PRIMARY KEY (`identifier`)
);
```

### Code Lua

```lua
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    bank       = "number",
    job        = "string",
    group      = "string",
}, { primaryKey = "identifier" })

-- Connexion d'un joueur (deferrals : la connexion attend la base)
AddEventHandler("playerConnecting", function(name, setKickReason, deferrals)
    local src = source
    deferrals.defer()
    Wait(0)

    local license = GetPlayerIdentifierByType(src, "license")
    User.findOrCreate({ identifier = license }, {
        money = 500,
        bank  = 5000,
        job   = "unemployed",
        group = "user",   -- `group` est un mot réservé MySQL : l'ORM l'échappe
    })

    deferrals.done()
end)

-- Sauvegarder à la déconnexion
AddEventHandler("playerDropped", function()
    local src = source
    local license = GetPlayerIdentifierByType(src, "license")

    User.upsert({
        identifier = license,
        money      = GetPlayerMoney(src),
        bank       = GetPlayerBank(src),
    })
end)

-- Donner de l'argent
RegisterCommand("givemoney", function(src, args)
    local targetId = tonumber(args[1])
    local amount = tonumber(args[2])
    local license = GetPlayerIdentifierByType(targetId, "license")

    -- increment calculé dans MySQL (money = money + ?) : aucune écriture concurrente n'est perdue
    if amount and User.increment("money", amount, { identifier = license }) > 0 then
        print("Donné " .. amount .. "$ à " .. license)
    end
end, true)
```

---

## Système de véhicules

### Tables SQL

```sql
CREATE TABLE `vehicles` (
    `id` INT AUTO_INCREMENT,
    `owner` VARCHAR(60) NOT NULL,
    `plate` VARCHAR(10) NOT NULL,
    `model` VARCHAR(50) NOT NULL,
    `garage` VARCHAR(50) DEFAULT 'main',
    `fuel` INT DEFAULT 100,
    PRIMARY KEY (`id`)
);
```

### Code Lua

```lua
local Vehicle = OrvexORM.model("vehicles", {
    id     = "number",
    owner  = "string",
    plate  = "string",
    model  = "string",
    garage = "string",
    fuel   = "number",
})

-- Relation : un joueur a plusieurs véhicules
User.hasMany("vehicles", Vehicle, { foreignKey = "owner" })
Vehicle.belongsTo("owner_player", User, { foreignKey = "owner" })

-- Acheter un véhicule
RegisterCommand("buycar", function(src, args)
    local license = GetPlayerIdentifierByType(src, "license")
    local modelName = args[1]
    local plate = GeneratePlate()

    Vehicle.create({
        owner  = license,
        plate  = plate,
        model  = modelName,
        garage = "main",
        fuel   = 100,
    })

    print(license .. " a acheté un " .. modelName .. " (" .. plate .. ")")
end, false)

-- Voir mes véhicules
RegisterCommand("mygarage", function(src)
    local license = GetPlayerIdentifierByType(src, "license")

    local vehicles = Vehicle.findAll({ owner = license, garage = "main" })

    for _, v in ipairs(vehicles) do
        print(v.plate .. " — " .. v.model .. " (" .. v.fuel .. "% d'essence)")
    end
end, false)

-- Chercher les véhicules d'un joueur avec la relation
RegisterCommand("checkvehicles", function(src)
    local license = GetPlayerIdentifierByType(src, "license")
    local player = User.find({ identifier = license })

    if player then
        local vehicles = player:get("vehicles")
        print(player.identifier .. " a " .. #vehicles .. " véhicule(s)")
    end
end, false)
```

---

## Système de rôles (permissions)

### Tables SQL

```sql
CREATE TABLE `roles` (
    `id` INT AUTO_INCREMENT,
    `name` VARCHAR(50) NOT NULL UNIQUE,
    PRIMARY KEY (`id`)
);

CREATE TABLE `user_roles` (
    `user_id` VARCHAR(60) NOT NULL,
    `role_id` INT NOT NULL,
    PRIMARY KEY (`user_id`, `role_id`)
);
```

### Code Lua

```lua
local Role = OrvexORM.model("roles", {
    id   = "number",
    name = "string",
})

-- Relation many-to-many
User.belongsToMany("roles", Role, {
    pivot      = "user_roles",
    foreignKey = "user_id",
    otherKey   = "role_id",
})

-- Donner un rôle
RegisterCommand("giverole", function(src, args)
    local targetLicense = args[1]
    local roleName = args[2]

    local player = User.find({ identifier = targetLicense })
    local role = Role.find({ name = roleName })

    if player and role then
        player:attach("roles", role)
        print("Rôle " .. roleName .. " attribué à " .. targetLicense)
    end
end, true)

-- Retirer un rôle
RegisterCommand("removerole", function(src, args)
    local targetLicense = args[1]
    local roleName = args[2]

    local player = User.find({ identifier = targetLicense })
    local role = Role.find({ name = roleName })

    if player and role then
        player:detach("roles", role)
        print("Rôle " .. roleName .. " retiré à " .. targetLicense)
    end
end, true)

-- Vérifier si un joueur a un rôle
RegisterCommand("checkadmin", function(src)
    local license = GetPlayerIdentifierByType(src, "license")
    local player = User.find({ identifier = license })

    if player then
        local roles = player:get("roles")
        for _, role in ipairs(roles) do
            if role.name == "admin" then
                print(license .. " est admin !")
                return
            end
        end
        print(license .. " n'est pas admin")
    end
end, false)
```

---

## Classement (Leaderboard)

```lua
-- Top 10 des joueurs les plus riches
RegisterCommand("top10", function()
    local top = User.query()
        :where("money", ">", 0)
        :orderBy("money", "DESC")
        :limit(10)
        :get()

    for i, player in ipairs(top) do
        print(("#%d — %s : %d$"):format(i, player.identifier, player.money))
    end
end, false)

-- Statistiques du serveur
RegisterCommand("stats", function()
    local totalPlayers = User.count()
    local totalMoney   = User.sum("money")
    local avgMoney     = User.avg("money")
    local richest      = User.max("money")

    print(("Joueurs : %d | Argent total : %d$ | Moyenne : %d$ | Max : %d$"):format(
        totalPlayers, totalMoney, avgMoney, richest
    ))
end, false)

-- Joueurs par job
RegisterCommand("jobstats", function()
    local stats = User.query()
        :select("job, COUNT(*) as nb, SUM(money) as total")
        :groupBy("job")
        :orderBy("nb", "DESC")
        :get()

    for _, s in ipairs(stats) do
        print(("%s : %d joueurs, %d$ au total"):format(s.job, s.nb, s.total))
    end
end, false)
```

---

## Recherche avancée

```lua
-- Chercher des joueurs avec des filtres combinés
RegisterCommand("search", function(src, args)
    local results = User.query()
        :where({ job = OrvexORM.op("IN", { "police", "medic" }) })
        :where({ money = OrvexORM.op("BETWEEN", { 1000, 50000 }) })
        :where({ group = OrvexORM.op("!=", "banned") })
        :orderBy("money", "DESC")
        :limit(20)
        :get()

    print(#results .. " résultat(s) trouvé(s)")
    for _, p in ipairs(results) do
        print(p.identifier .. " | " .. p.job .. " | " .. p.money .. "$")
    end
end, true)
```

---

## Pagination

```lua
-- Afficher les joueurs page par page
RegisterCommand("players", function(src, args)
    local pageNum = tonumber(args[1]) or 1

    local page = User.query()
        :orderBy("money", "DESC")
        :paginate(pageNum, 10)

    print(("Page %d/%d (%d joueurs au total)"):format(
        page.page, page.lastPage, page.total
    ))

    for i, player in ipairs(page.data) do
        print(("  %s — %d$"):format(player.identifier, player.money))
    end
end, false)
```

---

## Transfert d'argent

Une transaction ne vérifie pas le nombre de lignes touchées entre deux requêtes : un débit conditionnel qui ne trouve pas assez d'argent n'empêche pas le crédit qui suit. Le transfert passe donc par **une seule requête conditionnelle**, dont on vérifie ensuite le résultat (détails dans le [guide Transactions](/docs/guides/transactions#transfert-dargent)).

```lua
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

    return affected == 2  -- débiteur + créditeur modifiés
end

RegisterCommand("pay", function(src, args)
    local from = GetPlayerIdentifierByType(src, "license")
    local to = GetPlayerIdentifierByType(tonumber(args[1]), "license")
    local amount = math.floor(tonumber(args[2]) or 0)

    if transferMoney(from, to, amount) then
        print(("Transfert de %d$ réussi"):format(amount))
    else
        print("Transfert refusé : solde insuffisant ou joueur introuvable")
    end
end, false)
```

## Transaction callback

Pour plusieurs écritures **inconditionnelles** qui doivent réussir ensemble :

```lua
local function resetPlayer(identifier)
    return OrvexORM.transaction(function(tx)
        tx:delete("vehicles", { owner = identifier })
        tx:delete("inventories", { owner = identifier })
        tx:update("users", { money = 500, bank = 0 }, { identifier = identifier })
    end)
end
```

---

## findOrFail, exists, pluck

```lua
-- findOrFail : pas besoin de vérifier nil
RegisterCommand("getplayer", function(src, args)
    local ok, err = pcall(function()
        local player = User.findOrFail({ identifier = args[1] })
        print(player.identifier .. " a " .. player.money .. "$")
    end)
    if not ok then
        print("Joueur introuvable : " .. args[1])
    end
end, true)

-- exists : vérifier rapidement sans charger les données
RegisterCommand("checkplayer", function(src, args)
    if User.exists({ identifier = args[1] }) then
        print("Le joueur existe")
    else
        print("Joueur introuvable")
    end
end, true)

-- pluck : juste les valeurs d'une colonne
RegisterCommand("alljobs", function()
    local jobs = User.pluck("job")
    print("Jobs : " .. table.concat(jobs, ", "))
end, false)

-- chunkById : traiter par lots (coût constant, même sur une grosse table)
RegisterCommand("resetall", function()
    User.query():chunkById(50, function(players, idx)
        print("Traitement du lot " .. idx .. " (" .. #players .. " joueurs)")
        for _, p in ipairs(players) do
            p:update({ money = 0 })
        end
    end, "identifier")
    print("Tous les joueurs ont été réinitialisés")
end, true)
```

---

## Scopes réutilisables

```lua
-- Définir des scopes pour filtrer facilement
local User = OrvexORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
    group      = "string",
}, {
    primaryKey = "identifier",
    scopes = {
        rich = function(b) b:where("money", ">", 10000) end,
        vip  = function(b) b:where("group", "vip") end,
        cops = function(b) b:where("job", "police") end,
    },
})

RegisterCommand("vipcops", function()
    -- Utiliser les scopes comme méthodes
    local richPlayers = User.rich():orderBy("money", "DESC"):get()
    local vipCops     = User.vip():where("job", "police"):get()

    -- Combiner avec findAll et opérateurs
    local richCops = User.findAll({
        job   = "police",
        money = OrvexORM.op(">", 10000),
    })
    print(#richPlayers, #vipCops, #richCops)
end, true)
```

---

## OrvexORM Studio

Pour visualiser et gérer ta base de données sans écrire de code, tape dans la console txAdmin :

```
orvexstudio
```

Le studio s'ouvre dans ton navigateur avec un lien sécurisé. Rien à installer : il fait partie de la ressource. Tout le détail est dans le guide [Studio](/docs/guides/studio).
