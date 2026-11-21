-- tests/support/fivem_mock.lua
-- FiveM runtime double for the model-level suites. Requiring it installs the
-- globals the ORM expects (json, promise, Citizen, exports, MySQL) and a
-- MySQL driver that records every statement instead of running it.
-- exports.orvexorm is the driver double of tests/support/driver_mock.lua: it
-- records into the same Mock.log / results / txLog (see that file for the
-- extra fields: serverInfo, batchResult, driverLoaded, hang, calls).
-- Usage:
--   local Mock = require("tests.support.fivem_mock")
--   Mock.results[1] = { { id = 1 } }  -- rows returned by the 1st statement
--   Mock.results[2] = function(sql, params) return rows end
--                                      -- computed while the 2nd statement runs
--   ... Mock.log[1].sql, Mock.txLog[1] ...
--   Mock.reset()                       -- clears log, results and txLog in place

local DriverMock = require("tests.support.driver_mock")

local Mock = {
    log     = {}, ---@type { sql: string, params: any[] }[] statements, in order
    results = {}, ---@type table<integer, any> result of the n-th statement, or a function computing it
    txLog   = {}, ---@type table[] query batches sent to MySQL.transaction or the batch export
    calls   = {}, ---@type table[] every call to an orvexorm export
    hang    = {}, ---@type table<string, boolean> orvexorm exports that never answer
}

-- Real JSON codec: escaping and array round-trips are exercised for real.
json = require("tests.support.json")

promise = {
    new = function()
        local p = { _value = nil }
        function p:resolve(v) self._value = v end
        return p
    end,
}

--- Runs `fn` as a FiveM thread: it starts at once and may yield.
local function runThread(fn)
    local co = coroutine.create(fn)
    local ok, err = coroutine.resume(co)
    if not ok then error(err, 0) end
end

Citizen = {
    Await = function(p) return p._value end,
    CreateThreadNow = runThread,
    CreateThread = runThread,
}

local orvexExports = DriverMock.exports(Mock)

-- exports.orvexorm is the driver double; any other resource resolves to a
-- no-op, so the AutoDriver falls back to the MySQL global.
exports = setmetatable({}, {
    __index = function(_, resource)
        if resource == "orvexorm" then return orvexExports end
        return setmetatable({}, {
            __index = function() return function() return nil end end,
        })
    end,
})

--- Driver call: logs the statement, then answers with the queued result,
--- or 1 (insert id / affected rows) and {} for a SELECT. A queued function
--- runs before the answer, like work interleaved during a yielding call.
local function driverCall(query, params, cb)
    Mock.log[#Mock.log + 1] = { sql = query, params = params }
    local result = Mock.results[#Mock.log]
    if type(result) == "function" then result = result(query, params) end
    if result ~= nil then return cb(result) end
    if query:match("^SELECT") then return cb({}) end
    return cb(1)
end

local function transaction(queries, cb)
    Mock.txLog[#Mock.txLog + 1] = queries
    cb(true)
end

MySQL = {
    prepare = driverCall,
    query = driverCall,
    insert = driverCall,
    update = driverCall,
    transaction = transaction,
    Async = {
        fetchAll = driverCall,
        execute = driverCall,
        insert = driverCall,
        transaction = transaction,
    },
}

---@param t table
local function clear(t)
    for k in pairs(t) do t[k] = nil end
end

--- Forgets what the driver recorded. Tables are cleared in place, so the
--- references a suite keeps to Mock.log / results / txLog stay valid.
function Mock.reset()
    clear(Mock.log)
    clear(Mock.results)
    clear(Mock.txLog)
    clear(Mock.calls)
    clear(Mock.hang)
    Mock.serverInfo = nil
    Mock.batchResult = nil
    Mock.pingResult = nil
    Mock.driverLoaded = nil
end

return Mock
