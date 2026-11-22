-- tests/test_write_errors.lua
-- Typed errors of the multi-statement writes (ARGUS A-09, A-16): createMany split in
-- several INSERTs and createWith keep the driver's OrvexDbError (err.code) instead of a
-- string; createWith does not delete the rows it created when the outcome of the nested
-- transaction is unknown (COMMIT_UNKNOWN, DRIVER_UNRESPONSIVE, QUERY_TIMEOUT raised by the
-- commit itself). A statement of the batch that fails, a timeout included, was rolled back:
-- the created rows are removed.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_write_errors.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")
local T = require("tests.support.harness")

local ORM = require("core.orm")
local Driver = require("database.driver")

local function reset()
    Mock.reset()
    ORM.flushCache()
end

---@param fn function
---@return any err the error raised by fn (nil when it did not raise)
local function errorOf(fn)
    local ok, err = pcall(fn)
    if ok then return nil end
    return err
end

---@return integer deletes the DELETE statements sent outside a batch
local function deleteCount()
    local count = 0
    for _, entry in ipairs(Mock.log) do
        if entry.sql:match("^%s*DELETE") then count = count + 1 end
    end
    return count
end

local Users = ORM.model("we_users", { id = "number", name = "string", vip = "boolean" })
local Posts = ORM.model("we_posts", { id = "number", user_id = "number", title = "string" })
Users.hasMany("posts", Posts, { foreignKey = "user_id" })

-- ─── createMany ────────────────────────────────────────────────────

T.section("createMany split in several INSERTs keeps the typed cause")

reset()
Mock.batchResult = DriverMock.failure("UNIQUE_VIOLATION", "Duplicate entry 'a'", { index = 2 })
local err = errorOf(function() Users.createMany({ { name = "a" }, { name = "a", vip = true } }) end)
T.eq(#Mock.txLog, 1, "the rows with different key sets are sent in one batch")
T.eq(Driver.errorCode(err), "UNIQUE_VIOLATION", "the error keeps err.code")
T.eq(type(err) == "table" and err.index or nil, 2, "the error keeps the index of the failing statement")

reset()
Mock.results[1] = function() error(Driver.newError("UNIQUE_VIOLATION", "Duplicate entry 'a'"), 0) end
err = errorOf(function() Users.createMany({ { name = "a" }, { name = "a" } }) end)
T.eq(Driver.errorCode(err), "UNIQUE_VIOLATION", "a single INSERT gives the same code")

reset()
Mock.batchResult = DriverMock.failure("COMMIT_UNKNOWN", "the connection was lost during COMMIT")
err = errorOf(function() Users.createMany({ { name = "a" }, { name = "b", vip = true } }) end)
T.eq(Driver.errorCode(err), "COMMIT_UNKNOWN", "an unknown outcome keeps its code")

-- ─── createWith ────────────────────────────────────────────────────

T.section("createWith keeps the typed cause and compensates a known failure")

reset()
Mock.results[1] = 7
Mock.batchResult = DriverMock.failure("FOREIGN_KEY_VIOLATION", "no such user", { index = 1 })
err = errorOf(function() Users.createWith({ name = "a", posts = { { title = "p" } } }) end)
T.eq(Driver.errorCode(err), "FOREIGN_KEY_VIOLATION", "the nested failure keeps err.code")
T.eq(deleteCount(), 1, "the created parent is removed")
T.match(tostring(err), "created rows removed", "the message says the created rows were removed")

T.section("createWith compensates a statement timeout reported by the batch")

reset()
Mock.results[1] = 9
Mock.batchResult = DriverMock.failure("QUERY_TIMEOUT", "statement timeout", { index = 1, retryable = true })
err = errorOf(function() Users.createWith({ name = "c", posts = { { title = "p" } } }) end)
T.eq(Driver.errorCode(err), "QUERY_TIMEOUT", "the timeout keeps its code")
T.eq(deleteCount(), 1, "the batch was rolled back, so the created parent is removed")
T.match(tostring(err), "created rows removed", "the message says the created rows were removed")

for _, code in ipairs({ "COMMIT_UNKNOWN", "DRIVER_UNRESPONSIVE", "QUERY_TIMEOUT" }) do
    T.section(("createWith with an unknown outcome (%s)"):format(code))
    reset()
    Mock.results[1] = 8
    Mock.batchResult = DriverMock.failure(code, "the outcome is unknown")
    err = errorOf(function() Users.createWith({ name = "b", posts = { { title = "p" } } }) end)
    T.eq(Driver.errorCode(err), code, "the error keeps its code")
    T.eq(deleteCount(), 0, "no compensating DELETE is sent")
    T.match(tostring(err), "we_users#8", "the message names the created rows left in place")
end

T.finish()
