-- tests/test_studio_query_log.lua
-- The Studio query log: started in the driver with a Studio session and stopped with it,
-- served on GET /api/queries behind the Studio token, its SQL masked and cut to 300
-- characters, never a param.
-- Run: sh scripts/lua-tests.sh tests/test_studio_query_log.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local handler, studioCommand
local configuredToken = "f3a9c1d27b4e8f60a5d3c9e1b7f2046a8d5c3e9f1a7b6d4c2e0f8a9b3c5d7e1f"
local convars = { orvex_studio_token = configuredToken }

function SetHttpHandler(callback) handler = callback end
function RegisterCommand(_, callback) studioCommand = callback end
function GetConvar(name, default)
    if convars[name] ~= nil then return tostring(convars[name]) end
    return default
end
function GetConvarInt(name, default) return tonumber(convars[name]) or default end
function GetCurrentResourceName() return "orvexorm" end
function GetResourcePath() return "." end
Citizen = { CreateThread = function(fn) fn() end }

json = require("tests.support.json")

local Dialect = require("database.dialect")

-- ─── Driver double: the queryLog export of the bundled driver ───

local SECRET = "Pa55-S3cret"
local driverCalls = {}
local driverLog = { active = false, entries = {} }
local fakeDriver = {}
function fakeDriver.queryLog(_, command, lifetimeMs)
    driverCalls[#driverCalls + 1] = { command = command, lifetimeMs = lifetimeMs }
    if command == "start" then driverLog = { active = true, entries = {} } end
    if command == "stop" then driverLog = { active = false, entries = {} } end
    return { active = driverLog.active, capacity = 500, entries = driverLog.entries }
end
function fakeDriver.randomBytes(_, count) return ("5a"):rep(count) end

local adapter = { dialect = Dialect.get("mysql"), driver = fakeDriver }
OrvexORM = { getAdapter = function() return adapter end }

local Logger = require("utils.logger")
Logger.setSink(function() end)
require("lib.studio")

-- ─── HTTP and console helpers ───

local AUTH = { ["x-studio-token"] = configuredToken, Host = "localhost:30120" }

local function request(path, headers)
    local response = {}
    handler({
        path = path, method = "GET", headers = headers or { Host = "localhost:30120" },
        address = "127.0.0.1:30120",
        setDataHandler = function() end, setCancelHandler = function() end,
    }, {
        writeHead = function(status, responseHeaders) response.status, response.headers = status, responseHeaders end,
        send = function(body) response.body = body end,
    })
    return response
end

-- luacheck: push ignore 121
local realPrint = print
local function quietly(action)
    print = function() end
    local ok, err = pcall(action)
    print = realPrint
    if not ok then error(err, 0) end
end
-- luacheck: pop

local function command(args) quietly(function() studioCommand(0, args) end) end

local function lastCall() return driverCalls[#driverCalls] end

-- ─── Lifetime ───

T.section("Studio query log: started and stopped with the Studio session")

command({})
T.eq(lastCall() and lastCall().command, "start", "orvexstudio starts the driver's query log")
T.eq(lastCall() and lastCall().lifetimeMs, 1800000, "with the lifetime of the Studio token (30 minutes)")

command({ "stop" })
T.eq(lastCall() and lastCall().command, "stop", "orvexstudio stop stops the query log")
T.eq(driverLog.active, false, "the driver's log is off once the Studio stopped")

-- ─── The route ───

T.section("Studio query log: GET /api/queries")

command({})
convars.orvex_slow_query_ms = 150
local longSql = "SELECT " .. string.rep("col, ", 100) .. "id FROM users WHERE id = ?"
driverLog.entries = {
    { at = 1700000000500, resource = "es_extended", sql = "ALTER USER app IDENTIFIED BY '" .. SECRET .. "'",
      durationMs = 212.4, rows = 0, affectedRows = 0 },
    { at = 1700000000000, resource = "qbx_core", sql = longSql, durationMs = 3.1, rows = 12 },
    { at = 1699999999000, resource = "shop", sql = "INSERT INTO t VALUES (?)", durationMs = 1.2, error = "UNIQUE_VIOLATION" },
}

local refused = request("/api/queries")
T.eq(refused.status, 403, "without the Studio token the query log is refused")

local response = request("/api/queries", AUTH)
T.eq(response.status, 200, "with the token the query log answers")
local payload = json.decode(response.body or "{}")
T.eq(payload.available, true, "the bundled driver keeps a query log")
T.eq(payload.active, true, "the log runs while the Studio session runs")
T.eq(payload.capacity, 500, "the page is told how many entries the driver keeps")
T.eq(payload.slowQueryMs, 150, "the page is told the slow query threshold (orvex_slow_query_ms)")
T.eq(#payload.entries, 3, "every entry is served, newest first")
local first = payload.entries[1] or {}
T.eq(first.resource, "es_extended", "an entry names its resource")
T.eq(first.durationMs, 212.4, "an entry keeps its duration")
T.eq(first.at, 1700000000500, "an entry keeps its time")
T.check(not (response.body or ""):find(SECRET, 1, true), "a credential literal of the SQL is masked")
local second = payload.entries[2] or {}
T.eq(second.rows, 12, "an entry keeps its row count")
T.eq(utf8.len(second.sql or ""), 303, "the SQL is cut to 300 characters (and '...')")
T.eq((payload.entries[3] or {}).error, "UNIQUE_VIOLATION", "a failed entry keeps its stable code")

convars.orvex_slow_query_ms = nil
T.eq(json.decode(request("/api/queries", AUTH).body).slowQueryMs, 0, "no threshold: 0")

-- ─── A driver without a query log ───

T.section("Studio query log: a custom driver")

adapter = { dialect = Dialect.get("mysql"), driver = {} }
local custom = json.decode(request("/api/queries", AUTH).body or "{}")
T.eq(custom.available, false, "a driver without queryLog answers available = false")
T.eq(#(custom.entries or {}), 0, "and no entry")
command({ "stop" })
command({})
T.check(true, "a custom driver does not keep the Studio from starting or stopping")
adapter = { dialect = Dialect.get("mysql"), driver = fakeDriver }

-- ─── Expiry ───

T.section("Studio query log: the session expires")

command({ "stop" })
command({})
local realTime = os.time
local now = realTime()
os.time = function() return now + 1801 end -- luacheck: ignore 122
local expired = request("/api/queries", AUTH)
os.time = realTime -- luacheck: ignore 122
T.eq(expired.status, 401, "an expired session refuses the query log")
T.eq(lastCall() and lastCall().command, "stop", "the expiry stops the driver's query log")

T.finish()
