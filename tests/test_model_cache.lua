-- tests/test_model_cache.lua
-- Query cache: basic operations, statistics and integration with models.
-- Run: sh scripts/lua-tests.sh tests/test_model_cache.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults = Mock.log, Mock.results
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

-- ─── Test: Cache ───────────────────────────────────────────────────

T.section("Cache")

local CacheLib = require("utils.cache")

-- Basic cache operations
local cache = CacheLib.new({ ttl = 60, enabled = true })

cache:set("key1", { "data" })
local val, hit = cache:get("key1")
T.eq(hit, true, "cache hit on existing key")
T.eq(val[1], "data", "cache returns correct value")

local val2, hit2 = cache:get("nonexistent")
T.eq(hit2, false, "cache miss on unknown key")

-- Cache size
cache:set("key2", "other")
T.eq(cache:size(), 2, "cache size is 2")

-- Invalidate single key
cache:invalidate("key1")
local _, hit3 = cache:get("key1")
T.eq(hit3, false, "invalidate removes key")

-- Invalidate by table name
cache:set("SELECT * FROM users:1", "r1")
cache:set("SELECT * FROM users:2", "r2")
cache:set("SELECT * FROM vehicles:1", "r3")
cache:invalidateTable("users")
local _, hitU = cache:get("SELECT * FROM users:1")
local _, hitV = cache:get("SELECT * FROM vehicles:1")
T.eq(hitU, false, "invalidateTable removes matching keys")
T.eq(hitV, true, "invalidateTable keeps non-matching keys")

-- Flush
cache:flush()
T.eq(cache:size(), 0, "flush clears all entries")

-- Disabled cache
local disabledCache = CacheLib.new({ enabled = false })
disabledCache:set("key", "val")
local _, hitD = disabledCache:get("key")
T.eq(hitD, false, "disabled cache always misses")

-- Cache key generation
local cacheKey = CacheLib.makeKey("SELECT * FROM users WHERE id = ?", { 1 })
T.match(cacheKey, "SELECT %* FROM users WHERE id = %?:1", "makeKey generates correct key")

-- TTL expiration
local shortCache = CacheLib.new({ ttl = 0, enabled = true })
shortCache:set("expire", "data")
local _, hitE = shortCache:get("expire")
T.eq(hitE, false, "expired entry returns miss")

-- ─── Test: Cache integration with Model ────────────────────────────

T.section("Cache Integration")

reset()
ORM.enableCache({ ttl = 60 })

