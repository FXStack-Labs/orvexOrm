-- tests/test_relations_pivot.lua
-- attach() / detach() through the real OrvexDriver (A-01): a pivot without AUTO_INCREMENT
-- answers no insert id (MySQL 0, PostgreSQL none), which is not a failure; the pivot's cache
-- is invalidated whatever the outcome; a 1.x driver that swallows its error still fails.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_relations_pivot.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local Driver   = require("database.driver")
local Adapter  = require("database.adapter")
local CacheLib = require("utils.cache")
local ORM      = require("core.orm")

-- ─── Fixtures ──────────────────────────────────────────────────────

--- Real OrvexDriver whose export call is simulated: `answer(name, sql)` gives the wire
--- value (or raises), every statement is recorded in `sent`.
---@param answer fun(sql: string): table
local function simulatedDriver(answer)
    local driver = Driver.new()
    driver.sent = {}
    function driver:_call(_, args)
        local sql = args[1]
        self.sent[#self.sent + 1] = sql
        return answer(sql)
    end
    return driver
end

local function rowsAnswer(rows)
    return { rows = rows, columns = { "id" }, affectedRows = 0 }
end

--- Pivot write answer of each dialect: MySQL reports insertId 0, PostgreSQL none.
local PIVOT_INSERT = {
    mysql    = { rows = {}, affectedRows = 1, insertId = 0 },
    postgres = { rows = {}, affectedRows = 1 },
}

---@param dialect string
---@param pivotAnswer fun(sql: string): table
local function pivotModels(dialect, pivotAnswer)
    local driver = simulatedDriver(function(sql)
        if sql:find("pv_user_roles", 1, true) then return pivotAnswer(sql) end
        if sql:match("^%s*SELECT") then return rowsAnswer({ { id = 1 } }) end
        return { rows = {}, affectedRows = 1, insertId = 1 }
    end)
    local adapter = Adapter.new(driver, { dialect = dialect })
    local cache = CacheLib.new({ ttl = 60, enabled = true })
    local User = ORM.model("pv_users_" .. dialect, { id = "number" }, { adapter = adapter, cache = cache })
    local Role = ORM.model("pv_roles_" .. dialect, { id = "number" }, { adapter = adapter, cache = cache })
    User.belongsToMany("roles", Role, { pivot = "pv_user_roles", foreignKey = "user_id", otherKey = "role_id" })
    local user = User._wrapRow({ id = 1 })
    return user, { id = 2 }, cache, driver
end

--- Puts a cached SELECT on the pivot table and tells whether it is still there.
local function primePivotCache(cache)
    local key = "SELECT * FROM pv_user_roles"
    cache:set(key, { { user_id = 1, role_id = 2 } }, nil, { "pv_user_roles" })
    return function() return cache:get(key) ~= nil end
end

-- ─── Pivot without insert id ───────────────────────────────────────

for _, dialect in ipairs({ "mysql", "postgres" }) do
    T.section(("attach() on a pivot without insert id (%s)"):format(dialect))

    local user, role, cache, driver = pivotModels(dialect, function(sql)
        if sql:match("^%s*INSERT") then return PIVOT_INSERT[dialect] end
        return { rows = {}, affectedRows = 1 }
    end)
    local cached = primePivotCache(cache)
    local ok, result = pcall(user.attach, user, "roles", role)
    T.check(ok, "attach() does not raise when the driver answers no insert id: " .. tostring(result))
    T.eq(result, true, "attach() returns true")
    T.match(driver.sent[#driver.sent], "INSERT INTO", "the pivot INSERT was sent")
    T.eq(cached(), false, "attach() invalidates the pivot cache")

    cached = primePivotCache(cache)
    T.eq(user:detach("roles", role), true, "detach() returns true")
    T.eq(cached(), false, "detach() invalidates the pivot cache")

    T.section(("attach() whose driver raises (%s)"):format(dialect))

    local failing, failingRole, failingCache = pivotModels(dialect, function()
        error(Driver.newError("CONNECTION_LOST", "the connection was lost"), 0)
    end)
    cached = primePivotCache(failingCache)
    local raised, err = pcall(failing.attach, failing, "roles", failingRole)
    T.eq(raised, false, "attach() raises the driver error")
    T.eq(Driver.errorCode(err), "CONNECTION_LOST", "the typed driver error is kept")
    T.eq(cached(), false, "the pivot cache is invalidated even when the driver raises")

    cached = primePivotCache(failingCache)
    raised = pcall(failing.detach, failing, "roles", failingRole)
    T.eq(raised, false, "detach() raises the driver error")
    T.eq(cached(), false, "the pivot cache is invalidated even when detach() raises")
end

-- ─── 1.x driver ────────────────────────────────────────────────────

T.section("attach() on a 1.x driver that swallows its error")

do
    local legacy = {}
    function legacy.execute() return {} end
    function legacy.scalar(_, sql) if sql:find("pv_user_roles", 1, true) then return nil end return 1 end
    local adapter = Adapter.new(legacy)
    local cache = CacheLib.new({ ttl = 60, enabled = true })
    local User = ORM.model("pv_legacy_users", { id = "number" }, { adapter = adapter, cache = cache })
    local Role = ORM.model("pv_legacy_roles", { id = "number" }, { adapter = adapter, cache = cache })
    User.belongsToMany("roles", Role, { pivot = "pv_user_roles", foreignKey = "user_id", otherKey = "role_id" })
    local user = User._wrapRow({ id = 1 })
    local cached = primePivotCache(cache)
    T.raises(function() user:attach("roles", { id = 2 }) end, "a nil 1.x answer still raises", "[OrvexORM]")
    T.eq(cached(), false, "the pivot cache is invalidated after the 1.x failure too")
end

T.finish()
