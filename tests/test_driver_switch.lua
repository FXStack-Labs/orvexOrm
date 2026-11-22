-- tests/test_driver_switch.lua
-- Switch-over of plan 2.0 J9: the ORM runs on its own driver only. No oxmysql or
-- mysql-async code path, global, module or manifest entry is left, the default adapter
-- talks to exports.orvexorm, and the 1.x return values of Adapter and ORM.transaction hold.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_driver_switch.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")

local ORM = require("core.orm")
local Adapter = require("database.adapter")
local Driver = require("database.driver")
local Result = require("database.result")
local Helpers = require("utils.helpers")

local function readFile(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("a")
    file:close()
    return text
end

local function exportNames()
    local names = {}
    for index, call in ipairs(Mock.calls) do names[index] = call[1] end
    return table.concat(names, ",")
end

T.section("legacy drivers are gone")

T.eq(rawget(_G, "MySQL"), nil, "the suite runs without any MySQL global (no oxmysql lib)")
T.eq(rawget(_G, "OrvexMySQLDriver"), nil, "no OrvexMySQLDriver global once the ORM is loaded")
T.check(not pcall(require, "database.mysql"), "database/mysql.lua no longer exists")
T.eq(Result.fromLegacy, nil, "Result.fromLegacy is removed")
T.eq(Helpers.quoteId, nil, "Helpers.quoteId is removed (the dialect quotes)")
T.eq(Helpers.quoteColumnList, nil, "Helpers.quoteColumnList is removed (the dialect quotes)")
T.eq(Helpers.placeholders, nil, "Helpers.placeholders is removed")
T.check(not Driver.isQueryTimeout("[OrvexORM] query timed out after 60000 ms: SELECT 1"),
    "the AutoDriver timeout text is no longer read as a timeout")

T.section("manifest and lint configuration")

local manifest = readFile("fxmanifest.lua")
T.check(not manifest:find("database/mysql.lua", 1, true), "fxmanifest no longer loads database/mysql.lua")
T.check(not manifest:lower():find("oxmysql", 1, true), "fxmanifest does not name oxmysql")
local luacheckrc = readFile(".luacheckrc")
T.check(not luacheckrc:find('"MySQL"', 1, true), ".luacheckrc no longer declares the MySQL global")
T.check(not luacheckrc:find("OrvexMySQLDriver", 1, true), ".luacheckrc no longer declares OrvexMySQLDriver")
T.check(not readFile(".luarc.json"):find('"MySQL"', 1, true), ".luarc.json no longer declares the MySQL global")

T.section("no oxmysql or mysql-async left in the shipped Lua")

local grep = io.popen("grep -rIil -e oxmysql -e mysql-async -e mysql_async core database utils lib fxmanifest.lua studio.html")
local leftovers = grep and grep:read("a") or "grep unavailable"
if grep then grep:close() end
T.eq(leftovers, "", "no shipped file names oxmysql or mysql-async")

T.section("the default adapter runs on the bundled driver")

Mock.reset()
local User = ORM.model("switch_users", { name = "string", money = "number" })
local created = User.create({ name = "ana", money = 5 })
T.eq(created.id, 1, "create reads the insert id of the driver")
T.match(exportNames(), "^query", "create goes through exports.orvexorm:query")
T.eq(Mock.log[1].n, 2, "with an explicit param count")

Mock.reset()
Mock.results[1] = { { id = 1, name = "ana", money = 5 } }
T.eq(User.find({ id = 1 }).name, "ana", "find reads the rows of the driver")

Mock.reset()
Mock.results[1] = 3
T.eq(ORM.rawExec("UPDATE switch_users SET money = ?", { 1 }), 3, "rawExec of an UPDATE returns the rows found")

Mock.reset()
ORM.rawExec("INSERT INTO switch_files (blob) VALUES (?)", { ORM.binary("\0\255") })
T.eq(Mock.log[1].params[1].__orvex_b64, "AP8=", "ORM.binary() works on the default adapter")

T.section("ORM.transaction keeps its 1.x return values")

Mock.reset()
local ok, partially, cause = ORM.transaction(function(tx)
    tx:addRaw("UPDATE a SET v = ?", { 1 })
    tx:addRaw("UPDATE b SET v = ?", { 2 })
end)
T.eq(ok, true, "success is true")
T.eq(partially, false, "partiallyCommitted is false")
T.eq(cause, nil, "no cause")
T.eq(exportNames(), "batch", "the queries go in one batch export")
T.eq(Mock.txLog[1][2].query, "UPDATE b SET v = ?", "txLog keeps the 1.x { query, values } form")
T.eq(Mock.txLog[1][2].values[1], 2, "with its values")

Mock.reset()
Mock.batchResult = DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint b_v", { index = 2 })
ok, partially, cause = ORM.transaction(function(tx)
    tx:addRaw("UPDATE a SET v = ?", { 1 })
    tx:addRaw("UPDATE b SET v = ?", { 2 })
end)
T.eq(ok, false, "a failing query gives false")
T.eq(partially, false, "nothing was committed")
T.eq(cause, "query 2 failed: UNIQUE_VIOLATION: duplicate value on constraint b_v", "the cause names the query")

T.section("Adapter keeps its 1.x return values")

Mock.reset()
local adapter = Adapter.new(Driver.new())
Mock.results[1] = { { id = 7 } }
Mock.results[2] = 2
Mock.results[3] = 4
T.eq(adapter:execute("SELECT id FROM t", {})[1].id, 7, "execute of a read returns the rows")
T.eq(adapter:execute("UPDATE t SET v = 1", {}).affectedRows, 2, "execute of a write returns { affectedRows }")
T.eq(adapter:scalar("INSERT INTO t (v) VALUES (1)", {}), 4, "scalar of an INSERT returns the insert id")

local custom = { execute = function() return {} end, scalar = function() return 1 end }
T.raises(function() Adapter.new(custom):run("SELECT 1", {}) end,
    "Adapter:run needs a driver with :run()", "has no :run(")

T.section("ORM.ready on the default adapter")

Mock.reset()
ORM.ready(10000)
T.eq(ORM.schema()._dialect.flavor, "mariadb", "ready gives the default adapter the server engine")
T.eq(ORM.serverInfo().serverVersion, "11.4.4-MariaDB", "and caches the server info")

T.finish()
