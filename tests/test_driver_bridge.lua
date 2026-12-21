-- tests/test_driver_bridge.lua
-- database/driver.lua (OrvexDriver) against the orvexorm export double: envelopes, typed
-- errors, params on the wire, watchdog, DRIVER_NOT_LOADED, THREAD_REQUIRED, the 1.x
-- execute/scalar/transaction contract, Adapter, ORM.ready() and ORM.dialect().
-- Run: sh scripts/lua-tests.sh tests/test_driver_bridge.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")

-- ─── Fake FiveM clock and scheduler ───

local clock = 0
local timers = {}
local convars = {}
local eventHandlers = {}

function GetGameTimer() return clock end
function SetTimeout(ms, fn) timers[#timers + 1] = { at = clock + ms, fn = fn } end
function GetConvarInt(name, default) return tonumber(convars[name]) or default end
function GetConvar(name, default) return convars[name] or default end
function AddEventHandler(name, fn) eventHandlers[name] = eventHandlers[name] or {}; table.insert(eventHandlers[name], fn) end

--- Fires the earliest timer; false when none is left.
local function fireNextTimer()
    table.sort(timers, function(a, b) return a.at < b.at end)
    local timer = table.remove(timers, 1)
    if not timer then return false end
    clock = math.max(clock, timer.at)
    timer.fn()
    return true
end

function Wait(ms)
    local target = clock + ms
    while timers[1] and timers[1].at <= target do fireNextTimer() end
    clock = target
end

--- An unresolved await lets time pass until a timer settles it, like the FiveM scheduler.
local plainAwait = Citizen.Await
Citizen.Await = function(p)
    while p._value == nil and fireNextTimer() do end
    return plainAwait(p)
end

local Driver = require("database.driver")
local Adapter = require("database.adapter")
local Helpers = require("utils.helpers")
local Result = require("database.result")

--- Pending timers (the watchdog sweep) run out, as time would pass between tests.
local function reset()
    Mock.reset()
    while fireNextTimer() do end
    convars = {}
end

local function caught(fn)
    local ok, err = pcall(fn)
    if ok then return nil end
    return err
end

local driver = Driver.new()

-- ─── run ───

T.section("run: query export and result")

reset()
Mock.results[1] = { { id = 1, avatar = { __orvex_b64 = "AP8=" } } }
local result = driver:run("SELECT id, avatar FROM users WHERE id = ?", { 1 })
T.eq(result.rows[1].id, 1, "rows come from the envelope value")
T.eq(result.rows[1].avatar, "\0\255", "a BLOB marker is decoded into a binary Lua string")
T.eq(Mock.log[1].sql, "SELECT id, avatar FROM users WHERE id = ?", "the SQL reaches the export unchanged")
T.eq(Mock.log[1].n, 1, "the param count n travels explicitly")
T.eq(Mock.log[1].opts, nil, "no options table when none is given (an empty table would arrive as [])")

reset()
driver:run("SELECT 1", nil, { columns = true, timeoutMs = 2000 })
T.eq(Mock.log[1].n, 0, "nil params send n = 0")
T.eq(Mock.log[1].opts.columns, true, "columns option is forwarded")
T.eq(Mock.log[1].opts.timeoutMs, 2000, "timeoutMs option is forwarded")

T.section("ensureBindableParams")

local original = { 9007199254740991, 9007199254740992, -9007199254740993, math.maxinteger, 1.5, "x", true }
local wire, n = Driver.ensureBindableParams(original)
T.eq(n, 7, "n counts every positional param")
T.eq(wire[1], 9007199254740991, "2^53 - 1 stays an integer")
T.eq(wire[2], "9007199254740992", "2^53 is sent as a string")
T.eq(wire[3], "-9007199254740993", "below -2^53 is sent as a string")
T.eq(wire[4], "9223372036854775807", "math.maxinteger (Steam64, Discord ids) is sent as a string")
T.eq(wire[5], 1.5, "floats are kept")
T.eq(original[4], math.maxinteger, "the caller's table is not modified")

local holes, holeCount = Driver.ensureBindableParams({ 1, Helpers.NULL, 3, [5] = "e" })
T.eq(holeCount, 5, "n is the highest index: holes and ORM.NULL become SQL NULL")
T.eq(holes[2], nil, "ORM.NULL is sent as nil (NULL)")
T.eq(holes[4], nil, "a hole is sent as nil (NULL)")
local binaryWire = Driver.ensureBindableParams({ Driver.binary("\0\1") })
T.eq(binaryWire[1].__orvex_b64, "AAE=", "Driver.binary() values travel as the base64 marker")

local named = caught(function() Driver.ensureBindableParams({ ["@id"] = 1 }) end)
T.eq(Driver.errorCode(named), "PARAMS_INVALID", "named @params are refused with PARAMS_INVALID")
T.match(tostring(named), "@name", "the refusal names the @name form")
T.eq(Driver.errorCode(caught(function() Driver.ensureBindableParams({ { 1 } }) end)), "PARAMS_INVALID",
    "a nested table is refused")
T.eq(Driver.errorCode(caught(function() Driver.ensureBindableParams("x") end)), "PARAMS_INVALID",
    "params that are not a table are refused")

T.section("typed errors")

reset()
Mock.results[1] = DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint users_email",
    { dbMessage = "Duplicate entry 'a@b.c' for key 'users_email'", sqlState = "23000", constraint = "users_email" })
