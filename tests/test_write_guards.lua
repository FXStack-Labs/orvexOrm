-- tests/test_write_guards.lua
-- Class writes on soft delete models leave trashed rows alone, callers
-- cannot set the ORM-managed columns, and createMany invalidates the
-- cache through its transaction. Date columns read back as the stored
-- string, written values must be bindable, and ORM.NULL writes SQL NULL.
-- Run: sh scripts/lua-tests.sh tests/test_write_guards.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, txLog = Mock.log, Mock.txLog
local reset = Mock.reset

local ORM = require("core.orm")
local CacheLib = require("utils.cache")

---@param params any[]
---@param value any
---@return boolean
local function hasParam(params, value)
    for _, param in ipairs(params or {}) do
        if param == value then return true end
    end
    return false
end

local OLD_STAMP = "2020-01-01 00:00:00"

-- ─── Soft delete scope ─────────────────────────────────────────────

T.section("Class writes skip trashed rows")

local Soft = ORM.model("w_soft", { id = "number", name = "string", score = "number" }, { softDelete = true })
local Plain = ORM.model("w_plain", { id = "number", name = "string" })

reset()
Soft.update({ name = "x" }, { id = 1 })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `name` = ? WHERE `id` = ? AND `deleted_at` IS NULL",
    "update only targets rows that are not trashed")

reset()
Soft.updateWhere({ id = 1 }, { name = "x" })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `name` = ? WHERE `id` = ? AND `deleted_at` IS NULL",
    "updateWhere only targets rows that are not trashed")

reset()
Soft.increment("score", 2, { id = 1 })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `score` = `score` + ? WHERE `id` = ? AND `deleted_at` IS NULL",
    "increment only targets rows that are not trashed")

reset()
Soft.decrement("score", 2, { id = 1 })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `score` = `score` - ? WHERE `id` = ? AND `deleted_at` IS NULL",
    "decrement only targets rows that are not trashed")

reset()
Soft.delete({ id = 1 })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `deleted_at` = ? WHERE `id` = ? AND `deleted_at` IS NULL",
    "a soft delete keeps the deleted_at of rows already trashed")

reset()
Soft.restore({ id = 1 })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `deleted_at` = NULL WHERE `id` = ? AND `deleted_at` IS NOT NULL",
    "restore still targets trashed rows")

reset()
Soft.forceDelete({ id = 1 })
T.eq((dbLog[1] or {}).sql, "DELETE FROM `w_soft` WHERE `id` = ?", "forceDelete is unchanged")

