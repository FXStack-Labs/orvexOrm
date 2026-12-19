-- tests/test_error_event.lua
-- The orvexorm:error event: a statement that fails with a typed error raises the local
-- event with code, resource, durationMs and retryable only (never the SQL, a param, the
-- message or dbMessage); orvex_error_events turns it off. And Logger.setSink receives the
-- fields of the console line.
-- Run: sh scripts/lua-tests.sh tests/test_error_event.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")

local Adapter = require("database.adapter")
local Driver = require("database.driver")
local Logger = require("utils.logger")
local ORM = require("core.orm")

local PARAM_SENTINEL = "s3ntinel-param-value"
local DB_MESSAGE_SENTINEL = "Duplicate entry 's3ntinel-db-message'"
local SQL_SENTINEL = "INSERT INTO s3ntinel_table (v) VALUES (?)"

Logger.setSink(function() end)

-- ─── FiveM doubles ────────────────────────────────────────────────

local clock = 0
local convars = {}
local convarReads = 0
local triggered = {}
_G.GetGameTimer = function() return clock end
_G.GetConvar = function(name, default)
    convarReads = convarReads + 1
    local value = convars[name]
    if value == nil then return default end
    return value
end
_G.GetCurrentResourceName = function() return "my_shop" end
_G.TriggerEvent = function(name, payload) triggered[#triggered + 1] = { name = name, payload = payload } end

local seconds = 0
---@diagnostic disable-next-line: duplicate-set-field
os.time = function() return seconds end -- luacheck: ignore 122

local function setEvents(value)
    convars.orvex_error_events = value
    seconds = seconds + 1
end

local function typedError(code, retryable)
    return Driver.newError(code, "statement failed on s3ntinel_table", {
        dbMessage = DB_MESSAGE_SENTINEL, sqlState = "23000", dbCode = 1062, retryable = retryable,
    })
end

--- Driver whose every call takes `elapsed` ms of game time, then raises `failure` when set.
local function failingDriver(elapsed, failure)
    local driver = {}
    local function work()
        clock = clock + elapsed
        if failure then error(failure, 0) end
    end
    function driver:run() work(); return { rows = {}, affectedRows = 0 } end
    function driver:execute() work(); return {} end
    function driver:scalar() work(); return 1 end
    return driver
end

local function keysOf(payload)
    local keys = {}
    for key in pairs(payload) do keys[#keys + 1] = key end
    table.sort(keys)
    return table.concat(keys, ",")
end

--- Every string the payload holds, joined: no sentinel may appear in it.
local function textOf(payload)
    local parts = {}
    for key, value in pairs(payload) do parts[#parts + 1] = tostring(key) .. "=" .. tostring(value) end
    return table.concat(parts, " ")
end

local function contains(haystack, needle) return haystack:find(needle, 1, true) ~= nil end

T.section("orvexorm:error: a failing statement")

triggered = {}
local failure = typedError("UNIQUE_VIOLATION", false)
local ok, raised = pcall(function()
    Adapter.new(failingDriver(42, failure)):run(SQL_SENTINEL, { PARAM_SENTINEL })
end)
T.check(not ok and raised == failure, "the error reaches the caller unchanged")
T.eq(#triggered, 1, "one event per failed statement")
local event = triggered[1] or { payload = {} }
T.eq(event.name, "orvexorm:error", "the event is orvexorm:error")
T.eq(keysOf(event.payload), "code,durationMs,resource,retryable", "the payload carries four fields only")
T.eq(event.payload.code, "UNIQUE_VIOLATION", "code")
T.eq(event.payload.resource, "my_shop", "the resource that sent the statement")
T.eq(event.payload.durationMs, 42, "the wall time of the statement")
T.eq(event.payload.retryable, false, "retryable")
local text = textOf(event.payload)
T.check(not contains(text, DB_MESSAGE_SENTINEL), "no dbMessage")
T.check(not contains(text, PARAM_SENTINEL), "no param")
T.check(not contains(text, "s3ntinel_table"), "neither the SQL nor the message")

triggered = {}
pcall(function() Adapter.new(failingDriver(5, typedError("DEADLOCK", true))):execute("SELECT 1", {}) end)
pcall(function() Adapter.new(failingDriver(5, typedError("QUERY_TIMEOUT", true))):scalar("SELECT 1", {}) end)
T.eq(#triggered, 2, "execute and scalar report too")
T.eq(triggered[1] and triggered[1].payload.retryable, true, "a retryable error says so")
T.eq(triggered[2] and triggered[2].payload.code, "QUERY_TIMEOUT", "each event has its own code")

T.section("orvexorm:error: what does not report")

triggered = {}
Adapter.new(failingDriver(5)):run("SELECT 1", {})
T.eq(#triggered, 0, "a statement that succeeds raises no event")

ok, raised = pcall(function() Adapter.new(failingDriver(5, "plain failure")):run("SELECT 1", {}) end)
T.check(not ok and raised == "plain failure", "an untyped error still reaches the caller")
T.eq(#triggered, 0, "an error without a code raises no event")

_G.GetCurrentResourceName = nil
pcall(function() Adapter.new(failingDriver(5, typedError("SYNTAX_ERROR"))):run("SELEC 1", {}) end)
T.eq(triggered[1] and triggered[1].payload.resource, nil, "no resource field outside FiveM")
T.eq(triggered[1] and triggered[1].payload.code, "SYNTAX_ERROR", "but the event still leaves")
_G.GetCurrentResourceName = function() return "my_shop" end

T.section("orvexorm:error: batch transactions")

local batchDriver = failingDriver(0)
function batchDriver:transaction()
    clock = clock + 7
    return false, false, "query 2 failed: FOREIGN_KEY_VIOLATION: no parent", typedError("FOREIGN_KEY_VIOLATION")
end
triggered = {}
local success = Adapter.new(batchDriver):transaction({ { query = "UPDATE a SET v = ?", values = { PARAM_SENTINEL } } })
T.eq(success, false, "the transaction still returns false")
T.eq(#triggered, 1, "a failed batch reports its typed error")
T.eq(triggered[1] and triggered[1].payload.code, "FOREIGN_KEY_VIOLATION", "with its code")
T.eq(triggered[1] and triggered[1].payload.durationMs, 7, "and the time of the batch")

function batchDriver:transaction() return true, false end
triggered = {}
Adapter.new(batchDriver):transaction({ { query = "UPDATE a SET v = 1" } })
T.eq(#triggered, 0, "a committed batch raises no event")

-- A custom driver without :transaction, run query by query (allowNonAtomicTransactions).
local nonAtomicFailure = typedError("DEADLOCK", true)
local nonAtomic = failingDriver(0)
local nonAtomicCalls = 0
function nonAtomic:scalar()
    nonAtomicCalls = nonAtomicCalls + 1
    clock = clock + 3
    if nonAtomicCalls == 2 then error(nonAtomicFailure, 0) end
    return 1
end
triggered = {}
local nonAtomicResults = table.pack(Adapter.new(nonAtomic, { allowNonAtomicTransactions = true }):transaction({
    { query = "UPDATE a SET v = 1", values = {} }, { query = "UPDATE b SET v = 2", values = {} },
}))
T.eq(nonAtomicResults[1], false, "the non-atomic fallback returns false on a failing query")
T.eq(nonAtomicResults[2], true, "partially committed")
T.eq(nonAtomicResults[4], nonAtomicFailure, "and the typed error 4th, as driver:transaction does")
T.eq(#triggered, 1, "the non-atomic fallback reports the typed error")
T.eq(triggered[1] and triggered[1].payload.code, "DEADLOCK", "with its code")

T.section("orvexorm:error: the convar")

convarReads = 0
setEvents("false")
triggered = {}
pcall(function() Adapter.new(failingDriver(5, typedError("DB_ERROR"))):run("SELECT 1", {}) end)
T.eq(#triggered, 0, "orvex_error_events false turns the event off")
setEvents("0")
pcall(function() Adapter.new(failingDriver(5, typedError("DB_ERROR"))):run("SELECT 1", {}) end)
T.eq(#triggered, 0, "0 turns it off too")
setEvents(" FALSE ")
pcall(function() Adapter.new(failingDriver(5, typedError("DB_ERROR"))):run("SELECT 1", {}) end)
T.eq(#triggered, 0, "the value is read without regard to case or spaces")
setEvents("true")
pcall(function() Adapter.new(failingDriver(5, typedError("DB_ERROR"))):run("SELECT 1", {}) end)
T.eq(#triggered, 1, "true turns it back on")
setEvents(nil)
pcall(function() Adapter.new(failingDriver(5, typedError("DB_ERROR"))):run("SELECT 1", {}) end)
T.eq(#triggered, 2, "on by default")

convarReads = 0
for _ = 1, 20 do pcall(function() Adapter.new(failingDriver(1, typedError("DB_ERROR"))):run("SELECT 1", {}) end) end
T.eq(convarReads, 0, "within the same second the convar is not read again")

T.section("orvexorm:error: a broken subscriber")

_G.TriggerEvent = function() error("subscriber crashed", 0) end
ok, raised = pcall(function() Adapter.new(failingDriver(5, failure)):run("SELECT 1", {}) end)
T.check(not ok and raised == failure, "the caller still gets its own error")
_G.TriggerEvent = nil
ok, raised = pcall(function() Adapter.new(failingDriver(5, failure)):run("SELECT 1", {}) end)
T.check(not ok and raised == failure, "no TriggerEvent (outside FiveM): nothing breaks")
_G.TriggerEvent = function(name, payload) triggered[#triggered + 1] = { name = name, payload = payload } end

T.section("orvexorm:error: interactive transactions")

Mock.reset()
triggered = {}
Mock.beginResult = DriverMock.failure("POOL_TIMEOUT", "no free connection", { retryable = true })
ok = ORM.interactive(function() end)
T.eq(ok, false, "a refused BEGIN still returns false")
T.eq(triggered[1] and triggered[1].payload.code, "POOL_TIMEOUT", "a failed BEGIN reports")
T.eq(triggered[1] and triggered[1].payload.retryable, true, "with retryable")

Mock.reset()
triggered = {}
Mock.commitResult = DriverMock.failure("COMMIT_UNKNOWN", "the connection was lost during COMMIT")
pcall(ORM.interactive, function() end)
T.eq(#triggered, 1, "a failed COMMIT reports once")
T.eq(triggered[1] and triggered[1].payload.code, "COMMIT_UNKNOWN", "with its code")

Mock.reset()
triggered = {}
Mock.results[1] = DriverMock.failure("UNIQUE_VIOLATION", "duplicate key", { dbMessage = DB_MESSAGE_SENTINEL })
ok = ORM.interactive(function(tx) tx:query("INSERT INTO t (v) VALUES (?)", { PARAM_SENTINEL }) end)
T.eq(ok, false, "a failed statement rolls the transaction back")
T.eq(triggered[1] and triggered[1].payload.code, "UNIQUE_VIOLATION", "the failed statement of the session reports")
T.check(not contains(textOf(triggered[1] and triggered[1].payload or {}), DB_MESSAGE_SENTINEL), "still no dbMessage")

Mock.reset()
triggered = {}
ORM.interactive(function(tx) tx:query("SELECT 1", {}) end)
T.eq(#triggered, 0, "a committed interactive transaction raises no event")

T.section("Logger.setSink: the fields of the console line")

local sunk = {}
Logger.setSink(function(line, fields) sunk[#sunk + 1] = { line = line, fields = fields } end)
Logger.warn("[OrvexORM] something happened", { code = "DB_ERROR", resource = "my_shop", dbMessage = DB_MESSAGE_SENTINEL })
local entry = sunk[1] or { line = "", fields = {} }
T.eq(keysOf(entry.fields), "code,level,message,resource,service,timestamp", "the sink gets every field of the line")
T.eq(entry.fields.message, "[OrvexORM] something happened", "message")
T.eq(entry.fields.level, "warn", "level")
T.check(contains(entry.line, '"code":"DB_ERROR"') and contains(entry.line, '"resource":"my_shop"'),
    "the line holds the same fields")
T.check(not contains(entry.line, DB_MESSAGE_SENTINEL) and entry.fields.dbMessage == nil,
    "dbMessage is dropped from both")

local printed = {}
local realPrint = print
_G.print = function(line) printed[#printed + 1] = line end
Logger.setSink(function() error("sink crashed", 0) end)
Logger.warn("[OrvexORM] fallback")
Logger.setSink(nil)
Logger.warn("[OrvexORM] console")
_G.print = realPrint
T.eq(#printed, 2, "a failing sink falls back to the console, and setSink(nil) restores it")
T.check(contains(printed[1] or "", "fallback"), "the line the sink dropped is printed")

T.finish()