local CachedUser = ORM.model("cached_users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

-- First find → cache miss → DB query
mockResults[1] = { { identifier = "license:abc", money = 500 } }
local p1 = CachedUser.find({ identifier = "license:abc" })
T.eq(p1.money, 500, "cache: first find returns DB data")
T.eq(#dbLog, 1, "cache: first find hits DB")

-- Second find → cache hit → no DB query
local p2 = CachedUser.find({ identifier = "license:abc" })
T.eq(p2.money, 500, "cache: second find returns cached data")
T.eq(#dbLog, 1, "cache: second find does NOT hit DB")

-- Write invalidates cache
CachedUser.update({ money = 1000 }, { identifier = "license:abc" })
mockResults[3] = { { identifier = "license:abc", money = 1000 } }
local p3 = CachedUser.find({ identifier = "license:abc" })
T.eq(#dbLog, 3, "cache: find after update hits DB again")

ORM.disableCache()

-- cache stats
T.section("Cache stats")

local statCache = CacheLib.new({ ttl = 60, enabled = true })
statCache:set("k", { 1 })
statCache:get("k")
statCache:get("missing")
local stats = statCache:stats()
T.eq(stats.hits, 1, "stats: hits counted")
T.eq(stats.misses, 1, "stats: misses counted")
T.eq(stats.entries, 1, "stats: entries counted")

-- cache does not get corrupted by wrapping (mutation bug fix)
T.section("Cache integrity")

reset()
local CIUser = ORM.model("ci_users", {
    id       = "number",
    position = "json",
}, { primaryKey = "id", cache = CacheLib.new({ ttl = 60, enabled = true }) })

mockResults[1] = { { id = 1, position = '{"x":1}' } }
local first = CIUser.find({ id = 1 })
T.eq(type(first.position), "table", "cache integrity: 1st read decodes json")
-- Second read comes from cache; must decode again from the raw cached row
local second = CIUser.find({ id = 1 })
T.eq(#dbLog, 1, "cache integrity: 2nd read served from cache")
T.eq(type(second.position), "table", "cache integrity: cached read decodes json")
T.eq(second.position.x, 1, "cache integrity: cached json value intact")
T.eq(second._tableName ~= nil, true, "cache integrity: cached read is a full instance")

-- A write landing while a read is in flight must not let that read cache
-- its pre-write rows.
T.section("Write during an in-flight read")

--- Queues, as the next statement, a read whose driver call runs `write`
--- before answering with the pre-write rows.
---@param write fun()
---@param staleRows table[]
local function readInterleavedWith(write, staleRows)
    mockResults[#dbLog + 1] = function()
        write()
        return staleRows
    end
end

reset()
local RaceUser = ORM.model("race_users", {
    id    = "number",
    money = "number",
}, { primaryKey = "id", cache = CacheLib.new({ ttl = 60, enabled = true }) })

readInterleavedWith(function()
    RaceUser.update({ money = 1000 }, { id = 1 })
end, { { id = 1, money = 500 } })
local inFlight = RaceUser.find({ id = 1 })
T.eq(inFlight.money, 500, "race: in-flight read returns what the DB answered")

mockResults[#dbLog + 1] = { { id = 1, money = 1000 } }
local afterWrite = RaceUser.find({ id = 1 })
T.eq(#dbLog, 3, "race: next read goes back to the DB")
T.eq(afterWrite.money, 1000, "race: next read sees the write")

local settled = RaceUser.find({ id = 1 })
T.eq(#dbLog, 3, "race: an undisturbed read is cached again")
T.eq(settled.money, 1000, "race: cached read holds the fresh rows")

reset()
ORM.enableCache({ ttl = 60 })
local RaceItem = ORM.model("race_items", {
    id    = "number",
    label = "string",
}, { primaryKey = "id" })

readInterleavedWith(function()
    RaceItem.update({ label = "new" }, { id = 1 })
end, { { id = 1, label = "old" } })
RaceItem.query():where({ id = 1 }):get()

mockResults[#dbLog + 1] = { { id = 1, label = "new" } }
local rows = RaceItem.query():where({ id = 1 }):get()
T.eq(#dbLog, 3, "race (builder, global cache): next read goes back to the DB")
T.eq(rows[1] and rows[1].label, "new", "race (builder, global cache): next read sees the write")

readInterleavedWith(function() ORM.flushCache() end, { { id = 2, label = "old" } })
RaceItem.query():where({ id = 2 }):get()
mockResults[#dbLog + 1] = { { id = 2, label = "new" } }
local afterFlush = RaceItem.query():where({ id = 2 }):get()
T.eq(afterFlush[1] and afterFlush[1].label, "new", "race: a flush during a read also discards its rows")
ORM.disableCache()

T.section("Cache: one model per database (S4)")
local function rowsDriver(rows)
    return {
        execute = function() return rows end,
        scalar = function() return 1 end,
        run = function() return { rows = {}, affectedRows = 1 } end,
    }
end
local adapterA = OrvexAdapter.new(rowsDriver({ { id = 1, name = "admin-from-db-A" } }), { dialect = "mysql" })
local adapterB = OrvexAdapter.new(rowsDriver({ { id = 1, name = "guest-from-db-B" } }), { dialect = "mysql" })
ORM.enableCache({ ttl = 60 })
local UsersA = ORM.model("s4_users", { id = "auto", name = "string" }, { adapter = adapterA })
local UsersB = ORM.model("s4_users", { id = "auto", name = "string" }, { adapter = adapterB })
T.eq(UsersA.find({ id = 1 }).name, "admin-from-db-A", "the first database's row is read")
T.eq(UsersB.find({ id = 1 }).name, "guest-from-db-B", "the same query on another adapter is not served the first database's row")
T.eq(UsersA.find({ id = 1 }).name, "admin-from-db-A", "each adapter keeps its own cached rows")
ORM.disableCache()

T.section("Cache: hostile lookup values stay cheap (S3)")
ORM.enableCache({ ttl = 60 })
reset()
local Players = ORM.model("s3_players", { id = "auto", name = "string" })
-- n / 2n ratio instead of a CPU budget (A-13): a slow runner changes the times, not the ratio.
-- Every call looks up a new name, so the cache never answers it for free.
local Scaling = require("tests.support.scaling")
local linear, detail = Scaling.check(function(repeats, call) return ("from a "):rep(repeats) .. call end,
    function(name) Players.find({ name = name }) end, 2341)
T.check(linear, "a model lookup with 16 to 32 KB of 'from a ' grows linearly: " .. detail)
ORM.disableCache()

T.section("Cache: rows changed by a foreign key cascade (S8)")
local function cascadeAdapter(state)
    return OrvexAdapter.new({
        execute = function(_, sql)
            if sql:find("vehicles", 1, true) then return state.vehicles end
            if sql:find("perms", 1, true) then return state.perms end
            return {}
        end,
        scalar = function() return 1 end,
        run = function(_, sql)
            if sql:find("^DELETE FROM `s8_users`") then state.vehicles, state.perms = {}, {} end
            return { rows = {}, affectedRows = 1 }
        end,
    }, { dialect = "mysql" })
end
ORM.enableCache({ ttl = 60 })
local cascade = { vehicles = { { id = 10, owner = 1 } }, perms = { { id = 5, user_id = 1 } } }
local cascadeDb = cascadeAdapter(cascade)
local S8Users = ORM.model("s8_users", { id = "auto" }, { adapter = cascadeDb, invalidates = { "s8_perms" } })
local S8Vehicles = ORM.model("s8_vehicles", { id = "auto", owner = "number" }, { adapter = cascadeDb })
local S8Perms = ORM.model("s8_perms", { id = "auto", user_id = "number" }, { adapter = cascadeDb })
S8Vehicles.belongsTo("ownerUser", S8Users, { foreignKey = "owner" })
T.eq(#S8Vehicles.findAll({ owner = 1 }), 1, "the child row is cached")
T.eq(#S8Perms.findAll({ user_id = 1 }), 1, "the other child row is cached")
S8Users.delete({ id = 1 })
T.eq(#S8Vehicles.findAll({ owner = 1 }), 0, "a parent write invalidates the tables that belong to it")
T.eq(#S8Perms.findAll({ user_id = 1 }), 0, "opts.invalidates lists the tables a write also changes")
ORM.disableCache()

T.section("Cache: a table whose name ends in _join")
reset()
local GuildJoin = ORM.model("guild_join", {
    id    = "number",
    money = "number",
}, { primaryKey = "id", cache = CacheLib.new({ ttl = 60, enabled = true }) })
mockResults[1] = { { id = 1, money = 500 } }
T.eq(GuildJoin.find({ id = 1 }).money, 500, "_join table: the first find reads the database")
GuildJoin.update({ money = 1000 }, { id = 1 })
mockResults[3] = { { id = 1, money = 1000 } }
T.eq(GuildJoin.find({ id = 1 }).money, 1000, "_join table: a write purges the cached read")
T.eq(#dbLog, 3, "_join table: the find after the update hits the database")

T.section("Cache: a whereRaw subquery with a comment after FROM")
for _, fragment in ipairs({
    "id IN (SELECT user_id FROM /* active */ wr_bans)",
    "id IN (SELECT user_id FROM -- active\n wr_bans)",
}) do
    reset()
    local sharedCache = CacheLib.new({ ttl = 60, enabled = true })
    local WrUsers = ORM.model("wr_users", { id = "number" }, { cache = sharedCache })
    local WrBans = ORM.model("wr_bans", { id = "number", user_id = "number" }, { cache = sharedCache })
    mockResults[1] = { { id = 1 } }
    T.eq(#WrUsers.query():whereRaw(fragment):get(), 1, "whereRaw with a comment: the first read hits the database")
    WrBans.delete({ id = 1 })
    mockResults[3] = {}
    T.eq(#WrUsers.query():whereRaw(fragment):get(), 0, "a write on the subquery's table purges the read")
    T.eq(#dbLog, 3, "the read after the write hits the database")
end

T.section("Cache: a createMany split in several INSERTs purges its table and dependents")
do
    reset()
    local sharedCache = CacheLib.new({ ttl = 60, enabled = true })
    local Items = ORM.model("CmItems", { id = "number", name = "string", qty = "number" },
        { cache = sharedCache, invalidates = { "cm_views" } })
    local Views = ORM.model("cm_views", { id = "number" }, { cache = sharedCache })
    mockResults[1] = { { id = 1, name = "a" } }
    mockResults[2] = { { id = 9 } }
    Items.findAll({ name = "a" })
    Views.findAll({ id = 9 })
    T.eq(#dbLog, 2, "both reads hit the database once")
    Items.findAll({ name = "a" })
    Views.findAll({ id = 9 })
    T.eq(#dbLog, 2, "the repeated reads come from the cache")

    -- Two key sets: two INSERTs, sent in one transaction.
    Items.createMany({ { name = "b" }, { name = "c", qty = 2 } })
    T.eq(#Mock.txLog, 1, "the INSERTs went through one transaction")
    T.eq(#Mock.txLog[1], 2, "one INSERT per key set")
    Items.findAll({ name = "a" })
    T.eq(#dbLog, 3, "the model's read after the commit hits the database")
    Views.findAll({ id = 9 })
    T.eq(#dbLog, 4, "the dependent table's read hits the database too")
end

T.finish()