local err = caught(function() driver:run("INSERT INTO users (email) VALUES (?)", { "a@b.c" }) end)
T.eq(type(err), "table", "a failure envelope is raised as a table")
T.eq(err.code, "UNIQUE_VIOLATION", "the code survives the bridge")
T.eq(err.constraint, "users_email", "constraint is kept")
T.eq(err.sqlState, "23000", "sqlState is kept")
T.eq(err.dbMessage, "Duplicate entry 'a@b.c' for key 'users_email'", "dbMessage is kept on the table")
T.eq(tostring(err), "[OrvexORM] UNIQUE_VIOLATION: duplicate value on constraint users_email",
    "tostring gives [OrvexORM] CODE: message, without the server text")
T.eq(Driver.errorCode(err), "UNIQUE_VIOLATION", "OrvexDriver.errorCode reads the code")
T.eq(Driver.errorCode("plain string"), nil, "errorCode of a string error is nil")
T.check(not Driver.isQueryTimeout(err), "a unique violation is not a timeout")

reset()
local longSql = "SELECT " .. string.rep("x", 200)
Mock.results[1] = DriverMock.failure("QUERY_TIMEOUT", "query timed out after 500 ms", { retryable = true })
local timeout = caught(function() driver:run(longSql) end)
T.check(Driver.isQueryTimeout(timeout), "QUERY_TIMEOUT is recognized by isQueryTimeout")
T.eq(timeout.message, "query timed out after 500 ms: " .. longSql:sub(1, 80) .. "...",
    "the Lua side adds the 80-character excerpt core/migration.lua expects")
reset()
Mock.results[1] = DriverMock.failure("QUERY_TIMEOUT", "query timed out after 500 ms", { retryable = true })
local ddlTimeout = caught(function() driver:run("ALTER USER app IDENTIFIED BY 'TopSecret1'") end)
T.check(not tostring(ddlTimeout.message):find("TopSecret1", 1, true),
    "the excerpt of a timeout masks a credential literal: " .. tostring(ddlTimeout.message))

T.section("DRIVER_NOT_LOADED")

reset()
Mock.driverLoaded = false
local notLoaded = caught(function() driver:run("SELECT 1") end)
T.eq(Driver.errorCode(notLoaded), "DRIVER_NOT_LOADED", "'No such export' becomes DRIVER_NOT_LOADED")
T.match(tostring(notLoaded), "Node 22", "the message says what to check (Node 22)")
T.match(tostring(notLoaded), "12913", "and the FXServer artifact")

T.section("watchdog: DRIVER_UNRESPONSIVE")

reset()
convars.orvex_query_timeout = "1000"
Mock.hang.query = true
local startedAt = clock
local stuck = caught(function() driver:run("SELECT 1") end)
T.eq(Driver.errorCode(stuck), "DRIVER_UNRESPONSIVE", "a driver that never answers releases the thread")
T.check(clock - startedAt >= 1000 + 10000 + 5000,
    "the deadline is queryTimeout + acquireTimeout + 5 s once the driver answered before")

reset()
convars.orvex_query_timeout = "0"
Mock.hang.query = true
SetTimeout(50, function()
    for _, handler in ipairs(eventHandlers.onResourceStop or {}) do handler("orvexorm") end
end)
local stopStartedAt = clock
local stopped = caught(function() driver:run("SELECT 1") end)
T.eq(Driver.errorCode(stopped), "DRIVER_UNRESPONSIVE", "stopping orvexorm releases pending calls at once")
T.check(clock - stopStartedAt < 1000, "without waiting for a deadline (none with orvex_query_timeout = 0)")

-- onResourceStop is a local event any resource can raise: FXServer raises the real one with
-- no invoking resource, a TriggerEvent carries the raising resource's name.
reset()
convars.orvex_query_timeout = "1000"
Mock.hang.query = true
local savedInvoking = GetInvokingResource
GetInvokingResource = function() return "evil" end
SetTimeout(50, function()
    for _, handler in ipairs(eventHandlers.onResourceStop or {}) do handler("orvexorm") end
end)
local spoofStartedAt = clock
local spoofed = caught(function() driver:run("SELECT 1") end)
GetInvokingResource = savedInvoking
T.eq(Driver.errorCode(spoofed), "DRIVER_UNRESPONSIVE", "a spoofed stop: the call still ends at its deadline")
T.check(clock - spoofStartedAt >= 1000, "but a stop raised by another resource does not release it early")

