-- tests/test_security_where.lua
-- Regression tests for the where-value hardening: operator conditions only
-- through ORM.op markers, scalar-only bound values (where, IN, cursors,
-- pivot keys, relation keys, instance identity) and the identity of
-- instances read through joins.
-- Run: sh scripts/lua-tests.sh tests/test_security_where.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults = Mock.log, Mock.results
local reset = Mock.reset

local ORM = require("core.orm")
local Builder = require("core.builder")

-- ─── Fixtures ──────────────────────────────────────────────────────

local Account = ORM.model("accounts", {
    identifier = "string", pin = "string", money = "number",
}, { primaryKey = "identifier" })

local Trashable = ORM.model("trashables", {
    id = "number", name = "string",
}, { softDelete = true })

local User = ORM.model("users", {
    id = "number", identifier = "string", money = "number",
})

local Post = ORM.model("posts", {
    id = "number", user_id = "number", title = "string",
})

local Role = ORM.model("roles", { id = "number", name = "string" })

User.hasMany("posts", Post, { foreignKey = "user_id" })
User.belongsToMany("roles", Role, { pivot = "user_roles", foreignKey = "user_id", otherKey = "role_id" })
Post.belongsTo("author", User, { foreignKey = "user_id" })

local FORGED = { "LIKE", "%" }

