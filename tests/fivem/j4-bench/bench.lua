-- tests/fivem/j4-bench/bench.lua
-- J4 criterion: the ORM workload through the bundled driver at most 10 % slower than through
-- oxmysql. `orvexbench [rounds]` runs the same mix (create, find, update, raw select) from
-- 10 threads through OrvexAdapter.new(OrvexDriver.new()) and through the AutoDriver
-- (oxmysql through @oxmysql/lib/MySQL.lua, as ESX and QBCore use it), alternating the order
-- each round, and prints the times and the ratio. Needs oxmysql and orvexorm started first.
-- Printing is the purpose of this test resource.

local SELF = GetCurrentResourceName()
local THREADS = 10
local OPS_PER_THREAD = 200
local DEFAULT_ROUNDS = 3

local ORM = OrvexORM

local function nowMs() return GetGameTimer() end

local function say(text) print(("[%s] %s"):format(SELF, text)) end

local function prepareTable(adapter)
    adapter:execute("DROP TABLE IF EXISTS j4_bench", {})
    adapter:execute("CREATE TABLE j4_bench (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50), "
        .. "money INT, created_at BIGINT NULL, updated_at BIGINT NULL)", {})
end

--- One thread's share of the workload; returns the number of failed operations.
local function workload(Bench, adapter, thread)
    local failures = 0
    for i = 1, OPS_PER_THREAD do
        local ok = pcall(function()
            local row = Bench.create({ name = ("p%d_%d"):format(thread, i), money = i })
            Bench.update({ money = i + 1 }, { id = row.id })
            local found = Bench.find({ id = row.id })
            if found.money ~= i + 1 then error("wrong value") end
            adapter:execute("SELECT id, name FROM j4_bench WHERE id = ?", { row.id })
        end)
        if not ok then failures = failures + 1 end
    end
    return failures
end

--- Runs the workload through one adapter; returns elapsed ms and failures.
local function timed(adapter)
    ORM.setAdapter(adapter)
    prepareTable(adapter)
    local Bench = ORM.model("j4_bench", { name = "string", money = "number" })
    local finished, failures = 0, 0
    local startedAt = nowMs()
    for thread = 1, THREADS do
        CreateThread(function()
            failures = failures + workload(Bench, adapter, thread)
            finished = finished + 1
        end)
    end
    while finished < THREADS do Wait(0) end
    return nowMs() - startedAt, failures
end

local function runBench(rounds)
    local orvex = OrvexAdapter.new(OrvexDriver.new())
    local ox = OrvexAdapter.new(OrvexMySQLDriver.new())
    ORM.setAdapter(orvex)
    ORM.ready(30000)
    timed(orvex)
    timed(ox)
    local totals = { orvex = 0, ox = 0 }
    for round = 1, rounds do
        local order = round % 2 == 1 and { "orvex", "ox" } or { "ox", "orvex" }
        for _, name in ipairs(order) do
            local elapsed, failures = timed(name == "orvex" and orvex or ox)
            totals[name] = totals[name] + elapsed
            say(("bench tour %d %-6s %d ms, %d échecs"):format(round, name, elapsed, failures))
        end
    end
    orvex:execute("DROP TABLE IF EXISTS j4_bench", {})
    local ratio = totals.orvex / totals.ox
    say(("bench : orvexorm %d ms, oxmysql %d ms, rapport %.3f (%s)"):format(totals.orvex, totals.ox, ratio,
        ratio <= 1.10 and "OK, au plus 10 % plus lent" or "ÉCHEC, plus de 10 % plus lent"))
end

RegisterCommand("orvexbench", function(source, args)
    if source ~= 0 then return end
    CreateThread(function() runBench(tonumber(args[1]) or DEFAULT_ROUNDS) end)
end, true)

say("prêt : tapez `orvexbench [tours]` dans la console")
