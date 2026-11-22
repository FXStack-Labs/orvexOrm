-- tests/test_studio_dialect_types.lua
-- Column types and write outcomes of the Studio on both dialects (J11 review): `=` without
-- case only on character columns (a PostgreSQL uuid has no lower()), text columns folded
-- like varchar, JSON columns neither sorted nor compared, binary columns neither filtered
-- nor sorted (no content oracle) nor usable as a key, generated columns read-only on the
-- server, and the PostgreSQL write session: bounded in time, one at a time, and its
-- outcomes (pool busy, aborted, expired, commit unknown) mapped to Studio codes.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_studio_dialect_types.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local S = require("tests.support.studio_api")
local DriverMock = require("tests.support.driver_mock")
local Logger = require("utils.logger")

local Mock = S.Mock
Logger.setSink(function() end)

local function reason(ok, result)
    if ok or type(result) ~= "table" then return nil end
    return result.reason
end

local function rowsSql(name, params)
    S.use(name)
    S.call("GET", "/api/tables/users/rows", params)
    local first = S.sent()[1]
    return first and first.sql
end

for _, name in ipairs({ "mysql", "postgres" }) do
    local pg = name == "postgres"
    local function q(id) return S.quote(name, id) end
    local function qt(id) return S.quoteTable(name, id) end
    local selectUsers = "SELECT * FROM " .. qt("users") .. " WHERE "

    -- ─── Equality without case: character columns only ────────────

    T.section(name .. ": equality without case on character columns only")

    T.sql(rowsSql(name, { filter_col = "token", filter_op = "=", filter_val = "0b5e1c9a-4f0e-4c7b-9a51-3d2f6e8b7c10" }),
        selectUsers .. q("token") .. " = ? LIMIT ? OFFSET ?",
        pg and "a uuid column is compared without LOWER() (no lower(uuid))" or "a CHAR column relies on the collation", name)
    T.sql(rowsSql(name, { filter_col = "token", filter_op = "!=", filter_val = "x" }),
        selectUsers .. q("token") .. " != ? LIMIT ? OFFSET ?", "!= on a uuid column too", name)
    T.sql(rowsSql(name, { filter_col = "bio", filter_op = "=", filter_val = "Hello" }), {
        mysql = "SELECT * FROM `users` WHERE `bio` = ? LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "public"."users" WHERE LOWER("bio") = LOWER(?) LIMIT ? OFFSET ?',
    }, "a text column ignores case like a varchar column", name)
    T.sql(rowsSql(name, { filter_col = "bio", filter_op = "!=", filter_val = "Hello" }), {
        mysql = "SELECT * FROM `users` WHERE `bio` != ? LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "public"."users" WHERE LOWER("bio") != LOWER(?) LIMIT ? OFFSET ?',
    }, "!= on a text column too", name)

    -- ─── JSON and binary columns ──────────────────────────────────

    T.section(name .. ": JSON and binary columns are neither sorted nor compared")

    local function refusedRead(params, message)
        S.use(name)
        T.eq(S.errorCode(S.call("GET", "/api/tables/users/rows", params)), "VALIDATION_ERROR", message)
        T.eq(#S.sent(), 0, message .. ": no statement")
    end
    refusedRead({ sort = "meta" }, "sorting on a JSON column is refused")
    for _, op in ipairs({ "=", "!=", "<", ">", "<=", ">=" }) do
        refusedRead({ filter_col = "meta", filter_op = op, filter_val = "{}" }, op .. " on a JSON column is refused")
    end
    T.sql(rowsSql(name, { filter_col = "meta", filter_op = "LIKE", filter_val = "gold" }), {
        mysql = "SELECT * FROM `users` WHERE `meta` LIKE ? ESCAPE '!' LIMIT ? OFFSET ?",
        postgres = 'SELECT * FROM "public"."users" WHERE CAST("meta" AS TEXT) ILIKE ? ESCAPE \'!\' LIMIT ? OFFSET ?',
    }, "LIKE still searches the text of a JSON column", name)
    T.sql(rowsSql(name, { filter_col = "meta", filter_op = "IS NULL" }), selectUsers .. q("meta") .. " IS NULL LIMIT ? OFFSET ?",
        "IS NULL on a JSON column", name)

    refusedRead({ sort = "avatar" }, "sorting on a binary column is refused")
    for _, op in ipairs({ "=", "!=", "<", ">", "LIKE" }) do
        refusedRead({ filter_col = "avatar", filter_op = op, filter_val = "ab" }, op .. " on a binary column is refused")
    end
    T.sql(rowsSql(name, { filter_col = "avatar", filter_op = "IS NOT NULL" }),
        selectUsers .. q("avatar") .. " IS NOT NULL LIMIT ? OFFSET ?", "IS NOT NULL on a binary column", name)

    -- ─── Generated columns and binary keys ────────────────────────

    T.section(name .. ": generated columns and binary keys")

    S.use(name)
    local ok, payload = S.call("GET", "/api/tables/users/schema")
    local byName = {}
    for _, column in ipairs(ok and payload.schema or {}) do byName[column.name] = column end
    T.eq(byName.doubled and byName.doubled.generated, true, "a generated column is flagged")
    T.eq(byName.money and byName.money.generated, false, "a plain column is not")
    T.eq(byName.token and byName.token.rawType, pg and "uuid" or "char(36)", "rawType is sent")

    local function refusedWrite(method, tableName, body, message)
        S.use(name)
        T.eq(S.errorCode(S.call(method, "/api/tables/" .. tableName .. "/rows", nil, body)), "VALIDATION_ERROR", message)
        T.eq(#S.sent(), 0, message .. ": no statement")
    end
    refusedWrite("POST", "users", { data = { name = "a", doubled = 4 } }, "a generated column cannot be inserted")
    refusedWrite("PUT", "users", { pk = { id = 1 }, data = { doubled = 4 } }, "a generated column cannot be updated")
    refusedWrite("PUT", "users", { pk = { id = 1 }, data = {}, nulls = { "doubled" } }, "nor set to NULL")
    refusedWrite("PUT", "hashes", { pk = { digest = "[binary, 16 bytes]" }, data = { label = "x" } },
        "a row keyed by a binary column cannot be edited")
    refusedWrite("DELETE", "hashes", { pk = { digest = "[binary, 16 bytes]" } }, "nor deleted")

    -- ─── Inserts and unchanged updates ────────────────────────────

    T.section(name .. ": composite-key insert and unchanged update")

    S.use(name)
    S.answer = function(sql) if sql:find("^INSERT") then return { affectedRows = 1 } end end
    ok, payload = S.call("POST", "/api/tables/inventory/rows", nil, { data = { item_id = 1, user_id = 2, qty = 3 } })
    T.check(ok, "an insert into a composite-key table succeeds")
    T.sql(S.sent()[1].sql, "INSERT INTO " .. qt("inventory") .. " (" .. q("item_id") .. ", " .. q("qty") .. ", "
        .. q("user_id") .. ") VALUES (?, ?, ?)", "without RETURNING: the key has two columns", name)
    T.eq(ok and payload.insertId, nil, "and no generated id")

    S.use(name)
    S.answer = function(sql) if sql:find("^UPDATE") then return { affectedRows = 1, changedRows = 0 } end end
    ok, payload = S.call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = 10 } })
    T.check(ok and payload.affectedRows == 1, "an update that changes nothing on an existing row still succeeds")

    -- ─── Write outcomes ───────────────────────────────────────────

    T.section(name .. ": write outcomes")

    S.use(name)
    if pg then
        Mock.beginResult = DriverMock.failure("POOL_BUSY", "no connection left for a session")
    else
        S.answer = function(sql) if sql:find("^UPDATE") then return DriverMock.failure("POOL_BUSY", "pool busy") end end
    end
    ok, payload = S.call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = 1 } })
    T.eq(S.errorCode(ok, payload), "SERVICE_UNAVAILABLE", "POOL_BUSY is SERVICE_UNAVAILABLE (503)")
    T.eq(reason(ok, payload), "POOL_BUSY", "with its reason")
