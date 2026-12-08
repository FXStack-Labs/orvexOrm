-- tests/test_query_dialects.lua
-- core/query.lua bound to a dialect (Query.with, plan 2.0 J7): golden SQL under MySQL and
-- PostgreSQL (tests/golden/query.json), typed columns (LOWER equality on `string`
-- columns, exact case on `exact_string` ones, booleans), RETURNING, DEFAULT VALUES,
-- upsert conflict targets and their validation, binary values.
-- Run: sh scripts/lua-tests.sh tests/test_query_dialects.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Golden = require("tests.support.golden")
local Dialect = require("database.dialect")
local Helpers = require("utils.helpers")
local Result = require("database.result")
local Query = require("core.query")
local Transaction = require("core.transaction")
local Relations = require("core.relations")

local NULL = Helpers.NULL
local STAMP = "2026-01-01 00:00:00"
local USERS = {
    id = "number", identifier = "string", name = "string", money = "number", vip = "boolean",
    meta = "json", created_at = "datetime", updated_at = "datetime", deleted_at = "datetime",
    token = "exact_string",
}
local COLUMNS = { types = USERS, primaryKey = "id" }

---@param d OrvexDialect
local function typed(d) return Query.with(d, COLUMNS) end

---@param q OrvexQueryResult
local function unpackQuery(q) return q.sql, q.params end

--- users.belongsToMany(roles) through the composite-key pivot user_roles (user_id, role_id).
---@param d OrvexDialect
local function rolesPivot(d)
    return {
        model = { _adapter = { dialect = d }, _primaryKey = "id" },
        pivot = "user_roles", localKey = "id", foreignKey = "user_id", otherKey = "role_id",
    }
end

-- ─── Golden SQL ───

T.section("golden SQL (tests/golden/query.json)")

Golden.check(T, "query", {
    ["insert.returning"] = function(d)
        return unpackQuery(typed(d).insert("users", { name = "Bob", vip = true, money = 5 }, { returning = "id" }))
    end,
    ["insert.defaultValues"] = function(d) return unpackQuery(typed(d).insert("users", {}, { returning = "id" })) end,
    ["insert.booleanFromInteger"] = function(d) return unpackQuery(typed(d).insert("users", { name = "Bob", vip = 1 })) end,
    ["insert.null"] = function(d) return unpackQuery(typed(d).insert("users", { name = "Bob", meta = NULL })) end,
    insertMany = function(d)
        return unpackQuery(typed(d).insertMany("users", { { name = "a", vip = 0 }, { name = "b", vip = true } }))
    end,
    ["select.typedWhere"] = function(d) return unpackQuery(typed(d).select("users", { name = "Bob", id = 3 }, nil, 1)) end,
    ["select.columns"] = function(d)
        return unpackQuery(typed(d).select("users", { identifier = "license:x" }, "id, name"))
    end,
    ["select.exactString"] = function(d) return unpackQuery(typed(d).select("users", { token = "AbC" })) end,
    ["select.booleanWhere"] = function(d) return unpackQuery(typed(d).select("users", { vip = 1 })) end,
    ["select.untyped"] = function(d) return unpackQuery(Query.with(d).select("users", { name = "Bob" })) end,
    ["select.qualifiedString"] = function(d)
        return unpackQuery(typed(d).select("users", { ["users.identifier"] = "License:A" }))
    end,
    ["update.qualifiedString"] = function(d)
        return unpackQuery(typed(d).update("users", { money = 1 }, { ["users.identifier"] = "License:A" }))
    end,
    ["update.softDelete"] = function(d)
        return unpackQuery(typed(d).update("users", { vip = 0, name = NULL }, { id = 3 }, { "deleted_at" }))
    end,
    ["update.stringWhere"] = function(d)
        return unpackQuery(typed(d).update("users", { money = 1 }, { identifier = "license:x" }))
    end,
    ["pivot.attach"] = function(d)
        return unpackQuery(Relations.attachQuery({ id = 3 }, rolesPivot(d), { id = 2 }))
    end,
    ["pivot.detach"] = function(d)
        return unpackQuery(Relations.detachQuery({ id = 3 }, rolesPivot(d), { id = 2 }))
    end,
    ["delete.string"] = function(d) return unpackQuery(typed(d).delete("users", { name = "Bob" })) end,
    restore = function(d) return unpackQuery(typed(d).restore("users", { id = 3 }, { updated_at = STAMP })) end,
    ["upsert.primaryKey"] = function(d)
        return unpackQuery(typed(d).upsert("users", { id = 3, name = "Bob", money = 5 }))
    end,
    ["upsert.conflictString"] = function(d)
        return unpackQuery(typed(d).upsert("users", { identifier = "license:x", money = 5 }, nil, { "identifier" }))
    end,
    ["upsert.conflictExactString"] = function(d)
        return unpackQuery(typed(d).upsert("users", { token = "AbC", money = 5 }, nil, { "token" }))
    end,
    ["upsert.nothingToUpdate"] = function(d) return unpackQuery(typed(d).upsert("users", { id = 3 })) end,
    ["upsert.updateFields"] = function(d)
        return unpackQuery(typed(d).upsert("users", { id = 3, name = "Bob", created_at = STAMP }, { id = true, name = true }))
    end,
    increment = function(d)
        return unpackQuery(typed(d).increment("users", "money", 5, { identifier = "license:x" }, { "deleted_at" },
            { updated_at = STAMP }))
    end,
    decrement = function(d) return unpackQuery(typed(d).decrement("users", "money", 2, { id = 3 })) end,
    selectJoin = function(d)
        return unpackQuery(Query.with(d).selectJoin("roles", "user_roles", "role_id", "id", "user_id", 1))
    end,
})