-- A script that really stops orvexorm (StopResource, ExecuteCommand("stop ...")) raises the
-- event under its own name too (FXServer 38435): the stop is told from a TriggerEvent by the
-- resource state on the next tick ("stopped"), or by the start that follows a restart.
local function raiseScriptStop(name, stateAfter, restart)
    local savedState = GetResourceState
    GetInvokingResource = function() return "admin_menu" end
    GetResourceState = function() return "started" end -- still "started" during the event
    for _, handler in ipairs(eventHandlers.onResourceStop or {}) do handler(name) end
    if restart then
        for _, handler in ipairs(eventHandlers.onResourceStart or {}) do handler(name) end
    end
    GetInvokingResource = savedInvoking
    GetResourceState = function() return stateAfter end
    return function() GetResourceState = savedState end
end

reset()
convars.orvex_query_timeout = "0"
Mock.hang.query = true
local restoreState
SetTimeout(50, function() restoreState = raiseScriptStop("orvexorm", "stopped", false) end)
local scriptStopAt = clock
local scriptStopped = caught(function() driver:run("SELECT 1") end)
restoreState()
T.eq(Driver.errorCode(scriptStopped), "DRIVER_UNRESPONSIVE", "orvexorm stopped by a script releases pending calls")
T.check(clock - scriptStopAt < 1000, "as soon as the resource state says stopped (" .. (clock - scriptStopAt) .. " ms)")

reset()
convars.orvex_query_timeout = "0"
Mock.hang.query = true
SetTimeout(50, function() restoreState = raiseScriptStop("orvexorm", "started", true) end)
local restartAt = clock
local restarted = caught(function() driver:run("SELECT 1") end)
restoreState()
T.eq(Driver.errorCode(restarted), "DRIVER_UNRESPONSIVE", "orvexorm restarted by a script releases pending calls")
T.check(clock - restartAt < 1000, "at the start that follows the stop (" .. (clock - restartAt) .. " ms)")

