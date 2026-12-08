-- tests/test_studio_dialects.lua
-- The Studio API on both dialects (plan 2.0 J11): tables and columns read through the
-- normalized introspection (table name bound, no SHOW TABLES / DESCRIBE), identifiers
-- quoted by the dialect behind the allowlist (the table qualified by its schema on
-- PostgreSQL), case-insensitive search, writes keyed by the exact primary key checked on
-- the server, one row at most per write (LIMIT 1 on MySQL, a transaction rolled back past
-- one row on PostgreSQL), and driver errors that reach the browser as a code and a generic
-- message, never the server text. Column types: tests/test_studio_dialect_types.lua.
-- Run: sh scripts/lua-tests.sh tests/test_studio_dialects.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local S = require("tests.support.studio_api")
local DriverMock = require("tests.support.driver_mock")
local Logger = require("utils.logger")
local StudioResponse = require("lib.studio.response")
local StudioJson = require("lib.studio.json")

local Mock = S.Mock
local loggedEvents = {}
Logger.setSink(function(_, event) loggedEvents[#loggedEvents + 1] = event end)

for _, name in ipairs({ "mysql", "postgres" }) do
    local pg = name == "postgres"
    local function q(id) return S.quote(name, id) end
    local function qt(id) return S.quoteTable(name, id) end

    -- ─── Tables and columns ───────────────────────────────────────

    T.section(name .. ": tables and columns through the normalized introspection")

    S.use(name)
    local ok, payload = S.call("GET", "/api/tables")
    T.check(ok and payload.tables[1] == "Players" and payload.tables[3] == "users", "the table list comes from information_schema")
    for _, entry in ipairs(Mock.log) do
        T.check(not entry.sql:find("SHOW", 1, true) and not entry.sql:find("DESCRIBE", 1, true), "no SHOW TABLES nor DESCRIBE")
    end

    S.use(name)
    ok, payload = S.call("GET", "/api/tables/users/schema")
    T.check(ok, "the schema route answers")
    T.eq(S.introspections()[1].params[1], "users", "the table name is bound, not spliced into the SQL")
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

    S.use(name)
    T.eq(S.errorCode(S.call("GET", "/api/tables/ghost/schema")), "NOT_FOUND", "a table without columns is not found")
    S.use(name)
    T.eq(S.errorCode(S.call("GET", "/api/tables/users;drop/schema")), "VALIDATION_ERROR", "a name outside the allowlist is refused")
    T.eq(#Mock.log, 0, "a refused name sends no query")

    -- ─── Reads ────────────────────────────────────────────────────

    T.section(name .. ": reads, quoting and case-insensitive search")

    S.use(name)
    ok, payload = S.call("GET", "/api/tables/Players/count")
    T.sql(S.sent()[1].sql, "SELECT COUNT(*) AS cnt FROM " .. qt("Players"), "count quotes the table with the dialect")

    S.use(name)
    T.eq(S.errorCode(S.call("GET", "/api/tables/pg_stat_activity/count")), "NOT_FOUND",
        "count of a relation the introspection does not list is NOT_FOUND")
    T.eq(#S.sent(), 0, "and sends no COUNT")
    S.TABLES.pg_settings = S.TABLES.Players
    S.use(name)
    S.call("GET", "/api/tables/pg_settings/count")
    S.TABLES.pg_settings = nil
    T.sql(S.sent()[1].sql, "SELECT COUNT(*) AS cnt FROM " .. qt("pg_settings"),
        "a user table named like a catalog relation is read in the introspected schema")

    S.use(name)
    S.answer = function(sql) if sql:find("COUNT", 1, true) then return { { cnt = 3 } } end return {} end
    ok, payload = S.call("GET", "/api/tables/users/rows", { filter_col = "name", filter_op = "LIKE", filter_val = "50%_off", sort = "money", dir = "desc" })
    T.check(ok and payload.total == 3, "rows report the filtered total")
    T.sql(S.sent()[1].sql, {
        mysql = "SELECT * FROM `users` WHERE `name` LIKE ? ESCAPE '!' ORDER BY `money` DESC LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "public"."users" WHERE CAST("name" AS TEXT) ILIKE ? ESCAPE \'!\' ORDER BY "money" DESC NULLS LAST LIMIT ? OFFSET ?',
    }, "the search is case-insensitive and sorted like MySQL", name)
    T.eq(S.sent()[1].params[1], "%50!%!_off%", "the search text matches literally")
    T.sql(S.sent()[2].sql, {
        mysql = "SELECT COUNT(*) AS cnt FROM `users` WHERE `name` LIKE ? ESCAPE '!'",
        postgres = 'SELECT COUNT(*) AS cnt FROM "public"."users" WHERE CAST("name" AS TEXT) ILIKE ? ESCAPE \'!\'',
    }, "the count uses the same filter", name)

    S.use(name)
    S.call("GET", "/api/tables/users/rows", { filter_col = "name", filter_op = "=", filter_val = "Bob" })
    T.sql(S.sent()[1].sql, {
        mysql = "SELECT * FROM `users` WHERE `name` = ? LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "public"."users" WHERE LOWER("name") = LOWER(?) LIMIT ? OFFSET ?',
    }, "equality on a text column ignores case", name)

    S.use(name)
    S.call("GET", "/api/tables/users/rows", { filter_col = "money", filter_op = ">=", filter_val = "10" })
    T.sql(S.sent()[1].sql, "SELECT * FROM " .. qt("users") .. " WHERE " .. q("money") .. " >= ? LIMIT ? OFFSET ?",
        "a comparison binds its value", name)

    S.use(name)
    T.eq(S.errorCode(S.call("GET", "/api/tables/users/rows", { sort = "ghost" })), "VALIDATION_ERROR", "sorting on an unknown column is refused")
    T.eq(S.errorCode(S.call("GET", "/api/tables/users/rows", { filter_col = "ghost", filter_op = "=", filter_val = "1" })),
        "VALIDATION_ERROR", "filtering on an unknown column is refused")
    T.eq(S.errorCode(S.call("GET", "/api/tables/users/rows", { page = "1e300" })), "VALIDATION_ERROR", "a huge page is refused")
    T.eq(S.errorCode(S.call("GET", "/api/tables/users/rows", { page = "1.5" })), "VALIDATION_ERROR", "a fractional page is refused")
    T.eq(#S.sent(), 0, "refused reads send no query")

    S.use(name)
    local createdAt = os.time({ year = 2026, month = 11, day = 22, hour = 10, min = 5, sec = 9 }) * 1000
    S.answer = function(sql)
        if sql:find("COUNT", 1, true) then return { { cnt = 1 } } end
        return { { id = 1, created_at = createdAt, avatar = "\0\255\1" } }
    end
    ok, payload = S.call("GET", "/api/tables/users/rows", {})
    local row = ok and payload.rows[1] or {}
    T.eq(row.created_at, "2026-11-22 10:05:09", "dates are shown in the server's local time")
    T.eq(row.avatar, "[binary, 3 bytes]", "binary values are not sent as raw bytes")

    -- ─── Inserts ──────────────────────────────────────────────────

    T.section(name .. ": inserts")

    S.use(name)
    S.answer = function(sql) if sql:find("^INSERT") then return pg and { { id = 42 } } or { affectedRows = 1, insertId = 42 } end end
    ok, payload = S.call("POST", "/api/tables/users/rows", nil, { data = { name = "Bob", vip = 1 }, nulls = { "created_at" } })
    T.check(ok, "the insert succeeds")
    T.sql(S.sent()[1].sql, {
        mysql = "INSERT INTO `users` (`name`, `vip`, `created_at`) VALUES (?, ?, NULL)",
        postgres = 'INSERT INTO "public"."users" ("name", "vip", "created_at") VALUES (?, ?, NULL) RETURNING "id"',
    }, "the insert quotes its columns" .. (pg and " and returns the id" or ""), name)
    T.eq(ok and payload.insertId, 42, "the generated id comes back")
    T.eq(S.sent()[1].params[2], pg and true or 1, pg and "1 for a boolean column is bound as true" or "1 is bound as is")

    S.use(name)
    T.eq(S.errorCode(S.call("POST", "/api/tables/users/rows", nil, { data = { ghost = 1 } })), "VALIDATION_ERROR",
        "an unknown column is refused")
    T.eq(S.errorCode(S.call("POST", "/api/tables/users/rows", nil, { data = { avatar = "x" } })), "VALIDATION_ERROR",
        "a binary column cannot be written")
    T.eq(#S.sent(), 0, "refused inserts send no statement")

    -- ─── Updates and deletes: the exact primary key ───────────────

    T.section(name .. ": updates and deletes keyed by the exact primary key")

    S.use(name)
    S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
    ok, payload = S.call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = "10" } })
    T.check(ok and payload.affectedRows == 1, "the update succeeds")
    T.sql(S.sent()[1].sql, {
        mysql = "UPDATE `users` SET `money` = ? WHERE `id` = ? LIMIT 1",
        postgres = 'UPDATE "public"."users" SET "money" = ? WHERE "id" = ?',
    }, "the update is keyed by the primary key", name)
    T.eq(S.events(), pg and "begin,commit" or "", pg and "PostgreSQL writes in a transaction" or "MySQL relies on LIMIT 1")

    S.use(name)
    local function refused(body, message)
        S.clear()
        T.eq(S.errorCode(S.call("PUT", "/api/tables/inventory/rows", nil, body)), "VALIDATION_ERROR", message)
        T.eq(#S.sent(), 0, message .. ": no statement")
    end
    refused({ pk = { item_id = 1 }, data = { qty = 2 } }, "a partial composite key is refused")
    refused({ pk = { item_id = 1, user_id = 2, qty = 3 }, data = { qty = 2 } }, "a key with an extra column is refused")
    refused({ pk = { qty = 3 }, data = { qty = 2 } }, "a non-key column as key is refused")
    refused({ pk = "item_id", pkValue = 1, data = { qty = 2 } }, "the single-column form cannot name half a composite key")
    refused({ pk = { item_id = 1, user_id = 2 }, data = { ghost = 2 } }, "an unknown column in data is refused")
    S.clear()
    T.eq(S.errorCode(S.call("DELETE", "/api/tables/logs/rows", nil, { pk = { message = "x" } })), "VALIDATION_ERROR",
        "a table without primary key cannot be edited")

    S.use(name)
    S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
    ok = S.call("PUT", "/api/tables/inventory/rows", nil, { pk = { user_id = 2, item_id = 1 }, data = { qty = 5 } })
    T.check(ok, "the full composite key is accepted")
    T.sql(S.sent()[1].sql, "UPDATE " .. qt("inventory") .. " SET " .. q("qty") .. " = ? WHERE " .. q("item_id") .. " = ? AND "
        .. q("user_id") .. " = ?" .. (pg and "" or " LIMIT 1"), "every key part reaches the WHERE clause", name)

    S.use(name)
    S.answer = function(sql) if sql:find("^UPDATE") then return 0 end end
    T.eq(S.errorCode(S.call("PUT", "/api/tables/users/rows", nil, { pk = { id = 9 }, data = { money = 1 } })), "NOT_FOUND",
        "an update that finds no row is NOT_FOUND")
    T.eq(#S.sent(), 1, "no existence probe: affectedRows counts the rows found")

    S.use(name)
    S.answer = function(sql) if sql:find("^DELETE") then return 1 end end
    ok = S.call("DELETE", "/api/tables/users/rows", nil, { pk = { id = 7 } })
    T.check(ok, "the delete succeeds")
    T.sql(S.sent()[1].sql, "DELETE FROM " .. qt("users") .. " WHERE " .. q("id") .. " = ?" .. (pg and "" or " LIMIT 1"),
        "the delete removes one row by primary key", name)

    if pg then
        S.use(name)
        S.answer = function(sql) if sql:find("^UPDATE") or sql:find("^DELETE") then return 2 end end
        T.eq(S.errorCode(S.call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = 1 } })), "CONFLICT",
            "an update that matched two rows is refused")
        T.eq(S.events(), "begin,rollback", "and rolled back")
        S.clear()
        T.eq(S.errorCode(S.call("DELETE", "/api/tables/users/rows", nil, { pk = { id = 7 } })), "CONFLICT",
            "a delete that matched two rows is refused")
        T.eq(S.events(), "begin,rollback", "and rolled back")
    end

    -- ─── Driver errors never reach the browser ────────────────────

    T.section(name .. ": driver errors reach the browser as a code only")

    S.use(name)
    loggedEvents = {}
    S.answer = function(sql)
        if sql:find("^INSERT") then
            return DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint users_name_key",
                { dbMessage = "Duplicate entry 'secret-value' for key 'users_name_key'" })
        end
    end
    ok, payload = S.call("POST", "/api/tables/users/rows", nil, { data = { name = "secret-value" } })
    T.eq(S.errorCode(ok, payload), "CONFLICT", "a unique violation is a CONFLICT")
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

    S.use(name)
    S.answer = function(sql) if sql:find("^SELECT %*") then return DriverMock.failure("QUERY_TIMEOUT", "query timed out after 60000 ms") end end
    T.eq(S.errorCode(S.call("GET", "/api/tables/users/rows", {})), "TIMEOUT", "a query timeout is a TIMEOUT")

    -- An SQL user without the rights on a table: a stable answer, not a 500 the page retries.
    S.use(name)
    S.answer = function(sql) if sql:find("^SELECT %*") then return DriverMock.failure("PERMISSION_DENIED", "permission denied") end end
    ok, payload = S.call("GET", "/api/tables/users/rows", {})
    T.eq(S.errorCode(ok, payload), "FORBIDDEN", "a permission denied is FORBIDDEN")
    T.check(type(payload) == "table" and payload.status == 403 and payload.retryable == false,
        "a permission denied answers 403 and is not retried")
    T.eq(type(payload) == "table" and payload.reason, "PERMISSION_DENIED", "the stable driver code is the reason")

    for _, code in ipairs({ "AUTH_UNSUPPORTED", "AUTH_FAILED", "TLS_REQUIRED", "CONFIG_INVALID" }) do
        S.use(name)
        S.answer = function(sql) if sql:find("^SELECT COUNT") then return DriverMock.failure(code, "connection refused") end end
        T.eq(S.errorCode(S.call("GET", "/api/tables/users/count")), "SERVICE_UNAVAILABLE", code .. " is SERVICE_UNAVAILABLE")
    end

    S.use(name)
    ok, payload = S.call("GET", "/api/connection")
    T.eq(ok and payload.dialect, name, "the connection route names the dialect")
end

T.finish()