-- ─── Binding ───

T.section("Query.with: one bound query per dialect")

local PG = Dialect.get("postgres")
local MySQL = Dialect.get("mysql")
T.eq(Query.with(PG), Query.with(PG), "an untyped bound query is shared per dialect")
T.eq(Query.with(PG).dialect, PG, "the bound query names its dialect")
T.eq(Query.with(nil).dialect, MySQL, "no dialect is the default (mysql)")
T.eq(Query.with("postgres").dialect, PG, "a dialect name is resolved")
T.eq(Query.insert("t", { a = 1 }).sql, Query.with(MySQL).insert("t", { a = 1 }).sql,
    "the module functions are the default dialect's")
T.eq(Query.with(Dialect.forServer({ dialect = "mysql", flavor = "mariadb" })).dialect.name, "mysql",
    "a server variant binds like its dialect")

-- ─── Upsert conflict targets (ADR 0008) ───

T.section("upsert conflict targets")

T.raises(function() Query.with(PG).upsert("users", { id = 1, name = "a" }) end,
    "an untyped upsert on PostgreSQL without a conflict target is refused", "conflict")
T.raises(function() typed(PG).upsert("users", { identifier = "x", money = 1 }) end,
    "PostgreSQL: the default target (primary key) must be among the inserted columns", "conflict")
T.eq(typed(MySQL).upsert("users", { identifier = "x", money = 1 }).sql,
    "INSERT INTO `users` (`identifier`, `money`) VALUES (?, ?) ON DUPLICATE KEY UPDATE `identifier` = VALUES(`identifier`), "
        .. "`money` = VALUES(`money`)",
    "MySQL: without the key in the row, any unique key decides and every column is updated")
T.eq(Query.with(MySQL).upsert("users", { id = 1, name = "a" }).sql,
    "INSERT INTO `users` (`id`, `name`) VALUES (?, ?) ON DUPLICATE KEY UPDATE `id` = VALUES(`id`), `name` = VALUES(`name`)",
    "MySQL: an untyped upsert keeps the 1.x SQL")

T.section("upsert conflict validation")

for _, conflict in ipairs({ "name", {}, { name = true } }) do
    T.raises(function() Query.with(MySQL, COLUMNS).upsert("users", { id = 1, name = "A" }, nil, conflict) end,
        ("a conflict of %s is refused, even on MySQL"):format(type(conflict) == "table" and "a non-array table" or "a string"),
        'conflict must be a non-empty array of column names, e.g. { conflict = { "identifier" } }')
end
T.raises(function() Transaction.new({ dialect = MySQL }):upsert("users", { id = 1, name = "A" }, { conflict = "name" }) end,
    "tx:upsert refuses a string conflict on MySQL", "non-empty array of column names")
T.raises(function() Transaction.new({ dialect = PG }):upsert("users", { id = 1, name = "A" }, { conflict = "name" }) end,
    "tx:upsert names the expected form on PostgreSQL too", "non-empty array of column names")
T.raises(function() Transaction.new({ dialect = MySQL }):upsert("users", { id = 1 }, "id") end,
    "tx:upsert refuses opts that are not a table", "opts must be a table")

for _, d in ipairs({ MySQL, PG }) do
    T.raises(function() typed(d).upsert("users", { id = 3, identifier = "x", money = 1 }, nil, { "identifier" }) end,
        d.name .. ": a conflict target without the primary key refuses data that carries the key",
        "the data carries the primary key 'id'")
    T.check(pcall(typed(d).upsert, "users", { id = 3, identifier = "x" }, nil, { "id", "identifier" }),
        d.name .. ": a target that holds the primary key accepts it")
end

-- ─── Values ───

T.section("written values")

local binary = Result.binary("\0\255raw")
local q = typed(PG).insert("users", { name = "a", meta = binary })
T.eq(q.params[1], binary, "an ORM.binary() marker is bound as is")
T.raises(function() typed(PG).insert("users", { name = { "a" } }) end,
    "a plain table is still refused as a written value", "string, number or boolean")
T.raises(function() typed(PG).select("users", { name = binary }) end,
    "a binary marker is not a where value", "string, number or boolean")
q = typed(PG).update("users", { money = 1 }, { identifier = 42 })
T.eq(q.sql, 'UPDATE "users" SET "money" = ? WHERE "identifier" = ?', "LOWER() only applies to a string value")
q = Query.with(PG, { types = { code = "string" }, primaryKey = "code" }).delete("codes", { code = "AbC" })
T.eq(q.sql, 'DELETE FROM "codes" WHERE "code" = ?', "a string primary key stays case-sensitive")

-- ─── Written tables ───

T.section("written tables per dialect")

local tables = Query.with(PG).writtenTables('UPDATE "public"."Users" SET "a" = 1')
T.eq(tables and tables[1], "Users", "a quoted PostgreSQL table is read, schema dropped (the cache folds the case)")
tables = Query.with(MySQL).writtenTables("UPDATE `users` SET a = 1")
T.eq(tables and tables[1], "users", "a quoted MySQL table is read")

T.finish()
