-- tests/test_core_orm.lua
-- Tests for the ORM facade (core/orm.lua): setAdapter, fromTable, the
-- shared cache controls (enableCache, disableCache, cacheStats, flushCache),
-- Model.flushCache, and cache invalidation by raw SQL.
-- Run: sh scripts/lua-tests.sh tests/test_core_orm.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

-- ─── Mock FiveM globals ────────────────────────────────────────────

json = require("tests.support.json")


promise = {
    new = function()
        local p = {}
        function p:resolve(v) self._value = v end
        return p
    end,
}

Citizen = { Await = function(p) return p._value end }

exports = setmetatable({}, {
    __index = function()
        return setmetatable({}, { __index = function() return function() return nil end end })
    end,
})

local T = require("tests.support.harness")

--- Adapter double: logs every statement and answers SELECT / information_schema
--- statements from `rowsFor(sql)`, which defaults to one row per query.
local function fakeAdapter(name)
    local adapter = { name = name, log = {} }
    function adapter.rowsFor(_) return { { id = 1, name = "row" } } end
    function adapter:execute(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        return self.rowsFor(sql)
    end
    function adapter:scalar(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        return 1
    end
    function adapter:transaction() return true end
    function adapter:reset() self.log = {} end
    return adapter
end

local ORM = require("core.orm")

-- ─── ORM.setAdapter ─────────────────────────────────────────────────

T.section("ORM.setAdapter")

local first = fakeAdapter("first")
local second = fakeAdapter("second")

ORM.setAdapter(first)
local BuiltBefore = ORM.model("orm_before", { id = "number" })
ORM.setAdapter(second)
local BuiltAfter = ORM.model("orm_after", { id = "number" })

BuiltAfter.find({ id = 1 })
T.eq(#second.log, 1, "a model built after setAdapter queries the new adapter")
T.eq(#first.log, 0, "the previous adapter receives nothing from that model")

BuiltBefore.find({ id = 1 })
T.eq(#first.log, 1, "a model keeps the adapter it was built with")

second:reset()
ORM.raw("SELECT 1")
ORM.rawExec("UPDATE orm_after SET id = 2")
T.eq(#second.log, 2, "ORM.raw and ORM.rawExec use the adapter set last")

second:reset()
T.eq(ORM.rawSingle("SELECT * FROM orm_after WHERE id = ?", { 1 }).name, "row",
    "ORM.rawSingle runs on an adapter without :run()")
T.raises(function() ORM.rawScalar("SELECT COUNT(*) FROM orm_after") end,
    "ORM.rawScalar refuses an adapter without :run()",
    "[OrvexORM] ORM.rawScalar() needs :run() on the default adapter")
T.eq(#second.log, 1, "the refused ORM.rawScalar sends no statement")

-- An Adapter.new always has :run(): what counts is its driver's.
local Adapter = require("database.adapter")
local noRunLog = {}
local noRunDriver = {
    execute = function(_, sql) noRunLog[#noRunLog + 1] = sql; return {} end,
    scalar = function(_, sql) noRunLog[#noRunLog + 1] = sql; return 0 end,
    dialectName = function() return "mysql" end,
}
ORM.setAdapter(Adapter.new(noRunDriver))
local TransactionModule = require("core.transaction")
local realInvalidate, invalidated = TransactionModule.invalidateWritten, 0
TransactionModule.invalidateWritten = function(...) invalidated = invalidated + 1; return realInvalidate(...) end
T.raises(function() ORM.rawScalar("UPDATE orm_norun SET id = 2") end,
    "ORM.rawScalar refuses an Adapter.new whose driver has no :run()",
    "[OrvexORM] ORM.rawScalar() needs :run() on the default adapter's driver")
TransactionModule.invalidateWritten = realInvalidate
T.eq(#noRunLog, 0, "the refused ORM.rawScalar sends nothing to that driver")
T.eq(invalidated, 0, "and invalidates nothing: the check runs before the statement")
ORM.setAdapter(second)

local explicit = fakeAdapter("explicit")
ORM.model("orm_explicit", { id = "number" }, { adapter = explicit }).find({ id = 1 })
T.eq(#explicit.log, 1, "opts.adapter still wins over the default adapter")

-- ─── ORM.fromTable ──────────────────────────────────────────────────

T.section("ORM.fromTable")

--- information_schema.COLUMNS rows of the MySQL dialect's columns query.
local function column(name, columnType, key)
    return { column_name = name, column_type = columnType, data_type = columnType:match("^%a+"),
        is_nullable = "YES", column_key = key or "", extra = "" }
end

local describeRows = {
    orm_players = {
        column("citizenid", "varchar(50)", "PRI"),
        column("money", "int(11)"),
        column("is_admin", "tinyint(1)"),
        column("position", "json"),
    },
    orm_vehicles = {
        column("plate", "varchar(8)", "PRI"),
    },
    orm_prices = {
        column("id", "int(11)", "PRI"),
        column("price", "decimal(10,2)"),
        column("ratio", "double"),
    },
}

local introspected = fakeAdapter("introspected")
function introspected.rowsFor(sql)
    if sql:find("information_schema.COLUMNS", 1, true) then return describeRows[introspected.table] or {} end
    return { { citizenid = "ABC", money = 5, is_admin = 1, position = '{"x":1.5,"y":[1,2]}' } }
end
local executeRows = introspected.execute
function introspected:execute(sql, params)
    self.table = params and params[1]
    return executeRows(self, sql, params)
end

local Player = ORM.fromTable("orm_players", { adapter = introspected })
T.match(introspected.log[1].sql, "FROM information_schema.COLUMNS", "fromTable reads information_schema through opts.adapter")
T.eq(introspected.log[1].params[1], "orm_players", "fromTable binds the table name")
T.eq(Player._primaryKey, "citizenid", "fromTable uses the PRI column as primary key")

introspected:reset()
local player = Player.find({ citizenid = "ABC" })
T.eq(introspected.log[1].sql, "SELECT * FROM `orm_players` WHERE `citizenid` = ? LIMIT 1",
    "the introspected model builds queries for its table")
T.eq(player.money, 5, "number columns are read back")
T.eq(type(player.position), "table", "json columns are decoded")
T.eq(player.position.y[2], 2, "json arrays inside a column round-trip")

local Override = ORM.fromTable("orm_players", { adapter = introspected, primaryKey = "money" })
T.eq(Override._primaryKey, "money", "an explicit opts.primaryKey overrides the PRI column")

local sharedOpts = { adapter = introspected }
ORM.fromTable("orm_players", sharedOpts)
local Vehicle = ORM.fromTable("orm_vehicles", sharedOpts)
T.eq(Vehicle._primaryKey, "plate", "reusing one opts table does not leak the previous table's primary key")
T.eq(sharedOpts.primaryKey, nil, "fromTable leaves the caller's opts untouched")

local priceFields = ORM.introspect("orm_prices", introspected)
T.eq(priceFields.price, "float", "decimal columns are introspected as float")
T.eq(priceFields.ratio, "float", "double columns are introspected as float")
T.eq(priceFields.id, "number", "integer columns stay number")

T.raises(function() ORM.fromTable("orm_missing", { adapter = introspected }) end,
    "fromTable raises for a table that does not exist", "orm_missing")
T.raises(function() ORM.fromTable("bad name; DROP", { adapter = introspected }) end,
    "fromTable rejects an unsafe table name")

-- ─── Shared cache: enableCache / cacheStats / flushCache ────────────

T.section("Shared cache controls")

local cached = fakeAdapter("cached")
local Cached = ORM.model("orm_cached", { id = "number", name = "string" }, { adapter = cached })
local Other = ORM.model("orm_other", { id = "number" }, { adapter = cached })

ORM.flushCache()
local baseline = ORM.cacheStats()
Cached.find({ id = 1 })
Cached.find({ id = 1 })
T.eq(#cached.log, 2, "the shared cache is disabled by default")

ORM.enableCache({ ttl = 30 })
cached:reset()
Cached.find({ id = 1 })
Cached.find({ id = 1 })
T.eq(#cached.log, 1, "enableCache serves the second identical find from the cache")

local stats = ORM.cacheStats()
T.eq(stats.hits - baseline.hits, 1, "cacheStats counts the hit")
T.eq(stats.misses - baseline.misses, 1, "cacheStats counts the miss")
T.eq(stats.entries, 1, "cacheStats reports the stored entry")
T.check(stats.hitRate > 0 and stats.hitRate <= 1, "cacheStats reports a hit rate between 0 and 1")

ORM.flushCache()
T.eq(ORM.cacheStats().entries, 0, "flushCache empties the shared cache")
Cached.find({ id = 1 })
T.eq(#cached.log, 2, "a find after flushCache goes back to the database")

-- ─── TTL set through enableCache ────────────────────────────────────

T.section("enableCache ttl")

local realTime = os.time
local now = realTime()
os.time = function(t) if t then return realTime(t) end return now end

ORM.flushCache()
ORM.enableCache({ ttl = 5 })
cached:reset()
Cached.find({ id = 2 })
now = now + 4
Cached.find({ id = 2 })
T.eq(#cached.log, 1, "an entry younger than the ttl is served from the cache")
now = now + 2
Cached.find({ id = 2 })
T.eq(#cached.log, 2, "an entry older than the ttl is fetched again")

os.time = realTime

-- A ttl read from a convar is a string: refused at the call, not at the next cached read.
ORM.disableCache()
T.raises(function() ORM.enableCache({ ttl = "60" }) end, "a string ttl is refused at the call", "ttl must be a number")
T.raises(function() ORM.enableCache({ ttl = 0 / 0 }) end, "a NaN ttl is refused at the call", "ttl must be a number")
T.check(pcall(ORM.enableCache, { ttl = math.huge }), "an infinite ttl (never expires) is still accepted")
ORM.disableCache()
cached:reset()
Cached.find({ id = 3 })
Cached.find({ id = 3 })
T.eq(#cached.log, 2, "a refused ttl leaves the cache as it was (disabled), and finds still work")
ORM.enableCache()
cached:reset()
Cached.find({ id = 3 })
Cached.find({ id = 3 })
T.eq(#cached.log, 1, "enableCache() without a ttl still enables the cache")

-- ─── Model.flushCache ───────────────────────────────────────────────

T.section("Model.flushCache")

ORM.flushCache()
cached:reset()
Cached.find({ id = 1 })
Other.find({ id = 1 })
Cached.flushCache()
Cached.find({ id = 1 })
Other.find({ id = 1 })
T.eq(#cached.log, 3, "Model.flushCache drops only that model's table")
T.eq(cached.log[3].sql:find("orm_cached", 1, true) ~= nil, true, "the flushed model queries again")

local Cache = require("utils.cache")
local ownCache = Cache.new({ ttl = 60, enabled = true })
local Private = ORM.model("orm_private", { id = "number" }, { adapter = cached, cache = ownCache })
cached:reset()
Private.find({ id = 1 })
ORM.flushCache()
Private.find({ id = 1 })
T.eq(#cached.log, 1, "ORM.flushCache does not touch a model's own opts.cache")
Private.flushCache()
Private.find({ id = 1 })
T.eq(#cached.log, 2, "Model.flushCache clears a model's own opts.cache")

-- ─── Raw SQL invalidation ───────────────────────────────────────────

T.section("Raw SQL invalidates the shared cache")

ORM.setAdapter(cached)
ORM.flushCache()
cached:reset()
Cached.find({ id = 1 })
Other.find({ id = 1 })
ORM.rawExec("UPDATE `orm_cached` SET name = ? WHERE id = ?", { "x", 1 })
Cached.find({ id = 1 })
Other.find({ id = 1 })
T.eq(#cached.log, 4, "a raw UPDATE drops the written table and keeps the others")

cached:reset()
ORM.raw("CALL refresh_everything()")
Cached.find({ id = 1 })
Other.find({ id = 1 })
T.eq(#cached.log, 3, "a raw statement whose table cannot be told flushes everything")

-- ─── disableCache ───────────────────────────────────────────────────

T.section("ORM.disableCache")

ORM.disableCache()
cached:reset()
Cached.find({ id = 1 })
Cached.find({ id = 1 })
T.eq(#cached.log, 2, "disableCache sends every find to the database again")

-- ─── opts.invalidates ───────────────────────────────────────────────

T.section("opts.invalidates")

local depCache = Cache.new({ ttl = 60, enabled = true })
T.raises(function()
    ORM.model("orm_inv_text", { id = "number" }, { adapter = cached, cache = depCache, invalidates = "orm_inv_logs" })
end, "a string opts.invalidates is refused", "opts.invalidates must list table names")
T.raises(function()
    ORM.model("orm_inv_hole", { id = "number" },
        { adapter = cached, cache = depCache, invalidates = { "orm_inv_a", nil, "orm_inv_b" } })
end, "an opts.invalidates with a nil hole is refused", "opts.invalidates must list table names")

local Source = ORM.model("orm_inv_source", { id = "number", name = "string" },
    { adapter = cached, cache = depCache, invalidates = { "orm_inv_logs" } })
local Logs = ORM.model("orm_inv_logs", { id = "number" }, { adapter = cached, cache = depCache })
cached:reset()
Logs.find({ id = 1 })
Logs.find({ id = 1 })
T.eq(#cached.log, 1, "the dependent table is cached")
Source.update({ name = "x" }, { id = 1 })
Logs.find({ id = 1 })
T.eq(#cached.log, 3, "a dense opts.invalidates still purges the dependent table on a write")

-- ─── Arguments checked at the call ──────────────────────────────────

T.section("ORM.setAdapter refuses what is not an adapter")

local inPlace = ORM.getAdapter()
T.raises(function() ORM.setAdapter(nil) end, "setAdapter(nil) is refused", "adapter must be an OrvexAdapter")
T.raises(function() ORM.setAdapter(42) end, "setAdapter(42) is refused", "adapter must be an OrvexAdapter")
T.eq(ORM.getAdapter(), inPlace, "a refused setAdapter keeps the adapter in place")

T.section("Adapters and options passed as arguments are checked")

T.raises(function() ORM.transaction(true) end, "ORM.transaction(true) is refused at the call",
    "adapter must be an OrvexAdapter")
local fnRan = false
T.raises(function() ORM.transaction(function() fnRan = true end, 42) end,
    "ORM.transaction(fn, 42) is refused at the call", "adapter must be an OrvexAdapter")
T.eq(fnRan, false, "the function does not run with an invalid adapter")
T.eq(ORM.transaction(false)._adapter, inPlace, "ORM.transaction(false) still uses the default adapter")
T.raises(function() ORM.migrate(42) end, "ORM.migrate(42) is refused", "adapter must be an OrvexAdapter")
T.raises(function() ORM.rollback(42) end, "ORM.rollback(42) is refused", "adapter must be an OrvexAdapter")
T.raises(function() ORM.introspect("orm_players", 42) end, "ORM.introspect(name, 42) is refused",
    "adapter must be an OrvexAdapter")
T.raises(function() ORM.model("orm_bad_adapter", { id = "number" }, { adapter = 42 }) end,
    "opts.adapter = 42 is refused when the model is built", "adapter must be an OrvexAdapter")
T.raises(function() ORM.fromTable("orm_players", { adapter = 42 }) end,
    "ORM.fromTable with opts.adapter = 42 is refused", "adapter must be an OrvexAdapter")

T.raises(function() ORM.model("orm_bad_opts", { id = "number" }, 42) end,
    "ORM.model refuses opts that are not a table", "opts must be a table")
T.raises(function() ORM.model("orm_bad_opts", { id = "number" }, true) end,
    "ORM.model refuses opts = true", "opts must be a table")
T.check(pcall(ORM.model, "orm_false_opts", { id = "number" }, false),
    "ORM.model still takes opts = false (the `cond and {...}` idiom)")
T.raises(function() ORM.fromTable("orm_players", 42) end,
    "ORM.fromTable refuses opts that are not a table", "opts must be a table")

-- ─── ORM.stats and ORM.ping ─────────────────────────────────────────

T.section("ORM.stats and ORM.ping call the default adapter's driver")

local calls = {}
local poolStats = { pool = { total = 4, idle = 3, waiting = 0 } }
local monitored = fakeAdapter("monitored")
monitored.driver = {
    stats = function(self) calls[#calls + 1] = { "stats", self }; return poolStats end,
    ping = function(self) calls[#calls + 1] = { "ping", self }; return { latencyMs = 1.5 } end,
}
ORM.setAdapter(monitored)
T.eq(ORM.stats(), poolStats, "ORM.stats() returns the driver's stats")
T.eq(ORM.ping().latencyMs, 1.5, "ORM.ping() returns the driver's round trip")
T.eq(#calls, 2, "each alias calls its driver method once")
T.eq(calls[1][2], monitored.driver, "stats is called as a method of the driver")
T.eq(calls[2][2], monitored.driver, "ping is called as a method of the driver")

T.section("ORM.stats and ORM.ping name what is missing on a custom adapter")

ORM.setAdapter(fakeAdapter("no driver"))
T.raises(function() ORM.stats() end, "ORM.stats() without a driver raises",
    "[OrvexORM] ORM.stats(): the default adapter's driver has no :stats()")
T.raises(function() ORM.ping() end, "ORM.ping() without a driver raises",
    "[OrvexORM] ORM.ping(): the default adapter's driver has no :ping()")
local partial = fakeAdapter("partial")
partial.driver = { stats = function() return {} end }
ORM.setAdapter(partial)
T.check(pcall(ORM.stats), "a driver with :stats() answers ORM.stats()")
T.raises(function() ORM.ping() end, "a driver without :ping() is named",
    "the default adapter's driver has no :ping()")
ORM.setAdapter(inPlace)

T.finish()