--- Runs `fn`, expects an error containing `fragment`, and checks that no
--- statement reached the driver.
local function rejects(fn, message, fragment)
    reset()
    T.raises(fn, message, fragment)
    T.eq(#dbLog, 0, message .. " (no driver call)")
end

-- ─── ORM.op markers ────────────────────────────────────────────────

T.section("ORM.op markers")

T.eq(type(ORM.op), "function", "ORM.op is exposed")
T.eq(Builder.op, ORM.op, "Builder.op is the same constructor")
T.raises(function() ORM.op("DROP", 1) end, "ORM.op rejects an unknown operator", "Invalid SQL operator")
T.raises(function() ORM.op(">", nil) end, "ORM.op rejects a nil value", "nil")
T.match(tostring(ORM.op(">", 5)), "ORM%.op", "an ORM.op marker prints readably")

local sql, params = Account.query():where({ money = ORM.op(">", 100) }):toSQL()
T.match(sql, "WHERE `money` > %?", "table-form where honours an ORM.op marker")
T.eq(params[1], 100, "the marker value is bound")

sql, params = Account.query():where({ money = ORM.op("IN", { 1, 2, 3 }) }):toSQL()
T.match(sql, "`money` IN %(%?, %?, %?%)", "ORM.op IN marker")
T.eq(#params, 3, "IN marker binds every element")

sql = Account.query():where("money", ORM.op(">=", 7)):toSQL()
T.match(sql, "`money` >= %?", "where(field, ORM.op(...)) uses the marker operator")

reset()
Account.findAll({ money = ORM.op(">", 1000), pin = "1234" })
T.match(dbLog[1].sql, "`money` > %?", "findAll accepts ORM.op markers")

-- ─── Plain tables are not operators ────────────────────────────────

T.section("Plain table where values are rejected")

local entries = {
    { "find", function() Account.find({ identifier = "a", pin = FORGED }) end },
    { "findAll", function() Account.findAll({ pin = FORGED }) end },
    { "findOrFail", function() Account.findOrFail({ pin = FORGED }) end },
    { "findOrCreate", function() Account.findOrCreate({ pin = FORGED }) end },
    { "updateOrCreate", function() Account.updateOrCreate({ pin = FORGED }, { money = 1 }) end },
    { "count", function() Account.count({ pin = FORGED }) end },
    { "first", function() Account.first({ pin = FORGED }) end },
    { "exists", function() Account.exists({ identifier = "a", pin = FORGED }) end },
    { "pluck", function() Account.pluck("money", { pin = FORGED }) end },
    { "keyBy", function() Account.keyBy("money", { pin = FORGED }) end },
    { "pluckKeyed", function() Account.pluckKeyed("money", "identifier", { pin = FORGED }) end },
    { "sum", function() Account.sum("money", { pin = FORGED }) end },
    { "avg", function() Account.avg("money", { pin = FORGED }) end },
    { "min", function() Account.min("money", { pin = FORGED }) end },
    { "max", function() Account.max("money", { pin = FORGED }) end },
    { "countByRelation", function() User.countByRelation("posts", { identifier = FORGED }) end },
    { "Builder:where", function() Account.query():where({ pin = FORGED }):get() end },
    { "Builder:orWhere", function() Account.query():orWhere({ pin = FORGED }):get() end },
}
for _, entry in ipairs(entries) do
    rejects(entry[2], entry[1] .. "() rejects { op, value } tuples", "ORM.op")
end

rejects(function() Account.find({ identifier = { identifier = 1 } }) end,
    "find() rejects a map-shaped table value", "ORM.op")
rejects(function() Account.findOrCreate({ pin = ORM.op("!=", "") }) end,
    "findOrCreate() refuses ORM.op markers (the where is also the created row)", "findOrCreate")
rejects(function() Account.updateOrCreate({ pin = ORM.op("!=", "") }, { money = 1 }) end,
    "updateOrCreate() refuses ORM.op markers", "updateOrCreate")

-- ─── Non-scalar binds ──────────────────────────────────────────────

T.section("Non-scalar bound values are rejected")

local MAP = { identifier = 1 }
local function fn() end

rejects(function() Account.update({ money = 0 }, { identifier = MAP }) end, "class update", "string, number or boolean")
rejects(function() Account.updateWhere({ identifier = MAP }, { money = 0 }) end, "updateWhere", "string, number or boolean")
rejects(function() Account.delete({ identifier = MAP }) end, "class delete", "string, number or boolean")
rejects(function() Account.deleteWhere({ identifier = fn }) end, "deleteWhere with a function", "string, number or boolean")
rejects(function() Trashable.delete({ id = MAP }) end, "soft delete", "string, number or boolean")
rejects(function() Trashable.forceDelete({ id = MAP }) end, "forceDelete", "string, number or boolean")
rejects(function() Trashable.restore({ id = MAP }) end, "restore", "string, number or boolean")
rejects(function() Account.increment("money", 1, { identifier = MAP }) end, "class increment", "string, number or boolean")
rejects(function() Account.decrement("money", 1, { identifier = MAP }) end, "class decrement", "string, number or boolean")
rejects(function() Account.update({ money = 0 }, { identifier = ORM.op("!=", "") }) end,
    "class update refuses ORM.op markers (equality only)", "equality")

rejects(function() Account.find({ identifier = fn }) end, "find fast path rejects a function", "string, number or boolean")
rejects(function() Account.find({ money = 0 / 0 }) end, "find rejects NaN", "finite")
rejects(function() Account.find({ money = math.huge }) end, "find rejects infinity", "finite")

rejects(function() ORM.transaction(function(tx) tx:update("accounts", { money = 0 }, { identifier = MAP }) end) end,
    "Transaction:update", "string, number or boolean")
rejects(function() ORM.transaction(function(tx) tx:delete("accounts", { identifier = MAP }) end) end,
    "Transaction:delete", "string, number or boolean")

rejects(function() Account.query():where("identifier", MAP):get() end, "where(field, table)", "ORM.op")
rejects(function() Account.query():where("identifier", "=", MAP):get() end, "where(field, op, table)", "string, number or boolean")
rejects(function() Account.query():whereIn("money", { 1, MAP }):get() end, "whereIn element", "string, number or boolean")
rejects(function() Account.query():whereIn("money", { 1, nil, 3 }):get() end, "whereIn with a nil hole", "hole")
-- Filled key by key, as `ids[i] = row.id` does when a row has no id: `#` stops before the hole.
local holed = {}
holed[1], holed[3] = 1, 3
rejects(function() Account.query():whereIn("money", holed):get() end, "whereIn with a hole past # is refused", "hole")
rejects(function() Account.query():whereNotIn("money", holed):get() end, "whereNotIn with a hole past # is refused",
    "hole")
rejects(function() Account.query():where({ money = ORM.op("IN", holed) }):get() end,
    "ORM.op('IN') with a hole past # is refused", "hole")
-- Keys of mixed types (a client's array merged into a where) used to fail in table.sort.
local mixed = { money = 1, [1] = "x" }
rejects(function() Account.query():where(mixed):get() end, "a where with mixed key types names the bad key",
    "[OrvexORM] Invalid SQL identifier: '1'")
rejects(function() Account.findAll(mixed) end, "findAll with mixed key types names the bad key",
    "[OrvexORM] Invalid SQL identifier: '1'")
rejects(function() Account.delete({ identifier = "a", [2] = "x" }) end,
    "delete with mixed key types names the bad key", "[OrvexORM] Invalid SQL identifier: '2'")
rejects(function() Account.query():whereNotIn("money", { fn }):get() end, "whereNotIn element", "string, number or boolean")
rejects(function() Account.query():whereBetween("money", MAP, 5):get() end, "whereBetween bound", "string, number or boolean")
rejects(function() Account.query():where({ money = ORM.op("BETWEEN", { 1, MAP }) }):get() end,
    "BETWEEN element", "string, number or boolean")
rejects(function() Account.query():whereLike("pin", MAP):get() end, "whereLike pattern", "string, number or boolean")
rejects(function() Account.query():after("money", MAP):get() end, "after cursor", "string, number or boolean")
rejects(function() Account.query():before("money", fn):get() end, "before cursor", "string, number or boolean")

rejects(function() Account.increment("money", "5", { identifier = "a" }) end, "class increment amount must be a number", "amount")
rejects(function() Account.decrement("money", 0 / 0, { identifier = "a" }) end, "class decrement rejects NaN", "amount")

reset()
mockResults[1] = { { identifier = "a", money = 5 } }
local acc = Account.find({ identifier = "a" })
rejects(function() acc:increment("money", math.huge) end, "instance increment rejects infinity", "amount")
rejects(function() acc:decrement("money", MAP) end, "instance decrement rejects a table", "amount")

-- ─── Pivot and relation keys ───────────────────────────────────────

T.section("Pivot and relation keys")

reset()
mockResults[1] = { { id = 1, identifier = "u1", money = 0 } }
local user = User.find({ id = 1 })

rejects(function() user:attach("roles", { id = MAP }) end, "attach rejects a table related key", "string, number or boolean")
rejects(function() user:detach("roles", { id = MAP }) end, "detach rejects a table related key", "string, number or boolean")

local forged = User._wrapRow({ id = MAP })
rejects(function() forged:detach("roles", { id = 1 }) end, "detach rejects a table parent key", "string, number or boolean")

local mutated = User._wrapRow({ id = 1 })
mutated.id = ORM.op("!=", 0)
rejects(function() mutated:get("posts") end, "hasMany fetch refuses a marker key", "string, number or boolean")
rejects(function() mutated:get("roles") end, "belongsToMany fetch refuses a marker key", "string, number or boolean")
local post = Post._wrapRow({ id = 1, user_id = MAP })
rejects(function() post:get("author") end, "belongsTo fetch refuses a table key", "string, number or boolean")

-- ─── Instance identity ─────────────────────────────────────────────

T.section("Instance identity")

local badIdentity = User._wrapRow({ id = MAP, money = 1 })
rejects(function() badIdentity:update({ money = 2 }) end, "instance update refuses a table identity", "string, number or boolean")
rejects(function() badIdentity:delete() end, "instance delete refuses a table identity", "string, number or boolean")

local noIdentity = User._wrapRow({ money = 1 })
rejects(function() noIdentity:update({ money = 2 }) end, "instance update refuses a missing identity", "'id'")
rejects(function() noIdentity:delete() end, "instance delete refuses a missing identity", "'id'")
rejects(function() noIdentity:increment("money") end, "instance increment refuses a missing identity", "'id'")

-- ─── Joined rows ───────────────────────────────────────────────────

T.section("Joined model queries select the model's own columns")

sql = User.query():innerJoin("vehicles", "vehicles.owner", "users.identifier"):toSQL()
T.match(sql, "^SELECT `users`%.%* FROM `users` INNER JOIN", "joined default select becomes `users`.*")

sql = User.query():leftJoin("vehicles", "vehicles.owner", "users.identifier")
    :select("users.id, vehicles.plate"):toSQL()
T.match(sql, "^SELECT `users`%.`id`, `vehicles`%.`plate` FROM", "an explicit select is untouched")

sql = User.query():toSQL()
T.match(sql, "^SELECT %* FROM `users`", "no join keeps SELECT *")

reset()
mockResults[1] = { { id = 2, money = 500 } }
local joined = User.query():innerJoin("vehicles", "vehicles.owner", "users.identifier"):first()
T.match(dbLog[1].sql, "^SELECT `users`%.%*", "first() over a join emits `users`.*")
T.eq(joined.id, 2, "the instance is built from the main table's row")

-- ─── Empty where tables ────────────────────────────────────────────

T.section("An explicit empty where is refused")

-- `{ discord = nil }` is `{}` in Lua: a lookup on a missing identifier
-- must not silently match every row.
local missing = nil
local emptyWheres = {
    { "find", function() Account.find({ identifier = missing }) end },
    { "findAll", function() Account.findAll({}) end },
    { "findOrFail", function() Account.findOrFail({}) end },
    { "first", function() Account.first({}) end },
    { "exists", function() Account.exists({}) end },
    { "count", function() Account.count({}) end },
    { "pluck", function() Account.pluck("money", {}) end },
    { "keyBy", function() Account.keyBy("money", {}) end },
    { "pluckKeyed", function() Account.pluckKeyed("money", "identifier", {}) end },
    { "sum", function() Account.sum("money", {}) end },
    { "max", function() Account.max("money", {}) end },
    { "countByRelation", function() User.countByRelation("posts", {}) end },
    { "where", function() Account.query():where({}) end },
    { "orWhere", function() Account.query():orWhere({}) end },
}
for _, entry in ipairs(emptyWheres) do
    rejects(entry[2], entry[1] .. "() refuses an empty where", entry[1] .. "(): empty where")
end
rejects(function() Account.findOrCreate({}, { money = 1 }) end, "findOrCreate() refuses an empty where", "findOrCreate")
rejects(function() Account.updateOrCreate({}, { money = 1 }) end, "updateOrCreate() refuses an empty where", "updateOrCreate")

-- `false` (or any non-table) is no "omitted where" either.
local notTables = {
    { "find", function() Account.find(false) end },
    { "findAll", function() Account.findAll(false) end },
    { "findOrFail", function() Account.findOrFail("x") end },
    { "count", function() Account.count(false) end },
    { "first", function() Account.first(0) end },
    { "exists", function() Account.exists(false) end },
    { "sum", function() Account.sum("money", false) end },
    { "countByRelation", function() User.countByRelation("posts", false) end },
}
for _, entry in ipairs(notTables) do
    rejects(entry[2], entry[1] .. "() refuses a where that is not a table", entry[1] .. "(): where must be a table")
end

reset()
Account.find()
T.match(dbLog[1].sql, "^SELECT %* FROM `accounts` LIMIT 1$", "find() without a where reads the first row")
reset()
Account.all()
T.match(dbLog[1].sql, "^SELECT %* FROM `accounts`$", "all() reads every row")
reset()
Account.findAll()
T.eq(#dbLog, 1, "findAll() without a where is allowed")
reset()
mockResults[1] = { { n = 3 } }
Account.count()
T.eq(#dbLog, 1, "count() without a where is allowed")

-- ─── Declared column types ─────────────────────────────────────────

T.section("Where values must match the declared column type")

local Code = ORM.model("codes", {
    id = "number", code = "string", active = "boolean", meta = "json", any = "auto", used_at = "datetime",
})

local typed = {
    { "find", function() Code.find({ code = 0 }) end, "expected string, got number" },
    { "findAll", function() Code.findAll({ id = "1abc" }) end, "expected number, got string" },
    { "findAll op", function() Code.findAll({ id = ORM.op(">", "1e3") }) end, "expected number, got string" },
    { "findAll IN", function() Code.findAll({ code = ORM.op("IN", { "a", 0 }) }) end, "expected string, got number" },
    { "update", function() Code.update({ active = true }, { code = 0 }) end, "expected string, got number" },
    { "delete", function() Code.delete({ code = true }) end, "expected string, got boolean" },
    { "forceDelete", function() Code.forceDelete({ id = "x" }) end, "expected number, got string" },
    { "increment", function() Code.increment("id", 1, { code = 0 }) end, "expected string, got number" },
    { "findOrCreate", function() Code.findOrCreate({ code = 0 }) end, "expected string, got number" },
    { "updateOrCreate", function() Code.updateOrCreate({ code = 0 }, { id = 1 }) end, "expected string, got number" },
    { "count", function() Code.count({ code = 0 }) end, "expected string, got number" },
    { "exists", function() Code.exists({ used_at = 0 }) end, "expected string, got number" },
    { "query where", function() Code.query():where("code", true) end, "expected string, got boolean" },
    { "query where op", function() Code.query():where("code", "=", 0) end, "expected string, got number" },
    { "query orWhere", function() Code.query():orWhere("codes.code", 0) end, "expected string, got number" },
    { "query whereIn", function() Code.query():whereIn("id", { 1, "2 OR 1" }) end, "expected number, got string" },
    { "query whereBetween", function() Code.query():whereBetween("id", "01", 5) end, "expected number, got string" },
    { "query after", function() Code.query():after("id", "0x5") end, "expected number, got string" },
    { "query before", function() Code.query():before("code", 5) end, "expected string, got number" },
    { "find qualified", function() Code.find({ ["codes.code"] = 0 }) end, "expected string, got number" },
    { "update qualified", function() Code.update({ active = true }, { ["codes.code"] = 0 }) end,
        "expected string, got number" },
    { "delete qualified", function() Code.delete({ ["codes.id"] = "x" }) end, "expected number, got string" },
}
for _, entry in ipairs(typed) do
    rejects(entry[2], entry[1] .. " checks the declared type", entry[3])
end

local function accepts(fn, message)
    reset()
    local ok, err = pcall(fn)
    T.check(ok, message .. (ok and "" or (": " .. tostring(err))))
end
accepts(function() Code.find({ code = "0", id = 1 }) end, "matching types pass")
accepts(function() Code.findAll({ id = "12" }) end, "a number column accepts a decimal string (BIGINT read back)")
accepts(function() Code.query():whereIn("id", { "1", 2.5, "-3.25" }):get() end, "whereIn accepts decimal strings")
accepts(function() Code.findAll({ active = 1 }) end, "a boolean column accepts 0 / 1")
accepts(function() Code.findAll({ active = false }) end, "a boolean column accepts a boolean")
accepts(function() Code.findAll({ any = 3, meta = "x" }) end, "auto and json columns are not checked")
accepts(function() Code.findAll({ undeclared = 3 }) end, "an undeclared column is left to the database")
accepts(function() Code.query():whereLike("id", "%5%"):get() end, "LIKE patterns are not type-checked")
accepts(function() Code.query():where({ used_at = ORM.op("IS NOT", "NULL") }):get() end, "IS NULL is not type-checked")
accepts(function() Code.query():where("other.code", 0):get() end, "a column of another table is not checked")

T.section("The where type guard reads the column however it is written")

local otherSpellings = { "Code", "CODE", "codes.Code", "Codes.code", "mydb.codes.code", "mydb.codes.CODE" }
for _, key in ipairs(otherSpellings) do
    rejects(function() Code.find({ [key] = 0 }) end, "find where " .. key, "expected string, got number")
    rejects(function() Code.query():where(key, 0):get() end, "query where " .. key, "expected string, got number")
    rejects(function() Code.delete({ [key] = 0 }) end, "delete where " .. key, "expected string, got number")
end
accepts(function() Code.query():where("mydb.other.code", 0):get() end,
    "a three-part column of another table is not checked")

T.finish()
