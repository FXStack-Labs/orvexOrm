-- tests/test_model_postgres.lua
-- Models, instances, relations, transactions and the cache on a PostgreSQL adapter
-- (plan 2.0 J7), against the orvexorm export double: RETURNING ids, DEFAULT VALUES,
-- LOWER equality and ILIKE, booleans, upsert conflict targets, ORM.binary and cache
-- invalidation of quoted ("ident") tables.
-- Run: sh scripts/lua-tests.sh tests/test_model_postgres.lua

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
local ORM = require("core.orm")

local pg = Adapter.new(Driver.new(), { dialect = "postgres" })
ORM.setAdapter(pg)

local PLAYER_FIELDS = { id = "number", identifier = "string", name = "string", vip = "boolean", avatar = "string" }
local Players = ORM.model("players", PLAYER_FIELDS, { adapter = pg })
local Posts = ORM.model("posts", { id = "number", user_id = "number", title = "string" }, { adapter = pg })
local Users = ORM.model("users", { id = "number", name = "string" }, { adapter = pg })
Users.hasMany("posts", Posts, { foreignKey = "user_id" })

local function reset()
    Mock.reset()
    ORM.flushCache()
end

---@return string[]
local function sentSql()
    local list = {}
    for i, entry in ipairs(Mock.log) do list[i] = entry.sql end
    for _, batch in ipairs(Mock.txLog) do
        for _, q in ipairs(batch) do list[#list + 1] = q.sql end
    end
    return list
end

local everySql = {}
local function remember()
    for _, sql in ipairs(sentSql()) do everySql[#everySql + 1] = sql end
end

-- ─── create: RETURNING and DEFAULT VALUES ───

T.section("create reads the id back with RETURNING")

reset()
local bob = Players.create({ name = "Bob", vip = true })
T.eq(Mock.log[1].sql, 'INSERT INTO "players" ("name", "vip") VALUES (?, ?) RETURNING "id"', "INSERT ... RETURNING the primary key")
T.eq(Mock.log[1].params[2], true, "a boolean is bound as is")
T.eq(Mock.log[1].opts and Mock.log[1].opts.insertIdColumn, "id", "the driver reads the id from the primary key column")
T.eq(bob.id, 1, "the instance gets the generated id")
remember()

reset()
Mock.results[1] = DriverMock.ok({ rows = { { id = 42 } }, affectedRows = 1, changedRows = 0, warnings = 0 })
T.eq(Players.create({ name = "Ann" }).id, 42, "without insertId, the RETURNING row gives the id")
remember()

reset()
Players.create({})
T.eq(Mock.log[1].sql, 'INSERT INTO "players" DEFAULT VALUES RETURNING "id"', "an empty row is DEFAULT VALUES")
remember()

reset()
local avatar = ORM.binary("\0\255")
Players.create({ name = "Pic", avatar = avatar })
T.eq(Mock.log[1].params[1], avatar, "an ORM.binary() value is written through a string field")
remember()

reset()
local mysqlAdapter = Adapter.new(Driver.new(), { dialect = "mysql" })
local MyPlayers = ORM.model("players", PLAYER_FIELDS, { adapter = mysqlAdapter })
Mock.results[1] = 0
T.eq(MyPlayers.create({ name = "NoAuto" }).id, nil, "MySQL: an insert id of 0 (no AUTO_INCREMENT) is no id")
T.eq(Mock.log[1].sql, "INSERT INTO `players` (`name`) VALUES (?)", "MySQL: no RETURNING clause")

-- ─── reads: LOWER equality and ILIKE ───

T.section("reads compare text without case")

reset()
Players.find({ name = "bob" })
T.eq(Mock.log[1].sql, 'SELECT * FROM "players" WHERE LOWER("name") = LOWER(?) LIMIT 1', "find on a string column uses LOWER()")
reset()
Players.findAll({ id = 3 })
T.eq(Mock.log[1].sql, 'SELECT * FROM "players" WHERE "id" = ?', "the primary key keeps =")
reset()
Players.findAll({ ["players.identifier"] = "License:A" })
Players.count({ ["players.identifier"] = "License:A" })
Players.delete({ ["players.identifier"] = "License:A" })
T.eq(Mock.log[1].sql, 'SELECT * FROM "players" WHERE LOWER("players"."identifier") = LOWER(?)',
    "findAll folds the case of a key qualified by its table")
T.eq(Mock.log[2].sql, 'SELECT COUNT(*) AS cnt FROM "players" WHERE LOWER("players"."identifier") = LOWER(?)',
    "count folds it the same way")
T.eq(Mock.log[3].sql, 'DELETE FROM "players" WHERE LOWER("players"."identifier") = LOWER(?)', "delete too")
reset()
Players.findAll({ ["players.id"] = 3 })
T.eq(Mock.log[1].sql, 'SELECT * FROM "players" WHERE "players"."id" = ?', "a qualified primary key keeps =")
remember()
reset()
Players.query():where("name", "LIKE", "%b%"):orderBy("name"):get()
T.eq(Mock.log[1].sql, 'SELECT * FROM "players" WHERE "name" ILIKE ? ESCAPE \'!\' ORDER BY "name" ASC NULLS FIRST',
    "LIKE becomes ILIKE and NULLs sort first, like MySQL")
remember()

-- ─── writes ───

T.section("writes")

reset()
Players.update({ vip = false }, { identifier = "license:A" })
T.eq(Mock.log[1].sql, 'UPDATE "players" SET "vip" = ? WHERE LOWER("identifier") = LOWER(?)', "update quotes and folds case")
reset()
Players.findAll({ vip = 1 })
T.eq(Mock.log[1].params[1], true, "1 compared with a boolean column is bound as true (PostgreSQL refuses boolean = integer)")
remember()

reset()
Mock.results[1] = { { id = 7, name = "a" } }
local seven = Players.find({ id = 7 })
seven:update({ name = "b" })
T.eq(Mock.log[2].sql, 'UPDATE "players" SET "name" = ? WHERE "id" = ?', "instance writes target the primary key")
seven:delete()
T.eq(Mock.log[3].sql, 'DELETE FROM "players" WHERE "id" = ?', "instance delete")
remember()

T.section("upsert conflict targets (ADR 0008)")

reset()
Players.upsert({ id = 3, name = "x" })
T.eq(Mock.log[1].sql, 'INSERT INTO "players" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = EXCLUDED."name"',
    "the default target is the primary key, left out of the update")
reset()
Mock.results[1] = DriverMock.ok({ rows = {}, affectedRows = 1, changedRows = 0, warnings = 0 })
T.eq(Players.upsert({ id = 3, name = "x" }), true, "an upsert without insert id (no RETURNING) is not a failed write")
T.eq(Players.update({ name = "y" }, { id = 3 }), 1, "the bundled driver's affected rows are read from its result")
reset()
T.raises(function() Players.upsert({ identifier = "x", name = "y" }) end,
    "without the primary key in the row, PostgreSQL needs opts.conflict", "conflict")
T.eq(#Mock.log, 0, "nothing was sent")
Players.upsert({ identifier = "x", name = "y" }, { conflict = { "identifier" } })
T.eq(Mock.log[1].sql, 'INSERT INTO "players" ("identifier", "name") VALUES (?, ?) ON CONFLICT ((LOWER("identifier"))) '
    .. 'DO UPDATE SET "name" = EXCLUDED."name"', "a string target is inferred through its LOWER() index")
T.raises(function() Players.upsert({ id = 1 }, { conflict = {} }) end, "an empty conflict list is refused", "conflict")
remember()

T.section("transactions")

reset()
T.raises(function() ORM.transaction(function(tx) tx:upsert("players", { id = 1, name = "a" }) end, pg) end,
    "tx:upsert without a model and without conflict is refused on PostgreSQL", "conflict")
ORM.transaction(function(tx) tx:upsert("players", { id = 1, name = "a" }, { conflict = { "id" } }) end, pg)
T.eq(Mock.txLog[1][1].sql, 'INSERT INTO "players" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = EXCLUDED."name"',
    "tx:upsert with opts.conflict")
remember()

-- ─── relations ───

T.section("relations")

reset()
Mock.results[1] = { { id = 1, name = "u" } }
Users.find({ id = 1 }, { include = { "posts" } })
T.eq(Mock.log[2] and Mock.log[2].sql, 'SELECT * FROM "posts" WHERE "user_id" IN (?)', "eager loading quotes for PostgreSQL")
remember()
reset()
Users.whereHas("posts", function(q) q:where("title", "x") end):get()
T.eq(Mock.log[1].sql, 'SELECT * FROM "users" WHERE EXISTS (SELECT 1 FROM "posts" WHERE "posts"."user_id" = "users"."id" '
    .. 'AND LOWER("title") = LOWER(?))', "whereHas correlates with quoted identifiers")
remember()
reset()
Mock.results[1] = { { id = 1, name = "u" } }
Users.countByRelation("posts")
remember()
reset()
local Roles = ORM.model("roles", { id = "number", name = "string" }, { adapter = pg })
Users.belongsToMany("roles", Roles, { pivot = "user_roles", foreignKey = "user_id", otherKey = "role_id" })
Users.createWith({ name = "u", roles = { { name = "admin" } } })
T.eq(Mock.txLog[1] and Mock.txLog[1][1].sql, 'INSERT INTO "user_roles" ("role_id", "user_id") VALUES (?, ?)',
    "createWith writes the belongsToMany pivot in the adapter's dialect")
remember()

-- ─── raw SQL and the cache ───

T.section("cache invalidation of quoted tables (risk R7)")

reset()
ORM.enableCache()
Players.find({ id = 3 })
Players.find({ id = 3 })
T.eq(#Mock.log, 1, "the second find is served by the cache")
ORM.raw('UPDATE "other_table" SET "a" = ?', { 1 })
Players.find({ id = 3 })
T.eq(#Mock.log, 2, "a write to another quoted table keeps the players entry")
ORM.raw('UPDATE "public"."players" SET "name" = ? WHERE "id" = ?', { "z", 3 })
Players.find({ id = 3 })
T.eq(#Mock.log, 4, 'a write to "public"."players" invalidates it')
ORM.disableCache()

T.section("named parameters are refused")

T.raises(function() Players.query():whereRaw("name = @name", { ["@name"] = "x" }) end,
    "whereRaw refuses @name params", "named parameters (@name)")
T.raises(function() ORM.raw("SELECT 1 WHERE @a = 1", { ["@a"] = 1 }) end, "ORM.raw refuses @name params", "named parameters")

-- ─── server variant ───

T.section("models follow the adapter's dialect after ORM.ready()")

local mariadb = Adapter.new(Driver.new(), { dialect = "mysql" })
local Codes = ORM.model("codes", { id = "number", code = "string" }, { adapter = mariadb })
local generic = Codes._query.dialect
mariadb:useServer({ dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.34-MariaDB" })
T.check(mariadb.dialect ~= generic, "useServer replaces the adapter's dialect with the server variant")
T.eq(Codes._query.dialect, mariadb.dialect, "a model declared before useServer writes with the server variant")
reset()
Codes.create({ code = "a" })
T.eq(Mock.log[1].sql, "INSERT INTO `codes` (`code`) VALUES (?)", "the variant writes the same DML")

-- ─── every statement ───

T.section("no MySQL syntax reaches PostgreSQL")

local backtick = nil
for _, sql in ipairs(everySql) do
    if sql:find("`", 1, true) or sql:find("ON DUPLICATE", 1, true) then backtick = sql end
end
T.eq(backtick, nil, ("no backtick nor ON DUPLICATE KEY in the %d statements sent"):format(#everySql))

T.section("createMany of empty rows")

reset()
local Defaults = ORM.model("pg_defaults", { id = "number", name = "string" }, { adapter = pg })
Defaults.createMany({ {}, {}, {} })
T.eq(Mock.log[1].sql, 'INSERT INTO "pg_defaults" SELECT FROM generate_series(1, 3)', "one row of defaults per empty row")
reset()
Defaults.createMany({ {} })
T.eq(Mock.log[1].sql, 'INSERT INTO "pg_defaults" DEFAULT VALUES', "a single empty row")

T.finish()
