-- tests/test_orm_helpers.lua
-- ORM-level helpers: raw SQL, debug logger, seed, introspection, unpack.
-- Run: sh scripts/lua-tests.sh tests/test_orm_helpers.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults = Mock.log, Mock.results
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

-- ─── Test: Raw SQL ────────────────────────────────────────────────

T.section("Raw SQL")

reset()
mockResults[1] = { { cnt = 42 } }
local rawResult = ORM.raw("SELECT COUNT(*) as cnt FROM users WHERE money > ?", { 1000 })
T.eq(rawResult[1].cnt, 42, "ORM.raw: returns correct result")
T.match(dbLog[1].sql, "SELECT COUNT", "ORM.raw: executes SQL")

reset()
ORM.rawExec("DELETE FROM logs WHERE age > ?", { 30 })
T.match(dbLog[1].sql, "DELETE FROM logs", "ORM.rawExec: executes SQL")

-- SQL that is not a string reaches the driver, which raises its typed error.
local Driver = require("database.driver")
reset()
local rawOk, rawErr = pcall(ORM.raw, nil)
T.eq(rawOk, false, "ORM.raw(nil) raises")
T.eq(Driver.errorCode(rawErr), "PARAMS_INVALID", "ORM.raw(nil): the driver's PARAMS_INVALID, not a lexer error")
local execOk, execErr = pcall(ORM.rawExec, 42)
T.eq(execOk, false, "ORM.rawExec(42) raises")
T.eq(Driver.errorCode(execErr), "PARAMS_INVALID", "ORM.rawExec(42): the driver's PARAMS_INVALID")
T.eq(#dbLog, 0, "no statement is sent")

-- ─── Test: ORM.rawSingle / ORM.rawScalar ──────────────────────────

T.section("ORM.rawSingle")

local DriverMock = require("tests.support.driver_mock")

reset()
mockResults[1] = { { id = 7, name = "Ann" }, { id = 8, name = "Bob" } }
local single = ORM.rawSingle("SELECT * FROM users WHERE job = ?", { "police" })
T.eq(single and single.id, 7, "ORM.rawSingle: the first row")
T.eq(dbLog[1].params[1], "police", "ORM.rawSingle: the params are bound")

reset()
mockResults[1] = {}
T.eq(ORM.rawSingle("SELECT * FROM users WHERE id = ?", { 404 }), nil, "ORM.rawSingle: nil without a row")

reset()
T.eq(ORM.rawSingle("DELETE FROM logs WHERE age > ?", { 30 }), nil, "ORM.rawSingle: nil for a write")

reset()
mockResults[1] = { { id = 1 } }
ORM.rawSingle("SELECT * FROM users")
T.eq(#dbLog, 1, "ORM.rawSingle: params are optional")

T.raises(function() ORM.rawSingle("SELECT ?", { {} }) end, "ORM.rawSingle checks its params",
    "ORM.rawSingle() param 1")

T.section("ORM.rawScalar")

reset()
mockResults[1] = DriverMock.ok({ rows = { { total = 12, job = "police" } }, columns = { "total", "job" },
    affectedRows = 0, warnings = 0 })
T.eq(ORM.rawScalar("SELECT COUNT(*) AS total, job FROM users WHERE job = ?", { "police" }), 12,
    "ORM.rawScalar: the first column of the first row, in the statement's order")
T.eq(dbLog[1].opts and dbLog[1].opts.columns, true, "ORM.rawScalar: asks the driver for the column names")

reset()
mockResults[1] = DriverMock.ok({ rows = { {} }, columns = { "name" }, affectedRows = 0, warnings = 0 })
T.eq(ORM.rawScalar("SELECT name FROM users WHERE id = ?", { 1 }), nil, "ORM.rawScalar: nil for a NULL value")

reset()
mockResults[1] = DriverMock.ok({ rows = {}, columns = { "name" }, affectedRows = 0, warnings = 0 })
T.eq(ORM.rawScalar("SELECT name FROM users WHERE id = ?", { 404 }), nil, "ORM.rawScalar: nil without a row")

reset()
T.eq(ORM.rawScalar("UPDATE users SET money = 0"), nil, "ORM.rawScalar: nil for a write")

reset()
mockResults[1] = DriverMock.ok({ rows = { { n = 3 } }, affectedRows = 0, warnings = 0 })
T.raises(function() ORM.rawScalar("SELECT 3 AS n") end, "ORM.rawScalar: refuses a result without column names",
    "[OrvexORM] ORM.rawScalar(): the driver did not return the column names")

-- Rows are keyed by name: a first column whose name comes back later lost its value.
reset()
mockResults[1] = DriverMock.ok({ rows = { { id = 9 } }, columns = { "id", "id" }, affectedRows = 0, warnings = 0 })
T.raises(function() ORM.rawScalar("SELECT a.id, b.id FROM a JOIN b ON b.a_id = a.id") end,
    "ORM.rawScalar: refuses a first column whose name is not unique",
    "[OrvexORM] ORM.rawScalar(): the first column \"id\" is not the only one with that name")

reset()
mockResults[1] = DriverMock.ok({ rows = { { total = 2, id = 9 } }, columns = { "total", "id", "id" },
    affectedRows = 0, warnings = 0 })
T.eq(ORM.rawScalar("SELECT COUNT(*) AS total, a.id, b.id FROM a JOIN b ON b.a_id = a.id"), 2,
    "ORM.rawScalar: a duplicate name after the first column does not matter")

T.raises(function() ORM.rawScalar("SELECT ?", { {} }) end, "ORM.rawScalar checks its params",
    "ORM.rawScalar() param 1")

reset()
local scalarOk, scalarErr = pcall(ORM.rawScalar, 42)
T.eq(scalarOk, false, "ORM.rawScalar(42) raises")
T.eq(Driver.errorCode(scalarErr), "PARAMS_INVALID", "ORM.rawScalar(42): the driver's PARAMS_INVALID")

-- ─── Test: Debug / Logger ─────────────────────────────────────────

T.section("Debug / Logger")

local LoggerLib = require("utils.logger")
T.eq(LoggerLib._enabled, false, "logger: disabled by default")
ORM.debug(true)
T.eq(LoggerLib._enabled, true, "logger: ORM.debug(true) enables it")
ORM.debug(false)
T.eq(LoggerLib._enabled, false, "logger: ORM.debug(false) disables it")

-- ─── Test: Seed ───────────────────────────────────────────────────

T.section("Seed")

local seedRan = false
ORM.seed(function(orm)
    seedRan = true
end)
T.eq(seedRan, true, "ORM.seed: callback executed")

T.raises(function() ORM.seed(nil) end, "ORM.seed(nil) is refused", "fn must be a function")
T.raises(function() ORM.seed(42) end, "ORM.seed(42) is refused", "fn must be a function")
local callableRan = false
ORM.seed(setmetatable({}, { __call = function() callableRan = true end }))
T.eq(callableRan, true, "ORM.seed takes a callable table")

-- ─── Test: Introspection ─────────────────────────────────────────

T.section("Introspection")

reset()
-- information_schema.COLUMNS rows, aliased in lower case by the MySQL dialect.
local function column(name, columnType, extra)
    local row = { column_name = name, column_type = columnType, data_type = columnType:match("^%a+"),
        is_nullable = "YES", column_key = "", extra = "" }
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end
mockResults[1] = {
    column("id", "int(11)", { is_nullable = "NO", column_key = "PRI", extra = "auto_increment" }),
    column("name", "varchar(255)"),
    column("money", "float", { column_default = "0" }),
    column("is_active", "tinyint(1)", { column_default = "1" }),
    column("metadata", "json"),
    column("created_at", "datetime"),
}
local fields, pk = ORM.introspect("test_table")
T.eq(pk, "id", "introspect: primary key detected")
T.eq(fields.id, "number", "introspect: int → number")
T.eq(fields.name, "string", "introspect: varchar → string")
T.eq(fields.money, "float", "introspect: float → float")
T.eq(fields.is_active, "boolean", "introspect: tinyint(1) → boolean")
T.eq(fields.metadata, "json", "introspect: json → json")
T.eq(fields.created_at, "datetime", "introspect: datetime → datetime")
T.match(dbLog[1].sql, "information_schema.COLUMNS", "introspect: reads information_schema")
T.eq(dbLog[1].params[1], "test_table", "introspect: the table name is bound")

-- ─── Test: ORM.unpack() ─────────────────────────────────────────

T.section("ORM.unpack")

local model, raw, migrate, transaction = ORM.unpack()
T.eq(type(model), "function", "unpack: model is a function")
T.eq(type(raw), "function", "unpack: raw is a function")
T.eq(type(migrate), "function", "unpack: migrate is a function")
T.eq(type(transaction), "function", "unpack: transaction is a function")

T.finish()
