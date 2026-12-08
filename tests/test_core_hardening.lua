-- tests/test_core_hardening.lua
-- Core hardening: soft delete shortcuts, query logging, failed writes,
-- cache invalidation on failure, paging, IN caps, batch splitting,
-- migration DDL and validation, eager loading of unknown relations.

package.path = "./?/init.lua;./?.lua;" .. package.path

require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local ORM       = require("core.orm")
local Adapter   = require("database.adapter")
local CacheLib  = require("utils.cache")
local Logger    = require("utils.logger")
local Builder   = require("core.builder")
local Query     = require("core.query")
local Migration = require("core.migration")
local Write     = require("core.model.write")
local Transaction = require("core.transaction")

-- ─── Fixtures ──────────────────────────────────────────────────────

--- Default driver answer: {} for a SELECT, 1 (insert id / affected rows)
--- otherwise.
local function defaultAnswer(sql)
    if sql:match("^%s*SELECT") then return {} end
    return 1
end

--- Driver double: `respond(sql, params, n)` answers the n-th statement
--- (returning nil simulates a driver that swallowed an error).
---@param opts? { respond?: fun(sql: string, params: any[], n: integer): any, noTransaction?: boolean }
local function newDriver(opts)
    opts = opts or {}
    local driver = { log = {}, txLog = {} }
    local respond = opts.respond or defaultAnswer
    local function call(sql, params)
        driver.log[#driver.log + 1] = { sql = sql, params = params }
        return respond(sql, params, #driver.log)
    end
    function driver.execute(_, sql, params) return call(sql, params) end
    function driver.scalar(_, sql, params) return call(sql, params) end
    if not opts.noTransaction then
        function driver.transaction(_, queries)
            driver.txLog[#driver.txLog + 1] = queries
            return true
        end
    end
    return driver
end

local function newModel(tableName, fields, driver, extra)
    local opts = { adapter = Adapter.new(driver, extra and extra.adapterOpts),
        cache = CacheLib.new({ ttl = 60, enabled = true }) }
    for k, v in pairs(extra or {}) do
        if k ~= "adapterOpts" then opts[k] = v end
    end
    return ORM.model(tableName, fields, opts)
end

local logged = {}
Logger.setSink(function(_, event) logged[#logged + 1] = event end)
local function captureLogs()
    for k in pairs(logged) do logged[k] = nil end
    Logger.setEnabled(true)
end
local function stopLogs() Logger.setEnabled(false) end

-- ─── Soft delete shortcuts ─────────────────────────────────────────

T.section("Soft delete shortcuts honour an explicit deleted_at condition")

do
    local driver = newDriver()
    local Soft = newModel("soft_items", { name = "string" }, driver, { softDelete = true })

    Soft.count({ deleted_at = ORM.op("IS NOT", "NULL") })
    T.check(not driver.log[1].sql:find("`deleted_at` IS NULL", 1, true),
        "count() with deleted_at does not add the live-rows filter")
    T.match(driver.log[1].sql, "`deleted_at` IS NOT NULL", "count() keeps the caller's deleted_at condition")

    Soft.first({ deleted_at = "2024-01-01 00:00:00" })
    T.check(not driver.log[2].sql:find("`deleted_at` IS NULL", 1, true),
        "first() with deleted_at does not add the live-rows filter")

    Soft.count({ name = "a" })
    T.match(driver.log[3].sql, "`deleted_at` IS NULL", "count() without deleted_at still hides trashed rows")
end

-- ─── Logging ───────────────────────────────────────────────────────

T.section("Builder queries go through Logger.query")

do
    local driver = newDriver()
    local Item = newModel("log_items", { name = "string" }, driver)
    captureLogs()
    Item.query():where("name", "a"):get()
    T.eq(#logged, 1, "a builder read emits one query event")
    Item.query():where("name", "a"):get()
    T.eq(#logged, 1, "a cache hit emits no query event")
    stopLogs()
end

T.section("The adapter logs every statement it sends (J9 review)")

do
    local driver = newDriver()
    driver.run = function(_, sql) driver.log[#driver.log + 1] = { sql = sql }; return { rows = {}, affectedRows = 1 } end
    local adapter = Adapter.new(driver)
    captureLogs()
    adapter:execute("SELECT 1", {})
    adapter:scalar("UPDATE t SET a = ?", { 1 })
    adapter:run("DELETE FROM t", {})
    T.eq(#logged, 3, "execute, scalar and run each emit one query event")
    adapter:transaction({ { query = "UPDATE a SET v = 1", values = {} }, { query = "UPDATE b SET v = 2", values = {} } })
    T.eq(#logged, 5, "a transaction emits one event per query")
    stopLogs()

    captureLogs()
    ORM.setAdapter(adapter)
    ORM.raw("SELECT 1")
    ORM.rawExec("UPDATE t SET a = 1")
    T.eq(#logged, 2, "ORM.raw and ORM.rawExec are logged once each, by the adapter")
    local Item = newModel("adapter_log_items", { name = "string" }, driver)
    Item.create({ name = "a" })
    T.eq(#logged, 3, "a model write is logged once")
    stopLogs()
end

T.section("Transactions log at commit, not when queued")

do
    local driver = newDriver()
    local tx = Transaction.new(Adapter.new(driver))
    captureLogs()
    Write.queueInsertGroups(tx, "t", { { { a = 1 } }, { { b = 2 } } })
    tx:addRaw("UPDATE `t` SET `a` = ?", { 1 })
    T.eq(#logged, 0, "queued statements are not logged")
    tx:commit()
    T.eq(#logged, 3, "every statement is logged at commit")
    stopLogs()
end

-- ─── Failed writes ─────────────────────────────────────────────────

T.section("A nil driver result is a failed write")

do
    local failInsert = false
    local driver = newDriver({ respond = function(sql)
        if failInsert and not sql:match("^SELECT") then return nil end
        return defaultAnswer(sql)
    end })
    local fired = 0
    local Item = newModel("fail_items", { name = "string" }, driver,
        { hooks = { afterCreate = function() fired = fired + 1 end } })

    failInsert = true
    T.raises(function() Item.create({ name = "x" }) end,
        "create() raises when the driver returns no result", "[OrvexORM]")
    T.eq(fired, 0, "afterCreate does not fire for a failed INSERT")
    T.raises(function() Item.update({ name = "y" }, { id = 1 }) end,
        "update() raises when the driver returns no result", "driver returned no result")
    failInsert = false
    T.eq(Item.create({ name = "ok" }).id, 1, "a successful create still returns its insert id")
end

T.section("A write that raises still invalidates the cache")

do
    local raiseWrite = false
    local driver = newDriver({ respond = function(sql)
        if raiseWrite and not sql:match("^SELECT") then error("connection reset", 0) end
        return defaultAnswer(sql)
    end })
    local Item = newModel("inv_items", { name = "string" }, driver)
    Item.query():get()
    local before = #driver.log
    raiseWrite = true
    T.raises(function() Item.update({ name = "y" }, { id = 1 }) end, "the driver error is raised", "connection reset")
    T.raises(function() Item.create({ name = "y" }) end, "create() raises the driver error", "connection reset")
    raiseWrite = false
    Item.query():get()
    T.eq(#driver.log, before + 3, "the next read misses the cache")
end

do
    local raiseWrite = false
    local driver = newDriver({ respond = function(sql)
        if raiseWrite and not sql:match("^SELECT") then error("timeout", 0) end
        return defaultAnswer(sql)
    end })
    ORM.setAdapter(Adapter.new(driver))
    ORM.enableCache()
    local Global = ORM.model("raw_items", { name = "string" }, { adapter = Adapter.new(driver) })
    Global.query():get()
    raiseWrite = true
    T.raises(function() ORM.rawExec("UPDATE `raw_items` SET `name` = ?", { "a" }) end,
        "rawExec raises the driver error", "timeout")
    raiseWrite = false
    local before = #driver.log
    Global.query():get()
    T.eq(#driver.log, before + 1, "rawExec invalidated the table before raising")
    ORM.disableCache()
    ORM.flushCache()
end

-- ─── Nested writes ─────────────────────────────────────────────────

T.section("createWith invalidates touched caches on a partial commit")

do
    local failSecondInsert = false
    local inserts = 0
    local driver = newDriver({ noTransaction = true, respond = function(sql)
        if sql:match("^INSERT") then
            inserts = inserts + 1
            if failSecondInsert and inserts == 3 then error("duplicate key", 0) end
        end
        return defaultAnswer(sql)
    end })
    local opts = { adapterOpts = { allowNonAtomicTransactions = true } }
    local Parent = newModel("nw_parents", { name = "string" }, driver, opts)
    local Child = newModel("nw_children", { title = "string", parent_id = "number" }, driver, opts)
    local Note = newModel("nw_notes", { body = "string", parent_id = "number" }, driver, opts)
    Parent.hasMany("children", Child, { foreignKey = "parent_id" })
    Parent.hasMany("notes", Note, { foreignKey = "parent_id" })

    Child.query():get()
    Note.query():get()
    failSecondInsert = true
    local err = T.errorOf(function()
        Parent.createWith({ name = "p", children = { { title = "a" } }, notes = { { body = "b" } } })
    end)
    T.match(err, "createWith", "the failed nested write raises")
    T.match(err, "may have been committed", "the error says part of the nested rows may be in the database")
    T.check(not tostring(err):find("were not written", 1, true), "the error does not claim nothing was written")
    local before = #driver.log
    Child.query():get()
    Note.query():get()
    T.eq(#driver.log, before + 2, "both child caches were invalidated")
end

T.section("createWith reports a compensating DELETE that removed nothing")

do
    local driver = newDriver({ respond = function(sql)
        if sql:match("^DELETE") then return 0 end
        return defaultAnswer(sql)
    end })
    driver.transaction = function() return false end
    local Parent = newModel("cd_parents", { name = "string" }, driver)
    local Child = newModel("cd_children", { title = "string", parent_id = "number" }, driver)
    Parent.hasMany("children", Child, { foreignKey = "parent_id" })
    local err = T.errorOf(function() Parent.createWith({ name = "p", children = { { title = "a" } } }) end)
    T.match(err, "could not be removed", "a DELETE matching no row is a leftover")
end

-- ─── Pivot writes ──────────────────────────────────────────────────

T.section("attach / detach log and check the driver result")

do
    local failPivot = false
    local driver = newDriver({ respond = function(sql)
        if failPivot then return nil end
        return defaultAnswer(sql)
    end })
    local User = newModel("pv_users", { name = "string" }, driver)
    local Role = newModel("pv_roles", { name = "string" }, driver)
    User.belongsToMany("roles", Role, { pivot = "pv_user_roles", foreignKey = "user_id", otherKey = "role_id" })
    local user = User.create({ name = "u" })
    local role = Role.create({ name = "r" })
    captureLogs()
    user:attach("roles", role)
    T.eq(#logged, 1, "attach logs its INSERT")
    user:detach("roles", role)
    T.eq(#logged, 2, "detach logs its DELETE")
    stopLogs()
    failPivot = true
    T.raises(function() user:attach("roles", role) end, "attach raises on a nil result", "[OrvexORM]")
    T.raises(function() user:detach("roles", role) end, "detach raises on a nil result", "[OrvexORM]")
end

-- ─── Migrations ────────────────────────────────────────────────────

T.section("Migration.sync checks the driver result and logs")

do
    local driver = newDriver({ respond = function() return nil end })
    T.raises(function() Migration.sync("s_items", { name = "string" }, "id", Adapter.new(driver)) end,
        "sync raises when CREATE TABLE returns no result", "[OrvexORM]")
    captureLogs()
    Migration.sync("s_items", { name = "string" }, "id", Adapter.new(newDriver()))
    T.eq(#logged, 1, "sync logs its CREATE TABLE")
    stopLogs()
end

T.section("Migrations log their SQL and flush the shared cache")

do
    local driver = newDriver({ respond = function(sql)
        if sql:match("information_schema") then return { { COLUMN_NAME = "resource" } } end
        return defaultAnswer(sql)
    end })
    local adapter = Adapter.new(driver)
    ORM.enableCache()
    local Cached = ORM.model("mg_items", { name = "string" }, { adapter = adapter })
    Cached.query():get()
    ORM.migrations({ { name = "hardening_create_mg", up = function(s)
        s:create("mg_other", function(t) t:id() end)
    end, down = function(s) s:drop("mg_other") end } })
    captureLogs()
    ORM.migrate(adapter)
    local sawCreate = false
    for _, event in ipairs(logged) do
        if tostring(event.sql):find("CREATE TABLE IF NOT EXISTS `mg_other`", 1, true) then sawCreate = true end
    end
    T.check(sawCreate, "migration DDL is logged")
    stopLogs()
    local before = #driver.log
    Cached.query():get()
    T.eq(#driver.log, before + 1, "migrate() flushed the shared cache")
    ORM.disableCache()
end

T.section("Migration lists are validated before anything runs")

do
    local driver = newDriver()
    local adapter = Adapter.new(driver)
    T.raises(function() Migration.migrate({ { up = function() end, down = function() end } }, adapter, "r") end,
        "a migration without a name is refused", "[OrvexORM] Migration #1")
    T.raises(function()
        Migration.migrate({
            { name = "dup", up = function() end, down = function() end },
            { name = "dup", up = function() end, down = function() end },
        }, adapter, "r")
    end, "duplicate names are refused", "dup")
    T.raises(function() Migration.migrate({ { name = "noup", down = function() end } }, adapter, "r") end,
        "a migration without up is refused", "up")
    T.raises(function() Migration.migrate({ { name = "nodown", up = function() end } }, adapter, "r") end,
        "a migration without down is refused", "down")
    T.eq(#driver.log, 0, "nothing ran")
end

T.section("Schema builder DDL")

do
    local sb = Migration.SchemaBuilder.new()
    sb:create("ts", function(t) t:id(); t:timestamps() end)
    local sql = sb:toSQL()[1]
    T.check(not sql:find("CURRENT_TIMESTAMP", 1, true), "timestamps() leaves stamping to the ORM (UTC)")

    T.raises(function()
        Migration.SchemaBuilder.new():create("pk2", function(t) t:id(); t:primaryString("code") end)
    end, "a second primary column is refused", "primary")

    local fk = Migration.SchemaBuilder.new()
    fk:table("users", function(t) t:integer("job_id", { unsigned = true }); t:bigInteger("big", { unsigned = true }) end)
    T.match(fk:toSQL()[1], "`job_id` INT UNSIGNED NULL", "integer() accepts unsigned")
    T.match(fk:toSQL()[2], "`big` BIGINT UNSIGNED NULL", "bigInteger() accepts unsigned")

    T.raises(function() Migration.columnToSQL("x", { type = "string", length = 99999 }) end,
        "columnToSQL refuses an out-of-range VARCHAR length", "VARCHAR length")
    T.raises(function() Migration.columnToSQL("x", { type = "string", length = 2.5 }) end,
        "columnToSQL refuses a fractional VARCHAR length", "VARCHAR length")
    T.match(Migration.columnToSQL("x", { type = "json", default = "{}", nullable = false }),
        "DEFAULT %('{}'%)", "a JSON default uses the expression form")
end

-- ─── Timestamps on partial writes ──────────────────────────────────

T.section("Writes that skip updated_at stamp it when timestamps are on")

do
    local driver = newDriver({ respond = function(sql)
        if sql:match("^SELECT") then return { { id = 1, money = 5 } } end
        return 1
    end })
    local Acc = newModel("ts_accounts", { money = "number" }, driver, { timestamps = true, softDelete = true })
    Acc.increment("money", 1, { id = 1 })
    T.match(driver.log[#driver.log].sql, "`updated_at` = %?", "class increment stamps updated_at")
    Acc.delete({ id = 1 })
    T.match(driver.log[#driver.log].sql, "`updated_at` = %?", "class soft delete stamps updated_at")
    Acc.restore({ id = 1 })
    T.match(driver.log[#driver.log].sql, "`updated_at` = %?", "class restore stamps updated_at")
    local acc = Acc.find({ id = 1 })
    acc:increment("money")
    T.match(driver.log[#driver.log].sql, "`updated_at` = %?", "instance increment stamps updated_at")
    acc:delete()
    T.match(driver.log[#driver.log].sql, "`updated_at` = %?", "instance soft delete stamps updated_at")
    acc:restore()
    T.match(driver.log[#driver.log].sql, "`updated_at` = %?", "instance restore stamps updated_at")
end

-- ─── Builder terminals and paging ──────────────────────────────────

T.section("first() and paginate() leave the builder untouched")

do
    local driver = newDriver()
    local q = Builder.new("users", Adapter.new(driver)):where("a", 1)
    q:first()
    T.eq(q:toSQL(), "SELECT * FROM `users` WHERE `a` = ?", "first() does not set a limit on the builder")
    q:paginate(2, 10)
    T.eq(q:toSQL(), "SELECT * FROM `users` WHERE `a` = ?", "paginate() does not set limit/offset on the builder")
end

T.section("chunk() and paginate() order deterministically")

do
    local driver = newDriver()
    local Item = newModel("ord_items", { money = "number" }, driver)
    Item.query():chunk(2, function() end)
    T.match(driver.log[1].sql, "ORDER BY `ord_items`.`id` ASC LIMIT 2 OFFSET 0", "chunk() defaults to the primary key order")
    Item.query():orderBy("money", "DESC"):paginate(1, 10)
    T.match(driver.log[#driver.log].sql, "ORDER BY `money` DESC, `ord_items`.`id` DESC LIMIT 10",
        "paginate() breaks ties on the primary key")
    Item.query():orderBy("id"):chunk(5, function() end)
    T.match(driver.log[#driver.log].sql, "ORDER BY `id` ASC LIMIT 5", "ordering on the key adds no tie-breaker")
end

T.section("IN lists are capped whatever the syntax")

do
    local saved = Builder.MAX_IN_VALUES
    Builder.MAX_IN_VALUES = 3
    local b = Builder.new("users", Adapter.new(newDriver()))
    T.raises(function() b:clone():where("id", "IN", { 1, 2, 3, 4 }) end, "where(f, 'IN', list) is capped", "MAX_IN_VALUES")
    T.raises(function() b:clone():where({ id = ORM.op("IN", { 1, 2, 3, 4 }) }) end, "ORM.op('IN') is capped", "MAX_IN_VALUES")
    T.raises(function() b:clone():whereIn("id", { 1, 2, 3, 4 }) end, "whereIn() is still capped", "MAX_IN_VALUES")
    Builder.MAX_IN_VALUES = saved
end

-- ─── Batch inserts ─────────────────────────────────────────────────

T.section("createMany splits large batches")

do
    local saved = Query.MAX_INSERT_ROWS
    Query.MAX_INSERT_ROWS = 2
    local driver = newDriver()
    local Item = newModel("batch_items", { name = "string" }, driver)
    Item.createMany({ { name = "a" }, { name = "b" }, { name = "c" }, { name = "d" }, { name = "e" } })
    T.eq(#driver.txLog, 1, "the slices run in one transaction")
    T.eq(#driver.txLog[1], 3, "5 rows with a cap of 2 make 3 INSERTs")
    Query.MAX_INSERT_ROWS = saved

    local slices = Query.insertBatches({ { a = 1, b = 2, c = 3 }, { a = 1, b = 2, c = 3 } }, 5)
    T.eq(#slices, 2, "the placeholder ceiling splits a batch too")
end

T.section("Query.update refuses empty data")

T.raises(function() Query.update("t", {}, { id = 1 }) end, "update with no column to set raises", "at least one column")

-- ─── Eager loading ─────────────────────────────────────────────────

T.section("Unknown relations in include raise")

do
    local driver = newDriver({ respond = function(sql)
        if sql:match("^SELECT") then return { { id = 1, owner_id = 1 } } end
        return 1
    end })
    local Owner = newModel("el_owners", { name = "string" }, driver)
    local Car = newModel("el_cars", { owner_id = "number" }, driver)
    Owner.hasMany("cars", Car, { foreignKey = "owner_id" })
    T.raises(function() Owner.find({ id = 1 }, { include = { "crs" } }) end, "find include typo raises", "Unknown relation")
    T.raises(function() Owner.all({ include = { "crs" } }) end, "findAll include typo raises", "Unknown relation")
    local owner = Owner.find({ id = 1 }, { include = { "cars" } })
    T.eq(#owner.cars, 1, "find include still loads a declared relation")
end

T.section("Unknown relations in include raise when no row matches")

do
    local driver = newDriver()
    local Owner = newModel("ez_owners", { name = "string" }, driver)
    local Car = newModel("ez_cars", { owner_id = "number" }, driver)
    Owner.hasMany("cars", Car, { foreignKey = "owner_id" })
    for _, entry in ipairs({
        { "find", function() Owner.find({ id = 1 }, { include = { "crs" } }) end },
        { "findAll", function() Owner.findAll({ name = "x" }, { include = { "crs" } }) end },
        { "all", function() Owner.all({ include = { "crs" } }) end },
        { "find with select", function() Owner.find({ id = 1 }, { select = { "name" }, include = { "crs" } }) end },
    }) do
        local before = #driver.log
        T.raises(entry[2], entry[1] .. ": an include typo raises without rows", "Unknown relation")
        T.eq(#driver.log, before + 1, entry[1] .. ": only the main query runs")
    end
    local before = #driver.log
    T.eq(Owner.find({ id = 2 }, { include = { "cars" } }), nil, "a declared include without rows finds nothing")
    T.eq(#driver.log, before + 1, "a declared include without rows sends no relation query")
end

T.section("include and select must be arrays without holes")

do
    local driver = newDriver({ respond = function(sql)
        if sql:match("^SELECT") and sql:find("ia_owners", 1, true) then return { { id = 1, name = "o", money = 2 } } end
        return defaultAnswer(sql)
    end })
    local Owner = newModel("ia_owners", { name = "string", money = "number" }, driver)
    local Car = newModel("ia_cars", { owner_id = "number" }, driver)
    local Profile = newModel("ia_profiles", { owner_id = "number" }, driver)
    Owner.hasMany("cars", Car, { foreignKey = "owner_id" })
    Owner.hasOne("profile", Profile, { foreignKey = "owner_id" })
    local function refused(fn, message, fragment)
        local before = #driver.log
        T.raises(fn, message, fragment)
        T.eq(#driver.log, before, message .. " (no query)")
    end
    refused(function() Owner.all({ include = "cars" }) end, "include as a string is refused", "include")
    refused(function() Owner.find({ id = 1 }, { include = "cars" }) end, "find: include as a string is refused", "include")
    refused(function() Owner.all({ include = { "cars", nil, "profile" } }) end, "include with a hole is refused",
        "include")
    refused(function() Owner.all({ include = { cars = true } }) end, "include as a keyed table is refused", "include")
    refused(function() Owner.all({ select = { "name", nil, "money" } }) end, "select with a hole is refused", "select")
    local before = #driver.log
    Owner.all({ select = "name, money", include = { "cars", "profile" } })
    T.eq(#driver.log, before + 3, "a select string and a dense include are still accepted")
end

T.finish()
