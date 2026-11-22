-- tests/fivem/j9-consumer/consumer.lua
-- J9 check: `orvexj9` in the server console runs the ORM through import.lua and its default
-- adapter (no ORM.setAdapter): the bundled driver is the only one, oxmysql is not running
-- and no MySQL global exists. Migration, CRUD with the 2.0 counts (rows found), typed
-- errors, ORM.transaction and its 1.x return values, raw SQL (the id of an INSERT, RETURNING
-- on PostgreSQL), a binary round trip, 10 threads with the pool back at rest, then the
-- rollback. `orvexj9 load|hang|conns` are the J4 runtime criteria (runtime.lua).
-- Printing is the purpose.

-- luacheck: read globals OrvexJ9Runtime

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local PLAYERS = "orvex_j9_players"
local THREADS, OPS_PER_THREAD = 10, 100
local BYTES = "\0\255\128\1orvex"
local ORM = OrvexORM

local results = {}

local function report(name, passed, detail)
    results[#results + 1] = passed
    print(("[%s] %s %s%s"):format(SELF, passed and "OK   " or "ÉCHEC", name, detail and (" : " .. detail) or ""))
end

local function check(name, fn)
    local ok, passed, detail = pcall(fn)
    if ok then report(name, passed ~= false, detail and tostring(detail) or nil)
    else report(name, false, tostring(passed)) end
end

ORM.migrations({
    {
        name = "j9_001_players",
        up = function(schema)
            schema:create(PLAYERS, function(t)
                t:id()
                t:string("identifier", 60)
                t:string("name", 60)
                t:integer("money")
                t:boolean("vip")
                t:binary("avatar")
                t:unique("identifier")
            end)
        end,
        down = function(schema) schema:dropIfExists(PLAYERS) end,
    },
})

local Players = ORM.model(PLAYERS, {
    id = "number", identifier = "string", name = "string", money = "number", vip = "boolean", avatar = "string",
})

local function cleanup()
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS " .. PLAYERS, {})
    pcall(ORM.rawExec, "DELETE FROM orvex_migrations WHERE resource = ?", { SELF })
end

local function environmentChecks()
    check("aucun autre pilote", function()
        local state = GetResourceState("oxmysql")
        local clean = state ~= "started" and rawget(_G, "MySQL") == nil and rawget(_G, "OrvexMySQLDriver") == nil
        return clean, ("oxmysql %s, MySQL %s"):format(state, type(rawget(_G, "MySQL")))
    end)
    check("ORM.ready sur l'adapter par défaut", function()
        local info = ORM.ready(30000)
        return info.dialect == ORM.dialect(), ("%s %s %s"):format(info.dialect, info.flavor, info.serverVersion)
    end)
    check("migration", function()
        cleanup()
        local count = ORM.migrate()
        return count == 1, count .. " migration(s)"
    end)
end

local function crudChecks()
    local ana
    check("create lit l'id généré", function()
        ana = Players.create({ identifier = "license:ana", name = "Ana", money = 5, vip = true })
        Players.create({ identifier = "license:bob", name = "Bob", money = 7, vip = false })
        return type(ana.id) == "number" and ana.id > 0, "id " .. tostring(ana.id)
    end)
    check("find et findAll", function()
        local found = Players.find({ id = ana.id })
        local all = Players.query():orderBy("id"):get()
        return found.name == "Ana" and found.vip == true and #all == 2 and all[2].vip == false
    end)
    check("update compte les lignes trouvées", function()
        local changed = Players.update({ money = 6 }, { id = ana.id })
        local same = Players.update({ money = 6 }, { id = ana.id })
        return changed == 1 and same == 1, ("%s puis %s (même valeur)"):format(changed, same)
    end)
    check("instance:update et count", function()
        local found = Players.find({ id = ana.id })
        found:update({ name = "Ana B" })
        return Players.find({ id = ana.id }).name == "Ana B" and Players.count() == 2
    end)
    check("erreur typée sur doublon", function()
        local ok, err = pcall(Players.create, { identifier = "license:ana", name = "Copy", money = 1 })
        return not ok and tostring(err):find("UNIQUE_VIOLATION", 1, true) ~= nil, tostring(err)
    end)
    check("ORM.binary aller-retour", function()
        Players.update({ avatar = ORM.binary(BYTES) }, { id = ana.id })
        return Players.find({ id = ana.id }).avatar == BYTES
    end)
    check("SQL brut", function()
        local rows = ORM.raw("SELECT name FROM " .. PLAYERS .. " WHERE money > ? ORDER BY id", { 6 })
        local found = ORM.rawExec("UPDATE " .. PLAYERS .. " SET money = money + 1 WHERE money >= ?", { 6 })
        return #rows == 1 and rows[1].name == "Bob" and found == 2
    end)
    check("SQL brut : id d'un INSERT", function()
        local insert = "INSERT INTO " .. PLAYERS .. " (identifier, name, money) VALUES (?, ?, ?)"
        local postgres = ORM.dialect() == "postgres"
        local id = ORM.rawExec(insert .. (postgres and " RETURNING id" or ""), { "license:raw", "Raw", 1 })
        local rows = postgres and ORM.raw(insert .. " RETURNING id, name", { "license:raw2", "Raw2", 1 }) or { { id = 0 } }
        ORM.rawExec("DELETE FROM " .. PLAYERS .. " WHERE identifier LIKE ?", { "license:raw%" })
        return type(id) == "number" and id > 0 and type(rows[1]) == "table" and rows[1].id ~= nil,
            ("rawExec -> %s, raw RETURNING -> %s"):format(tostring(id), tostring(rows[1] and rows[1].id))
    end)
    return ana
end

local function transactionChecks(ana)
    check("ORM.transaction réussie", function()
        local ok, partially, cause = ORM.transaction(function(tx)
            tx:insert(PLAYERS, { identifier = "license:cid", name = "Cid", money = 1 })
            tx:update(PLAYERS, { money = 100 }, { id = ana.id })
        end)
        return ok == true and partially == false and cause == nil and Players.count() == 3
    end)
    check("ORM.transaction en échec : rien n'est écrit", function()
        local ok, partially, cause = ORM.transaction(function(tx)
            tx:update(PLAYERS, { money = 1 }, { id = ana.id })
            tx:insert(PLAYERS, { identifier = "license:bob", name = "Twin", money = 1 })
        end)
        local kept = Players.find({ id = ana.id }).money == 100
        return ok == false and partially == false and kept and tostring(cause):find("query 2 failed", 1, true) ~= nil,
            tostring(cause)
    end)
end

local function loadCheck()
    check(("%d threads x %d opérations, pool au repos"):format(THREADS, OPS_PER_THREAD), function()
        local finished, failures = 0, 0
        local startedAt = GetGameTimer()
        for thread = 1, THREADS do
            CreateThread(function()
                for i = 1, OPS_PER_THREAD do
                    local ok = pcall(function()
                        local row = Players.create({ identifier = ("load:%d:%d"):format(thread, i), name = "L", money = i })
                        if Players.find({ id = row.id }).money ~= i then error("wrong value") end
                    end)
                    if not ok then failures = failures + 1 end
                end
                finished = finished + 1
            end)
        end
        while finished < THREADS do Wait(0) end
        local pool = OrvexDriver.new():stats().pool
        local atRest = pool.busy == 0 and pool.waiting == 0
        return failures == 0 and atRest, ("%d ms, %d échecs, pool open=%d busy=%d waiting=%d")
            :format(GetGameTimer() - startedAt, failures, pool.open, pool.busy, pool.waiting)
    end)
end

local function runAll()
    results = {}
    environmentChecks()
    local ana = crudChecks()
    transactionChecks(ana)
    loadCheck()
    check("rollback de la migration", function()
        local count = ORM.rollback()
        local gone = not pcall(ORM.raw, "SELECT 1 FROM " .. PLAYERS, {})
        return count == 1 and gone, count .. " migration(s) annulée(s)"
    end)
    local passed = 0
    for _, value in ipairs(results) do if value then passed = passed + 1 end end
    print(("[%s] critère J9 : %s (%d/%d)"):format(SELF, passed == #results and "OK" or "ÉCHEC", passed, #results))
end

RegisterCommand("orvexj9", function(source, args)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(OrvexJ9Runtime[args[1] or ""] or runAll)
end, true)

print(("[%s] prêt : tapez `orvexj9` (ou `orvexj9 load|hang|conns`) dans la console"):format(SELF))
