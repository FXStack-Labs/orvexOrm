-- tests/fivem/j10-consumer/consumer.lua
-- J10 check (spike S5): `orvexj10` in the server console runs ORM.interactive through
-- import.lua: read-decide-write then commit, rollback on a Lua error, a failing query
-- (TX_ABORTED afterwards), tx:model with lockForUpdate, lockForUpdate refused outside,
-- isolation, time limit (SESSION_EXPIRED), quota (POOL_TIMEOUT), cache invalidated after the
-- commit, nothing pinned at the end. `orvexj10 hold` and `orvexj10 holdsleep` lock the row
-- id 1 and keep it (idle, or running a 30 s sleep) until `stop orvex-j10-consumer`; the
-- resource orvex-j10-observer measures when the lock is free.
-- Printing is the purpose.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local ACCOUNTS = "orvex_j10_accounts"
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

local function codeOf(err) return OrvexDriver.errorCode(err) or tostring(err) end

ORM.migrations({
    {
        name = "j10_001_accounts",
        up = function(schema)
            schema:create(ACCOUNTS, function(t)
                t:id()
                t:string("owner", 60)
                t:integer("balance")
                t:unique("owner")
            end)
        end,
        down = function(schema) schema:dropIfExists(ACCOUNTS) end,
    },
})

local Accounts = ORM.model(ACCOUNTS, { id = "number", owner = "string", balance = "number" })

local function sleepSql(seconds)
    if ORM.dialect() == "postgres" then return ("SELECT pg_sleep(%d)"):format(seconds) end
    return ("SELECT SLEEP(%d)"):format(seconds)
end

local function setup()
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS " .. ACCOUNTS, {})
    pcall(ORM.rawExec, "DELETE FROM orvex_migrations WHERE resource = ?", { SELF })
    ORM.ready(30000)
    ORM.migrate()
    Accounts.create({ owner = "ana", balance = 100 })
    Accounts.create({ owner = "bob", balance = 0 })
end

local function sessions()
    return exports.orvexorm:stats().value.sessions
end

local function commitChecks()
    check("lire, décider, écrire puis commit", function()
        local ok, paid = ORM.interactive(function(tx)
            local A = tx:model(Accounts)
            local ana = A.query():where("owner", "ana"):lockForUpdate():first()
            if ana.balance < 30 then error("solde insuffisant", 0) end
            A.update({ balance = ana.balance - 30 }, { owner = "ana" })
            tx:query("UPDATE " .. ACCOUNTS .. " SET balance = balance + ? WHERE owner = ?", { 30, "bob" })
            return 30
        end)
        local ana, bob = Accounts.find({ owner = "ana" }), Accounts.find({ owner = "bob" })
        return ok and paid == 30 and ana.balance == 70 and bob.balance == 30,
            ("ok=%s ana=%d bob=%d"):format(tostring(ok), ana.balance, bob.balance)
    end)
    check("erreur Lua : rollback, rien d'écrit", function()
        local ok, cause = ORM.interactive(function(tx)
            tx:model(Accounts).update({ balance = 0 }, { owner = "ana" })
            error("abandon", 0)
        end)
        return not ok and cause == "abandon" and Accounts.find({ owner = "ana" }).balance == 70
    end)
    check("requête en échec : (false, UNIQUE_VIOLATION), puis TX_ABORTED", function()
        local after
        local ok, cause = ORM.interactive(function(tx)
            local A = tx:model(Accounts)
            pcall(A.create, { owner = "ana", balance = 1 })
            after = codeOf(select(2, pcall(A.find, { owner = "bob" })))
        end)
        return not ok and codeOf(cause) == "TX_ABORTED" and after == "TX_ABORTED", codeOf(cause) .. ", puis " .. after
    end)
    check("lockForUpdate refusé hors transaction", function()
        local ok, err = pcall(function() return Accounts.query():lockForUpdate() end)
        return not ok and tostring(err):find("only inside ORM.interactive", 1, true) ~= nil
    end)
    check("cache invalidé après le commit", function()
        ORM.enableCache({ ttl = 60 })
        local before = Accounts.find({ owner = "bob" }).balance
        ORM.interactive(function(tx) tx:model(Accounts).update({ balance = before + 1 }, { owner = "bob" }) end)
        local after = Accounts.find({ owner = "bob" }).balance
        ORM.disableCache()
        return after == before + 1, ("%d -> %d"):format(before, after)
    end)
end

local function limitChecks()
    check("isolation SERIALIZABLE et readOnly", function()
        local ok, cause = ORM.interactive(function(tx)
            tx:query("UPDATE " .. ACCOUNTS .. " SET balance = 0", {})
        end, { isolation = "SERIALIZABLE", readOnly = true })
        return not ok, codeOf(cause)
    end)
    check("délai dépassé : SESSION_EXPIRED, rollback serveur", function()
        local ok, cause = ORM.interactive(function(tx)
            tx:model(Accounts).update({ balance = 0 }, { owner = "ana" })
            Wait(1500)
        end, { timeoutMs = 1000 })
        return not ok and codeOf(cause) == "SESSION_EXPIRED" and Accounts.find({ owner = "ana" }).balance == 70,
            codeOf(cause)
    end)
    check("quota de 2 sessions par ressource : POOL_TIMEOUT", function()
        local holding = 0
        for _ = 1, 2 do
            CreateThread(function()
                ORM.interactive(function()
                    holding = holding + 1
                    Wait(12000)
                end)
            end)
        end
        while holding < 2 do Wait(10) end
        local ok, cause = ORM.interactive(function() end)
        while sessions().open > 0 do Wait(100) end
        return not ok and codeOf(cause) == "POOL_TIMEOUT", cause and cause.message
    end)
    check("plus rien d'épinglé", function()
        local stats = exports.orvexorm:stats().value
        return stats.sessions.open == 0 and stats.pool.busy == 0, ("sessions=%d busy=%d")
            :format(stats.sessions.open, stats.pool.busy)
    end)
end

local function runAll()
    results = {}
    check("préparation", function() setup() end)
    commitChecks()
    limitChecks()
    local passed = 0
    for _, value in ipairs(results) do if value then passed = passed + 1 end end
    print(("[%s] critère J10 : %s (%d/%d)"):format(SELF, passed == #results and "OK" or "ÉCHEC", passed, #results))
end

--- Locks the account id 1 and keeps the transaction open (idle, or running a long sleep).
local function hold(withSleep)
    return function()
        local ok, cause = ORM.interactive(function(tx)
            tx:model(Accounts).query():where("id", 1):lockForUpdate():first()
            print(("[%s] verrou pris sur la ligne 1%s"):format(SELF, withSleep and ", requête longue en cours" or ""))
            if withSleep then tx:query(sleepSql(30), {}) else Wait(60000) end
        end, { timeoutMs = 120000 })
        print(("[%s] hold terminé : %s %s"):format(SELF, tostring(ok), codeOf(cause)))
    end
end

local COMMANDS = { hold = hold(false), holdsleep = hold(true) }

RegisterCommand("orvexj10", function(source, args)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(COMMANDS[args[1] or ""] or runAll)
end, true)

print(("[%s] prêt : tapez `orvexj10` (ou `orvexj10 hold|holdsleep`) dans la console"):format(SELF))
