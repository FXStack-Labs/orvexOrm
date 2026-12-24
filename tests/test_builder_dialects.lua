-- tests/test_builder_dialects.lua
-- core/builder.lua on the adapter's dialect (plan 2.0 J7): golden SQL under MySQL and
-- PostgreSQL (tests/golden/builder.json): quoting, LOWER equality on `string` columns,
-- exact case on `exact_string` columns, ILIKE (on a text cast for a column not declared
-- `string`), booleans, LIMIT / OFFSET, NULL ordering and the paging orders.
-- Run: sh scripts/lua-tests.sh tests/test_builder_dialects.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Golden = require("tests.support.golden")
local Dialect = require("database.dialect")
local Helpers = require("utils.helpers")
local Builder = require("core.builder")

local USERS = {
    id = "number", identifier = "string", name = "string", money = "number", vip = "boolean",
    meta = "json", created_at = "datetime", updated_at = "datetime", deleted_at = "datetime",
    token = "exact_string",
}

--- Adapter double on `d` that records every statement; `rowsFor(n)` answers the n-th.
---@param d OrvexDialect
---@param rowsFor? fun(n: integer): table[]
local function recorder(d, rowsFor)
    local adapter = { dialect = d, log = {} }
    function adapter:execute(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        return rowsFor and rowsFor(#self.log) or {}
    end
    return adapter
end

---@param d OrvexDialect
---@param adapter? table
---@return OrvexBuilder
local function users(d, adapter)
    return Builder.new("users", adapter or recorder(d), nil, nil, "id", USERS)
end

--- SQL of the n-th statement a terminal method sent (the last one by default).
---@param d OrvexDialect
---@param run fun(b: OrvexBuilder)
---@param n? integer
---@param rowsFor? fun(n: integer): table[]
local function sent(d, run, n, rowsFor)
    local adapter = recorder(d, rowsFor)
    run(users(d, adapter))
    local entry = adapter.log[n or #adapter.log]
    return entry.sql, entry.params
end

T.section("golden SQL (tests/golden/builder.json)")

Golden.check(T, "builder", {
    ["where.string"] = function(d) return users(d):where("name", "Bob"):toSQL() end,
    ["where.primaryKey"] = function(d) return users(d):where({ id = 3 }):toSQL() end,
    ["where.notEqualString"] = function(d) return users(d):where("name", "!=", "Bob"):toSQL() end,
    ["where.greaterString"] = function(d) return users(d):where("name", ">", "M"):toSQL() end,
    ["where.qualified"] = function(d) return users(d):where("users.name", "Bob"):toSQL() end,
    ["where.exactString"] = function(d) return users(d):where("token", "AbC"):toSQL() end,
    ["where.undeclared"] = function(d) return users(d):where("nickname", "Bob"):toSQL() end,
    ["whereIn.strings"] = function(d) return users(d):whereIn("name", { "a", "b" }):toSQL() end,
    ["whereNotIn.numbers"] = function(d) return users(d):whereNotIn("money", { 1, 2 }):toSQL() end,
    whereLike = function(d) return users(d):whereLike("name", "%bo%"):toSQL() end,
    ["whereLike.exactString"] = function(d) return users(d):whereLike("token", "Ab%"):toSQL() end,
    ["whereLike.number"] = function(d) return users(d):whereLike("money", "1%"):toSQL() end,
    ["whereLike.undeclared"] = function(d) return users(d):whereLike("nickname", "%bo%"):toSQL() end,
    whereNotLike = function(d) return users(d):where({ name = Helpers.op("NOT LIKE", "a%") }):toSQL() end,
    whereBetween = function(d) return users(d):whereBetween("money", 1, 10):toSQL() end,
    whereNull = function(d) return users(d):whereNull("deleted_at"):toSQL() end,
    whereColumn = function(d) return users(d):whereColumn("created_at", "<", "updated_at"):toSQL() end,
    whereInSub = function(d)
        return users(d):whereInSub("id", "SELECT user_id FROM profiles WHERE bio = ?", { "x" }):toSQL()
    end,
    whereNotNull = function(d) return users(d):whereNotNull("deleted_at"):toSQL() end,
    whereNotBetween = function(d) return users(d):whereNotBetween("money", 1, 10):toSQL() end,
    whereNotInSub = function(d)
        return users(d):whereNotInSub("id", "SELECT user_id FROM profiles WHERE bio = ?", { "x" }):toSQL()
    end,
    whereExists = function(d)
        return users(d):whereExists("SELECT 1 FROM profiles WHERE bio = ?", { "x" }):toSQL()
    end,
    -- Without its parentheses the OR would escape the first condition.
    ["whereRaw.orGrouped"] = function(d)
        return users(d):where("id", 3):whereRaw("money > ? OR money < ?", { 10, 1 }):toSQL()
    end,
    orWhere = function(d) return users(d):where("money", ">", 5):orWhere("name", "Bob"):toSQL() end,
    ["constraint.orWhere"] = function(d)
        return users(d):constrain(function(q) q:whereNull("deleted_at") end)
            :where("name", "a"):orWhere("name", "b"):toSQL()
    end,
    ["orderBy.ascPaging"] = function(d) return users(d):orderBy("name"):limit(10):offset(20):toSQL() end,
    ["orderBy.desc"] = function(d) return users(d):orderByDesc("money"):toSQL() end,
    latest = function(d) return users(d):latest():toSQL() end,
    oldest = function(d) return users(d):oldest():toSQL() end,
    offsetOnly = function(d) return users(d):offset(5):toSQL() end,
    ["select.joins"] = function(d)
        return users(d):select("users.name, profiles.bio"):leftJoin("profiles", "profiles.user_id", "users.id"):toSQL()
    end,
    ["select.innerJoin"] = function(d)
        return users(d):select("users.name, profiles.bio"):innerJoin("profiles", "profiles.user_id", "users.id"):toSQL()
    end,
    ["select.rightJoin"] = function(d)
        return users(d):select("users.name, profiles.bio"):rightJoin("profiles", "profiles.user_id", "users.id"):toSQL()
    end,
    -- The soft delete filter of a model names its table: a joined table's deleted_at
    -- would make the bare column ambiguous.
    ["softDelete.join"] = function(d)
        local ORM = require("core.orm")
        local Users = ORM.model("users", { id = "number", name = "string" },
            { softDelete = true, adapter = recorder(d) })
        return Users.query():select("users.name, profiles.bio")
            :leftJoin("profiles", "profiles.user_id", "users.id"):toSQL()
    end,
    ["groupBy.having"] = function(d)
        return users(d):select("money, COUNT(*) AS n"):groupBy("money"):having("COUNT(*) > ?", 1):toSQL()
    end,
    ["distinct.select"] = function(d) return users(d):distinct():select("name"):toSQL() end,
    ["count.distinct"] = function(d) return sent(d, function(b) b:distinct():count() end) end,
    ["sum.booleanWhere"] = function(d) return sent(d, function(b) b:where("vip", 1):sum("money") end) end,
    ["aggregate.groupBy"] = function(d) return sent(d, function(b) b:select("money"):groupBy("money"):max("money") end) end,
    avg = function(d) return sent(d, function(b) b:avg("money") end) end,
    min = function(d) return sent(d, function(b) b:min("money") end) end,
    -- lockForUpdate() is refused outside a session: the double stands for the adapter of a tx.
    lockForUpdate = function(d)
        local adapter = recorder(d)
        adapter.interactive = true
        return users(d, adapter):where("id", 3):lockForUpdate():toSQL()
    end,
    pluck = function(d) return sent(d, function(b) b:pluck("name") end) end,
    pluckKeyed = function(d) return sent(d, function(b) b:pluckKeyed("name", "users.id") end) end,
    exists = function(d) return sent(d, function(b) b:where("id", 3):exists() end) end,
    ["exists.distinctOrdered"] = function(d) return sent(d, function(b) b:distinct():orderBy("name"):exists() end) end,
    ["exists.aliasOrdered"] = function(d)
        return sent(d, function(b) b:select("money, COUNT(*) AS n"):groupBy("money"):orderBy("n"):exists() end)
    end,
    ["first.ordered"] = function(d) return sent(d, function(b) b:orderBy("name"):first() end) end,
    ["paginate.tieBreaker"] = function(d) return sent(d, function(b) b:orderBy("name"):paginate(2, 10) end) end,
    ["paginate.noOrder"] = function(d) return sent(d, function(b) b:paginate(1, 10) end) end,
    ["chunkById.nextPage"] = function(d)
        local pages = { { { id = 1 }, { id = 2 } } }
        return sent(d, function(b) b:chunkById(2, function() end) end, 2, function(n) return pages[n] or {} end)
    end,
    ["after.cursor"] = function(d) return users(d):after("money", 5):limit(10):toSQL() end,
    ["before.cursor"] = function(d) return users(d):before("money", 5):limit(10):toSQL() end,
})

T.section("dialect of the builder")

T.eq(Builder.new("users", nil)._dialect.name, "mysql", "a builder without adapter speaks the default dialect")
T.eq(users(Dialect.get("postgres"))._dialect.name, "postgres", "a builder speaks its adapter's dialect")
T.eq(users(Dialect.get("postgres")):clone()._dialect.name, "postgres", "a clone keeps the dialect")

T.finish()
