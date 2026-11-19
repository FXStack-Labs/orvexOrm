-- tests/test_audit_writes.lua
-- Writes, validation and serialization: date columns read back as the
-- stored string, soft delete upsert / restore / delete scopes, finite
-- numbers and bindable data values, the ORM.NULL sentinel, and the
-- relation keys find() adds to a select with include.

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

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

-- ─── W1: date columns ──────────────────────────────────────────────

T.section("W1: date / datetime / timestamp columns are decoded on read")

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

-- ─── W3: upsert resurrects a soft-deleted row ──────────────────────

T.section("W3: upsert on a soft delete model clears deleted_at")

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

-- ─── W5: restore / delete scopes ───────────────────────────────────

T.section("W5: restore targets trashed rows, delete live ones")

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

-- ─── W6 + SQL-3: finite numbers and bindable data ──────────────────

T.section("W6 / SQL-3: data values must be bindable")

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

-- ─── W7: ORM.NULL ──────────────────────────────────────────────────

T.section("W7: ORM.NULL writes SQL NULL")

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

-- ─── R5: select + include ──────────────────────────────────────────

T.section("R5: find with select and include selects the relation keys")

do
    local Owner = ORM.model("a_owners", { id = "number", name = "string" })
    local Car = ORM.model("a_cars", { id = "number", plate = "string", owner_id = "number", code = "string" })
    Car.belongsTo("owner", Owner, { foreignKey = "owner_id" })
    Owner.hasMany("cars", Car, { foreignKey = "owner_ref", localKey = "name" })

    reset()
    results[1] = { { id = 1, plate = "AB", owner_id = 4 } }
    results[2] = { { id = 4, name = "Bob" } }
    local cars = Car.findAll({}, { select = { "plate" }, include = { "owner" } })
    T.eq((dbLog[1] or {}).sql, "SELECT `plate`, `id`, `owner_id` FROM `a_cars`", "findAll adds the belongsTo foreign key")
    T.eq(cars[1] and cars[1].owner and cars[1].owner.id, 4, "the owner is loaded")

    reset()
    Owner.find({ id = 4 }, { select = { "id" }, include = { "cars" } })
    T.eq((dbLog[1] or {}).sql, "SELECT `id`, `name` FROM `a_owners` WHERE `id` = ? LIMIT 1",
        "find adds the hasMany local key")

    reset()
    Car.findAll({}, { select = { "plate", "owner_id" }, include = { "owner" } })
    T.eq((dbLog[1] or {}).sql, "SELECT `plate`, `owner_id`, `id` FROM `a_cars`", "a key already selected is not repeated")
end

T.finish()
