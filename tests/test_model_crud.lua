-- tests/test_model_crud.lua
-- Model CRUD: create, find, update, delete, upsert, JSON columns, soft delete, timestamps, shortcuts, instances.
-- Run: sh scripts/lua-tests.sh tests/test_model_crud.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults = Mock.log, Mock.results
local reset = Mock.reset

-- ─── Test: ORM CRUD ────────────────────────────────────────────────

T.section("ORM CRUD")

reset()
local ORM = require("core.orm")

local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

local player = User.create({ identifier = "license:abc", money = 500, job = "unemployed" })
T.eq(player.identifier, "license:abc", "create returns instance")
T.match(dbLog[1].sql, "INSERT INTO `users`", "create runs INSERT")

reset()
mockResults[1] = { { identifier = "license:abc", money = 500, job = "unemployed" } }
local found = User.find({ identifier = "license:abc" })
T.eq(found.money, 500, "find returns correct data")

reset()
found:update({ money = 1000 })
T.eq(found.money, 1000, "instance update changes local object")
T.match(dbLog[1].sql, "UPDATE `users` SET", "instance update runs UPDATE")

reset()
User.update({ money = 9999 }, { identifier = "license:abc" })
T.match(dbLog[1].sql, "UPDATE `users` SET", "class update runs UPDATE")

reset()
found:delete()
T.match(dbLog[1].sql, "DELETE FROM `users`", "delete runs DELETE")

reset()
User.upsert({ identifier = "license:abc", money = 2000 })
T.match(dbLog[1].sql, "ON DUPLICATE KEY UPDATE", "upsert runs UPSERT")

-- Model with auto type
reset()
local Player = ORM.model("players", {
    identifier = "string",
    position   = "auto",
    inventory  = "auto",
}, { primaryKey = "identifier" })

-- Create with auto JSON
local pp = Player.create({
    identifier = "license:json",
    position   = { x = 100, y = 200 },
    inventory  = { { item = "bread", count = 5 } },
})
T.eq(type(dbLog[1].params[2]), "string", "auto: table encoded to string on INSERT")

-- Find with auto JSON decode
reset()
mockResults[1] = { {
    identifier = "license:json",
    position = '{"x":100,"y":200}',
    inventory = '[{"item":"bread","count":5}]',
} }
local pp2 = Player.find({ identifier = "license:json" })
T.eq(type(pp2.position), "table", "auto: JSON string decoded to table on SELECT")
T.eq(pp2.position.x, 100, "auto: decoded JSON has correct values")

-- ─── Test: Soft Delete ────────────────────────────────────────────

T.section("Soft Delete")

reset()
local SoftUser = ORM.model("soft_users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier", softDelete = true })

-- Create works normally
local su = SoftUser.create({ identifier = "license:soft1", money = 100 })
T.eq(su.identifier, "license:soft1", "soft delete: create works")

-- Delete sets deleted_at instead of DELETE FROM
reset()
mockResults[1] = { { identifier = "license:soft1", money = 100, deleted_at = nil } }
local su2 = SoftUser.find({ identifier = "license:soft1" })
reset()
su2:delete()
T.match(dbLog[1].sql, "UPDATE `soft_users` SET", "soft delete: delete uses UPDATE")
T.match(dbLog[1].sql, "deleted_at", "soft delete: delete sets deleted_at")

-- forceDelete uses real DELETE
reset()
su2:forceDelete()
T.match(dbLog[1].sql, "DELETE FROM `soft_users`", "soft delete: forceDelete uses DELETE")

-- Class-level delete also uses UPDATE
reset()
SoftUser.delete({ identifier = "license:soft1" })
T.match(dbLog[1].sql, "UPDATE `soft_users` SET", "soft delete: class delete uses UPDATE")

-- Class-level forceDelete uses real DELETE
reset()
SoftUser.forceDelete({ identifier = "license:soft1" })
T.match(dbLog[1].sql, "DELETE FROM `soft_users`", "soft delete: class forceDelete uses DELETE")