-- Only the calls waiting at the stop are settled: the restarted driver answers the next ones.
Mock.hang.query = false
T.eq(#driver:run("SELECT 1").rows, 0, "after a restart by a script, the next call reaches the restarted driver")

reset()
convars.orvex_query_timeout = "1000"
Mock.hang.query = true
SetTimeout(50, function() restoreState = raiseScriptStop("orvexorm", "started", false) end)
local spoofAt = clock
local stillSpoofed = caught(function() driver:run("SELECT 1") end)
restoreState()
T.eq(Driver.errorCode(stillSpoofed), "DRIVER_UNRESPONSIVE", "a TriggerEvent stop with the resource still started")
T.check(clock - spoofAt >= 1000, "does not release the call before its deadline")

reset()
for _, handler in ipairs(eventHandlers.onResourceStop or {}) do handler("another_resource") end
T.eq(#driver:run("SELECT 1").rows, 0, "the stop of another resource changes nothing")

T.section("THREAD_REQUIRED")

reset()
Mock.hang.query = true
local savedAwait = Citizen.Await
Citizen.Await = function(p)
    if p._value == nil then error("attempt to yield from outside a coroutine") end
    return p._value
end
local outside = caught(function() driver:run("SELECT 1") end)
Citizen.Await = savedAwait
T.eq(Driver.errorCode(outside), "THREAD_REQUIRED", "a yield outside a thread raises THREAD_REQUIRED")
T.match(tostring(outside), "Citizen.CreateThread", "the message says where to run the call")

-- Outside a thread, a pool export (a promise) can never be awaited: it is refused before
-- the call, so no statement runs and no session stays open until its time limit.
require("database.driver_session")
reset()
Mock.outsideThread = true
T.eq(Driver.errorCode(caught(function() driver:run("UPDATE users SET money = 0") end)), "THREAD_REQUIRED",
    "outside a thread, a statement raises THREAD_REQUIRED")
T.eq(Driver.errorCode(caught(function() driver:begin() end)), "THREAD_REQUIRED",
    "outside a thread, begin raises THREAD_REQUIRED")
T.eq(Driver.errorCode(caught(function() driver:transaction({ { query = "DELETE FROM a", values = {} } }) end)),
    "THREAD_REQUIRED", "outside a thread, a batch raises THREAD_REQUIRED")
T.eq(#Mock.calls, 0, "nothing reached the driver: no statement ran, no session was opened")
T.eq(type(driver:info()), "table", "info() still answers outside a thread")
T.eq(type(driver:stats()), "table", "stats() too")
T.eq(#driver:randomBytes(4), 8, "randomBytes() too")
Mock.outsideThread = nil
T.eq(#driver:run("SELECT 1").rows, 0, "inside a thread the same driver runs statements")

-- What the doubles replace: the real check is whether the running code may yield.
local mockedAwait = OrvexDriverAwait
local realAwait = assert(loadfile("database/driver_await.lua"))()
OrvexDriverAwait = mockedAwait
T.eq(realAwait.canWait(), false, "the main chunk is not a FiveM thread")
T.eq(coroutine.wrap(function() return realAwait.canWait() end)(), true, "a FiveM thread (a coroutine) can wait")

-- ─── Legacy contract ───

T.section("execute / scalar")

reset()
Mock.results[1] = { { id = 3 } }
T.eq(driver:execute("SELECT id FROM t", {})[1].id, 3, "execute returns the rows of a read")
Mock.results[2] = 2
local written = driver:execute("UPDATE t SET a = 1", {})
T.eq(written.affectedRows, 2, "execute of a write returns its affectedRows, as oxmysql did")
Mock.results[3] = 9
T.eq(driver:scalar("INSERT INTO t (a) VALUES (?)", { 1 }), 9, "scalar of an INSERT returns insertId")
Mock.results[4] = 4
T.eq(driver:scalar("DELETE FROM t WHERE a = ?", { 1 }), 4, "scalar of a DELETE returns the rows found")
Mock.results[5] = { { n = 1 } }
T.eq(driver:scalar("SELECT COUNT(*) AS n FROM t", {})[1].n, 1, "scalar of a read returns the rows")
T.eq(Mock.log[1].opts and Mock.log[1].opts.columns, true, "execute asks for the column names (a result set has some)")
T.eq(Mock.log[3].opts and Mock.log[3].opts.columns, true, "and so does scalar")

T.section("execute / scalar on PostgreSQL: RETURNING rows (J9 review)")

--- What the PostgreSQL driver answers: columns is [] for a statement without a result set.
local function pgAnswer(rows, columns, affectedRows)
    return DriverMock.ok({ rows = rows, columns = columns, affectedRows = affectedRows, warnings = 0 })
end

reset()
convars.orvex_connection_string = "postgres://u:p@db/game"
local pg = Driver.new()
Mock.results[1] = pgAnswer({ { id = 12 } }, { "id" }, 1)
local returned = pg:execute("INSERT INTO t (a) VALUES (?) RETURNING id", { 1 })
T.eq(returned[1] and returned[1].id, 12, "execute of an INSERT ... RETURNING returns its rows")
Mock.results[2] = pgAnswer({}, { "id" }, 0)
local noneReturned = pg:execute("INSERT INTO t (a) VALUES (?) ON CONFLICT DO NOTHING RETURNING id", { 1 })
T.eq(noneReturned.affectedRows, nil, "an empty RETURNING result set is still rows, not a write result")
T.eq(#noneReturned, 0, "with no row")
Mock.results[3] = pgAnswer({}, {}, 3)
T.eq(pg:execute("UPDATE t SET a = 1", {}).affectedRows, 3, "a write without RETURNING keeps { affectedRows }")
Mock.results[4] = pgAnswer({ { name = "x", id = 13 } }, { "id", "name" }, 1)
T.eq(pg:scalar("INSERT INTO t (a) VALUES (?) RETURNING id, name", { 1 }), 13,
    "scalar of an INSERT ... RETURNING returns the first column of the first row")
Mock.results[5] = pgAnswer({}, {}, 1)
T.eq(pg:scalar("INSERT INTO t (a) VALUES (?)", { 1 }), nil, "without RETURNING, PostgreSQL has no insert id")
Mock.results[6] = pgAnswer({ { id = 2 } }, { "id" }, 1)
T.eq(pg:scalar("UPDATE t SET a = 1 RETURNING id", {})[1].id, 2, "scalar of another statement with RETURNING returns its rows")
Mock.results[7] = pgAnswer({}, {}, 4)
T.eq(pg:scalar("DELETE FROM t", {}), 4, "scalar of a write without RETURNING returns the rows found")

reset()
convars.orvex_connection_string = "postgres://u:p@db/game"
local noColumns = DriverMock.ok({ rows = {}, affectedRows = 0, warnings = 0 })
Mock.results[1] = noColumns
T.eq(pg:execute("--note\nSELECT 1", {}).affectedRows, nil,
    "without column names, the PostgreSQL lexer reads the verb (--note is a comment there)")
convars.orvex_connection_string = "mysql://u:p@db/game"
Mock.results[2] = noColumns
T.eq(pg:execute("# note\nSELECT 1", {}).affectedRows, nil, "and the MySQL one on mysql:// (# is a comment there)")

T.section("transaction (batch export)")

reset()
local queries = {
    { query = "INSERT INTO a (v) VALUES (?)", values = { 1 } },
    { query = "UPDATE b SET v = ? WHERE id = ?", values = { math.maxinteger, 2 } },
}
local success, partial = driver:transaction(queries)
T.eq(success, true, "a committed batch returns true")
T.eq(partial, false, "never partially committed")
T.eq(Mock.txLog[1][1].sql, "INSERT INTO a (v) VALUES (?)", "queries are sent as { sql, params, n }")
T.eq(Mock.txLog[1][2].n, 2, "each query carries its n")
T.eq(Mock.txLog[1][2].params[1], "9223372036854775807", "big integers are converted in batches too")

reset()
Mock.batchResult = DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint a_v", { index = 2 })
local failed, partially, cause = driver:transaction(queries)
T.eq(failed, false, "a failing query makes the transaction return false")
T.eq(partially, false, "atomic: nothing was committed")
T.eq(cause, "query 2 failed: UNIQUE_VIOLATION: duplicate value on constraint a_v", "cause names the query and code")

reset()
Mock.batchResult = DriverMock.failure("COMMIT_UNKNOWN", "the connection was lost during COMMIT")
T.eq(Driver.errorCode(caught(function() driver:transaction(queries) end)), "COMMIT_UNKNOWN",
    "COMMIT_UNKNOWN is raised, not returned as false")

T.section("Adapter with OrvexDriver")

reset()
local adapter = Adapter.new(Driver.new())
Mock.results[1] = { { id = 1 } }
T.eq(adapter:run("SELECT id FROM t", {}).rows[1].id, 1, "Adapter:run returns the full result")
Mock.batchResult = DriverMock.failure("DEADLOCK", "deadlock detected", { index = 1 })
local adapterOk, adapterPartial, adapterCause = adapter:transaction(queries)
T.eq(adapterOk, false, "Adapter:transaction returns the driver failure")
T.eq(adapterPartial, false, "partiallyCommitted stays false")
T.eq(adapterCause, "query 1 failed: DEADLOCK: deadlock detected", "and passes the cause through")


-- ─── ORM.ready / ORM.dialect ───

local ORM = require("core.orm")

T.section("ORM.dialect")

reset()
T.eq(ORM.dialect(), "mysql", "no convar: mysql")
convars.mysql_connection_string = "postgresql://u:p@db/game"
T.eq(ORM.dialect(), "postgres", "the oxmysql convar is the fallback")
convars.orvex_connection_string = "mariadb://u:p@db/game"
T.eq(ORM.dialect(), "mysql", "orvex_connection_string wins; mariadb:// is the mysql dialect")
convars.orvex_connection_string = "  Postgres://u:p@db/game"
T.eq(ORM.dialect(), "postgres", "the scheme is case-insensitive")
convars.orvex_connection_string = "host=db;user=u;database=game"
T.eq(ORM.dialect(), "mysql", "the oxmysql key=value form is mysql")

T.section("ORM.ready")

reset()
local pings = 0
Mock.pingResult = function()
    pings = pings + 1
    if pings < 3 then return DriverMock.failure("CONNECT_FAILED", "the database server refused the connection") end
    return DriverMock.ok({ latencyMs = 1 })
end
local info = ORM.ready(10000)
T.eq(pings, 3, "ready retries while the database is not reachable yet")
T.eq(info.flavor, "mariadb", "ready returns the driver info")
T.eq(ORM.serverInfo().serverVersion, "11.4.4-MariaDB", "and caches it for the migrations")

reset()
local bridgeAdapter = Adapter.new(Driver.new())
T.eq(bridgeAdapter.dialect.name, "mysql", "an OrvexDriver adapter takes the dialect of the connection string")
ORM.setAdapter(bridgeAdapter)
ORM.ready(10000)
T.eq(bridgeAdapter.dialect.flavor, "mariadb", "ready gives the default adapter the server engine")
T.eq(bridgeAdapter.dialect.serverVersion, "11.4.4-MariaDB", "and the server version (MariaDB DDL)")
convars.orvex_connection_string = "postgres://u:p@db/game"
T.eq(Adapter.new(Driver.new()).dialect.name, "postgres", "a postgres:// connection string gives the postgres dialect")
convars.orvex_connection_string = nil
local customAdapter = Adapter.new({ execute = function() return {} end, scalar = function() return 1 end })
ORM.setAdapter(customAdapter)
ORM.ready(10000)
T.eq(customAdapter.dialect.flavor, nil, "a custom driver's adapter (another connection) does not take the bundled driver's server")

reset()
Mock.pingResult = DriverMock.failure("AUTH_FAILED", "access denied for the configured user")
local authErr = caught(function() ORM.ready(10000) end)
T.eq(Driver.errorCode(authErr), "AUTH_FAILED", "a permanent error is raised at once")

reset()
Mock.pingResult = DriverMock.failure("CONNECT_FAILED", "refused")
local before = clock
local late = caught(function() ORM.ready(2000) end)
T.eq(Driver.errorCode(late), "CONNECT_TIMEOUT", "past timeoutMs, ready raises CONNECT_TIMEOUT")
T.match(tostring(late), "CONNECT_FAILED", "naming the last error code")
T.check(clock - before >= 1750 and clock - before < 4000, "after about timeoutMs (" .. (clock - before) .. " ms)")

-- Lua 5.4: string.format("%d", 2000.5) raises "number has no integer representation".
reset()
Mock.pingResult = DriverMock.failure("CONNECT_FAILED", "refused")
local fractional = caught(function() ORM.ready(2000.5) end)
T.eq(Driver.errorCode(fractional), "CONNECT_TIMEOUT", "a fractional timeoutMs still ends in CONNECT_TIMEOUT")

reset()
Mock.hang.ping = true
local fractionalHang = caught(function() ORM.ready(2000.5) end)
T.eq(Driver.errorCode(fractionalHang), "CONNECT_TIMEOUT", "as does a ping that never answers (its watchdog message formats the deadline)")

reset()
convars.orvex_connection_string = "postgres://u:p@db/game"
local mismatch = caught(function() ORM.ready(1000) end)
T.eq(Driver.errorCode(mismatch), "CONFIG_INVALID", "a dialect that differs from the driver's is refused")
T.match(tostring(mismatch), "restart orvexorm", "the message says to restart orvexorm")

T.section("ORM.ready: timeoutMs")

reset()
local readyPings = 0
Mock.pingResult = function()
    readyPings = readyPings + 1
    return DriverMock.ok({ latencyMs = 1 })
end
T.eq(ORM.ready("5000").flavor, "mariadb", "a numeric string (a GetConvar value) is accepted, as before")
T.eq(ORM.ready(false).flavor, "mariadb", "false takes the default wait, as before")
T.eq(readyPings, 2, "both pinged the driver")
for _, bad in ipairs({ "soon", true, {} }) do
    local badErr = caught(function() ORM.ready(bad) end)
    T.match(tostring(badErr), "%[OrvexORM%] ready: timeoutMs must be a number of milliseconds, got " .. type(bad),
        ("a %s timeoutMs raises an [OrvexORM] error, not a Lua arithmetic error"):format(type(bad)))
end
for _, endless in ipairs({ math.huge, 0 / 0 }) do
    T.match(tostring(caught(function() ORM.ready(endless) end)), "timeoutMs must be a finite number of milliseconds",
        ("ready(%s) says the timeout is not finite"):format(tostring(endless)))
end
T.eq(readyPings, 2, "an invalid timeoutMs sends nothing")

T.section("review fixes: watchdog, limits, batch errors")

--- Runs fn in a coroutine whose awaits yield (a second FiveM thread), so another call can
--- run meanwhile from the main thread.
local function inBackground(fn)
    local background
    local plain = Citizen.Await
    Citizen.Await = function(p)
        if coroutine.running() == background then
            while p._value == nil do coroutine.yield() end
            return p._value
        end
        return plain(p)
    end
    background = coroutine.create(fn)
    coroutine.resume(background)
    return function() Citizen.Await = plain end
end

reset()
convars.orvex_query_timeout = "60000"
Mock.hang.batch = true
Mock.hang.info = true
local manyQueries = {}
for index = 1, 50 do manyQueries[index] = { query = "INSERT INTO t (v) VALUES (?)", values = { index } } end
local restoreAwait = inBackground(function() pcall(driver.batch, driver, manyQueries) end)
local infoStartedAt = clock
local stuckInfo = caught(function() Driver.new():info() end)
restoreAwait()
T.eq(Driver.errorCode(stuckInfo), "DRIVER_UNRESPONSIVE", "a stuck info() is released while a long batch is pending")
T.check(clock - infoStartedAt <= 10000 + 100,
    "at its own deadline, not the batch's (" .. (clock - infoStartedAt) .. " ms)")

reset()
local limited = Driver.new()
Mock.serverInfo = DriverMock.defaultServerInfo()
Mock.serverInfo.limits = { acquireTimeoutMs = 30000, queryTimeoutMs = 2000 }
limited:ready(1000)
Mock.hang.query = true
local limitedStartedAt = clock
caught(function() limited:run("SELECT 1") end)
T.eq(clock - limitedStartedAt, 2000 + 30000 + 5000,
    "the watchdog uses the limits the driver reports (queryTimeout + acquireTimeout + 5 s)")

reset()
convars.orvex_query_timeout = "1000"
convars.orvex_connection_string = "mysql://u:p@db/game?acquireTimeout=40000"
local parsed = Driver.new()
parsed:run("SELECT 1")
Mock.hang.query = true
local parsedStartedAt = clock
caught(function() parsed:run("SELECT 1") end)
T.eq(clock - parsedStartedAt, 1000 + 40000 + 5000,
    "before info(), acquireTimeout is read from the connection string")

reset()
local longSecond = "SELECT * FROM second_table_with_a_long_name WHERE some_column = ? AND another_column = ? ORDER BY id"
Mock.batchResult = DriverMock.failure("QUERY_TIMEOUT", "query timed out after 500 ms", { index = 2 })
local batchTimeout = caught(function()
    driver:batch({ { query = "SELECT 1", values = {} }, { query = longSecond, values = { 1, 2 } } })
end)
T.eq(batchTimeout.message, "query timed out after 500 ms: " .. longSecond:sub(1, 80) .. "...",
    "a batch timeout names the SQL of the query that timed out")

reset()
local okBad, partialBad, causeBad = driver:transaction({
    { query = "INSERT INTO a (v, w) VALUES (?, ?)", values = { 1, { 2 } } },
    { query = "INSERT INTO b (v) VALUES (?)", values = { 3 } },
})
T.eq(okBad, false, "an invalid param makes the transaction return false")
T.eq(partialBad, false, "nothing was sent")
T.match(causeBad, "^query 1 failed: PARAMS_INVALID", "the cause names the query, not the param position")
T.match(causeBad, "params%[2%]", "and the param position in the message")
local _, _, causeNamed = driver:transaction({
    { query = "SELECT 1", values = {} },
    { query = "SELECT @a", values = { a = 1 } },
})
T.match(causeNamed, "^query 2 failed: PARAMS_INVALID", "named params are returned as a failed query too")
T.eq(#Mock.txLog, 0, "no batch reached the driver")

-- Counted, not timed (A-13): every hole read goes through __index, which stops a regression
-- at the first hole instead of looping 2^40 times.
local holesRead = 0
local sparseParams = setmetatable({ [2 ^ 40 // 1] = 1 }, {
    __index = function()
        holesRead = holesRead + 1
        error("a hole was read")
    end,
})
local sparse = caught(function() Driver.ensureBindableParams(sparseParams) end)
T.eq(Driver.errorCode(sparse), "PARAMS_INVALID", "a sparse table with a huge index is refused")
T.eq(holesRead, 0, "at once, without looping over the holes")
T.eq(Driver.errorCode(caught(function() Driver.ensureBindableParams({ [65536] = 1 }) end)), "PARAMS_INVALID",
    "more than 65535 params are refused")
local _, maxN = Driver.ensureBindableParams({ [65535] = 1 })
T.eq(maxN, 65535, "65535 params are allowed")

reset()
for _, bad in ipairs({ "100", 0, -5, 1.5 }) do
    local badTimeout = caught(function() driver:run("SELECT 1", {}, { timeoutMs = bad }) end)
    T.eq(Driver.errorCode(badTimeout), "PARAMS_INVALID", "opts.timeoutMs " .. tostring(bad) .. " is PARAMS_INVALID")
end
T.eq(#Mock.log, 0, "an invalid timeout never reaches the driver")

reset()
convars.orvex_query_timeout = "0"
local hanging = {}
function hanging.query() coroutine.yield(); error("answered after the stop", 0) end
rawset(exports, "orvexorm_dev", hanging)
SetTimeout(50, function()
    for _, handler in ipairs(eventHandlers.onResourceStop or {}) do handler("orvexorm_dev") end
end)
local devStartedAt = clock
local devStopped = caught(function() Driver.new({ resource = "orvexorm_dev" }):run("SELECT 1") end)
rawset(exports, "orvexorm_dev", nil)
T.eq(Driver.errorCode(devStopped), "DRIVER_UNRESPONSIVE", "the stop of the driver's own resource releases its calls")
T.check(clock - devStartedAt < 1000, "at once, whatever the resource is named")

-- The raw text of the exception stays in the message for now (a decision of the maintainer).
reset()
rawset(exports, "orvexorm_boom", { query = function() error("boom", 0) end })
local boom = caught(function() Driver.new({ resource = "orvexorm_boom" }):run("SELECT 1") end)
rawset(exports, "orvexorm_boom", nil)
T.eq(Driver.errorCode(boom), "INTERNAL_ERROR", "an export that raises gives INTERNAL_ERROR")

T.section("boot wait: only an answer of the pool ends it")

--- Time a ping the driver never answers takes to be released.
local function hungPingMs(subject)
    Mock.hang.ping = true
    local startedAt = clock
    caught(function() subject:ping() end)
    return clock - startedAt
end

reset()
Mock.serverInfo = DriverMock.defaultServerInfo()
Mock.serverInfo.ready = false
local coldInfo = Driver.new()
coldInfo:info()
T.eq(hungPingMs(coldInfo), 10000 + 60000 + 5000,
    "info() of a pool not booted yet keeps the boot wait (10 s + orvex_boot_wait_ms + 5 s)")

reset()
local coldStats = Driver.new()
coldStats:stats()
coldStats:randomBytes(16)
T.eq(hungPingMs(coldStats), 10000 + 60000 + 5000, "stats() and randomBytes() keep the boot wait too")

reset()
local bootedInfo = Driver.new()
bootedInfo:info()
T.eq(hungPingMs(bootedInfo), 10000 + 10000 + 5000, "info() of a booted pool ends the boot wait")

T.section("restart of orvexorm: a living consumer forgets what the old driver answered")

local function stopResource(name)
    for _, handler in ipairs(eventHandlers.onResourceStop or {}) do handler(name) end
end

--- Time a query the driver never answers takes to be released.
local function hungQueryMs(subject)
    Mock.hang.query = true
    local startedAt = clock
    caught(function() subject:run("SELECT 1") end)
    return clock - startedAt
end

reset()
local survivor = Driver.new()
Mock.serverInfo = DriverMock.defaultServerInfo()
Mock.serverInfo.limits = { acquireTimeoutMs = 10000, queryTimeoutMs = 60000 }
survivor:ready(1000)
stopResource("orvexorm")
convars.orvex_query_timeout = "180000"
T.eq(hungQueryMs(survivor), 180000 + 60000 + 5000,
    "after a restart, the convars and the boot wait apply again (not the old limits)")

reset()
local answeredBefore = Driver.new()
answeredBefore:run("SELECT 1")
stopResource("orvexorm")
convars.orvex_query_timeout = "180000"
T.eq(hungQueryMs(answeredBefore), 180000 + 60000 + 5000, "a driver that answered before the restart waits for the boot again")

reset()
local otherStopped = Driver.new()
otherStopped:run("SELECT 1")
stopResource("another_resource")
convars.orvex_query_timeout = "1000"
T.eq(hungQueryMs(otherStopped), 1000 + 10000 + 5000, "the stop of another resource keeps what the driver answered")

reset()
local spoofedStop = Driver.new()
spoofedStop:run("SELECT 1")
GetInvokingResource = function() return "evil" end
stopResource("orvexorm")
GetInvokingResource = savedInvoking
convars.orvex_query_timeout = "1000"
T.eq(hungQueryMs(spoofedStop), 1000 + 10000 + 5000, "a stop raised by another resource is not a restart")

T.section("randomBytes")

reset()
local rng = Driver.new()
T.eq(rng:randomBytes(16), ("a5"):rep(16), "randomBytes returns the hex the export answers")
T.eq(Mock.calls[1][2], 16, "the byte count reaches the export")
for _, bad in ipairs({ 0, -1, 1.5, "16" }) do
    T.eq(Driver.errorCode(caught(function() rng:randomBytes(bad) end)), "PARAMS_INVALID",
        "byteCount " .. tostring(bad) .. " is PARAMS_INVALID")
end
T.eq(#Mock.calls, 1, "an invalid byteCount never reaches the driver")
Mock.randomBytesResult = DriverMock.failure("PARAMS_INVALID", "randomBytes count must be an integer in [1, 4096]")
T.eq(Driver.errorCode(caught(function() rng:randomBytes(4097) end)), "PARAMS_INVALID",
    "a failed envelope is raised as a typed error")

T.section("queryLog (Studio)")

reset()
local logged = Driver.new()
T.eq(logged:queryLog("start", 1800000).active, true, "queryLog start answers the log, now active")
T.eq(Mock.calls[1][2], "start", "the command reaches the export")
T.eq(Mock.calls[1][3], 1800000, "the lifetime reaches the export")
T.eq(logged:queryLog("read").capacity, 500, "queryLog read answers the log")
T.eq(logged:queryLog("stop").active, false, "queryLog stop answers the log, now off")
Mock.queryLogResult = DriverMock.failure("PERMISSION_DENIED", "only the resource that runs the driver can use the query log")
T.eq(Driver.errorCode(caught(function() logged:queryLog("read") end)), "PERMISSION_DENIED",
    "a refused queryLog is raised as a typed error")
Mock.queryLogResult = nil
Mock.outsideThread = true
T.eq(logged:queryLog("read").active, false, "queryLog answers outside a thread: it never waits for the pool")
Mock.outsideThread = nil

T.section("Interactive sessions under the watchdog")

require("database.driver_session")

reset()
convars.orvex_transaction_timeout = "2000"
local sessionDriver = Driver.new()
local sid = sessionDriver:begin()
Mock.hang.sessionQuery = true
local sessionStart = clock
local hung = caught(function() sessionDriver:sessionQuery(sid, "SELECT 1") end)
T.eq(Driver.errorCode(hung), "DRIVER_UNRESPONSIVE", "a session query the driver never answers releases the thread")
T.check(clock - sessionStart >= 2000 + 5000 + 5000 and clock - sessionStart < 60000,
    "its deadline is the transaction timeout + cancel grace + 5 s, not the pool wait")

reset()
ORM.setAdapter(Adapter.new(Driver.new()))
Mock.hang.commit = true
local unknown = caught(function() ORM.interactive(function() end) end)
T.eq(Driver.errorCode(unknown), "COMMIT_UNKNOWN", "an unanswered COMMIT is raised as COMMIT_UNKNOWN")

-- A batch inside a session returns the typed error as its 4th value, like Driver:transaction
-- (ADR 0010, A-09): createMany and createWith raise the same code in ORM.interactive.
reset()
local batchSessionDriver = Driver.new()
local batchSession = batchSessionDriver:session(batchSessionDriver:begin(), { open = true })
Mock.results[2] = DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint b_v")
local sessionOk, sessionPartial, sessionCause, sessionErr = batchSession:transaction({
    { query = "INSERT INTO a (v) VALUES (?)", values = { 1 } },
    { query = "INSERT INTO b (v) VALUES (?)", values = { 2 } },
})
T.eq(sessionOk, false, "a failed query in a session batch returns false")
T.eq(sessionPartial, false, "partiallyCommitted stays false")
T.eq(sessionCause, "query 2 failed: UNIQUE_VIOLATION: duplicate value on constraint b_v",
    "the cause names the query and the code")
T.eq(Driver.errorCode(sessionErr), "UNIQUE_VIOLATION", "the 4th value is the typed error")

T.section("Result stays reachable")
T.eq(Driver.binary("x").__orvex_b64, Result.binary("x").__orvex_b64, "Driver.binary is Result.binary")

T.finish()
