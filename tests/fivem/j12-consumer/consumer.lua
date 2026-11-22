-- tests/fivem/j12-consumer/consumer.lua
-- J12 check: `orvexj12` in the server console, with `set orvex_slow_query_ms 200` in
-- server.cfg. Captures the ORM log lines of this resource (OrvexLogger sink) and checks:
-- a 0.5 s statement is logged as slow with an excerpt and no param, a fast one is not;
-- a failed transaction logs its error code but neither the server text (dbMessage) nor the
-- duplicated value; stats() reports the latency of the queries, and on MySQL / MariaDB the hit
-- rate of the prepared statement cache. Printing is the purpose of this test resource.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local TABLE = "orvex_j12_items"
local SENTINEL = "j12-s3ntinel-value"
local SLOW_MS = 200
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

--- Runs fn with the ORM log lines captured; returns them joined.
local function captured(fn)
    local lines = {}
    OrvexLogger.setSink(function(line) lines[#lines + 1] = line end)
    local ok, err = pcall(fn)
    OrvexLogger.setSink(nil)
    if not ok then error(err, 0) end
    return table.concat(lines, "\n")
end

local function sleepSql(seconds)
    if ORM.dialect() == "postgres" then return ("SELECT pg_sleep(%s) AS s, ?::text AS v"):format(seconds) end
    return ("SELECT SLEEP(%s) AS s, ? AS v"):format(seconds)
end

local function slowQueryChecks()
    check("orvex_slow_query_ms lu", function()
        local value = GetConvarInt("orvex_slow_query_ms", 0)
        return value == SLOW_MS, tostring(value)
    end)
    check("requête lente journalisée, sans param", function()
        local log = captured(function() ORM.raw(sleepSql("0.5"), { SENTINEL }) end)
        local slow = log:find("slow query", 1, true) ~= nil and log:find('"durationMs"', 1, true) ~= nil
        return slow and not log:find(SENTINEL, 1, true), log:sub(1, 160)
    end)
    check("requête rapide non journalisée", function()
        local log = captured(function() ORM.raw("SELECT 1 AS one", {}) end)
        return log == "", log
    end)
end

local function logHygieneChecks()
    check("transaction en échec : code journalisé, ni dbMessage ni valeur", function()
        pcall(ORM.rawExec, "DROP TABLE IF EXISTS " .. TABLE, {})
        ORM.rawExec(("CREATE TABLE %s (v VARCHAR(64) PRIMARY KEY)"):format(TABLE), {})
        local insert = ("INSERT INTO %s (v) VALUES (?)"):format(TABLE)
        local success
        local log = captured(function()
            success = ORM.transaction(function(tx)
                tx:addRaw(insert, { SENTINEL })
                tx:addRaw(insert, { SENTINEL })
            end)
        end)
        ORM.rawExec("DROP TABLE " .. TABLE, {})
        local clean = not log:find(SENTINEL, 1, true) and not log:find("dbMessage", 1, true)
        return success == false and clean and log:find("UNIQUE_VIOLATION", 1, true) ~= nil, log:sub(1, 200)
    end)
end

local function statsChecks()
    check("stats() : latence et cache des requêtes préparées", function()
        for i = 1, 5 do ORM.raw("SELECT ? AS n", { i }) end
        local stats = OrvexDriver.new():stats()
        local latency = type(stats.latency) == "table" and stats.latency.queries or nil
        local statements = stats.statements
        local timed = type(latency) == "table" and latency.count >= 5 and latency.maxMs <= latency.totalMs
        local cache
        if ORM.dialect() == "postgres" then cache = statements == nil
        else cache = type(statements) == "table" and statements.hits >= 4 end
        return timed and cache, ("latency.queries count=%s total=%s max=%s, statements %s"):format(
            latency and latency.count, latency and latency.totalMs, latency and latency.maxMs,
            statements and ("hits=%d misses=%d"):format(statements.hits, statements.misses) or "nil")
    end)
end

local function runAll()
    results = {}
    check("ORM.ready", function()
        local info = ORM.ready(30000)
        return info.dialect == ORM.dialect(), ("%s %s %s"):format(info.dialect, info.flavor, info.serverVersion)
    end)
    slowQueryChecks()
    logHygieneChecks()
    statsChecks()
    local passed = 0
    for _, value in ipairs(results) do if value then passed = passed + 1 end end
    print(("[%s] critère J12 : %s (%d/%d)"):format(SELF, passed == #results and "OK" or "ÉCHEC", passed, #results))
end

RegisterCommand("orvexj12", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(runAll)
end, true)

print(("[%s] prêt : tapez `orvexj12` dans la console"):format(SELF))
