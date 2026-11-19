-- tests/test_audit_driver.lua
-- Audit batch "driver and migrations":
--   DRV-1 concurrent migrate()/rollback() must not run a step twice;
--   DRV-2 mysql-async callbacks that never come back time out.

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Migration = require("core.migration")

local function contains(str, fragment)
    return type(str) == "string" and str:find(fragment, 1, true) ~= nil
end

-- ─── Fake shared database ──────────────────────────────────────────
-- One in-memory orvex_migrations table reached by several callers. Every
-- adapter call yields first, so callers running as coroutines interleave
-- the way two FiveM threads do on real queries.

---@param opts? { hasResourceColumn?: boolean, columnAddedConcurrently?: boolean }
local function sharedDatabase(opts)
    opts = opts or {}
    local db = { log = {}, rows = {}, nextId = 1, hasTable = true, ran = {} }
    db.hasResourceColumn = opts.hasResourceColumn ~= false

    local function findRow(name)
        for i, row in ipairs(db.rows) do
            if row.name == name then return i, row end
        end
    end

    local function copyRows()
        local out = {}
        for i, row in ipairs(db.rows) do
            out[i] = { id = row.id, name = row.name, batch = row.batch, resource = row.resource }
        end
        return out
    end

    local function execute(sql)
        if contains(sql, "information_schema") then
            return db.hasResourceColumn and { { COLUMN_NAME = "resource" } } or {}
        end
        if sql:match("^SELECT id, name, batch, resource FROM orvex_migrations") then return copyRows() end
        return {}
    end

    local function updateBatch(params)
        local newBatch, name, resource, oldBatch = params[1], params[2], params[3], params[4]
        local _, row = findRow(name)
        if not row or row.resource ~= resource or row.batch ~= oldBatch then return 0 end
        row.batch = newBatch
        return 1
    end

    local function scalar(sql, params)
        if sql:match("^CREATE TABLE IF NOT EXISTS `orvex_migrations`") then return 0 end
        if sql:match("^ALTER TABLE `orvex_migrations` ADD COLUMN `resource`") then
            if opts.columnAddedConcurrently then db.hasResourceColumn = true end
            if db.hasResourceColumn then error("Duplicate column name 'resource'") end
            db.hasResourceColumn = true
            return 0
        end
        if sql:match("^INSERT INTO orvex_migrations") then
            if findRow(params[1]) then error("Duplicate entry '" .. params[1] .. "' for key 'name'") end
            db.rows[#db.rows + 1] = { id = db.nextId, name = params[1], batch = params[2], resource = params[3] }
            db.nextId = db.nextId + 1
            return db.nextId - 1
        end
        if sql:match("^UPDATE orvex_migrations SET batch") then return updateBatch(params) end
        if sql:match("^DELETE FROM orvex_migrations") then
            local index, row = findRow(params[1])
            if not index or row.resource ~= params[2] then return 0 end
            table.remove(db.rows, index)
            return 1
        end
        db.ran[#db.ran + 1] = sql
        return 0
    end

    local function logged(fn)
        return function(_, sql, params)
            db.log[#db.log + 1] = { sql = sql, params = params }
            if coroutine.isyieldable() then coroutine.yield() end
            return fn(sql, params)
        end
    end

    function db:adapter()
        return { execute = logged(execute), scalar = logged(scalar) }
    end

    function db:row(name)
        local _, row = findRow(name)
        return row
    end

    function db:indexOf(fragment)
        for i, entry in ipairs(self.log) do
            if contains(entry.sql, fragment) then return i end
        end
    end

    return db
end

--- Runs every function as a coroutine, round-robin, until all are done.
---@return { ok: boolean, value: any }[]
local function runConcurrently(...)
    local tasks = {}
    for i, fn in ipairs({ ... }) do tasks[i] = { co = coroutine.create(fn) } end
    local pending = #tasks
    while pending > 0 do
        pending = 0
        for _, task in ipairs(tasks) do
            if coroutine.status(task.co) ~= "dead" then
                local ok, value = coroutine.resume(task.co)
                if coroutine.status(task.co) == "dead" then
                    task.ok, task.value = ok, value
                else
                    pending = pending + 1
                end
            end
        end
    end
    return tasks
end

local function countingMigration(name, tableName, counter)
    counter[name] = { up = 0, down = 0 }
    return {
        name = name,
        up = function(schema)
            counter[name].up = counter[name].up + 1
            schema:create(tableName, function(t) t:id() end)
        end,
        down = function(schema)
            counter[name].down = counter[name].down + 1
            schema:drop(tableName)
        end,
    }
end

-- ─── DRV-1: migrate() reserves before running up ───────────────────

T.section("DRV-1: concurrent migrate() runs each up once")

do
    local db, counter = sharedDatabase(), {}
    local list = {
        countingMigration("001_a", "a", counter),
        countingMigration("002_b", "b", counter),
    }
    local tasks = runConcurrently(
        function() return Migration.migrate(list, db:adapter(), "res") end,
        function() return Migration.migrate(list, db:adapter(), "res") end
    )
    T.check(tasks[1].ok and tasks[2].ok, "neither concurrent caller raises: " .. tostring(tasks[1].value) .. " / " .. tostring(tasks[2].value))
    T.eq(counter["001_a"].up, 1, "001_a up ran exactly once")
    T.eq(counter["002_b"].up, 1, "002_b up ran exactly once")
    T.eq((tonumber(tasks[1].value) or 0) + (tonumber(tasks[2].value) or 0), 2, "applied counts add up to 2")
    T.check(db:row("001_a") and db:row("002_b"), "both migrations are recorded")
end

T.section("DRV-1: the tracking row is written before up")

do
    local db, counter = sharedDatabase(), {}
    Migration.migrate({ countingMigration("001_a", "a", counter) }, db:adapter(), "res")
    local insertAt, createAt = db:indexOf("INSERT INTO orvex_migrations"), db:indexOf("CREATE TABLE IF NOT EXISTS `a`")
    T.check(insertAt and createAt and insertAt < createAt, "INSERT reservation precedes the up statements")
end

T.section("DRV-1: a failing up releases its reservation")

do
    local db = sharedDatabase()
    local failing = { name = "001_a", up = function() error("boom") end, down = function() end }
    local err = T.errorOf(function() Migration.migrate({ failing }, db:adapter(), "res") end)
    T.check(contains(err, "Migration of migration '001_a' failed") and contains(err, "boom"),
        "the up error is raised as before: " .. tostring(err))
    T.eq(db:row("001_a"), nil, "the reserved row is deleted")
end

T.section("DRV-1: a reservation that fails for another reason raises")

do
    local db = sharedDatabase()
    local adapter = db:adapter()
    local scalar = adapter.scalar
    adapter.scalar = function(self, sql, params)
        if contains(sql, "INSERT INTO orvex_migrations") then return nil end
        return scalar(self, sql, params)
    end
    local counter = {}
    local err = T.errorOf(function() Migration.migrate({ countingMigration("001_a", "a", counter) }, adapter, "res") end)
    T.check(contains(err, "001_a") and contains(err, "record"), "the error names the unrecorded migration")
    T.eq(counter["001_a"].up, 0, "up does not run without a reservation")
end

T.section("DRV-1: a name taken by another resource during the run still raises")

do
    local db, counter = sharedDatabase(), {}
    local tasks = runConcurrently(
        function() return Migration.migrate({ countingMigration("001_a", "a", counter) }, db:adapter(), "res_a") end,
        function() return Migration.migrate({ countingMigration("001_a", "a", counter) }, db:adapter(), "res_b") end
    )
    local failures = (tasks[1].ok and 0 or 1) + (tasks[2].ok and 0 or 1)
    T.eq(failures, 1, "exactly one resource is refused")
    local err = tasks[1].ok and tasks[2].value or tasks[1].value
    T.check(contains(err, "already recorded by resource"), "the refusal names the owning resource: " .. tostring(err))
    T.eq(counter["001_a"].up, 1, "up ran once")
end

T.section("DRV-1: ensureTrackingTable tolerates a concurrent ADD COLUMN")

do
    local db = sharedDatabase({ hasResourceColumn = false, columnAddedConcurrently = true })
    local err = T.errorOf(function() Migration.ensureTrackingTable(db:adapter()) end)
    T.eq(err, nil, "a duplicate column added by another caller is not an error")
end

do
    local db = sharedDatabase({ hasResourceColumn = false })
    local adapter = db:adapter()
    adapter.scalar = function(_, sql)
        if contains(sql, "ALTER TABLE") then error("Access denied") end
        return 0
    end
    local err = T.errorOf(function() Migration.ensureTrackingTable(adapter) end)
    T.check(contains(err, "cannot add the resource column"), "any other ALTER failure still raises")
end

-- ─── DRV-1: rollback() claims a row before running down ────────────

local function seeded(counter)
    local db = sharedDatabase()
    local list = {
        countingMigration("001_a", "a", counter),
        countingMigration("002_b", "b", counter),
    }
    Migration.migrate(list, db:adapter(), "res")
    db.log = {}
    return db, list
end

T.section("DRV-1: concurrent rollback() runs each down once")

do
    local counter = {}
    local db, list = seeded(counter)
    local tasks = runConcurrently(
        function() return Migration.rollback(list, db:adapter(), "res") end,
        function() return Migration.rollback(list, db:adapter(), "res") end
    )
    T.check(tasks[1].ok and tasks[2].ok, "neither concurrent caller raises: " .. tostring(tasks[1].value) .. " / " .. tostring(tasks[2].value))
    T.eq(counter["001_a"].down, 1, "001_a down ran exactly once")
    T.eq(counter["002_b"].down, 1, "002_b down ran exactly once")
    T.eq(#db.rows, 0, "both rows are deleted")
end

T.section("DRV-1: rollback claims, runs down, then deletes")

do
    local counter = {}
    local db, list = seeded(counter)
    Migration.rollback(list, db:adapter(), "res")
    local claimAt = db:indexOf("UPDATE orvex_migrations SET batch")
    local dropAt = db:indexOf("DROP TABLE")
    local deleteAt = db:indexOf("DELETE FROM orvex_migrations")
    T.check(claimAt and dropAt and deleteAt and claimAt < dropAt and dropAt < deleteAt,
        "claim, down and DELETE happen in that order")
end

T.section("DRV-1: a failing down restores the claimed row")

do
    local counter = {}
    local db, list = seeded(counter)
    list[2] = { name = "002_b", up = list[2].up, down = function() error("down boom") end }
    local err = T.errorOf(function() Migration.rollback(list, db:adapter(), "res") end)
    T.check(contains(err, "Rollback of migration '002_b' failed"), "the down error is raised as before")
    T.eq(db:row("002_b") and db:row("002_b").batch, 1, "the row keeps its original batch")
    T.eq(db:row("001_a") and db:row("001_a").batch, 1, "the next migration is left untouched")
end

-- ─── DRV-2: mysql-async query timeout ──────────────────────────────

promise = {
    new = function()
        local p = { _done = false }
        function p:resolve(v)
            if self._done then return end
            self._value = v; self._done = true
        end
        return p
    end,
}
Citizen = {
    Await = function(p)
        while not p._done do coroutine.yield() end
        return p._value
    end,
}

local convars, timers, pendingCallbacks = {}, {}, {}
function GetConvarInt(name, default)
    local value = convars[name]
    if value == nil then return default end
    return value
end
function SetTimeout(ms, fn) timers[#timers + 1] = { ms = ms, fn = fn } end
local clockMs = 0
function GetGameTimer() return clockMs end
function GetResourceState() return "started" end

local asyncBehaviour = "hang"
local function asyncCall(cb, value)
    if asyncBehaviour == "hang" then
        pendingCallbacks[#pendingCallbacks + 1] = cb
    else
        cb(value)
    end
end

exports = setmetatable({}, {
    __index = function(_, resource)
        if resource ~= "mysql-async" then return setmetatable({}, { __index = function() return nil end }) end
        return {
            mysql_execute = function(_, _, _, cb) asyncCall(cb, 3) end,
            mysql_fetch_all = function(_, _, _, cb) asyncCall(cb, { { id = 1 } }) end,
            mysql_insert = function(_, _, _, cb) asyncCall(cb, 7) end,
            mysql_transaction = function(_, _, _, cb) asyncCall(cb, true) end,
        }
    end,
})

local Driver = require("database.mysql")

local function freshAsyncDriver(behaviour)
    MySQL = nil
    Driver._mode = nil
    convars, timers, pendingCallbacks = {}, {}, {}
    asyncBehaviour = behaviour
    return Driver.new()
end

local MAX_RESUMES = 100

--- Runs `fn` in a coroutine, fires every pending timer, then lets it finish.
local function runFiringTimers(fn)
    local co = coroutine.create(fn)
    local ok, value = coroutine.resume(co)
    clockMs = clockMs + 10 ^ 9
    for _, timer in ipairs(timers) do timer.fn() end
    for _ = 1, MAX_RESUMES do
        if not ok or coroutine.status(co) == "dead" then return ok, value end
        ok, value = coroutine.resume(co)
    end
    return false, "still waiting after the timers fired"
end

T.section("DRV-2: a mysql-async query that never calls back times out")

do
    local driver = freshAsyncDriver("hang")
    convars.orvex_query_timeout = 50
    local ok, err = runFiringTimers(function() return driver:execute("UPDATE users SET a = ?", { 1 }) end)
    T.check(not ok, "the hung query raises")
    T.eq(err, "[OrvexORM] query timed out after 50 ms: UPDATE users SET a = ?", "the error names the timeout and query")
    T.eq(timers[1] and timers[1].ms, 50, "the timer uses orvex_query_timeout")
    local late = pcall(pendingCallbacks[1], 5)
    T.check(late, "a late callback is ignored without error")
end

do
    local driver = freshAsyncDriver("hang")
    local longQuery = "SELECT * FROM users WHERE " .. string.rep("a = 1 AND ", 40) .. "b = 2"
    local _, err = runFiringTimers(function() return driver:execute(longQuery, {}) end)
    T.eq(timers[1] and timers[1].ms, 60000, "the default timeout is 60000 ms")
    T.check(contains(err, "query timed out after 60000 ms: SELECT * FROM users WHERE"), "read queries time out too")
    T.check(#tostring(err) < #longQuery, "the error carries only the start of a long query")
end

do
    local driver = freshAsyncDriver("hang")
    local ok, err = runFiringTimers(function() return driver:transaction({ { query = "UPDATE a SET b = 1", values = {} } }) end)
    T.check(not ok and contains(err, "query timed out after 60000 ms"), "a hung mysql-async transaction times out")
end

T.section("DRV-2: one shared timer for concurrent queries")

do
    local driver = freshAsyncDriver("hang")
    local waiting = {}
    for i = 1, 3 do
        waiting[i] = coroutine.create(function() return driver:execute("UPDATE users SET a = ?", { i }) end)
        coroutine.resume(waiting[i])
    end
    T.eq(#timers, 1, "three hung queries share a single timer")
    clockMs = clockMs + 10 ^ 9
    for _, timer in ipairs(timers) do timer.fn() end
    local timedOut = 0
    for _, co in ipairs(waiting) do
        local ok, err = coroutine.resume(co)
        if not ok and contains(err, "query timed out") then timedOut = timedOut + 1 end
    end
    T.eq(timedOut, 3, "each hung query still times out")
end

do
    local driver = freshAsyncDriver("answer")
    for i = 1, 5 do
        local co = coroutine.create(function() return driver:scalar("UPDATE users SET a = ?", { i }) end)
        coroutine.resume(co)
    end
    T.check(#timers <= 1, "answered queries do not pile up timers")
end

T.section("DRV-2: timeout disabled and normal answers")

do
    local driver = freshAsyncDriver("answer")
    convars.orvex_query_timeout = 0
    local ok, value = runFiringTimers(function() return driver:scalar("UPDATE users SET a = 1", {}) end)
    T.check(ok and value == 3, "the query answers normally")
    T.eq(#timers, 0, "orvex_query_timeout = 0 sets no timer")
end

do
    local driver = freshAsyncDriver("answer")
    local ok, value = runFiringTimers(function() return driver:scalar("INSERT INTO users (a) VALUES (1)", {}) end)
    T.check(ok and value == 7, "a timer firing after the answer changes nothing")
end

T.section("DRV-2: oxmysql keeps its behaviour")

do
    freshAsyncDriver("answer")
    MySQL = {
        prepare = function() end,
        query = function(_, _, cb) cb({ { id = 9 } }) end,
    }
    local driver = Driver.new()
    local ok, rows = runFiringTimers(function() return driver:execute("SELECT 1", {}) end)
    T.check(ok and rows[1].id == 9, "oxmysql callback form still answers")
    T.eq(#timers, 0, "no timer is set for oxmysql")
    MySQL = nil
end

T.finish()
