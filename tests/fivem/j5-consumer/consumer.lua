-- tests/fivem/j5-consumer/consumer.lua
-- J5 acceptance check: `orvexj5` in the server console runs, in threads, the PostgreSQL
-- criteria that need a real FXServer: ORM.ready() with the postgres dialect, 10 threads x
-- 200 queries with the pool back at rest, an atomic batch failing at its 3rd query, typed
-- errors, a canceled pg_sleep, big integers, bytea round trip, insertIdColumn (RETURNING) and
-- the "??" jsonb operator, all across the bridge. The model layer still writes MySQL SQL
-- until J7: it is not exercised here. Printing is the purpose of this resource.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local THREADS = 10
local QUERIES_PER_THREAD = 200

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

local function nowMs() return GetGameTimer() end

local ORM = OrvexORM
local driver = OrvexDriver.new()

local function codeOf(fn)
    local ok, err = pcall(fn)
    if ok then return "no error" end
    return OrvexDriver.errorCode(err) or tostring(err)
end

local function loadTest()
    local finished, failures = 0, 0
    local startedAt = nowMs()
    for thread = 1, THREADS do
        CreateThread(function()
            for i = 1, QUERIES_PER_THREAD do
                local expected = thread * 100000 + i
                local ok, result = pcall(driver.run, driver, "SELECT CAST(? AS int) AS v", { expected })
                if not ok or result.rows[1].v ~= expected then failures = failures + 1 end
            end
            finished = finished + 1
        end)
    end
    while finished < THREADS do Wait(10) end
    local elapsed = nowMs() - startedAt
    local pool = driver:stats().pool
    local atRest = pool.busy == 0 and pool.waiting == 0 and pool.opening == 0 and pool.open <= pool.size
    return failures == 0 and atRest, ("%d requêtes en %d ms, %d échecs, pool open=%d busy=%d waiting=%d")
        :format(THREADS * QUERIES_PER_THREAD, elapsed, failures, pool.open, pool.busy, pool.waiting)
end

local function batchTest()
    driver:run("DROP TABLE IF EXISTS j5_batch")
    driver:run("CREATE TABLE j5_batch (id int PRIMARY KEY)")
    local ok, err = pcall(driver.batch, driver, {
        { query = "INSERT INTO j5_batch (id) VALUES (?)", values = { 1 } },
        { query = "INSERT INTO j5_batch (id) VALUES (?)", values = { 2 } },
        { query = "INSERT INTO j5_batch (id) VALUES (?)", values = { 1 } },
    })
    local count = driver:run("SELECT count(*)::int AS n FROM j5_batch").rows[1].n
    driver:run("DROP TABLE j5_batch")
    return not ok and err.index == 3 and err.code == "UNIQUE_VIOLATION" and count == 0,
        ("%s, index=%s, lignes=%s"):format(tostring(err), tostring(err and err.index), tostring(count))
end

local function typesTest()
    driver:run("DROP TABLE IF EXISTS j5_types")
    driver:run("CREATE TABLE j5_types (id serial PRIMARY KEY, big bigint, bin bytea, doc jsonb, flag boolean, "
        .. "at timestamptz, nothing text)")
    local inserted = driver:run(
        "INSERT INTO j5_types (big, bin, doc, flag, at) VALUES (?, ?, ?, ?, now()) RETURNING id",
        { math.maxinteger, ORM.binary("\0\255\128"), '{"k": 1}', true },
        { insertIdColumn = "id" })
    local row = driver:run("SELECT big, bin, flag, at, nothing FROM j5_types WHERE id = ? AND doc ?? ?",
        { inserted.insertId, "k" }).rows[1]
    driver:run("DROP TABLE j5_types")
    local passed = inserted.insertId == 1 and row ~= nil and row.big == "9223372036854775807"
        and row.bin == "\0\255\128" and row.flag == true and math.type(row.at) ~= nil and row.nothing == nil
    return passed, ("insertId=%s big=%s bin=%d octets flag=%s at=%s"):format(tostring(inserted.insertId),
        tostring(row and row.big), #tostring(row and row.bin), tostring(row and row.flag), tostring(row and row.at))
end

local function runAll()
    results = {}
    check("ORM.ready()", function()
        local info = ORM.ready(30000)
        return info.ready == true and info.dialect == "postgres",
            ("%s %s, tls=%s, dialect=%s"):format(info.flavor, info.serverVersion, tostring(info.tls), ORM.dialect())
    end)
    check("10 threads x 200 requêtes, pool au repos", loadTest)
    check("batch : erreur à la 3e requête", batchTest)
    check("erreur typée", function()
        local code = codeOf(function() driver:run("SELEC 1") end)
        return code == "SYNTAX_ERROR", code
    end)
    check("QUERY_TIMEOUT (CancelRequest)", function()
        local code = codeOf(function() driver:run("SELECT pg_sleep(3)", nil, { timeoutMs = 300 }) end)
        local after = driver:run("SELECT 1 AS v").rows[1].v
        return code == "QUERY_TIMEOUT" and after == 1, code
    end)
    check("types (bigint, bytea, jsonb ??, bool, timestamptz, NULL, RETURNING)", typesTest)
    local passed = 0
    for _, ok in ipairs(results) do if ok then passed = passed + 1 end end
    print(("[%s] critères J5 : %d/%d OK"):format(SELF, passed, #results))
end

RegisterCommand("orvexj5", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(runAll)
end, true)

print(("[%s] prêt : tapez `orvexj5` dans la console"):format(SELF))
