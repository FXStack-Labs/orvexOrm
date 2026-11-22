-- tests/test_transaction.lua
-- Transactions: builder mode, callback mode, custom adapter.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_transaction.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local txLog = Mock.txLog
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

-- ─── Test: Transactions ────────────────────────────────────────────

T.section("Transactions")

reset()
local Transaction = require("core.transaction")
local Adapter     = require("database.adapter")
local OrvexDriver = require("database.driver")

local testAdapter = Adapter.new(OrvexDriver.new())

-- Transaction via module
local tx = Transaction.new(testAdapter)
tx:insert("users", { identifier = "license:tx1", money = 500 })
tx:update("users", { money = 1000 }, { identifier = "license:tx1" })
tx:delete("vehicles", { owner = "license:tx1" })

local queries = tx:getQueries()
T.eq(#queries, 3, "transaction has 3 queries")
T.match(queries[1].query, "INSERT INTO `users`", "tx query 1 is INSERT")
T.match(queries[2].query, "UPDATE `users` SET", "tx query 2 is UPDATE")
T.match(queries[3].query, "DELETE FROM `vehicles`", "tx query 3 is DELETE")

-- Commit
reset()
local success = tx:commit()
T.eq(success, true, "transaction commit returns true")
T.eq(#txLog, 1, "transaction sent to MySQL.transaction")
T.eq(#txLog[1], 3, "transaction has 3 queries in batch")

-- Transaction via ORM.transaction()
reset()
local tx2 = ORM.transaction()
tx2:insert("users", { identifier = "license:tx2", money = 100 })
tx2:upsert("users", { identifier = "license:tx2", money = 200 })
local success2 = tx2:commit()
T.eq(success2, true, "ORM.transaction commit works")
T.eq(#txLog[1], 2, "ORM.transaction has 2 queries")

-- Empty transaction
reset()
local tx3 = ORM.transaction()
T.eq(tx3:commit(), true, "empty transaction returns true")

-- Transaction with addRaw
reset()
local tx4 = ORM.transaction()
tx4:addRaw("ALTER TABLE users ADD COLUMN test INT", {})
tx4:insert("users", { identifier = "license:raw", money = 0 })
T.eq(#tx4:getQueries(), 2, "addRaw + insert = 2 queries")

-- ─── Test: Transaction callback ─────────────────────────────────

T.section("Transaction callback")

reset()
local txResult = ORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:cb1", money = 100 })
    tx:update("users", { money = 200 }, { identifier = "license:cb1" })
end)
T.eq(txResult, true, "tx callback: returns true on success")
T.eq(#txLog, 1, "tx callback: committed 1 transaction")
T.eq(#txLog[1], 2, "tx callback: has 2 queries")

-- Transaction callback with custom adapter
reset()
local txResult2 = ORM.transaction(function(tx)
    tx:insert("users", { identifier = "license:cb2", money = 500 })
end, testAdapter)
T.eq(txResult2, true, "tx callback with adapter: returns true")

-- Builder mode still works
reset()
local txBuilder = ORM.transaction()
txBuilder:insert("users", { identifier = "license:builder", money = 0 })
local txCommit = txBuilder:commit()
T.eq(txCommit, true, "tx builder mode: still works")

-- ─── Test: commit that raises ──────────────────────────────────────

T.section("Commit that raises")

-- The driver may raise after the server applied the commit (timeout,
-- connection reset): the touched tables must not keep serving old rows.
local CacheLib = require("utils.cache")
local raisingCache = CacheLib.new({ enabled = true, ttl = 60 })
raisingCache:set("SELECT * FROM `users`", { { money = 1 } })
local raisingAdapter = { transaction = function() error("connection reset", 0) end }
local raisingTx = Transaction.new(raisingAdapter, raisingCache)
raisingTx:update("users", { money = 2 }, { identifier = "license:raise" })
local ok, err = pcall(raisingTx.commit, raisingTx)
T.eq(ok, false, "commit re-raises the driver error")
T.eq(tostring(err):find("connection reset", 1, true) ~= nil, true, "commit keeps the driver error message")
T.eq(raisingCache:get("SELECT * FROM `users`"), nil, "commit that raises invalidates the touched tables")

-- ─── Partial commits report their cause ────────────────────────────

do
    local ORM         = require("core.orm")
    local Adapter     = require("database.adapter")
    local Transaction = require("core.transaction")
    local Logger      = require("utils.logger")


    T.section("Partial commits report their cause")

    local function failingSecondDriver()
        local calls = 0
        return {
            execute = function() return {} end,
            scalar = function()
                calls = calls + 1
                if calls == 2 then error("boom", 0) end
                return 1
            end,
        }
    end

    local events = {}
    Logger.setSink(function(_, event) events[#events + 1] = event end)

    local partialAdapter = Adapter.new(failingSecondDriver(), { allowNonAtomicTransactions = true })
    local success, partial, cause = ORM.transaction(function(tx)
        tx:addRaw("UPDATE a SET v = ?", { 1 })
        tx:addRaw("UPDATE b SET v = ?", { 2 })
    end, partialAdapter)
    T.eq(success, false, "partial commit: success is false")
    T.eq(partial, true, "partial commit: partiallyCommitted is true")
    T.match(cause, "query 2 failed: boom", "partial commit: cause is returned")

    local logged = false
    for _, event in ipairs(events) do
        if tostring(event.message):find("transaction", 1, true) and tostring(event.cause or ""):find("boom", 1, true) then
            logged = true
        end
    end
    T.check(logged, "partial commit: the cause is logged")
    Logger.setSink(nil)

    local okTx = Transaction.new(partialAdapter)
    T.eq(okTx:commit(), true, "empty commit still returns true")
end

T.finish()