end

-- ─── PostgreSQL write session ─────────────────────────────────────

T.section("postgres: the write session")

local function update()
    return S.call("PUT", "/api/tables/users/rows", nil, { pk = { id = 7 }, data = { money = 1 } })
end

S.use("postgres")
S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
update()
local session = Mock.sessions["session-1"] or {}
T.check(session.opts and math.type(session.opts.timeoutMs) == "integer", "the session has a time limit")
local updateEntry = S.sent()[1] or {}
T.check(updateEntry.opts and math.type(updateEntry.opts.timeoutMs) == "integer", "the statement has a time limit")
T.check(updateEntry.opts.timeoutMs < session.opts.timeoutMs, "shorter than the session")

S.use("postgres")
Mock.commitResult = DriverMock.failure("COMMIT_UNKNOWN", "the connection was lost during COMMIT")
S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
local ok, payload = update()
T.eq(S.errorCode(ok, payload), "CONFLICT", "COMMIT_UNKNOWN is not an internal error")
T.eq(reason(ok, payload), "COMMIT_UNKNOWN", "its reason tells the page to reload and check")
T.eq(type(payload) == "table" and payload.retryable, false, "and the browser is not told to retry")

S.use("postgres")
Mock.commitResult = DriverMock.failure("TX_ABORTED", "the transaction is aborted")
S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
ok, payload = update()
T.eq(S.errorCode(ok, payload), "SERVICE_UNAVAILABLE", "TX_ABORTED is SERVICE_UNAVAILABLE: nothing was written")

S.use("postgres")
S.answer = function(sql) if sql:find("^UPDATE") then return DriverMock.failure("SESSION_EXPIRED", "the session expired") end end
ok, payload = update()
T.eq(S.errorCode(ok, payload), "TIMEOUT", "SESSION_EXPIRED is a TIMEOUT")
T.eq(S.events(), "begin,rollback", "and the session is rolled back")

S.use("postgres")
local nested = {}
S.answer = function(sql)
    if sql:find("^UPDATE") then
        nested.ok, nested.payload = update()
        return 1
    end
end
ok = update()
T.check(ok, "the first write succeeds")
T.eq(S.errorCode(nested.ok, nested.payload), "SERVICE_UNAVAILABLE", "a second write while one is in flight is refused")
T.eq(reason(nested.ok, nested.payload), "STUDIO_WRITE_BUSY", "with its reason")
T.eq(S.events(), "begin,commit", "the refused write opens no session")
S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
T.check(update(), "the next write runs once the first one is done")

S.use("postgres")
S.answer = function(sql) if sql:find("^UPDATE") then return DriverMock.failure("QUERY_TIMEOUT", "canceled") end end
update()
S.answer = function(sql) if sql:find("^UPDATE") then return 1 end end
T.check(update(), "a failed write releases the slot too")

T.finish()
