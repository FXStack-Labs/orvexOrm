-- tests/test_studio_dialects.lua
-- The Studio API on both dialects (plan 2.0 J11): tables and columns read through the
-- normalized introspection (table name bound, no SHOW TABLES / DESCRIBE), identifiers
-- quoted by the dialect behind the allowlist, case-insensitive search, writes keyed by
-- the exact primary key checked on the server, one row at most per write (LIMIT 1 on
-- MySQL, a transaction rolled back past one row on PostgreSQL), and driver errors that
-- reach the browser as a code and a generic message, never the server text.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_studio_dialects.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")

function GetGameTimer() return 0 end
function SetTimeout() end
function GetConvarInt(_, default) return default end
function GetConvar(_, default) return default end
function AddEventHandler() end
function Wait() end

local Driver = require("database.driver")
local Adapter = require("database.adapter")
local Logger = require("utils.logger")
local ORM = require("core.orm")
local Api = require("lib.studio.api")
local StudioResponse = require("lib.studio.response")
local StudioJson = require("lib.studio.json")

local loggedEvents = {}
Logger.setSink(function(_, event) loggedEvents[#loggedEvents + 1] = event end)

local SERVER_INFO = {
    mysql = { version = "2.0.0-dev", dialect = "mysql", flavor = "mysql", serverVersion = "8.4.3", ready = true, tls = false },
    postgres = { version = "2.0.0-dev", dialect = "postgres", flavor = "postgres", serverVersion = "17.2", ready = true, tls = false },
}

-- ─── Fixture tables, as each dialect's information_schema query answers them ───

---@class StudioFixtureColumn
---@field name string
---@field mysql string MySQL COLUMN_TYPE
---@field pg string PostgreSQL data_type
---@field key? boolean primary key part
---@field auto? boolean AUTO_INCREMENT / identity
---@field null? boolean nullable

---@type table<string, StudioFixtureColumn[]>
local TABLES = {
    users = {
        { name = "id", mysql = "int", pg = "integer", key = true, auto = true },
        { name = "name", mysql = "varchar(64)", pg = "character varying", null = true },
        { name = "money", mysql = "int", pg = "integer" },
        { name = "vip", mysql = "tinyint(1)", pg = "boolean" },
        { name = "rank", mysql = "enum('user','admin')", pg = "character varying" },
        { name = "created_at", mysql = "datetime", pg = "timestamp without time zone", null = true },
        { name = "avatar", mysql = "blob", pg = "bytea", null = true },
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
}

---@param column StudioFixtureColumn
local function mysqlRow(column)
    return {
        column_name = column.name, column_type = column.mysql, data_type = column.mysql:match("^%a+"),
        is_nullable = column.null and "YES" or "NO", column_key = column.key and "PRI" or "",
        extra = column.auto and "auto_increment" or "",
    }
end

---@param column StudioFixtureColumn
local function postgresRow(column)
    return {
        column_name = column.name, data_type = column.pg, is_nullable = column.null and "YES" or "NO",
        is_identity = column.auto and "YES" or "NO", is_primary = column.key == true,
        character_maximum_length = column.pg == "character varying" and 64 or nil,
    }
end

-- ─── Driver answers ───────────────────────────────────────────────

local dialectName = "mysql"
--- Answer of the statements that are not introspection (nil: the mock's default).
local answer = function() return nil end

local function respond(sql, params)
    if sql:find("information_schema.tables", 1, true) or sql:find("information_schema.TABLES", 1, true) then
        return { { table_name = "Players" }, { table_name = "inventory" }, { table_name = "users" } }
    end
    if sql:find("information_schema", 1, true) then
        local rows = {}
        for i, column in ipairs(TABLES[params[1]] or {}) do
            rows[i] = dialectName == "mysql" and mysqlRow(column) or postgresRow(column)
        end
        return rows
    end
    return answer(sql, params)
end
setmetatable(Mock.results, { __index = function() return respond end })

local function use(name)
    dialectName = name
    Mock.reset()
    Mock.serverInfo = SERVER_INFO[name]
    answer = function() return nil end
    ORM.setAdapter(Adapter.new(Driver.new(), { dialect = name }))
end

--- Statements other than the introspection, in order.
local function sent()
    local list = {}
    for _, entry in ipairs(Mock.log) do
        if not entry.sql:find("information_schema", 1, true) then list[#list + 1] = entry end
    end
    return list
end

local function introspections()
    local list = {}
    for _, entry in ipairs(Mock.log) do
        if entry.sql:find("information_schema", 1, true) then list[#list + 1] = entry end
    end
    return list
end

local function events()
    local list = {}
    for i, event in ipairs(Mock.txEvents) do list[i] = event[1] end
    return table.concat(list, ",")
end

--- Calls a Studio route: (true, payload) or (false, appError).
local function call(method, path, params, body)
    local route, tableName = Api.findRoute(path)
    assert(route and route.methods[method], "no route for " .. method .. " " .. path)
    local ok, result
    Citizen.CreateThread(function()
        ok, result = pcall(route.methods[method], tableName, params or {}, body)
    end)
    return ok, result
end

local function errorCode(ok, result)
    if ok then return "ok" end
    return type(result) == "table" and result.code or tostring(result)
end

for _, name in ipairs({ "mysql", "postgres" }) do
    local pg = name == "postgres"
    local function q(id) return pg and ('"' .. id .. '"') or ("`" .. id .. "`") end

    -- ─── Tables and columns ───────────────────────────────────────

    T.section(name .. ": tables and columns through the normalized introspection")

    use(name)
    local ok, payload = call("GET", "/api/tables")
    T.check(ok and payload.tables[1] == "Players" and payload.tables[3] == "users", "the table list comes from information_schema")
    for _, entry in ipairs(Mock.log) do
        T.check(not entry.sql:find("SHOW", 1, true) and not entry.sql:find("DESCRIBE", 1, true), "no SHOW TABLES nor DESCRIBE")
    end

    use(name)
    ok, payload = call("GET", "/api/tables/users/schema")
    T.check(ok, "the schema route answers")
    T.eq(introspections()[1].params[1], "users", "the table name is bound, not spliced into the SQL")
    local columns = ok and payload.schema or {}
    T.eq(columns[1] and columns[1].name, "id", "columns keep the table order")
    T.eq(columns[1] and columns[1].primary, true, "the primary key column is flagged")
    T.eq(columns[1] and columns[1].autoIncrement, true, "the generated id is flagged")
    T.eq(columns[2] and columns[2].nullable, true, "nullable columns are flagged")
    T.eq(columns[4] and columns[4].type, "boolean", "the logical type is sent (" .. (pg and "boolean" or "tinyint(1)") .. ")")
    T.eq(ok and payload.primaryKey[1], "id", "the primary key list is sent")
    if not pg then
        T.eq(columns[5] and columns[5].enumValues and columns[5].enumValues[2], "admin", "ENUM values are read by the lexer")
    end
    T.eq(columns[1] and columns[1].collation, nil, "collation and comments stay on the server")

    use(name)
    T.eq(errorCode(call("GET", "/api/tables/ghost/schema")), "NOT_FOUND", "a table without columns is not found")
    use(name)
    T.eq(errorCode(call("GET", "/api/tables/users;drop/schema")), "VALIDATION_ERROR", "a name outside the allowlist is refused")
    T.eq(#Mock.log, 0, "a refused name sends no query")

    -- ─── Reads ────────────────────────────────────────────────────

    T.section(name .. ": reads, quoting and case-insensitive search")

    use(name)
    ok, payload = call("GET", "/api/tables/Players/count")
    T.sql(sent()[1].sql, "SELECT COUNT(*) AS cnt FROM " .. q("Players"), "count quotes the table with the dialect")

    use(name)
    answer = function(sql) if sql:find("COUNT", 1, true) then return { { cnt = 3 } } end return {} end
    ok, payload = call("GET", "/api/tables/users/rows", { filter_col = "name", filter_op = "LIKE", filter_val = "50%_off", sort = "money", dir = "desc" })
    T.check(ok and payload.total == 3, "rows report the filtered total")
    T.sql(sent()[1].sql, {
        mysql = "SELECT * FROM `users` WHERE `name` LIKE ? ESCAPE '!' ORDER BY `money` DESC LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "users" WHERE CAST("name" AS TEXT) ILIKE ? ESCAPE \'!\' ORDER BY "money" DESC NULLS LAST LIMIT ? OFFSET ?',
    }, "the search is case-insensitive and sorted like MySQL", name)
    T.eq(sent()[1].params[1], "%50!%!_off%", "the search text matches literally")
    T.sql(sent()[2].sql, {
        mysql = "SELECT COUNT(*) AS cnt FROM `users` WHERE `name` LIKE ? ESCAPE '!'",
        postgres = 'SELECT COUNT(*) AS cnt FROM "users" WHERE CAST("name" AS TEXT) ILIKE ? ESCAPE \'!\'',
    }, "the count uses the same filter", name)

    use(name)
    call("GET", "/api/tables/users/rows", { filter_col = "name", filter_op = "=", filter_val = "Bob" })
    T.sql(sent()[1].sql, {
        mysql = "SELECT * FROM `users` WHERE `name` = ? LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "users" WHERE LOWER("name") = LOWER(?) LIMIT ? OFFSET ?',
    }, "equality on a text column ignores case", name)

    use(name)
    call("GET", "/api/tables/users/rows", { filter_col = "money", filter_op = ">=", filter_val = "10" })
    T.sql(sent()[1].sql, "SELECT * FROM " .. q("users") .. " WHERE " .. q("money") .. " >= ? LIMIT ? OFFSET ?",
        "a comparison binds its value", name)

    use(name)
    T.eq(errorCode(call("GET", "/api/tables/users/rows", { sort = "ghost" })), "VALIDATION_ERROR", "sorting on an unknown column is refused")
    T.eq(errorCode(call("GET", "/api/tables/users/rows", { filter_col = "ghost", filter_op = "=", filter_val = "1" })),
        "VALIDATION_ERROR", "filtering on an unknown column is refused")
    T.eq(errorCode(call("GET", "/api/tables/users/rows", { page = "1e300" })), "VALIDATION_ERROR", "a huge page is refused")
    T.eq(errorCode(call("GET", "/api/tables/users/rows", { page = "1.5" })), "VALIDATION_ERROR", "a fractional page is refused")
    T.eq(#sent(), 0, "refused reads send no query")

    use(name)
    local createdAt = os.time({ year = 2026, month = 11, day = 22, hour = 10, min = 5, sec = 9 }) * 1000
    answer = function(sql)
        if sql:find("COUNT", 1, true) then return { { cnt = 1 } } end
        return { { id = 1, created_at = createdAt, avatar = "\0\255\1" } }
    end
    ok, payload = call("GET", "/api/tables/users/rows", {})
    local row = ok and payload.rows[1] or {}
    T.eq(row.created_at, "2026-11-22 10:05:09", "dates are shown in the server's local time")
    T.eq(row.avatar, "[binary, 3 bytes]", "binary values are not sent as raw bytes")

    -- ─── Inserts ──────────────────────────────────────────────────

    T.section(name .. ": inserts")

    use(name)
    answer = function(sql) if sql:find("^INSERT") then return pg and { { id = 42 } } or { affectedRows = 1, insertId = 42 } end end
    ok, payload = call("POST", "/api/tables/users/rows", nil, { data = { name = "Bob", vip = 1 }, nulls = { "created_at" } })
    T.check(ok, "the insert succeeds")
    T.sql(sent()[1].sql, {
        mysql = "INSERT INTO `users` (`name`, `vip`, `created_at`) VALUES (?, ?, NULL)",
        postgres = 'INSERT INTO "users" ("name", "vip", "created_at") VALUES (?, ?, NULL) RETURNING "id"',
    }, "the insert quotes its columns" .. (pg and " and returns the id" or ""), name)
    T.eq(ok and payload.insertId, 42, "the generated id comes back")
    T.eq(sent()[1].params[2], pg and true or 1, pg and "1 for a boolean column is bound as true" or "1 is bound as is")

    use(name)
    T.eq(errorCode(call("POST", "/api/tables/users/rows", nil, { data = { ghost = 1 } })), "VALIDATION_ERROR",
        "an unknown column is refused")
    T.eq(errorCode(call("POST", "/api/tables/users/rows", nil, { data = { avatar = "x" } })), "VALIDATION_ERROR",
        "a binary column cannot be written")
    T.eq(#sent(), 0, "refused inserts send no statement")

    -- ─── Updates and deletes: the exact primary key ───────────────

    T.section(name .. ": updates and deletes keyed by the exact primary key")

    use(name)
    answer = function(sql) if sql:find("^UPDATE") then return 1 end end
    ok, payload = call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = "10" } })
    T.check(ok and payload.affectedRows == 1, "the update succeeds")
    T.sql(sent()[1].sql, {
        mysql = "UPDATE `users` SET `money` = ? WHERE `id` = ? LIMIT 1",
        postgres = 'UPDATE "users" SET "money" = ? WHERE "id" = ?',
    }, "the update is keyed by the primary key", name)
    T.eq(events(), pg and "begin,commit" or "", pg and "PostgreSQL writes in a transaction" or "MySQL relies on LIMIT 1")

    use(name)
    local function refused(body, message)
        Mock.reset()
        Mock.serverInfo = SERVER_INFO[name]
        T.eq(errorCode(call("PUT", "/api/tables/inventory/rows", nil, body)), "VALIDATION_ERROR", message)
        T.eq(#sent(), 0, message .. ": no statement")
    end
    refused({ pk = { item_id = 1 }, data = { qty = 2 } }, "a partial composite key is refused")
    refused({ pk = { item_id = 1, user_id = 2, qty = 3 }, data = { qty = 2 } }, "a key with an extra column is refused")
    refused({ pk = { qty = 3 }, data = { qty = 2 } }, "a non-key column as key is refused")
    refused({ pk = "item_id", pkValue = 1, data = { qty = 2 } }, "the single-column form cannot name half a composite key")
    refused({ pk = { item_id = 1, user_id = 2 }, data = { ghost = 2 } }, "an unknown column in data is refused")
    Mock.reset()
    T.eq(errorCode(call("DELETE", "/api/tables/logs/rows", nil, { pk = { message = "x" } })), "VALIDATION_ERROR",
        "a table without primary key cannot be edited")

    use(name)
    answer = function(sql) if sql:find("^UPDATE") then return 1 end end
    ok = call("PUT", "/api/tables/inventory/rows", nil, { pk = { user_id = 2, item_id = 1 }, data = { qty = 5 } })
    T.check(ok, "the full composite key is accepted")
    T.sql(sent()[1].sql, "UPDATE " .. q("inventory") .. " SET " .. q("qty") .. " = ? WHERE " .. q("item_id") .. " = ? AND "
        .. q("user_id") .. " = ?" .. (pg and "" or " LIMIT 1"), "every key part reaches the WHERE clause", name)

    use(name)
    answer = function(sql) if sql:find("^UPDATE") then return 0 end end
    T.eq(errorCode(call("PUT", "/api/tables/users/rows", nil, { pk = { id = 9 }, data = { money = 1 } })), "NOT_FOUND",
        "an update that finds no row is NOT_FOUND")
    T.eq(#sent(), 1, "no existence probe: affectedRows counts the rows found")

    use(name)
    answer = function(sql) if sql:find("^DELETE") then return 1 end end
    ok = call("DELETE", "/api/tables/users/rows", nil, { pk = { id = 7 } })
    T.check(ok, "the delete succeeds")
    T.sql(sent()[1].sql, "DELETE FROM " .. q("users") .. " WHERE " .. q("id") .. " = ?" .. (pg and "" or " LIMIT 1"),
        "the delete removes one row by primary key", name)

    if pg then
        use(name)
        answer = function(sql) if sql:find("^UPDATE") or sql:find("^DELETE") then return 2 end end
        T.eq(errorCode(call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = 1 } })), "CONFLICT",
            "an update that matched two rows is refused")
        T.eq(events(), "begin,rollback", "and rolled back")
        Mock.reset()
        Mock.serverInfo = SERVER_INFO[name]
        T.eq(errorCode(call("DELETE", "/api/tables/users/rows", nil, { pk = { id = 7 } })), "CONFLICT",
            "a delete that matched two rows is refused")
        T.eq(events(), "begin,rollback", "and rolled back")
    end

    -- ─── Driver errors never reach the browser ────────────────────

    T.section(name .. ": driver errors reach the browser as a code only")

    use(name)
    loggedEvents = {}
    answer = function(sql)
        if sql:find("^INSERT") then
            return DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint users_name_key",
                { dbMessage = "Duplicate entry 'secret-value' for key 'users_name_key'" })
        end
    end
    ok, payload = call("POST", "/api/tables/users/rows", nil, { data = { name = "secret-value" } })
    T.eq(errorCode(ok, payload), "CONFLICT", "a unique violation is a CONFLICT")
    local response = {}
    StudioResponse.sendError({
        writeHead = function(status) response.status = status end,
        send = function(body) response.body = body end,
    }, payload, { correlationId = "c", route = "/api/tables/users/rows", method = "POST" })
    T.eq(response.status, 409, "the HTTP status is 409")
    T.check(not response.body:find("secret", 1, true), "the server text is not in the response")
    T.check(not response.body:find("dbMessage", 1, true), "no dbMessage field in the response")
    T.check(not response.body:find("users_name_key", 1, true), "no constraint name in the response")
    T.eq(StudioJson.decode(response.body).error.reason, "UNIQUE_VIOLATION", "the stable driver code is the reason")
    local leaked = false
    for _, event in ipairs(loggedEvents) do
        if StudioJson.encode(event):find("secret", 1, true) then leaked = true end
    end
    T.check(not leaked, "the server text is not logged either")

    use(name)
    answer = function(sql) if sql:find("^SELECT %*") then return DriverMock.failure("QUERY_TIMEOUT", "query timed out after 60000 ms") end end
    T.eq(errorCode(call("GET", "/api/tables/users/rows", {})), "TIMEOUT", "a query timeout is a TIMEOUT")

    for _, code in ipairs({ "AUTH_UNSUPPORTED", "AUTH_FAILED", "TLS_REQUIRED", "CONFIG_INVALID" }) do
        use(name)
        answer = function(sql) if sql:find("^SELECT COUNT") then return DriverMock.failure(code, "connection refused") end end
        T.eq(errorCode(call("GET", "/api/tables/users/count")), "SERVICE_UNAVAILABLE", code .. " is SERVICE_UNAVAILABLE")
    end

    use(name)
    ok, payload = call("GET", "/api/connection")
    T.eq(ok and payload.dialect, name, "the connection route names the dialect")
end

T.finish()
