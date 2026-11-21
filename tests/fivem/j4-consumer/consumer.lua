-- tests/fivem/j4-consumer/consumer.lua
-- J4 acceptance check: `orvexj4` in the server console runs, in threads, the J4 criteria that
-- need a real FXServer: ORM.ready(), 10 threads x 1000 queries with the pool back at rest,
-- a batch failing at its 3rd query (index 3, nothing written), typed errors across the
-- bridge, big integers, BLOB round trip and a model CRUD through Adapter.new(OrvexDriver.new()).
-- `orvexj4 hang` starts a slow query: run `stop orvexorm` meanwhile, the thread must get
-- DRIVER_UNRESPONSIVE. `orvexj4 load` runs the load test alone (with `orvexlag start|stop`
-- around it for the event-loop lag); `boot` is in boot.lua, the oxmysql bench in ../j4-bench.
-- Printing is the purpose of this resource: it is the acceptance evidence.

-- luacheck: read globals OrvexJ4Boot

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local THREADS = 10
local QUERIES_PER_THREAD = 1000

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
                local ok, result = pcall(driver.run, driver, "SELECT ? AS v", { thread * 100000 + i })
                if not ok or result.rows[1].v ~= thread * 100000 + i then failures = failures + 1 end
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
    driver:run("DROP TABLE IF EXISTS j4_batch")
    driver:run("CREATE TABLE j4_batch (id INT PRIMARY KEY)")
    local ok, err = pcall(driver.batch, driver, {
        { query = "INSERT INTO j4_batch (id) VALUES (?)", values = { 1 } },
        { query = "INSERT INTO j4_batch (id) VALUES (?)", values = { 2 } },
        { query = "INSERT INTO j4_batch (id) VALUES (?)", values = { 1 } },
    })
    local count = driver:run("SELECT COUNT(*) AS n FROM j4_batch").rows[1].n
    driver:run("DROP TABLE j4_batch")
    return not ok and err.index == 3 and err.code == "UNIQUE_VIOLATION" and count == 0,
        ("%s, index=%s, lignes=%s"):format(tostring(err), tostring(err and err.index), tostring(count))
end

--- A BLOB column: MySQL types a bare `SELECT ?` as text in the connection charset.
local function typesTest()
    driver:run("DROP TABLE IF EXISTS j4_types")
    driver:run("CREATE TABLE j4_types (id INT PRIMARY KEY, big BIGINT, bin BLOB, nothing INT NULL)")
    driver:run("INSERT INTO j4_types (id, big, bin) VALUES (?, ?, ?)", { 1, math.maxinteger, ORM.binary("\0\255\128") })
    local row = driver:run("SELECT big, bin, nothing FROM j4_types WHERE id = ?", { 1 }).rows[1]
    driver:run("DROP TABLE j4_types")
    return row.big == "9223372036854775807" and row.bin == "\0\255\128" and row.nothing == nil,
        ("big=%s bin=%d octets"):format(tostring(row.big), #tostring(row.bin))
end

local function modelTest()
    ORM.setAdapter(OrvexAdapter.new(OrvexDriver.new()))
    driver:run("DROP TABLE IF EXISTS j4_users")
    driver:run("CREATE TABLE j4_users (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50), money INT, "
        .. "created_at BIGINT NULL, updated_at BIGINT NULL)")
    local User = ORM.model("j4_users", { name = "string", money = "number" })
    local alice = User.create({ name = "alice", money = 10 })
    local updated = User.update({ money = 20 }, { id = alice.id })
    local found = User.find({ id = alice.id })
    local deleted = User.delete({ id = alice.id })
    driver:run("DROP TABLE j4_users")
    return alice.id ~= nil and updated == 1 and found.money == 20 and deleted == 1,
        ("id=%s update=%s money=%s delete=%s"):format(tostring(alice.id), tostring(updated), tostring(found and found.money), tostring(deleted))
end

local function runAll()
    results = {}
    check("ORM.ready()", function()
        local info = ORM.ready(30000)
        return info.ready == true, ("%s %s, tls=%s, dialect=%s"):format(info.flavor, info.serverVersion, tostring(info.tls), ORM.dialect())
    end)
    check("10 threads x 1000 requêtes, pool au repos", loadTest)
    check("batch : erreur à la 3e requête", batchTest)
    check("erreur typée", function()
        local code = codeOf(function() driver:run("SELEC 1") end)
        return code == "SYNTAX_ERROR", code
    end)
    check("QUERY_TIMEOUT", function()
        local code = codeOf(function() driver:run("SELECT SLEEP(3)", nil, { timeoutMs = 300 }) end)
        return code == "QUERY_TIMEOUT", code
    end)
    check("types (BIGINT, binaire, NULL)", typesTest)
    check("modèle via Adapter.new(OrvexDriver.new())", modelTest)
    local passed = 0
    for _, ok in ipairs(results) do if ok then passed = passed + 1 end end
    print(("[%s] critères J4 : %d/%d OK"):format(SELF, passed, #results))
end

local function runHang()
    print(("[%s] SELECT SLEEP(30) en cours : tapez `stop orvexorm`"):format(SELF))
    local startedAt = nowMs()
    local code = codeOf(function() driver:run("SELECT SLEEP(30)") end)
    print(("[%s] après %d ms : %s"):format(SELF, nowMs() - startedAt, code))
end

local function runLoad()
    check("10 threads x 1000 requêtes, pool au repos", loadTest)
end

local COMMANDS = {
    hang = runHang,
    load = runLoad,
    boot = function() OrvexJ4Boot() end,
}

RegisterCommand("orvexj4", function(source, args)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(COMMANDS[args[1]] or runAll)
end, true)

print(("[%s] prêt : tapez `orvexj4` (ou `orvexj4 hang|load|boot`) dans la console"):format(SELF))
