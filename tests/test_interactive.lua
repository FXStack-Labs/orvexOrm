-- tests/test_interactive.lua
-- ORM.interactive (plan J10, ADR 0006): sessions through the begin / sessionQuery / commit /
-- rollback exports, (ok, valueOrCause) results, rollback on a Lua error, COMMIT_UNKNOWN
-- raised, models bound to the transaction (tx:model), cache invalidated after the commit,
-- lockForUpdate only inside a transaction, opts.retries after a deadlock or a serialization failure.
-- Run: sh scripts/lua-tests.sh tests/test_interactive.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
local DriverMock = require("tests.support.driver_mock")

local ORM = require("core.orm")
local Driver = require("database.driver")
local Logger = require("utils.logger")

local User = ORM.model("users", { id = "number", name = "string", money = "number" })

--- The raw error a call raises (T.errorOf turns it into a string).
local function caught(fn)
    local ok, err = pcall(fn)
    if ok then return nil end
    return err
end

local function events()
    local list = {}
    for i, event in ipairs(Mock.txEvents) do list[i] = event[1] end
    return table.concat(list, ",")
end

-- ─── Commit and results ───────────────────────────────────────────

T.section("ORM.interactive: commit")

Mock.reset()
Mock.results[1] = { { money = 100 } }
local ok, value = ORM.interactive(function(tx)
    local rows = tx:query("SELECT money FROM users WHERE id = ? FOR UPDATE", { 1 }).rows
    tx:query("UPDATE users SET money = ? WHERE id = ?", { rows[1].money - 30, 1 })
    return rows[1].money - 30
end)
T.eq(ok, true, "a transaction that returns commits and reports ok")
T.eq(value, 70, "the value fn returned comes back")
T.eq(events(), "begin,commit", "begin then commit, no rollback")
T.eq(Mock.log[1].session, "session-1", "queries run in the session")
T.eq(Mock.log[2].params[1], 70, "params are bound")
T.eq(#Mock.txLog, 0, "no batch export is used")

Mock.reset()
ORM.interactive(function() end, { isolation = "SERIALIZABLE", readOnly = true, timeoutMs = 5000 })
local beginCall
for _, call in ipairs(Mock.calls) do if call[1] == "begin" then beginCall = call end end
T.eq(beginCall[2].isolation, "SERIALIZABLE", "opts.isolation reaches begin")
T.eq(beginCall[2].readOnly, true, "opts.readOnly reaches begin")
T.eq(beginCall[2].timeoutMs, 5000, "opts.timeoutMs reaches begin")

T.raises(function() ORM.interactive("nope") end, "fn must be a function", "fn must be a function")
T.raises(function() ORM.interactive(function() end, { unknown = 1 }) end, "an unknown option is refused",
    "unknown option")
T.raises(function() ORM.interactive(function() end, { readOnly = "yes" }) end, "readOnly must be a boolean",
    "readOnly must be a boolean")
T.raises(function() ORM.interactive(function() end, { isolation = 1 }) end, "an isolation that is not text is refused",
    "opts.isolation must be a string")
T.raises(function() ORM.interactive(function() end, { timeoutMs = 0 }) end, "timeoutMs = 0 is refused",
    "opts.timeoutMs must be a positive integer")

-- ─── Failures ─────────────────────────────────────────────────────

T.section("ORM.interactive: failures roll back")

Mock.reset()
ok, value = ORM.interactive(function(tx)
    tx:query("UPDATE users SET money = 0 WHERE id = ?", { 1 })
    error("out of stock", 0)
end)
T.eq(ok, false, "a Lua error reports false")
T.eq(value, "out of stock", "the cause is the error")
T.eq(events(), "begin,rollback", "a Lua error rolls back")

Mock.reset()
Mock.results[1] = DriverMock.failure("UNIQUE_VIOLATION", "duplicate value on constraint users_name")
ok, value = ORM.interactive(function(tx)
    tx:query("INSERT INTO users (name) VALUES (?)", { "a" })
    return "unreachable"
end)
T.eq(ok, false, "a failing query reports false")
T.eq(Driver.errorCode(value), "UNIQUE_VIOLATION", "the cause keeps its code")
T.eq(events(), "begin,rollback", "a failing query rolls back")

Mock.reset()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
ok, value = ORM.interactive(function(tx)
    pcall(tx.query, tx, "UPDATE users SET money = 1", {})
    tx:query("SELECT 1", {})
end)
T.eq(Driver.errorCode(value), "TX_ABORTED", "after a caught error, the session only accepts rollback")

Mock.reset()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
ok, value = ORM.interactive(function(tx)
    pcall(tx.query, tx, "UPDATE users SET money = 1", {})
end)
T.eq(ok, false, "a caught error still fails the commit")
T.eq(Driver.errorCode(value), "TX_ABORTED", "commit of an aborted session: TX_ABORTED")
T.eq(events(), "begin,rollback", "then it is rolled back")

Mock.reset()
Mock.beginResult = DriverMock.failure("POOL_TIMEOUT", "no interactive session slot; open sessions: shop: 2")
ok, value = ORM.interactive(function() error("never runs") end)
T.eq(ok, false, "a begin failure reports false")
T.eq(Driver.errorCode(value), "POOL_TIMEOUT", "with the begin error")
T.eq(events(), "", "nothing to roll back")

Mock.reset()
Mock.commitResult = DriverMock.failure("SERIALIZATION_FAILURE", "could not serialize")
ok, value = ORM.interactive(function() return 1 end)
T.eq(ok, false, "a server error answering COMMIT reports false")
T.eq(Driver.errorCode(value), "SERIALIZATION_FAILURE", "with its code")

Mock.reset()
Mock.commitResult = DriverMock.failure("COMMIT_UNKNOWN", "the connection was lost during COMMIT")
local err = caught(function() ORM.interactive(function() return 1 end) end)
T.eq(Driver.errorCode(err), "COMMIT_UNKNOWN", "COMMIT_UNKNOWN is raised, not returned")

Mock.reset()
Mock.commitResult = DriverMock.failure("SESSION_EXPIRED", "the session exceeded its time limit")
ok, value = ORM.interactive(function() return 1 end)
T.eq(Driver.errorCode(value), "SESSION_EXPIRED", "an expired session reports false with SESSION_EXPIRED")

-- A query of the same tx still running in another thread: the driver refuses the COMMIT
-- and keeps the session open, so it is rolled back instead of waiting for its time limit.
Mock.reset()
Mock.commitResult = DriverMock.failure("SESSION_BUSY", "a query of this session is still running")
ok, value = ORM.interactive(function() return 1 end)
T.eq(ok, false, "a COMMIT refused with SESSION_BUSY reports false")
T.eq(Driver.errorCode(value), "SESSION_BUSY", "with SESSION_BUSY")
T.eq(events(), "begin,commit,rollback", "the busy session is rolled back")

Mock.reset()
ok, value = ORM.interactive(function(tx) tx:query(nil) end)
T.eq(ok, false, "tx:query(nil) fails the transaction")
T.eq(Driver.errorCode(value), "PARAMS_INVALID", "tx:query(nil): the driver's PARAMS_INVALID, not a lexer error")
T.eq(events(), "begin,rollback", "tx:query(nil): the session is rolled back")

-- Characterization (audit c1-listes-trouees-4, decision pending): unlike ORM.raw and
-- tx:addRaw, which refuse a nil hole, tx:query sends it and the driver binds it as NULL.
-- Write ORM.NULL to mean NULL; this test only records the current behaviour.
Mock.reset()
ok = ORM.interactive(function(tx) tx:query("UPDATE users SET job = ? WHERE id = ?", { nil, 5 }) end)
T.eq(ok, true, "tx:query with a nil hole: the transaction commits")
T.eq(Mock.log[1].n, 2, "tx:query with a nil hole: both params are sent")
T.eq(Mock.log[1].params[1], nil, "tx:query with a nil hole: the hole is sent as nil (bound as NULL)")
T.eq(Mock.log[1].params[2], 5, "tx:query with a nil hole: the next param keeps its place")

-- ─── Retries ──────────────────────────────────────────────────────

T.section("ORM.interactive: opts.retries")

--- Pauses between attempts (Wait is FiveM's; here it only records the delay).
local waits = {}
function Wait(ms) waits[#waits + 1] = ms end

local function resetRetries()
    Mock.reset()
    for i in pairs(waits) do waits[i] = nil end
end

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
local attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    tx:query("UPDATE users SET money = 1 WHERE id = ?", { 1 })
end)
T.eq(attempts, 1, "without retries, a deadlock is not retried")
T.eq(Driver.errorCode(value), "DEADLOCK", "without retries, the DEADLOCK comes back")
T.eq(#waits, 0, "without retries, no pause")

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    tx:query("UPDATE users SET money = 1 WHERE id = ?", { 1 })
    return attempts
end, { retries = 3 })
T.eq(ok, true, "a deadlock then a success: the retried transaction commits")
T.eq(value, 2, "fn ran twice and its last value comes back")
T.eq(events(), "begin,rollback,begin,commit", "the first session is rolled back, a new one commits")
T.eq(Mock.log[2].session, "session-2", "the retry runs in a new session")
T.eq(#waits, 1, "one pause before the retry")
T.check(waits[1] > 0 and waits[1] <= 1000, "the pause is positive and capped")

resetRetries()
Mock.commitResult = function(_, count)
    if count == 1 then return DriverMock.failure("SERIALIZATION_FAILURE", "could not serialize") end
    return DriverMock.ok({})
end
attempts = 0
ok, value = ORM.interactive(function() attempts = attempts + 1; return "done" end,
    { isolation = "SERIALIZABLE", retries = 1 })
T.eq(ok, true, "a COMMIT refused with SERIALIZATION_FAILURE is retried")
T.eq(value, "done", "and the retry's value comes back")
T.eq(events(), "begin,commit,begin,commit", "a new session commits")

resetRetries()
for i = 1, 3 do Mock.results[i] = DriverMock.failure("DEADLOCK", "deadlock") end
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    tx:query("UPDATE users SET money = 1", {})
end, { retries = 2 })
T.eq(attempts, 3, "retries = 2: fn runs three times at most")
T.eq(ok, false, "every attempt failed: false")
T.eq(Driver.errorCode(value), "DEADLOCK", "with the last DEADLOCK")
T.eq(#waits, 2, "a pause before each retry")
T.check(waits[2] >= waits[1] // 2, "the pause does not shrink below half the previous one")

local function attemptsWith(code)
    resetRetries()
    Mock.results[1] = DriverMock.failure(code, "failure")
    local runs = 0
    local _, cause = ORM.interactive(function(tx)
        runs = runs + 1
        tx:query("UPDATE users SET money = 1", {})
    end, { retries = 3 })
    return runs, Driver.errorCode(cause)
end
for _, code in ipairs({ "LOCK_TIMEOUT", "UNIQUE_VIOLATION", "QUERY_TIMEOUT", "SESSION_EXPIRED" }) do
    local runs, returned = attemptsWith(code)
    T.eq(runs, 1, code .. " is never retried")
    T.eq(returned, code, code .. " comes back as is")
end

resetRetries()
Mock.commitResult = DriverMock.failure("COMMIT_UNKNOWN", "the connection was lost during COMMIT")
attempts = 0
err = caught(function()
    ORM.interactive(function() attempts = attempts + 1 end, { retries = 3 })
end)
T.eq(Driver.errorCode(err), "COMMIT_UNKNOWN", "COMMIT_UNKNOWN is still raised with retries")
T.eq(attempts, 1, "COMMIT_UNKNOWN is never retried")

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    pcall(tx.query, tx, "UPDATE users SET money = 1", {})
end, { retries = 3 })
T.eq(attempts, 1, "a deadlock fn caught is not retried (the commit answers TX_ABORTED)")
T.eq(Driver.errorCode(value), "TX_ABORTED", "TX_ABORTED comes back")

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
attempts = 0
ok, value = ORM.interactive(function()
    attempts = attempts + 1
    ORM.raw("UPDATE logs SET seen = 1 WHERE id = ?", { 1 })
end, { retries = 3 })
T.eq(attempts, 1, "a DEADLOCK of a pool query run from fn is not retried (the session did not fail)")
T.eq(Driver.errorCode(value), "DEADLOCK", "that DEADLOCK comes back")
T.eq(#waits, 0, "no pause before a retry that does not happen")

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
Mock.results[2] = DriverMock.failure("DEADLOCK", "deadlock")
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    pcall(tx.query, tx, "UPDATE users SET money = 1 WHERE id = ?", { 1 })
    ORM.raw("UPDATE logs SET seen = 1 WHERE id = ?", { 1 })
end, { retries = 3 })
T.eq(attempts, 1, "a pool DEADLOCK raised after a session DEADLOCK fn caught is not retried")
T.eq(Driver.errorCode(value), "DEADLOCK", "the pool DEADLOCK comes back")
T.eq(#waits, 0, "no pause: the propagated error is not one the session raised")

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    local caughtOk, sessionErr = pcall(tx.query, tx, "UPDATE users SET money = 1 WHERE id = ?", { 1 })
    if not caughtOk then error(sessionErr, 0) end
end, { retries = 1 })
T.eq(attempts, 2, "a session DEADLOCK fn caught and raised again is retried")
T.eq(ok, true, "and the retry commits")

resetRetries()
Mock.results[2] = DriverMock.failure("DEADLOCK", "deadlock")
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    ORM.raw("INSERT INTO logs (line) VALUES (?)", { "attempt" })
    tx:query("UPDATE users SET money = 1 WHERE id = ?", { 1 })
end, { retries = 1 })
T.eq(attempts, 2, "a DEADLOCK of the session is retried even after a pool write in fn")
T.eq(ok, true, "and the retry commits")

resetRetries()
attempts = 0
ORM.interactive(function() attempts = attempts + 1; error("out of stock", 0) end, { retries = 3 })
T.eq(attempts, 1, "a Lua error of fn is not retried")

resetRetries()
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
Mock.rollbackResult = DriverMock.failure("DRIVER_UNRESPONSIVE", "no answer")
attempts = 0
ok, value = ORM.interactive(function(tx)
    attempts = attempts + 1
    tx:query("UPDATE users SET money = 1", {})
end, { retries = 3 })
T.eq(attempts, 1, "without a confirmed rollback, a deadlock is not retried")
T.eq(Driver.errorCode(value), "DEADLOCK", "and the DEADLOCK comes back")

resetRetries()
local logged = {}
Logger.setSink(function(_, event) logged[#logged + 1] = event end)
Mock.results[1] = DriverMock.failure("DEADLOCK", "deadlock")
ORM.interactive(function(tx) tx:query("UPDATE users SET money = ? WHERE id = ?", { 999, 7 }) end, { retries = 1 })
Logger.setSink(nil)
local retryLine
for _, event in ipairs(logged) do
    if tostring(event.message):find("retried", 1, true) then retryLine = event end
end
T.check(retryLine ~= nil, "a retry is logged")
T.eq(retryLine and retryLine.code, "DEADLOCK", "the log line names the code")
T.eq(retryLine and retryLine.attempt, 2, "the log line names the next attempt")
T.check(retryLine and not tostring(retryLine.message):find("999", 1, true), "no param in the log line")

resetRetries()
ORM.interactive(function() end, { retries = 2, readOnly = true })
for _, call in ipairs(Mock.calls) do if call[1] == "begin" then beginCall = call end end
T.eq(beginCall[2].retries, nil, "retries is not sent to the driver")
T.eq(beginCall[2].readOnly, true, "the other options still reach begin")

resetRetries()
T.eq(ORM.interactive(function() return 1 end, { retries = 0 }), true, "retries = 0 is accepted")
for _, bad in ipairs({ -1, 1.5, "3", 11, true }) do
    T.raises(function() ORM.interactive(function() end, { retries = bad }) end,
        "retries = " .. tostring(bad) .. " is refused", "opts.retries must be an integer from 0 to 10")
end
T.raises(function() ORM.interactive(function() end, { retry = 3 }) end, "a misspelt retries is refused",
    "unknown option (expected isolation, readOnly, timeoutMs, retries)")

-- ─── The transaction object ───────────────────────────────────────

T.section("ORM.interactive: the tx object")

Mock.reset()
local escaped
ORM.interactive(function(tx) escaped = tx end)
T.raises(function() escaped:query("SELECT 1") end, "a tx used after its end raises", "finished")

Mock.reset()
ok, value = ORM.interactive(function()
    return ORM.interactive(function() end)
end)
T.eq(ok, false, "a nested ORM.interactive fails the outer one")
T.match(tostring(value), "already inside", "and says why")

Mock.reset()
Mock.results[1] = { affectedRows = 1, insertId = 9 }
ORM.interactive(function(tx)
    local result = tx:query("INSERT INTO users (name) VALUES (?)", { "x" })
    T.eq(result.insertId, 9, "tx:query returns the full result (insertId)")
    T.eq(result.affectedRows, 1, "tx:query returns the full result (affectedRows)")
end)

-- ─── Models inside the transaction ────────────────────────────────

T.section("ORM.interactive: tx:model")

Mock.reset()
Mock.results[1] = { { id = 1, name = "a", money = 100 } }
ok = ORM.interactive(function(tx)
    local Users = tx:model(User)
    T.eq(tx:model(User), Users, "tx:model returns the same bound model twice")
    local user = Users.find({ id = 1 })
    T.eq(user.money, 100, "a bound model reads in the session")
    Users.update({ money = 70 }, { id = 1 })
    Users.create({ name = "b", money = 0 })
end)
T.eq(ok, true, "model calls commit")
for i = 1, 3 do T.eq(Mock.log[i].session, "session-1", ("model statement %d runs in the session"):format(i)) end
T.eq(#Mock.txLog, 0, "no batch export")

Mock.reset()
ORM.interactive(function(tx)
    tx:model(User).createMany({ { name = "a", money = 1 }, { name = "b", money = 2 } })
end)
T.eq(#Mock.txLog, 0, "createMany in a transaction does not open a batch")
T.check(#Mock.log >= 1 and Mock.log[1].session == "session-1", "createMany runs in the session")

-- Cache: reads inside skip it, writes invalidate it once committed.
Mock.reset()
ORM.enableCache({ ttl = 60 })
Mock.results[1] = { { id = 1, name = "a", money = 100 } }
User.findAll({ id = 1 })
User.findAll({ id = 1 })
T.eq(#Mock.log, 1, "outside: the second read is cached")
ORM.interactive(function(tx)
    tx:model(User).findAll({ id = 1 })
    T.eq(#Mock.log, 2, "inside: the read skips the cache")
    tx:model(User).update({ money = 1 }, { id = 1 })
    User.findAll({ id = 1 })
    T.eq(#Mock.log, 3, "before the commit, the shared cache still serves its entry")
end)
User.findAll({ id = 1 })
T.eq(#Mock.log, 4, "after the commit, the written table is read again")

Mock.reset()
User.findAll({ id = 1 })
ORM.interactive(function(tx)
    tx:model(User).update({ money = 1 }, { id = 1 })
    error("abort", 0)
end)
local before = #Mock.log
User.findAll({ id = 1 })
T.eq(#Mock.log, before, "a rolled back write leaves the cache as it was")

Mock.reset()
Mock.commitResult = DriverMock.failure("COMMIT_UNKNOWN", "lost")
User.findAll({ id = 2 })
pcall(ORM.interactive, function(tx) tx:query("UPDATE users SET money = 0", {}) end)
before = #Mock.log
User.findAll({ id = 2 })
T.eq(#Mock.log, before + 1, "COMMIT_UNKNOWN invalidates the written tables before raising")

Mock.reset()
User.findAll({ id = 3 })
Mock.results[2] = DriverMock.failure("COMMIT_UNKNOWN", "the statement ended the transaction of the session")
local implicit = caught(function()
    ORM.interactive(function(tx)
        tx:model(User).update({ money = 5 }, { id = 3 })
        tx:query("ALTER TABLE users ADD c INT", {})
    end)
end)
T.eq(Driver.errorCode(implicit), "COMMIT_UNKNOWN", "S5: an implicit commit inside the session is raised, not returned")
T.eq(events(), "begin,rollback", "S5: the session is still rolled back")
before = #Mock.log
User.findAll({ id = 3 })
T.eq(#Mock.log, before + 1, "S5: the writes before the implicit commit are invalidated")
ORM.disableCache()

-- ─── lockForUpdate ────────────────────────────────────────────────

T.section("lockForUpdate")

T.raises(function() User.query():where("id", 1):lockForUpdate() end,
    "lockForUpdate outside a transaction is refused", "only inside ORM.interactive")

Mock.reset()
ORM.interactive(function(tx)
    tx:model(User).query():where("id", 1):lockForUpdate():first()
end)
T.match(Mock.log[1].sql, "LIMIT 1 FOR UPDATE$", "FOR UPDATE ends the statement, after LIMIT")

Mock.reset()
ORM.interactive(function(tx)
    local q = tx:model(User).query():lockForUpdate()
    T.raises(function() q:groupBy("name"):get() end, "no lock over grouped rows", "FOR UPDATE")
end)

-- ─── Driver contract ──────────────────────────────────────────────

T.section("OrvexDriver session calls")

Mock.reset()
local driver = Driver.new()
local id = driver:begin({ isolation = "READ COMMITTED" })
T.eq(id, "session-1", "begin returns the session id")
T.eq(driver:sessionQuery(id, "SELECT ?", { 1 }).rows[1], nil, "sessionQuery returns a result")
T.eq(driver:commit(id), true, "commit")
T.eq(driver:rollback(id), true, "rollback after commit: alreadyClosed")
T.eq(Driver.errorCode(caught(function() driver:sessionQuery(id, "SELECT 1") end)), "SESSION_NOT_FOUND",
    "a query after the end: SESSION_NOT_FOUND")

-- ─── Batch refused part-way ────────────────────────────────────────

T.section("a batch refused part-way cannot be committed")

Mock.reset()
-- Refused before it is sent: the driver keeps the session usable.
Mock.results[2] = function() error(Driver.newError("SESSION_BUSY", "a query of this session is still running"), 0) end
ok, value = ORM.interactive(function(tx)
    pcall(tx:model(User).createMany, { { name = "a" }, { name = "b", money = 2 } })
    local after = caught(function() tx:query("SELECT 1", {}) end)
    T.eq(Driver.errorCode(after), "TX_ABORTED", "the next query is refused")
end)
T.eq(ok, false, "half of a createMany is never committed, even when fn caught the error")
T.eq(Driver.errorCode(value), "TX_ABORTED", "the transaction reports TX_ABORTED")
T.eq(events(), "begin,rollback", "the session is rolled back")

T.finish()
