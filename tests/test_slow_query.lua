-- tests/test_slow_query.lua
-- Slow query log of the adapter (plan 2.0, J12): orvex_slow_query_ms, an 80-character
-- excerpt of the SQL, never a param; and no dbMessage in any log line.
-- Run: sh scripts/lua-tests.sh tests/test_slow_query.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local Adapter = require("database.adapter")
local Logger = require("utils.logger")

local PARAM_SENTINEL = "s3ntinel-param-value"
local DB_MESSAGE_SENTINEL = "Duplicate entry 's3ntinel-db-message'"

local lines = {}
Logger.setSink(function(line) lines[#lines + 1] = line end)

-- ─── FiveM doubles: a game timer the driver advances, the convar ───

local clock = 0
local convars = {}
local convarReads = 0
_G.GetGameTimer = function() return clock end
_G.GetConvarInt = function(name, default)
    convarReads = convarReads + 1
    local value = convars[name]
    if value == nil then return default end
    return value
end

-- The adapter reads orvex_slow_query_ms at most once per second of os.time().
local seconds = 0
---@diagnostic disable-next-line: duplicate-set-field
os.time = function() return seconds end -- luacheck: ignore 122

--- Sets the convar and lets a second pass, so the adapter reads it again.
local function setThreshold(value)
    convars.orvex_slow_query_ms = value
    seconds = seconds + 1
end

--- Driver whose every call takes `elapsed` ms of game time; fails when `failing` is set.
local function timedDriver(elapsed, failing)
    local driver = {}
    local function work()
        clock = clock + elapsed
        if failing then error(failing, 0) end
    end
    function driver:run() work(); return { rows = {}, affectedRows = 0 } end
    function driver:execute() work(); return {} end
    function driver:scalar() work(); return 1 end
    function driver:transaction() work(); return true, false end
    return driver
end

local function contains(haystack, needle) return haystack:find(needle, 1, true) ~= nil end

local function slowLines()
    local found = {}
    for _, line in ipairs(lines) do
        if contains(line, "slow query") then found[#found + 1] = line end
    end
    return found
end

local LONG_SQL = "SELECT `id`, `name`, `money`, `identifier`, `created_at` FROM `players` "
    .. "WHERE `identifier` = ? AND `money` > ? ORDER BY `id` LIMIT 50"

T.section("slow query: disabled by default")

lines = {}
setThreshold(nil)
Adapter.new(timedDriver(5000)):run(LONG_SQL, { PARAM_SENTINEL, 10 })
T.eq(#slowLines(), 0, "no slow query line without orvex_slow_query_ms")

setThreshold(0)
Adapter.new(timedDriver(5000)):run(LONG_SQL, { PARAM_SENTINEL, 10 })
T.eq(#slowLines(), 0, "orvex_slow_query_ms 0 keeps the log off")

T.section("slow query: threshold")

setThreshold(200)
lines = {}
Adapter.new(timedDriver(199)):run(LONG_SQL, { PARAM_SENTINEL, 10 })
T.eq(#slowLines(), 0, "a query under the threshold is not logged")

lines = {}
Adapter.new(timedDriver(200)):run(LONG_SQL, { PARAM_SENTINEL, 10 })
local slow = slowLines()
T.eq(#slow, 1, "a query reaching the threshold is logged once")
local line = slow[1] or ""
T.check(contains(line, '"level":"warn"'), "the line is a warning")
T.check(contains(line, '"durationMs":200'), "the line gives the duration")
T.check(contains(line, '"thresholdMs":200'), "the line gives the threshold")
T.check(contains(line, LONG_SQL:sub(1, 80)), "the line holds the first 80 characters of the SQL")
T.check(not contains(line, LONG_SQL:sub(1, 81)), "the excerpt stops at 80 characters")
T.check(not contains(line, PARAM_SENTINEL), "no param reaches the line")
T.check(not contains(line, "parameterCount"), "not even the param list")

T.section("slow query: every adapter entry point")

local adapter = Adapter.new(timedDriver(300))
lines = {}
adapter:execute("SELECT 1", { PARAM_SENTINEL })
adapter:scalar("SELECT 2", { PARAM_SENTINEL })
adapter:transaction({ { query = "UPDATE a SET v = ?", values = { PARAM_SENTINEL } },
    { query = "UPDATE b SET v = ?", values = { PARAM_SENTINEL } } })
slow = slowLines()
T.eq(#slow, 3, "execute, scalar and transaction are timed")
T.check(contains(slow[3] or "", '"queries":2'), "a transaction line counts its queries")
T.check(contains(slow[3] or "", "UPDATE a SET v = ?"), "a transaction line quotes its first query")
for _, slowLine in ipairs(slow) do
    T.check(not contains(slowLine, PARAM_SENTINEL), "no param in " .. slowLine:sub(1, 40))
end

T.section("slow query: whitespace and failures")

lines = {}
Adapter.new(timedDriver(300)):run("SELECT\n\t  1\n  FROM   dual", {})
T.check(contains(slowLines()[1] or "", '"sql":"SELECT 1 FROM dual"'), "runs of whitespace collapse to one space")

lines = {}
local failure = setmetatable({ code = "UNIQUE_VIOLATION", message = "duplicate key", dbMessage = DB_MESSAGE_SENTINEL },
    { __tostring = function(err) return "[OrvexORM] " .. err.code .. ": " .. err.message end })
local ok, raised = pcall(function() Adapter.new(timedDriver(300, failure)):run("INSERT INTO t VALUES (?)", {}) end)
T.check(not ok and raised == failure, "a failing query raises the driver error unchanged")
slow = slowLines()
T.eq(#slow, 1, "a failing slow query is logged too")
T.check(contains(slow[1] or "", '"failed":true'), "the line says the query failed")
T.check(not contains(slow[1] or "", DB_MESSAGE_SENTINEL), "the line never holds the server text")

T.section("slow query: credential literals of raw SQL")

lines = {}
Adapter.new(timedDriver(300)):run("ALTER USER app IDENTIFIED BY 'TopSecret1'", {})
Adapter.new(timedDriver(300)):run("CREATE ROLE app LOGIN PASSWORD 'TopSecret2'", {})
slow = slowLines()
T.eq(#slow, 2, "both statements are logged")
for _, slowLine in ipairs(slow) do
    T.check(not contains(slowLine, "TopSecret"), "the literal is masked: " .. slowLine:sub(1, 120))
end

T.section("slow query: the convar is read at most once per second")

convarReads = 0
local cached = Adapter.new(timedDriver(1))
for _ = 1, 50 do cached:run("SELECT 1", {}) end
T.eq(convarReads, 0, "statements within the same second do not read the convar again")
lines = {}
convars.orvex_slow_query_ms = 1
cached:run("SELECT 1", {})
T.eq(#slowLines(), 0, "a change waits for the next second")
seconds = seconds + 1
cached:run("SELECT 1", {})
T.eq(convarReads, 1, "the next second reads it once")
T.eq(#slowLines(), 1, "and the new threshold applies")
setThreshold(200)

T.section("slow query: a refused transaction raises the same error")

local function refusal()
    local _, err = pcall(function()
        Adapter.new({ execute = function() end, scalar = function() end }):transaction({ { query = "SELECT 1" } })
    end)
    return err
end
setThreshold(0)
local withoutLog = refusal()
setThreshold(200)
local withLog = refusal()
T.check(type(withoutLog) == "string" and withoutLog:find("allowNonAtomicTransactions", 1, true) ~= nil,
    "the refusal names the opt-in")
T.eq(withLog, withoutLog, "the message does not depend on orvex_slow_query_ms")

T.section("slow query: resource and time split")

local Driver = require("database.driver")
require("database.driver_session")

--- Driver whose run takes `elapsed` ms of game time and reports the given split.
local function splitDriver(elapsed, durationMs, waitMs)
    local driver = {}
    function driver:run()
        clock = clock + elapsed
        return { rows = {}, affectedRows = 0, durationMs = durationMs, waitMs = waitMs }
    end
    function driver:execute() clock = clock + elapsed; return {} end
    function driver:scalar() clock = clock + elapsed; return 1 end
    return driver
end

--- Value of a numeric field of a JSON line, as written.
local function field(text, name) return text:match('"' .. name .. '":([^,}]+)') end

_G.GetCurrentResourceName = function() return "my_shop" end
lines = {}
Adapter.new(splitDriver(300, 120.25, 30)):run("SELECT * FROM shops WHERE id = ?", { PARAM_SENTINEL })
line = slowLines()[1] or ""
T.check(contains(line, '"resource":"my_shop"'), "the line names the calling resource")
T.eq(field(line, "durationMs"), "300", "durationMs stays the wall time")
T.eq(field(line, "dbMs"), "120.3", "dbMs is the driver's durationMs, to 0.1 ms")
T.eq(field(line, "poolWaitMs"), "30", "poolWaitMs is the driver's waitMs")
T.eq(field(line, "bridgeMs"), "149.8", "bridgeMs is what the wall time leaves")
T.check(not contains(line, PARAM_SENTINEL), "still no param")

lines = {}
Adapter.new(splitDriver(300, 450, 10)):run("SELECT 1", {})
T.eq(field(slowLines()[1] or "", "bridgeMs"), "0", "bridgeMs never goes below 0")

lines = {}
Adapter.new(splitDriver(150, 20, 5)):run("SELECT 1", {})
T.eq(#slowLines(), 0, "the threshold applies to the wall time, not to dbMs + poolWaitMs")

lines = {}
local plain = splitDriver(300)
plain:run("SELECT 1", {})
Adapter.new(plain):run("SELECT 1", {})
Adapter.new(plain):execute("SELECT 1", {})
slow = slowLines()
T.eq(#slow, 2, "a driver without the split is still logged")
for _, slowLine in ipairs(slow) do
    T.check(field(slowLine, "dbMs") == nil and field(slowLine, "poolWaitMs") == nil
        and field(slowLine, "bridgeMs") == nil, "no split without the driver's timings: " .. slowLine:sub(1, 60))
end

_G.GetCurrentResourceName = nil
lines = {}
Adapter.new(splitDriver(300, 1, 1)):run("SELECT 1", {})
T.check(not contains(slowLines()[1] or "", '"resource"'), "no resource field outside FiveM")
_G.GetCurrentResourceName = function() return "my_shop" end

T.section("slow query: split through OrvexDriver")

--- OrvexDriver whose bridge takes `elapsed` ms and answers `wire` (or raises `failure`).
local function orvexDriver(elapsed, wire, failure)
    local driver = Driver.new()
    driver._call = function()
        clock = clock + elapsed
        if failure then error(failure, 0) end
        return wire
    end
    return driver
end

local queryWire = { rows = {}, columns = { "id" }, affectedRows = 0, durationMs = 80, waitMs = 20 }
local orvex = Adapter.new(orvexDriver(300, queryWire))
lines = {}
orvex:execute("SELECT id FROM t", {})
orvex:scalar("SELECT id FROM t", {})
slow = slowLines()
T.eq(#slow, 2, "execute and scalar are logged")
for _, slowLine in ipairs(slow) do
    T.eq(field(slowLine, "dbMs"), "80", "execute and scalar carry dbMs")
    T.eq(field(slowLine, "poolWaitMs"), "20", "and poolWaitMs")
    T.eq(field(slowLine, "bridgeMs"), "200", "and bridgeMs")
end

local batchWire = { results = {
    { rows = {}, affectedRows = 1, durationMs = 50, waitMs = 10 },
    { rows = {}, affectedRows = 1, durationMs = 70, waitMs = 10 },
} }
lines = {}
Adapter.new(orvexDriver(300, batchWire)):transaction({ { query = "UPDATE a SET v = ?", values = { 1 } },
    { query = "UPDATE b SET v = ?", values = { 2 } } })
line = slowLines()[1] or ""
T.eq(field(line, "dbMs"), "120", "a transaction adds the durationMs of its queries")
T.eq(field(line, "poolWaitMs"), "10", "its pool wait is counted once")
T.eq(field(line, "bridgeMs"), "170", "bridgeMs is what is left of the wall time")

local reused = orvexDriver(300, queryWire)
setThreshold(0)
Adapter.new(reused):run("SELECT 1", {})
setThreshold(200)
reused._call = function()
    clock = clock + 300
    error(Driver.newError("QUERY_FAILED", "boom"), 0)
end
lines = {}
pcall(function() Adapter.new(reused):run("SELECT 1", {}) end)
line = slowLines()[1] or ""
T.check(contains(line, '"failed":true'), "the failed query is logged")
T.eq(field(line, "dbMs"), nil, "a failed query never reuses the timings of an earlier one")

local sessionParent = orvexDriver(300, queryWire)
lines = {}
Adapter.new(sessionParent:session("s1", { open = true })):run("SELECT 1", {})
line = slowLines()[1] or ""
T.eq(#slowLines(), 1, "a statement of an interactive transaction is logged")
T.eq(field(line, "dbMs"), nil, "without the split: a session has no pool wait to tell apart")
T.check(contains(line, '"resource":"my_shop"'), "but with its resource")
_G.GetCurrentResourceName = nil

T.section("logs never carry dbMessage")

lines = {}
Logger.warn("[OrvexORM] transaction commit failed", { cause = failure, code = failure.code })
Logger.error("boom", { nested = { err = failure } })
for _, emitted in ipairs(lines) do
    T.check(not contains(emitted, DB_MESSAGE_SENTINEL), "dbMessage is dropped: " .. emitted:sub(1, 60))
end
T.check(contains(lines[1] or "", "UNIQUE_VIOLATION"), "the code of the error stays in the line")
T.eq(failure.dbMessage, DB_MESSAGE_SENTINEL, "the error itself keeps its dbMessage")

T.finish()