reset()
Soft.update({ name = "x" }, { deleted_at = OLD_STAMP })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_soft` SET `name` = ? WHERE `deleted_at` = ?",
    "an explicit deleted_at condition targets trashed rows on purpose")

reset()
Plain.update({ name = "x" }, { id = 1 })
T.eq((dbLog[1] or {}).sql, "UPDATE `w_plain` SET `name` = ? WHERE `id` = ?",
    "a model without soft delete gets no deleted_at condition")

-- ─── Managed columns ───────────────────────────────────────────────

T.section("Callers cannot set deleted_at")

local Stamped = ORM.model("w_stamped", { id = "number", name = "string" }, { timestamps = true, softDelete = true })

reset()
T.raises(function() Stamped.create({ name = "a", deleted_at = OLD_STAMP }) end,
    "create refuses deleted_at with a hint", "delete()")
T.raises(function() Stamped.createMany({ { name = "a" }, { name = "b", deleted_at = OLD_STAMP } }) end,
    "createMany refuses deleted_at", "deleted_at")
T.raises(function() Stamped.update({ deleted_at = OLD_STAMP }, { id = 1 }) end,
    "update refuses deleted_at with a hint", "restore()")
T.raises(function() Stamped.upsert({ id = 1, deleted_at = OLD_STAMP }) end,
    "upsert refuses deleted_at", "deleted_at")
T.raises(function() Stamped._wrapRow({ id = 1, name = "a" }):update({ deleted_at = OLD_STAMP }) end,
    "Instance:update refuses deleted_at", "deleted_at")
T.eq(#dbLog + #txLog, 0, "nothing reaches the database")

T.section("Callers cannot set timestamps unless the model allows it")

reset()
T.raises(function() Stamped.create({ name = "a", created_at = OLD_STAMP }) end,
    "create refuses created_at and names the option", "allowManagedColumns")
T.raises(function() Stamped.createMany({ { name = "a", updated_at = OLD_STAMP } }) end,
    "createMany refuses updated_at", "allowManagedColumns")
T.raises(function() Stamped.update({ updated_at = OLD_STAMP }, { id = 1 }) end,
    "update refuses updated_at", "allowManagedColumns")
T.raises(function() Stamped.upsert({ id = 1, created_at = OLD_STAMP }) end,
    "upsert refuses created_at", "allowManagedColumns")
T.raises(function() Stamped._wrapRow({ id = 1, name = "a" }):update({ updated_at = OLD_STAMP }) end,
    "Instance:update refuses updated_at", "allowManagedColumns")
T.eq(#dbLog + #txLog, 0, "nothing reaches the database")

local Parent = ORM.model("w_parents", { id = "number", name = "string" })
local Child = ORM.model("w_children", { id = "number", parent_id = "number", name = "string" }, { timestamps = true })
Parent.hasMany("children", Child, { foreignKey = "parent_id" })
reset()
T.raises(function() Parent.createWith({ name = "p", children = { { name = "c", created_at = OLD_STAMP } } }) end,
    "createWith refuses managed columns in nested rows", "allowManagedColumns")
T.eq(#dbLog + #txLog, 0, "the nested rows are checked before the parent is written")

reset()
local stamped = Stamped.create({ name = "a" })
T.eq(type(stamped.created_at), "string", "the ORM still stamps created_at")
T.eq(type(stamped.updated_at), "string", "the ORM still stamps updated_at")

reset()
Stamped.beforeCreate(function(data) data.created_at = OLD_STAMP end)
local hooked = Stamped.create({ name = "b" })
T.eq(hooked.created_at, OLD_STAMP, "a beforeCreate hook may still set created_at")

local Unmanaged = ORM.model("w_unmanaged", { id = "number", created_at = "datetime", deleted_at = "datetime" })
reset()
T.check(pcall(Unmanaged.create, { created_at = OLD_STAMP, deleted_at = OLD_STAMP }),
    "declared columns are plain fields when timestamps and soft delete are off")

T.section("allowManagedColumns = true")

local Imported = ORM.model("w_imported", { id = "number", name = "string" },
    { timestamps = true, softDelete = true, allowManagedColumns = true })

reset()
local imported = Imported.create({ name = "a", created_at = OLD_STAMP, updated_at = OLD_STAMP })
T.eq(imported.created_at, OLD_STAMP, "create keeps the caller's created_at")
T.check(hasParam((dbLog[1] or {}).params, OLD_STAMP), "the caller's timestamp is bound")
T.raises(function() Imported.update({ deleted_at = OLD_STAMP }, { id = 1 }) end,
    "deleted_at stays refused", "restore()")

T.section("Class and instance updates agree on updated_at")

reset()
Imported.update({ name = "x", updated_at = OLD_STAMP }, { id = 1 })
T.check(hasParam((dbLog[1] or {}).params, OLD_STAMP), "class update keeps an allowed updated_at")

reset()
Imported._wrapRow({ id = 1, name = "a" }):update({ name = "x", updated_at = OLD_STAMP })
T.check(hasParam((dbLog[1] or {}).params, OLD_STAMP), "Instance:update keeps an allowed updated_at")

local Touched = ORM.model("w_touched", { id = "number", name = "string" }, { timestamps = true })
Touched.beforeUpdate(function(_, data) data.updated_at = OLD_STAMP end)
Touched.beforeBulkUpdate(function(data) data.updated_at = OLD_STAMP end)

reset()
Touched.update({ name = "x" }, { id = 1 })
T.check(hasParam((dbLog[1] or {}).params, OLD_STAMP), "class update keeps an updated_at set by a hook")

reset()
Touched._wrapRow({ id = 1, name = "a" }):update({ name = "x" })
T.check(hasParam((dbLog[1] or {}).params, OLD_STAMP), "Instance:update keeps an updated_at set by a hook")

-- ─── createMany cache ──────────────────────────────────────────────

T.section("createMany invalidates the cache through its transaction")

local cache = CacheLib.new({ enabled = true })
local Cached = ORM.model("w_cached", { id = "number", name = "string", qty = "number" }, { cache = cache })
local cachedKey = CacheLib.makeKey("SELECT * FROM `w_cached`", {})

reset()
cache:set(cachedKey, { { id = 1 } })
Cached.createMany({ { name = "a", qty = 1 }, { name = "b" } })
T.eq(#txLog, 1, "rows with different key sets are written in one transaction")
local _, hit = cache:get(cachedKey)
T.eq(hit, false, "the committed transaction invalidates the model's table")

-- ─── Date columns, soft delete scopes, bindable data and ORM.NULL ───

do
    local dbLog, results, reset = Mock.log, Mock.results, Mock.reset

    local ORM = require("core.orm")
    local Query = require("core.query")
    local Validator = require("utils.validator")

    --- Epoch milliseconds mysql2 returns for a DATETIME string: it parses the
    --- string in the local time zone of the process.
    ---@param stored string "YYYY-MM-DD HH:MM:SS" or "YYYY-MM-DD"
    ---@return integer
    local function driverMillis(stored)
        local y, mo, d, h, mi, s = stored:match("^(%d+)-(%d+)-(%d+) ?(%d*):?(%d*):?(%d*)$")
        return os.time({
            year = tonumber(y), month = tonumber(mo), day = tonumber(d),
            hour = tonumber(h) or 0, min = tonumber(mi) or 0, sec = tonumber(s) or 0,
        }) * 1000
    end

    ---@param params any[]
    ---@return integer
    local function countParams(params)
        local n = 0
        for _ in pairs(params or {}) do n = n + 1 end
        return n
    end

    -- ─── Date columns ──────────────────────────────────────────────────

    T.section("Date / datetime / timestamp columns are decoded on read")

    local Event = ORM.model("a_events",
        { id = "number", starts_at = "datetime", day = "date", seen_at = "timestamp" },
        { timestamps = true, softDelete = true })

    do
        local stored = "2024-03-15 14:30:00"
        reset()
        results[1] = { {
            id = 1, starts_at = driverMillis(stored), day = driverMillis("2024-03-15"),
            seen_at = driverMillis("2024-07-01 23:59:59"), created_at = driverMillis("2024-01-02 03:04:05"),
            updated_at = "2024-01-02 03:04:05", deleted_at = nil,
        } }
        local event = Event.find({ id = 1 })
        T.eq(event and event.starts_at, stored, "datetime in ms becomes the stored string (local time)")
        T.eq(event and event.day, "2024-03-15", "date in ms becomes the stored date")
        T.eq(event and event.seen_at, "2024-07-01 23:59:59", "timestamp in ms becomes the stored string")
        T.eq(event and event.created_at, "2024-01-02 03:04:05", "managed created_at is decoded too")
        T.eq(event and event.updated_at, "2024-01-02 03:04:05", "a string date is left unchanged")

        reset()
        local ok = pcall(function() return event:update({ starts_at = event.starts_at }) end)
        T.check(ok, "a value read back can be written again (instance update)")
        T.check(pcall(function() return Event.update({ starts_at = event.starts_at }, { id = 1 }) end),
            "a value read back can be written again (class update)")
    end

    -- ─── Upsert resurrects a soft-deleted row ──────────────────────────

    T.section("Upsert on a soft delete model clears deleted_at")

    do
        local Post = ORM.model("a_posts", { id = "number", title = "string" }, { softDelete = true, timestamps = true })
        reset()
        Post.upsert({ id = 1, title = "x" })
        local sql = (dbLog[1] or {}).sql or ""
        T.match(sql, "ON DUPLICATE KEY UPDATE .*`deleted_at` = VALUES%(`deleted_at`%)",
            "the duplicate branch resets deleted_at")
        T.match(sql, "VALUES %([^)]*NULL", "deleted_at is inserted as NULL")
        T.check(not sql:find("`created_at` = VALUES", 1, true), "created_at is still kept on duplicates")

        local Bare = ORM.model("a_bare", { id = "number", title = "string" }, { softDelete = true })
        reset()
        Bare.upsert({ id = 1, title = "x" })
        T.match((dbLog[1] or {}).sql, "`deleted_at` = VALUES%(`deleted_at`%)",
            "without timestamps the duplicate branch resets deleted_at too")
    end

    -- ─── Restore / delete scopes ───────────────────────────────────────

    T.section("Restore targets trashed rows, delete live ones")

    do
        local q = Query.restore("posts", { title = "x" })
        T.eq(q.sql, "UPDATE `posts` SET `deleted_at` = NULL WHERE `title` = ? AND `deleted_at` IS NOT NULL",
            "Query.restore only matches soft-deleted rows")

        reset()
        local trashed = Event._wrapRow({ id = 9, deleted_at = "2024-01-01 00:00:00" })
        results[1] = 0
        trashed:delete()
        T.match((dbLog[1] or {}).sql, "WHERE `id` = %? AND `deleted_at` IS NULL$",
            "instance soft delete does not rewrite an existing deletion date")
        T.eq(trashed.deleted_at, "2024-01-01 00:00:00", "no row changed: the instance keeps its deletion date")

        reset()
        local live = Event._wrapRow({ id = 10, updated_at = "2024-01-01 00:00:00" })
        results[1] = 0
        live:restore()
        T.eq(live.updated_at, "2024-01-01 00:00:00", "restoring a live row leaves the instance's updated_at alone")

        reset()
        local deleted = Event._wrapRow({ id = 11, deleted_at = "2024-01-01 00:00:00", updated_at = "2024-01-01 00:00:00" })
        results[1] = 1
        deleted:restore()
        T.eq(deleted.deleted_at, nil, "restoring a trashed row clears the instance's deleted_at")
        T.check(deleted.updated_at ~= "2024-01-01 00:00:00", "restoring a trashed row stamps the instance's updated_at")
    end

    -- ─── Finite numbers and bindable data ──────────────────────────────

    T.section("Data values must be bindable")

    do
        for _, fieldType in ipairs({ "number", "float" }) do
            T.check(not Validator.checkType("n", 0 / 0, fieldType), fieldType .. " refuses NaN")
            T.check(not Validator.checkType("n", math.huge, fieldType), fieldType .. " refuses +inf")
            T.check(not Validator.checkType("n", -math.huge, fieldType), fieldType .. " refuses -inf")
            T.check(Validator.checkType("n", 1.5, fieldType), fieldType .. " accepts a finite number")
        end

        local Stat = ORM.model("a_stats", { id = "number", score = "float", n = "number" })
        T.raises(function() Stat.create({ score = 0 / 0 }) end, "Model.create refuses NaN", "finite number")
        T.raises(function() Stat.update({ n = math.huge }, { id = 1 }) end, "Model.update refuses inf", "finite number")

        T.raises(function() Query.insert("t", { a = {} }) end, "Query.insert refuses a table value", "insert('t')")
        T.raises(function() Query.insertMany("t", { { a = 1 }, { a = {} } }) end,
            "Query.insertMany refuses a table value", "insertMany('t')")
        T.raises(function() Query.update("t", { a = { token = 1 } }, { id = 1 }) end,
            "Query.update refuses a table value", "update('t')")
        T.raises(function() Query.upsert("t", { a = 0 / 0 }) end, "Query.upsert refuses NaN", "finite number")
        T.raises(function() Query.restore("t", { id = 1 }, { updated_at = {} }) end,
            "Query.restore refuses a table in its extra columns", "restore('t')")

        local tx = ORM.transaction()
        T.raises(function() tx:update("t", { a = {} }, { id = 1 }) end, "tx:update refuses a table value")
        T.raises(function() tx:insert("t", { a = function() end }) end, "tx:insert refuses a function value")
    end

    -- ─── ORM.NULL ──────────────────────────────────────────────────────

    T.section("ORM.NULL writes SQL NULL")

    do
        local NULL = ORM.NULL
        T.check(type(NULL) == "table", "ORM.NULL is exported")
        T.raises(function() NULL.x = 1 end, "ORM.NULL is read-only")
        T.check(Validator.checkType("job", NULL, "string"), "the validator accepts ORM.NULL for a string")
        T.check(Validator.checkType("data", NULL, "json"), "the validator accepts ORM.NULL for json")

        local q = Query.update("users", { job = NULL, money = 5 }, { id = 1 })
        T.eq(q.sql, "UPDATE `users` SET `job` = NULL, `money` = ? WHERE `id` = ?", "Query.update writes a NULL literal")
        T.eq(countParams(q.params), 2, "ORM.NULL is not bound")

        q = Query.insert("users", { job = NULL, money = 5 })
        T.eq(q.sql, "INSERT INTO `users` (`job`, `money`) VALUES (NULL, ?)", "Query.insert writes a NULL literal")
        T.eq(q.params[1], 5, "the other values keep their order")

        q = Query.insertMany("users", { { job = "a", money = 1 }, { job = NULL, money = 2 } })
        T.eq(q.sql, "INSERT INTO `users` (`job`, `money`) VALUES (?, ?), (NULL, ?)", "Query.insertMany writes NULL per row")
        T.eq(countParams(q.params), 3, "insertMany binds only the non-NULL values")

        q = Query.upsert("users", { id = 1, job = NULL })
        T.eq(q.sql, "INSERT INTO `users` (`id`, `job`) VALUES (?, NULL) ON DUPLICATE KEY UPDATE `id` = VALUES(`id`), `job` = VALUES(`job`)",
            "Query.upsert writes a NULL literal")

        T.raises(function() Query.select("users", { job = NULL }) end, "ORM.NULL is refused in a where")

        local User = ORM.model("a_users", { id = "number", job = "string", meta = "json", money = "number" })
        reset()
        User.update({ job = NULL }, { id = 1 })
        T.eq((dbLog[1] or {}).sql, "UPDATE `a_users` SET `job` = NULL WHERE `id` = ?", "Model.update clears a column")
        reset()
        User.updateWhere({ id = 1 }, { meta = NULL })
        T.eq((dbLog[1] or {}).sql, "UPDATE `a_users` SET `meta` = NULL WHERE `id` = ?", "updateWhere clears a json column")

        reset()
        local created = User.create({ job = NULL, money = 3 })
        T.eq((dbLog[1] or {}).sql, "INSERT INTO `a_users` (`job`, `money`) VALUES (NULL, ?)", "Model.create writes NULL")
        T.eq(rawget(created, "job"), nil, "the created instance sees the column at nil")

        reset()
        User.createMany({ { job = NULL, money = 1 }, { job = "cop", money = 2 } })
        T.eq((dbLog[1] or {}).sql, "INSERT INTO `a_users` (`job`, `money`) VALUES (NULL, ?), (?, ?)",
            "Model.createMany writes NULL")

        reset()
        User.upsert({ id = 1, job = NULL })
        T.match((dbLog[1] or {}).sql, "VALUES %(%?, NULL%)", "Model.upsert writes NULL")

        local inst = User._wrapRow({ id = 7, job = "cop", money = 1 })
        reset()
        inst:update({ job = NULL })
        T.eq((dbLog[1] or {}).sql, "UPDATE `a_users` SET `job` = NULL WHERE `id` = ?", "instance:update clears a column")
        T.eq(inst.job, nil, "the instance sees the column at nil")

        local tx = ORM.transaction()
        tx:insert("t", { a = NULL }):update("t", { a = NULL }, { id = 1 }):upsert("t", { id = 1, a = NULL })
        local queries = tx:getQueries()
        T.eq(queries[1].query, "INSERT INTO `t` (`a`) VALUES (NULL)", "tx:insert writes NULL")
        T.eq(queries[2].query, "UPDATE `t` SET `a` = NULL WHERE `id` = ?", "tx:update writes NULL")
        T.match(queries[3].query, "VALUES %(NULL, %?%)", "tx:upsert writes NULL")
    end

    -- ─── Select + include ──────────────────────────────────────────────

    T.section("Find with select and include selects the relation keys")

    do
        local Owner = ORM.model("a_owners", { id = "number", name = "string" })
        local Car = ORM.model("a_cars", { id = "number", plate = "string", owner_id = "number", code = "string" })
        Car.belongsTo("owner", Owner, { foreignKey = "owner_id" })
        Owner.hasMany("cars", Car, { foreignKey = "owner_ref", localKey = "name" })

        reset()
        results[1] = { { id = 1, plate = "AB", owner_id = 4 } }
        results[2] = { { id = 4, name = "Bob" } }
        local cars = Car.all({ select = { "plate" }, include = { "owner" } })
        T.eq((dbLog[1] or {}).sql, "SELECT `plate`, `id`, `owner_id` FROM `a_cars`", "findAll adds the belongsTo foreign key")
        T.eq(cars[1] and cars[1].owner and cars[1].owner.id, 4, "the owner is loaded")

        reset()
        Owner.find({ id = 4 }, { select = { "id" }, include = { "cars" } })
        T.eq((dbLog[1] or {}).sql, "SELECT `id`, `name` FROM `a_owners` WHERE `id` = ? LIMIT 1",
            "find adds the hasMany local key")

        reset()
        Car.all({ select = { "plate", "owner_id" }, include = { "owner" } })
        T.eq((dbLog[1] or {}).sql, "SELECT `plate`, `owner_id`, `id` FROM `a_cars`", "a key already selected is not repeated")
    end
end

-- ─── Rows with a nil hole ──────────────────────────────────────────

T.section("createMany and createWith refuse rows with a nil hole")

do
    local Row = ORM.model("h_rows", { id = "number", name = "string" })
    local Owner = ORM.model("h_owners", { id = "number", name = "string" })
    local Pet = ORM.model("h_pets", { id = "number", owner_id = "number", name = "string" })
    local Tag = ORM.model("h_tags", { id = "number", name = "string" })
    Owner.hasMany("pets", Pet, { foreignKey = "owner_id" })
    Owner.belongsToMany("tags", Tag, { pivot = "h_owner_tags", foreignKey = "owner_id", otherKey = "tag_id" })

    ---@param fn function
    ---@param message string
    ---@param fragment string
    local function refusedBeforeWriting(fn, message, fragment)
        reset()
        T.raises(fn, message, fragment)
        T.eq(#dbLog + #txLog, 0, message .. " (nothing written)")
    end

    refusedBeforeWriting(function() Row.createMany({ { name = "a" }, nil, { name = "c" } }) end,
        "createMany refuses a hole in the middle", "nil hole")
    refusedBeforeWriting(function() Row.createMany({ nil, { name = "b" } }) end,
        "createMany refuses a hole at the start", "createMany")
    local built = {}
    built[1], built[3] = { name = "a" }, { name = "c" }
    refusedBeforeWriting(function() Row.createMany(built) end, "createMany refuses a hole past the border # returns",
        "nil hole")

    refusedBeforeWriting(function()
        Owner.createWith({ name = "o", pets = { { name = "p1" }, nil, { name = "p3" } } })
    end, "createWith refuses a hasMany hole", "nil hole")
    refusedBeforeWriting(function() Owner.createWith({ name = "o", pets = { nil, { name = "p2" } } }) end,
        "createWith refuses a hasMany hole at the start", "nil hole")
    refusedBeforeWriting(function()
        Owner.createWith({ name = "o", tags = { { name = "t1" }, nil, { name = "t3" } } })
    end, "createWith refuses a belongsToMany hole", "nil hole")

    reset()
    Row.createMany({ { name = "a" }, { name = "b" } })
    T.eq((dbLog[1] or {}).sql, "INSERT INTO `h_rows` (`name`) VALUES (?), (?)", "a dense list is still inserted")
    reset()
    Owner.createWith({ name = "o", pets = {} })
    T.eq(#dbLog, 1, "an empty hasMany list writes the parent only")

    refusedBeforeWriting(function() Owner.createWith({ name = "o", pets = { name = "p" } }) end,
        "createWith refuses a hasMany object instead of a list", "array of rows")
    refusedBeforeWriting(function() Owner.createWith({ name = "o", pets = { { name = "p1" }, name = "p2" } }) end,
        "createWith refuses a hasMany list with a named key", "array of rows")
    refusedBeforeWriting(function() Owner.createWith({ name = "o", tags = { name = "t" } }) end,
        "createWith refuses a belongsToMany object instead of a list", "array of rows")
end

-- ─── Data that is not a table ──────────────────────────────────────

T.section("Writes refuse data that is not a table")

do
    local Row = ORM.model("d_rows", { id = "number", name = "string" })
    local fired = 0
    Row.beforeCreate(function() fired = fired + 1 end)

    local function refused(fn, message)
        reset()
        T.raises(fn, message, "requires a data table")
        T.eq(#dbLog + #txLog, 0, message .. " (nothing sent)")
    end
    refused(function() Row.create(nil) end, "create(nil)")
    refused(function() Row.create("x") end, "create(string)")
    refused(function() Row.update(nil, { id = 1 }) end, "update(nil, where)")
    refused(function() Row.upsert(nil) end, "upsert(nil)")
    refused(function() Row.createWith(nil) end, "createWith(nil)")
    refused(function() Row._wrapRow({ id = 1, name = "a" }):update(nil) end, "instance:update(nil)")
    refused(function() Row.createMany({ 5 }) end, "createMany with a row that is not a table")
    fired = 0
    refused(function() Row.createMany({ { name = "a" }, "b" }) end, "createMany with a later row that is not a table")
    T.eq(fired, 0, "no beforeCreate hook ran before the bad row was refused")

    reset()
    Mock.results[1] = { { id = 1, name = "a" } }
    T.raises(function() Row.updateOrCreate({ id = 1 }, nil) end, "updateOrCreate(where, nil) on a found row",
        "requires a data table")
    T.eq(#dbLog, 1, "updateOrCreate only ran its lookup")
end

T.section("Statements refuse data and where that are not tables")

do
    local Query = require("core.query")
    local tx = ORM.transaction()
    for _, entry in ipairs({
        { "tx:insert(nil)", function() tx:insert("t", nil) end },
        { "tx:insert(number)", function() tx:insert("t", 5) end },
        { "tx:update(nil data)", function() tx:update("t", nil, { id = 1 }) end },
        { "tx:update(boolean where)", function() tx:update("t", { a = 1 }, true) end },
        { "tx:delete(nil where)", function() tx:delete("t", nil) end },
        { "tx:delete(string where)", function() tx:delete("t", "id = 1") end },
        { "tx:upsert(nil)", function() tx:upsert("t", nil, { conflict = { "id" } }) end },
        { "Query.select(string where)", function() Query.select("t", "id = 1") end },
    }) do
        T.raises(entry[2], entry[1] .. " raises an [OrvexORM] error", "[OrvexORM]")
    end
    T.eq(#tx:getQueries(), 0, "nothing was queued")
    T.raises(function() tx:delete("t", {}) end, "an empty where keeps its message", "requires at least one WHERE")
end

T.section("upsert conflict lists must be dense")

do
    local Query = require("core.query")
    local conflict = {}
    conflict[1], conflict[2], conflict[4], conflict[6] = "a", "b", "d", "f"
    T.raises(function() Query.upsert("t", { a = 1, b = 2, d = 3, f = 4 }, nil, conflict) end,
        "a conflict list with holes is refused", "conflict must be a non-empty array")
    T.raises(function() ORM.model("d_conflicts", { a = "string" }).upsert({ a = "x" }, { conflict = conflict }) end,
        "Model.upsert refuses it too", "conflict must be a non-empty array")
    T.check(pcall(Query.upsert, "t", { a = 1, b = 2 }, nil, { "a", "b" }), "a dense conflict list is accepted")
end

T.finish()