-- query() auto-adds IS NULL filter
local b_soft = SoftUser.query()
local sql_soft = b_soft:toSQL()
T.match(sql_soft, "`deleted_at` IS NULL", "soft delete: query auto-filters")

-- withTrashed() does not filter
local b_trashed = SoftUser.withTrashed()
local sql_trashed = b_trashed:toSQL()
-- Should NOT have deleted_at filter
local has_filter = sql_trashed:match("deleted_at")
T.eq(has_filter, nil, "soft delete: withTrashed has no filter")

-- onlyTrashed() filters for deleted
local b_only = SoftUser.onlyTrashed()
local sql_only = b_only:toSQL()
T.match(sql_only, "`deleted_at` IS NOT NULL", "soft delete: onlyTrashed filters deleted")

-- ─── Test: Timestamps ─────────────────────────────────────────────

T.section("Timestamps")

reset()
local TSUser = ORM.model("ts_users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier", timestamps = true })

local ts = TSUser.create({ identifier = "license:ts1", money = 100 })
T.eq(type(ts.created_at), "string", "timestamps: created_at auto-set")
T.eq(type(ts.updated_at), "string", "timestamps: updated_at auto-set")

-- Update should set updated_at
reset()
mockResults[1] = { { identifier = "license:ts2", money = 100, created_at = "2025-01-01", updated_at = "2025-01-01" } }
local ts2 = TSUser.find({ identifier = "license:ts2" })
reset()
ts2:update({ money = 200 })
T.match(dbLog[1].sql, "updated_at", "timestamps: update sets updated_at")

