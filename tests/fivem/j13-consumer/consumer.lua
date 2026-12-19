-- tests/fivem/j13-consumer/consumer.lua
-- J13 check: `orvexj13` in the server console, with `set orvex_slow_query_ms 200`.
--   orvexj13           raw helpers, orderByRaw, keyBy / pluckKeyed, stats / ping, the
--                      orvexorm:error event, the slow query split, retries after a deadlock
--   orvexj13 debug on|off   Logger.isEnabled() after `orvexorm debug add|remove <resource>`
--   orvexj13 shutdown spoofed   the ORM.onShutdown callback did NOT run after another
--                      resource raised txAdmin:events:serverShuttingDown (only txAdmin's
--                      `monitor` resource is trusted; FXServer keeps that name for txAdmin)
-- luacheck: read globals RemoveEventHandler
-- Printing is the purpose of this test resource.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local TABLE = "orvex_j13_items"
local SENTINEL = "j13-s3ntinel-value"
local ORM = OrvexORM

local results = {}
local shutdown = { ran = false, rows = nil, budgetMs = nil }

local function report(name, passed, detail)
    results[#results + 1] = passed
    print(("[%s] %s %s%s"):format(SELF, passed and "OK   " or "ÉCHEC", name, detail and (" : " .. detail) or ""))
end

local function check(name, fn)
    local ok, passed, detail = pcall(fn)
    if ok then report(name, passed ~= false, detail and tostring(detail) or nil)
    else report(name, false, tostring(passed)) end
end

local function captured(fn)
    local lines = {}
    OrvexLogger.setSink(function(line) lines[#lines + 1] = line end)
    local ok, err = pcall(fn)
    OrvexLogger.setSink(nil)
    if not ok then error(err, 0) end
    return table.concat(lines, "\n")
end

local function isPostgres() return ORM.dialect() == "postgres" end

local function createTable()
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS " .. TABLE, {})
    local id = isPostgres() and "id SERIAL PRIMARY KEY" or "id INT AUTO_INCREMENT PRIMARY KEY"
    ORM.rawExec(("CREATE TABLE %s (%s, code VARCHAR(16) NOT NULL, n INT NOT NULL)"):format(TABLE, id), {})
    for i, code in ipairs({ "a", "b", "c" }) do
        ORM.rawExec(("INSERT INTO %s (code, n) VALUES (?, ?)"):format(TABLE), { code, i * 10 })
    end
end

local function rawChecks()
    check("rawSingle : première ligne", function()
        local row = ORM.rawSingle(("SELECT code, n FROM %s WHERE n > ? ORDER BY n"):format(TABLE), { 15 })
        return row ~= nil and row.code == "b" and row.n == 20, row and (row.code .. "/" .. tostring(row.n))
    end)
    check("rawSingle : nil sans ligne", function()
        return ORM.rawSingle(("SELECT code FROM %s WHERE n > ?"):format(TABLE), { 1000 }) == nil
    end)
    check("rawScalar : première colonne", function()
        local value = ORM.rawScalar(("SELECT COUNT(*) AS total, MAX(n) AS top FROM %s"):format(TABLE), {})
        return value == 3, tostring(value) .. " (" .. math.type(value) .. ")"
    end)
    check("rawScalar : nil sans ligne", function()
        return ORM.rawScalar(("SELECT n FROM %s WHERE code = ?"):format(TABLE), { "zz" }) == nil
    end)
end

local function builderChecks()
    check("orderByRaw avec param lié", function()
        local rows = ORM.fromTable(TABLE).query():orderByRaw("CASE WHEN code = ? THEN 0 ELSE 1 END, n", { "c" }):get()
        local order = {}
        for _, row in ipairs(rows) do order[#order + 1] = row.code end
        return table.concat(order) == "cab", table.concat(order)
    end)
    check("keyBy('code')", function()
        local byCode = ORM.fromTable(TABLE).query():keyBy("code")
        return byCode.a and byCode.a.n == 10 and byCode.c and byCode.c.n == 30
    end)
    check("pluckKeyed('n', 'code')", function()
        local map = ORM.fromTable(TABLE).pluckKeyed("n", "code")
        return map.a == 10 and map.b == 20 and map.c == 30
    end)
end

local function statsChecks()
    check("ping()", function()
        local pong = ORM.ping()
        return type(pong.latencyMs) == "number" and pong.latencyMs >= 0, tostring(pong.latencyMs)
    end)
    check("stats() : temps de cette ressource", function()
        local stats = ORM.stats()
        local mine = stats.resources and stats.resources[SELF]
        local time = stats.resourceLatency and stats.resourceLatency[SELF]
        return mine ~= nil and time ~= nil and (time.count or 0) > 0,
            json.encode({ calls = mine, latency = time })
    end)
end

local function errorEventChecks()
    check("événement orvexorm:error, sans SQL ni param", function()
        local seen
        local handler = AddEventHandler("orvexorm:error", function(event) seen = event end)
        pcall(ORM.raw, "SELECT definitely_not_a_column, ? FROM " .. TABLE, { SENTINEL })
        local deadline = GetGameTimer() + 2000
        while not seen and GetGameTimer() < deadline do Wait(50) end
        RemoveEventHandler(handler)
        if not seen then return false, "aucun événement" end
        local encoded = json.encode(seen)
        local clean = not encoded:find(SENTINEL, 1, true) and not encoded:find("definitely_not", 1, true)
            and seen.sql == nil and seen.params == nil
        return clean and seen.resource == SELF and type(seen.code) == "string" and type(seen.durationMs) == "number",
            encoded
    end)
end

local function slowQueryChecks()
    check("requête lente : ressource et temps découpés", function()
        local sql = isPostgres() and "SELECT pg_sleep(0.4) AS s, ?::text AS v" or "SELECT SLEEP(0.4) AS s, ? AS v"
        local log = captured(function() ORM.raw(sql, { SENTINEL }) end)
        local ok = log:find("slow query", 1, true) and log:find(SELF, 1, true) and log:find('"dbMs"', 1, true)
            and not log:find(SENTINEL, 1, true)
        return ok ~= nil and ok ~= false, log:sub(1, 240)
    end)
end

local function retryChecks()
    check("retries : deadlock rejoué jusqu'au succès", function()
        local attempts, done = { 0, 0 }, { nil, nil }
        local function body(index, first, second)
            return function(tx)
                attempts[index] = attempts[index] + 1
                tx:query(("UPDATE %s SET n = n + 1 WHERE code = ?"):format(TABLE), { first })
                Wait(400)
                tx:query(("UPDATE %s SET n = n + 1 WHERE code = ?"):format(TABLE), { second })
            end
        end
        CreateThread(function()
            done[1] = { ORM.interactive(body(1, "a", "b"), { retries = 3 }) }
        end)
        CreateThread(function()
            done[2] = { ORM.interactive(body(2, "b", "a"), { retries = 3 }) }
        end)
        local deadline = GetGameTimer() + 15000
        while (not done[1] or not done[2]) and GetGameTimer() < deadline do Wait(100) end
        local detail = ("tentatives %d+%d, ok %s/%s"):format(attempts[1], attempts[2],
            tostring(done[1] and done[1][1]), tostring(done[2] and done[2][1]))
        -- SUM() is a DECIMAL on MySQL / MariaDB: compare its numeric value.
        local total = ORM.rawScalar(("SELECT SUM(n) AS total FROM %s"):format(TABLE), {})
        return done[1] and done[1][1] == true and done[2] and done[2][1] == true
            and attempts[1] + attempts[2] >= 3 and tonumber(total) == 60 + 4,
            ("%s, somme %s (%s)"):format(detail, tostring(total), type(total))
    end)
end

ORM.onShutdown(function(info)
    shutdown.rows = ORM.rawScalar("SELECT 1 AS one", {})
    shutdown.budgetMs = info.budgetMs
    shutdown.ran = true
end)

local function run(args)
    results = {}
    if args[1] == "debug" then
        local expected = args[2] == "on"
        check("orvex_debug (" .. GetConvar("orvex_debug", "") .. ")", function()
            return OrvexLogger.isEnabled() == expected, tostring(OrvexLogger.isEnabled())
        end)
    elseif args[1] == "shutdown" then
        Wait(1000)
        if args[2] == "spoofed" then
            check("ORM.onShutdown ignore un arrêt annoncé par une autre ressource", function()
                return not shutdown.ran, json.encode(shutdown)
            end)
        else
            check("ORM.onShutdown appelé, requête faite", function()
                return shutdown.ran and shutdown.rows == 1, json.encode(shutdown)
            end)
        end
    else
        local ok, err = pcall(createTable)
        if not ok then report("création de la table", false, tostring(err)) return end
        rawChecks()
        builderChecks()
        statsChecks()
        errorEventChecks()
        slowQueryChecks()
        retryChecks()
        pcall(ORM.rawExec, "DROP TABLE IF EXISTS " .. TABLE, {})
    end
    local passed = 0
    for _, ok in ipairs(results) do if ok then passed = passed + 1 end end
    print(("[%s] critère J13 : %d/%d"):format(SELF, passed, #results))
end

RegisterCommand("orvexj13", function(source, args)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(function() run(args) end)
end, true)
