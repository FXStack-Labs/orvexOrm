-- tests/support/studio_api.lua
-- Studio API on both dialects with the real ORM, fivem_mock and the routes (plan 2.0 J11),
-- shared by tests/test_studio_dialects.lua and tests/test_studio_dialect_types.lua. The
-- information_schema queries are answered from TABLES, as each dialect's query returns
-- them; any other statement is answered by S.answer (nil: the mock's default).
-- Usage:
--   local S = require("tests.support.studio_api")
--   S.use("postgres")
--   S.answer = function(sql, params) return rows end
--   local ok, payload = S.call("GET", "/api/tables/users/rows", { sort = "money" })
--   S.sent()[1].sql

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")

function GetGameTimer() return 0 end
function SetTimeout() end
function GetConvarInt(_, default) return default end
function GetConvar(_, default) return default end
function AddEventHandler() end
function Wait() end

local Driver = require("database.driver")
local Adapter = require("database.adapter")
local ORM = require("core.orm")
local Api = require("lib.studio.api")

local S = { Mock = Mock }

S.SERVER_INFO = {
    mysql = { version = "2.0.0-dev", dialect = "mysql", flavor = "mysql", serverVersion = "8.4.3", ready = true, tls = false },
    postgres = { version = "2.0.0-dev", dialect = "postgres", flavor = "postgres", serverVersion = "17.2", ready = true, tls = false },
}

--- Schema that the PostgreSQL introspection reports (current_schema()).
S.PG_SCHEMA = "public"

-- ─── Fixture tables, as each dialect's information_schema query answers them ───

---@class StudioFixtureColumn
---@field name string
---@field mysql string MySQL COLUMN_TYPE
---@field pg string PostgreSQL data_type
---@field key? boolean primary key part
---@field auto? boolean AUTO_INCREMENT / identity
---@field null? boolean nullable
---@field generated? string expression of a generated (STORED) column

---@type table<string, StudioFixtureColumn[]>
S.TABLES = {
    users = {
        { name = "id", mysql = "int", pg = "integer", key = true, auto = true },
        { name = "name", mysql = "varchar(64)", pg = "character varying", null = true },
        { name = "money", mysql = "int", pg = "integer" },
        { name = "vip", mysql = "tinyint(1)", pg = "boolean" },
        { name = "rank", mysql = "enum('user','admin')", pg = "character varying" },
        { name = "created_at", mysql = "datetime", pg = "timestamp without time zone", null = true },
        { name = "avatar", mysql = "blob", pg = "bytea", null = true },
        { name = "token", mysql = "char(36)", pg = "uuid", null = true },
        { name = "bio", mysql = "text", pg = "text", null = true },
        { name = "meta", mysql = "json", pg = "json", null = true },
        { name = "doubled", mysql = "int", pg = "integer", null = true, generated = "money * 2" },
    },
    inventory = {
        { name = "item_id", mysql = "int", pg = "integer", key = true },
        { name = "user_id", mysql = "int", pg = "integer", key = true },
        { name = "qty", mysql = "int", pg = "integer" },
    },
    logs = {
        { name = "message", mysql = "text", pg = "text" },
    },
    Players = {
        { name = "id", mysql = "int", pg = "integer", key = true },
    },
    hashes = {
        { name = "digest", mysql = "binary(16)", pg = "bytea", key = true },
        { name = "label", mysql = "varchar(32)", pg = "character varying" },
    },
}

---@param column StudioFixtureColumn
local function mysqlRow(column)
    local extra = column.auto and "auto_increment" or (column.generated and "STORED GENERATED" or "")
    return {
        column_name = column.name, column_type = column.mysql, data_type = column.mysql:match("^%a+"),
        is_nullable = column.null and "YES" or "NO", column_key = column.key and "PRI" or "",
        extra = extra, generation_expression = column.generated or "",
    }
end

---@param column StudioFixtureColumn
local function postgresRow(column)
    return {
        table_schema = S.PG_SCHEMA, column_name = column.name, data_type = column.pg,
        is_nullable = column.null and "YES" or "NO",
        is_identity = column.auto and "YES" or "NO", is_primary = column.key == true,
        character_maximum_length = column.pg == "character varying" and 64 or nil,
        is_generated = column.generated and "ALWAYS" or "NEVER", generation_expression = column.generated,
    }
end

-- ─── Driver answers ───────────────────────────────────────────────

local dialectName = "mysql"
--- Answer of the statements that are not introspection (nil: the mock's default).
S.answer = function() return nil end

local function respond(sql, params)
    if sql:find("information_schema.tables", 1, true) or sql:find("information_schema.TABLES", 1, true) then
        return { { table_name = "Players" }, { table_name = "inventory" }, { table_name = "users" } }
    end
    if sql:find("information_schema", 1, true) then
        local rows = {}
        for i, column in ipairs(S.TABLES[params[1]] or {}) do
            rows[i] = dialectName == "mysql" and mysqlRow(column) or postgresRow(column)
        end
        return rows
    end
    return S.answer(sql, params)
end
setmetatable(Mock.results, { __index = function() return respond end })

--- A fresh ORM on `name`, the mock cleared and S.answer reset.
---@param name "mysql"|"postgres"
function S.use(name)
    dialectName = name
    Mock.reset()
    Mock.serverInfo = S.SERVER_INFO[name]
    S.answer = function() return nil end
    ORM.setAdapter(Adapter.new(Driver.new(), { dialect = name }))
end

--- Clears what the mock recorded, keeping the adapter and S.answer.
function S.clear()
    Mock.reset()
    Mock.serverInfo = S.SERVER_INFO[dialectName]
end

--- Statements other than the introspection, in order.
function S.sent()
    local list = {}
    for _, entry in ipairs(Mock.log) do
        if not entry.sql:find("information_schema", 1, true) then list[#list + 1] = entry end
    end
    return list
end

function S.introspections()
    local list = {}
    for _, entry in ipairs(Mock.log) do
        if entry.sql:find("information_schema", 1, true) then list[#list + 1] = entry end
    end
    return list
end

--- begin / commit / rollback of the interactive sessions, joined by commas.
function S.events()
    local list = {}
    for i, event in ipairs(Mock.txEvents) do list[i] = event[1] end
    return table.concat(list, ",")
end

--- Calls a Studio route: (true, payload) or (false, appError).
function S.call(method, path, params, body)
    local route, tableName = Api.findRoute(path)
    assert(route and route.methods[method], "no route for " .. method .. " " .. path)
    local ok, result
    Citizen.CreateThread(function()
        ok, result = pcall(route.methods[method], tableName, params or {}, body)
    end)
    return ok, result
end

function S.errorCode(ok, result)
    if ok then return "ok" end
    return type(result) == "table" and result.code or tostring(result)
end

--- Quoted identifier of the dialect.
function S.quote(dialect, id)
    return dialect == "postgres" and ('"' .. id .. '"') or ("`" .. id .. "`")
end

--- Quoted table, qualified on PostgreSQL by the schema the introspection used.
function S.quoteTable(dialect, name)
    if dialect == "postgres" then return '"' .. S.PG_SCHEMA .. '"."' .. name .. '"' end
    return "`" .. name .. "`"
end

return S