local ScopeUser = ORM.model("scope_users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

-- ─── Test: createMany ─────────────────────────────────────────────

T.section("createMany")

reset()
ScopeUser.createMany({
    { identifier = "license:a", money = 100, job = "police" },
    { identifier = "license:b", money = 200, job = "medic" },
    { identifier = "license:c", money = 300, job = "mechanic" },
})
T.eq(#dbLog, 1, "createMany: single SQL query")
T.match(dbLog[1].sql, "INSERT INTO `scope_users`", "createMany: INSERT query")
T.match(dbLog[1].sql, "VALUES %(", "createMany: has VALUES")

-- ─── Test: Increment / Decrement ──────────────────────────────────

T.section("Increment / Decrement")

-- Class-level increment
reset()
ScopeUser.increment("money", 500, { identifier = "license:a" })
T.match(dbLog[1].sql, "`money` = `money` %+ %?", "class increment: SQL correct")
T.eq(dbLog[1].params[1], 500, "class increment: amount param correct")

-- Class-level decrement
reset()
ScopeUser.decrement("money", 100, { identifier = "license:a" })
T.match(dbLog[1].sql, "`money` = `money` %- %?", "class decrement: SQL correct")

-- Instance increment
reset()
mockResults[1] = { { identifier = "license:inc", money = 1000, job = "test" } }
local incUser = ScopeUser.find({ identifier = "license:inc" })
reset()
incUser:increment("money", 250)
T.eq(incUser.money, 1250, "instance increment: local value updated")
T.match(dbLog[1].sql, "`money` = `money` %+ %?", "instance increment: SQL correct")

-- Instance decrement
reset()
incUser:decrement("money", 50)
T.eq(incUser.money, 1200, "instance decrement: local value updated")

-- Instance increment with default amount
reset()
incUser:increment("money")
T.eq(incUser.money, 1201, "instance increment: default amount is 1")

T.section("Instance increment / decrement: local value")

do
    local Counter = ORM.model("ic_counters", { id = "number", n = "number", label = "string", flag = "boolean" },
        { timestamps = true })
    local function counter(row)
        reset()
        mockResults[1] = { row }
        local found = Counter.find({ id = row.id })
        reset()
        return found
    end

    -- No row touched: the local value stays as it was.
    local gone = counter({ id = 1, n = 10, updated_at = "2024-01-01 00:00:00" })
    local stampBefore = gone.updated_at
    mockResults[1] = 0
    T.eq(gone:increment("n", 5), 0, "increment on a row that no longer matches reports 0")
    T.eq(gone.n, 10, "the local value is not changed when no row was touched")
    T.eq(gone.updated_at, stampBefore, "nor is updated_at")
    reset()
    mockResults[1] = 0
    gone:decrement("n", 3)
    T.eq(gone.n, 10, "decrement leaves it too")

    -- A touched row still updates the local value, a numeric string included.
    local textual = counter({ id = 2, n = "10.50" })
    textual:increment("n", 1)
    T.eq(textual.n, 11.5, "a numeric string read back is incremented locally")
    local unread = counter({ id = 3 })
    unread:increment("n")
    T.eq(#dbLog, 1, "a column that was not read is still incremented in the database")
    T.eq(unread.n, nil, "and stays unread locally")

    -- A local value that is not a number: refused before the UPDATE.
    for _, entry in ipairs({
        { "a boolean", { id = 4, flag = true }, "flag" },
        { "false", { id = 5, flag = false }, "flag" },
        { "a non-numeric string", { id = 6, label = "abc" }, "label" },
    }) do
        local bad = counter(entry[2])
        T.raises(function() bad:increment(entry[3], 1) end, "increment refuses " .. entry[1], "[OrvexORM]")
        T.raises(function() bad:decrement(entry[3], 1) end, "decrement refuses " .. entry[1], "not a number")
        T.eq(#dbLog, 0, entry[1] .. ": no UPDATE was sent")
        T.eq(bad[entry[3]], entry[2][entry[3]], entry[1] .. ": the local value is unchanged")
    end
end

-- ─── Test: Select partial ─────────────────────────────────────────

T.section("Select Partial")

reset()
mockResults[1] = { { identifier = "license:sel", money = 500 } }
local partial = ScopeUser.find({ identifier = "license:sel" }, { select = { "money" } })
T.match(dbLog[1].sql, "SELECT `money`, `identifier` FROM", "select partial: correct columns (with PK)")

-- ─── Test: Model shortcuts ──────────────────────────────────────

T.section("Model shortcuts")

-- findOrFail: found
reset()
mockResults[1] = { { identifier = "license:exists", money = 500, job = "test" } }
local fof = User.findOrFail({ identifier = "license:exists" })
T.eq(fof.identifier, "license:exists", "findOrFail: returns instance when found")

-- findOrFail: not found → error
reset()
mockResults[1] = {}
local fofOk, fofErr = pcall(function()
    User.findOrFail({ identifier = "license:nope" })
end)
T.eq(fofOk, false, "findOrFail: throws error when not found")
T.match(fofErr, "Record not found", "findOrFail: error message correct")

-- Model.first
reset()
mockResults[1] = { { identifier = "license:first", money = 100, job = "test" } }
local firstUser = User.first({ job = "test" })
T.eq(firstUser.identifier, "license:first", "Model.first: returns first match")
T.match(dbLog[1].sql, "LIMIT 1", "Model.first: adds LIMIT 1")

-- Model.first without where
reset()
mockResults[1] = { { identifier = "license:any", money = 100, job = "test" } }
local anyUser = User.first()
T.eq(anyUser.identifier, "license:any", "Model.first: works without where")

-- Model.exists (true)
reset()
mockResults[1] = { { ["1"] = 1 } }
local ex = User.exists({ job = "police" })
T.eq(ex, true, "Model.exists: returns true")

-- Model.exists (false)
reset()
mockResults[1] = {}
local nex = User.exists({ job = "unicorn" })
T.eq(nex, false, "Model.exists: returns false")

-- Model.pluck
reset()
mockResults[1] = { { money = 100 }, { money = 200 }, { money = 300 } }
local moneys = User.pluck("money", { job = "police" })
T.eq(#moneys, 3, "Model.pluck: returns 3 values")
T.eq(moneys[1], 100, "Model.pluck: value correct")

-- Model.updateWhere
reset()
User.updateWhere({ identifier = "license:uw" }, { money = 9999 })
T.match(dbLog[1].sql, "UPDATE", "updateWhere: runs UPDATE")
T.match(dbLog[1].sql, "`money` = %?", "updateWhere: sets money")

-- Model.deleteWhere
reset()
User.deleteWhere({ identifier = "license:dw" })
T.match(dbLog[1].sql, "DELETE", "deleteWhere: runs DELETE")

-- upsert keeps created_at on duplicate
T.section("upsert timestamps")

reset()
local UPUser = ORM.model("up_users", {
    id         = "number",
    name       = "string",
    created_at = "datetime",
    updated_at = "datetime",
}, { primaryKey = "id", timestamps = true })
UPUser.upsert({ id = 1, name = "Bob" })
T.match(dbLog[1].sql, "ON DUPLICATE KEY UPDATE", "upsert: generates upsert SQL")
T.eq(dbLog[1].sql:find("`created_at` = VALUES", 1, true), nil, "upsert: created_at not overwritten on duplicate")
T.match(dbLog[1].sql, "`updated_at` = VALUES%(`updated_at`%)", "upsert: updated_at refreshed on duplicate")

-- toTable
T.section("Instance:toTable")

reset()
local TTUser = ORM.model("tt_users", {
    id       = "number",
    name     = "string",
    position = "json",
}, { primaryKey = "id" })

mockResults[1] = { { id = 1, name = "Bob", position = '{"x":10}' } }
local ttInst = TTUser.find({ id = 1 })
local plain = ttInst:toTable()
T.eq(plain.id, 1, "toTable: keeps public fields")
T.eq(plain.name, "Bob", "toTable: keeps name")
T.eq(plain._tableName, nil, "toTable: strips private fields")
T.eq(plain._adapter, nil, "toTable: strips adapter")
T.eq(getmetatable(plain), nil, "toTable: no metatable")
T.eq(type(plain.position), "table", "toTable: json field stays decoded")

-- refresh
T.section("Instance:refresh")

reset()
mockResults[1] = { { id = 2, name = "Old", position = nil } }
local rfInst = TTUser.find({ id = 2 })
mockResults[2] = { { id = 2, name = "New", position = nil } }
local refreshed = rfInst:refresh()
T.eq(refreshed, true, "refresh: returns true when row exists")
T.eq(rfInst.name, "New", "refresh: reloads fields from DB")

reset()
mockResults[1] = { { id = 3, name = "Ghost" } }
local ghost = TTUser.find({ id = 3 })
mockResults[2] = {}
T.eq(ghost:refresh(), false, "refresh: returns false when row is gone")

reset()
local NullableUser = ORM.model("nl_users", { id = "number", name = "string", position = "json", update = "string" })
mockResults[1] = { { id = 4, name = "Set", position = '{"x":1}', update = "u" } }
local cleared = NullableUser.find({ id = 4 })
cleared.extra = "kept"
mockResults[2] = { { id = 4 } } -- the driver leaves NULL columns out of the row
T.eq(cleared:refresh(), true, "refresh: the row still exists")
T.eq(cleared.name, nil, "refresh: a column now NULL in the database is cleared")
T.eq(cleared.position, nil, "refresh: a json column now NULL is cleared")
T.eq(cleared:getAttribute("update"), nil, "refresh: a column named like a method is cleared too")
T.eq(cleared.id, 4, "refresh: the key stays")
T.eq(cleared.extra, "kept", "refresh: a value that is not a declared column is left alone")

-- all()
T.section("Model.all")

reset()
mockResults[1] = { { id = 1, name = "A" }, { id = 2, name = "B" } }
local allRows = TTUser.all()
T.eq(#allRows, 2, "all: returns every row")

-- ─── ORM.NULL is refused as a condition value ──────────────────────

do
    local reset = Mock.reset

    local ORM = require("core.orm")

    local NULL_IN_CONDITION = "ORM.NULL is only a write value"

    T.section("ORM.NULL in a where or a raw param names whereNull()")

    local Player = ORM.model("r_players", { id = "number", job = "string" }, { softDelete = true })
    local Plain = ORM.model("r_plain", { id = "number", job = "string" })

    reset()
    T.raises(function() Player.findAll({ job = ORM.NULL }) end,
        "builder where (soft delete model) refuses ORM.NULL", NULL_IN_CONDITION)
    T.raises(function() Plain.findAll({ job = ORM.NULL }) end,
        "fast path where refuses ORM.NULL", NULL_IN_CONDITION)
    T.raises(function() Plain.update({ job = "x" }, { job = ORM.NULL }) end,
        "update where refuses ORM.NULL", NULL_IN_CONDITION)
    T.raises(function() Plain.query():where("job", "!=", ORM.NULL):get() end,
        "operator where refuses ORM.NULL", NULL_IN_CONDITION)
    T.raises(function() ORM.raw("SELECT ?", { ORM.NULL }) end,
        "raw params refuse ORM.NULL", NULL_IN_CONDITION)
    T.raises(function() Plain.query():whereRaw("job = ?", { ORM.NULL }):get() end,
        "whereRaw params refuse ORM.NULL", NULL_IN_CONDITION)
    T.check(#Mock.log == 0, "no statement reaches the driver")

    reset()
    T.check(pcall(function() Plain.update({ job = ORM.NULL }, { id = 1 }) end),
        "ORM.NULL is still accepted as a written value")
end

-- ─── Table without AUTO_INCREMENT ──────────────────────────────────

T.section("create without AUTO_INCREMENT (insertId 0)")

local Ticket = ORM.model("tickets", { id = "number", label = "string" })
reset()
mockResults[1] = 0
local ticket = Ticket.create({ label = "a" })
T.eq(ticket.id, nil, "an insertId of 0 gives no id rather than id = 0")
reset()
T.raises(function() ticket:update({ label = "b" }) end,
    "a later update names the missing key instead of targeting id = 0", "update(): the instance has no 'id' value")
T.raises(function() ticket:delete() end, "a later delete too", "delete(): the instance has no 'id' value")
T.eq(#dbLog, 0, "no statement was sent for the keyless instance")

T.section("A keyless instance is refused before its before* hooks")

do
    local fired = {}
    local Keyless = ORM.model("kl_rows", { id = "number", name = "string" }, { hooks = {
        beforeUpdate = function() fired[#fired + 1] = "beforeUpdate" end,
        beforeDelete = function() fired[#fired + 1] = "beforeDelete" end,
    } })
    local keyless = Keyless._wrapRow({ name = "x" })
    reset()
    T.raises(function() keyless:update({ name = "y" }) end, "update names the missing key", "update(): the instance has no 'id'")
    T.raises(function() keyless:delete() end, "delete names the missing key", "delete(): the instance has no 'id'")
    T.raises(function() keyless:forceDelete() end, "forceDelete names the missing key",
        "forceDelete(): the instance has no 'id'")
    T.eq(#fired, 0, "no before* hook ran for a row that cannot be identified")
    T.eq(#dbLog, 0, "no statement was sent")
end

T.section("toTable copies the relations loaded with include")

do
    local Owner = ORM.model("tt_owners", { id = "number", name = "string" })
    local Car = ORM.model("tt_cars", { id = "number", owner_id = "number" })
    Owner.hasMany("cars", Car, { foreignKey = "owner_id" })
    Car.belongsTo("owner", Owner, { foreignKey = "owner_id" })

    reset()
    mockResults[1] = { { id = 1, name = "a" } }
    mockResults[2] = { { id = 10, owner_id = 1 }, { id = 11, owner_id = 1 } }
    local owner = Owner.find({ id = 1 }, { include = { "cars" } })
    local plainOwner = owner:toTable()
    T.eq(#plainOwner.cars, 2, "a hasMany list is copied")
    T.eq(getmetatable(plainOwner.cars), nil, "the list has no metatable")
    T.eq(getmetatable(plainOwner.cars[1]), nil, "its rows are plain tables")
    T.eq(plainOwner.cars[2].id, 11, "its rows keep their columns")

    reset()
    mockResults[1] = { { id = 10, owner_id = 1 } }
    mockResults[2] = { { id = 1, name = "a" } }
    local car = Car.find({ id = 10 }, { include = { "owner" } })
    local plainCar = car:toTable()
    T.eq(getmetatable(plainCar.owner), nil, "a belongsTo instance becomes a plain table")
    T.eq(plainCar.owner.name, "a", "it keeps its columns")
end

T.section("Option tables of the reads must be tables")

do
    local Opt = ORM.model("opt_rows", { id = "number", name = "string" })
    local cases = {
        { "find(where, number)", function() Opt.find({ id = 1 }, 42) end },
        { "findAll(where, true)", function() Opt.findAll({ id = 1 }, true) end },
        { "all(string)", function() Opt.all("x") end },
        { "findOrFail(where, number)", function() Opt.findOrFail({ id = 1 }, 42) end },
        { "findOrCreate(where, number)", function() Opt.findOrCreate({ id = 1 }, 42) end },
    }
    for _, entry in ipairs(cases) do
        reset()
        T.raises(entry[2], entry[1] .. " raises an [OrvexORM] error", "[OrvexORM]")
    end
    reset()
    T.check(pcall(Opt.find, { id = 1 }, false), "find(where, false) is still accepted (opts absent)")
    T.check(pcall(Opt.all, nil), "all() without options is still accepted")
    reset()
    T.check(pcall(Opt.findOrCreate, { id = 1 }, false), "findOrCreate(where, false) is still accepted")
end

-- ─── updateOrCreate on a row deleted since it was read ─────────────

T.section("updateOrCreate when the row it read no longer exists")

Mock.reset()
ORM.flushCache()
Mock.results[1] = { { money = 1, identifier = "license:gone" } }
Mock.results[2] = 0
Mock.results[3] = {}
Mock.results[4] = 1
local upserted, wasCreated = User.updateOrCreate({ identifier = "license:gone" }, { job = "New" })
T.match(Mock.log[2].sql, "^UPDATE", "the row read is updated first")
T.match((Mock.log[3] or {}).sql, "^SELECT", "no row updated: the lookup runs again, outside the cache")
T.match((Mock.log[4] or {}).sql, "^INSERT", "the row is gone: it is created")
T.eq(wasCreated, true, "updateOrCreate reports the creation")
T.eq(upserted.job, "New", "the created instance is returned")

Mock.reset()
ORM.flushCache()
Mock.results[1] = { { money = 1, identifier = "license:moved" } }
Mock.results[2] = 0
Mock.results[3] = { { money = 2, identifier = "license:moved" } }
Mock.results[4] = 1
upserted, wasCreated = User.updateOrCreate({ identifier = "license:moved" }, { job = "New" })
T.eq(#Mock.log, 4, "a row found by the second lookup is updated, not created")
T.eq(wasCreated, false, "it is not a creation")
T.eq(upserted.money, 2, "the row found by the second lookup is returned")

T.section("findOrFail message holds no console code")

Mock.reset()
ORM.flushCache()
local hostileOk, hostile = pcall(User.findOrFail, { identifier = "a^1\nfake line" .. ("x"):rep(500) })
T.eq(hostileOk, false, "findOrFail raises")
T.check(not hostile:find("[%c^]"), "line breaks and colour codes of a value are not copied")
T.check(#hostile < 250, "a long value is cut")

T.finish()
