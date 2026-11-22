-- tests/fivem/big-bench/bench.lua
-- Printing is the purpose of this test resource.
-- big(n) bench (A-18 guard): duration of one n-row read and the longest server tick during it.
local ORM = OrvexORM
local SQL = "WITH RECURSIVE s(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM s WHERE n < 999) "
    .. "SELECT a.n * 1000 + b.n AS id, 'abcdefghij' AS label, 42 AS v FROM s a CROSS JOIN s b LIMIT ?"

local function big(n)
    local worst, running = 0, true
    CreateThread(function()
        local last = GetGameTimer()
        while running do
            Wait(0)
            local now = GetGameTimer()
            if now - last > worst then worst = now - last end
            last = now
        end
    end)
    Wait(200)
    worst = 0
    collectgarbage("collect")
    local memBefore = collectgarbage("count")
    local started = GetGameTimer()
    local ok, rows = pcall(ORM.raw, SQL, { n })
    local elapsed = GetGameTimer() - started
    local memAfter = collectgarbage("count")
    Wait(100)
    running = false
    local count = ok and #rows or 0
    local err = ok and "" or (" error " .. tostring(type(rows) == "table" and rows.code or rows))
    print(("[big-bench] n=%d rows=%d elapsed=%dms worstTick=%dms mem+%.1fMB%s"):format(
        n, count, elapsed, worst, (memAfter - memBefore) / 1024, err))
end

RegisterCommand("orvexbig", function(source, args)
    if source ~= 0 then return end
    CreateThread(function()
        ORM.ready()
        for _, n in ipairs(args) do big(tonumber(n)) end
    end)
end, true)
