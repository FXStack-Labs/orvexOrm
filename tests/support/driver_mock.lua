-- tests/support/driver_mock.lua
-- Double of the orvexorm driver exports (plan §2.4), answering envelopes like the real
-- bundle. It shares its state with tests/support/fivem_mock.lua:
--   state.log[n]      = { sql, params, n, opts }    every query export call, in order
--   state.results[n]  = rows | number | write result | envelope | function(sql, params) -> one of them
--                       (a number or a { affectedRows, insertId, changedRows } table is a write)
--   state.txLog[n]    = queries of the n-th batch export call ({ sql, params, n }, and the 1.x
--                       names query / values of the same values)
--   state.batchResult = envelope answered by the next batch calls (success by default)
--   state.serverInfo  = value of the info export
--   state.driverLoaded = false makes every export fail like FiveM's "No such export"
--   state.hang[name]  = true makes that export never answer (it yields forever)
--   state.calls       = every export call, as { name, ... }
--   state.randomBytesResult = envelope answered by the next randomBytes calls (count * 2 hex
--                       characters by default)
--   state.queryLog    = what the queryLog export keeps ({ active, entries }); state.queryLogResult
--                       = envelope answered by the next queryLog calls instead
-- Interactive sessions (begin / sessionQuery / commit / rollback) follow the driver's rules:
--   state.log[n].session = id of the session a sessionQuery ran in (same log and results)
--   state.sessions[id]   = { status = "open" | "failed" | "closed", opts } (the driver's check of
--                          the session owner is not simulated)
--   state.txEvents[n]    = { "begin" | "commit" | "rollback", id }
--   state.beginResult / state.commitResult = envelope answered by the next begin / commit
--                         (commitResult may be a function(id, count) returning the envelope)
--   state.rollbackResult = envelope answered by every rollback (a failure records nothing)

local DriverMock = {}

local RESOURCE = "orvexorm"

--- What a fresh FXServer with a MariaDB behind it would report.
function DriverMock.defaultServerInfo()
    return {
        version = "2.0.0-dev", dialect = "mysql", flavor = "mariadb",
        serverVersion = "11.4.4-MariaDB", ready = true, tls = false, game = "gta5",
    }
end

---@param value table
---@return table
function DriverMock.ok(value)
    return { ok = true, value = value }
end

---@param code string
---@param message string
---@param extra? table more WireError fields (dbMessage, sqlState, index...)
---@return table
function DriverMock.failure(code, message, extra)
    local error = { code = code, message = message, retryable = false }
    for key, value in pairs(extra or {}) do error[key] = value end
    return { ok = false, error = error }
end

--- Column names of a result set, as the driver lists them when opts.columns is set (the
--- keys of the first row, sorted: a Lua row has no column order). Unknown (nil) without
--- a row: the driver then falls back on the statement verb.
---@param rows table[]
---@return string[]|nil
local function columnNames(rows)
    if rows[1] == nil then return nil end
    local names = {}
    for name in pairs(rows[1]) do names[#names + 1] = name end
    table.sort(names)
    return names
end

---@param rows table[]
---@param opts? table query options
---@return table
local function rowsResult(rows, opts)
    local columns = opts and opts.columns and columnNames(rows) or nil
    return { rows = rows, columns = columns, affectedRows = 0, changedRows = 0, warnings = 0, durationMs = 0, waitMs = 0 }
end

---@param count integer
---@param sql string
---@return table
local function writeResult(count, sql)
    local isInsert = sql:match("^%s*[Ii][Nn][Ss][Ee][Rr][Tt]") ~= nil
    return {
        rows = {}, affectedRows = count, changedRows = count, warnings = 0,
        insertId = isInsert and count or nil, durationMs = 0, waitMs = 0,
    }
end

--- A queued { affectedRows, insertId, changedRows } table: the write result of 1.x drivers.
---@param result table
---@return boolean
local function isWriteResult(result)
    return result.affectedRows ~= nil or result.insertId ~= nil or result.changedRows ~= nil
end

--- Turns a queued result into the envelope the export answers.
---@param result any
---@param sql string
---@param opts? table query options
---@return table
local function toEnvelope(result, sql, opts)
    if type(result) == "table" and result.ok ~= nil then return result end
    if type(result) == "table" and isWriteResult(result) then
        local written = writeResult(result.affectedRows or 0, sql)
        written.insertId, written.changedRows = result.insertId, result.changedRows or written.changedRows
        return DriverMock.ok(written)
    end
    if type(result) == "table" then return DriverMock.ok(rowsResult(result, opts)) end
    if type(result) == "number" then return DriverMock.ok(writeResult(result, sql)) end
    if sql:match("^%s*[Ss][Ee][Ll][Ee][Cc][Tt]") then return DriverMock.ok(rowsResult({}, opts)) end
    return DriverMock.ok(writeResult(1, sql))
end

---@param state table
---@param name string
local function enter(state, name, ...)
    state.calls[#state.calls + 1] = { name, ... }
    if state.driverLoaded == false then
        error(("No such export %s in resource %s"):format(name, RESOURCE), 0)
    end
    if state.hang[name] then
        coroutine.yield()
        error("the driver answered after the watchdog", 0)
    end
end

--- Export table of the orvexorm resource, called as exports.orvexorm:name(...).
---@param state table
---@return table
function DriverMock.exports(state)
    state.calls = state.calls or {}
    state.hang = state.hang or {}
    state.sessions = state.sessions or {}
    state.txEvents = state.txEvents or {}
    local driver = {}
    function driver.query(_, sql, params, n, opts)
        enter(state, "query", sql, params, n, opts)
        state.log[#state.log + 1] = { sql = sql, params = params, n = n, opts = opts }
        local result = state.results[#state.log]
        if type(result) == "function" then result = result(sql, params) end
        return toEnvelope(result, sql, opts)
    end
    function driver.batch(_, queries, opts)
        enter(state, "batch", queries, opts)
        local logged = {}
        for i, q in ipairs(queries) do
            logged[i] = { sql = q.sql, params = q.params, n = q.n, query = q.sql, values = q.params }
        end
        state.txLog[#state.txLog + 1] = logged
        if state.batchResult then return state.batchResult end
        local results = {}
        for i, q in ipairs(queries) do results[i] = writeResult(1, q.sql) end
        return DriverMock.ok({ results = results })
    end
    function driver.begin(_, opts)
        enter(state, "begin", opts)
        if state.beginResult then return state.beginResult end
        state.sessionCount = (state.sessionCount or 0) + 1
        local id = ("session-%d"):format(state.sessionCount)
        state.sessions[id] = { status = "open", opts = opts }
        state.txEvents[#state.txEvents + 1] = { "begin", id }
        return DriverMock.ok({ sessionId = id })
    end
    local function sessionFailure(session)
        if session == nil then return DriverMock.failure("SESSION_NOT_FOUND", "no session has this id") end
        if session.status == "closed" then return DriverMock.failure("SESSION_NOT_FOUND", "the session already ended") end
        if session.status == "failed" then
            return DriverMock.failure("TX_ABORTED", "the transaction is aborted after an error; only rollback is accepted")
        end
        return nil
    end
    function driver.sessionQuery(_, id, sql, params, n, opts)
        enter(state, "sessionQuery", id, sql, params, n, opts)
        local session = state.sessions[id]
        local refused = sessionFailure(session)
        if refused then return refused end
        state.log[#state.log + 1] = { sql = sql, params = params, n = n, opts = opts, session = id }
        local result = state.results[#state.log]
        if type(result) == "function" then result = result(sql, params) end
        local envelope = toEnvelope(result, sql, opts)
        if not envelope.ok then session.status = "failed" end
        return envelope
    end
    function driver.commit(_, id)
        enter(state, "commit", id)
        local session = state.sessions[id]
        local refused = sessionFailure(session)
        if refused then return refused end
        state.txEvents[#state.txEvents + 1] = { "commit", id }
        session.status = "closed"
        state.commitCount = (state.commitCount or 0) + 1
        if type(state.commitResult) == "function" then return state.commitResult(id, state.commitCount) end
        return state.commitResult or DriverMock.ok({})
    end
    function driver.rollback(_, id)
        enter(state, "rollback", id)
        local session = state.sessions[id]
        if session == nil then return DriverMock.failure("SESSION_NOT_FOUND", "no session has this id") end
        if state.rollbackResult then return state.rollbackResult end
        state.txEvents[#state.txEvents + 1] = { "rollback", id }
        local already = session.status == "closed"
        session.status = "closed"
        return DriverMock.ok({ alreadyClosed = already })
    end
    function driver.info()
        enter(state, "info")
        return DriverMock.ok(state.serverInfo or DriverMock.defaultServerInfo())
    end
    function driver.ping()
        enter(state, "ping")
        if state.pingResult then
            local result = state.pingResult
            if type(result) == "function" then result = result() end
            return result
        end
        return DriverMock.ok({ latencyMs = 0.1 })
    end
    function driver.stats()
        enter(state, "stats")
        return DriverMock.ok({ counters = { queries = #state.log } })
    end
    function driver.queryLog(_, command, lifetimeMs)
        enter(state, "queryLog", command, lifetimeMs)
        if state.queryLogResult then return state.queryLogResult end
        local log = state.queryLog or { active = false, entries = {} }
        state.queryLog = log
        if command == "start" then log.active, log.entries = true, {} end
        if command == "stop" then log.active, log.entries = false, {} end
        return DriverMock.ok({ active = log.active, capacity = 500, entries = log.entries })
    end
    function driver.randomBytes(_, count)
        enter(state, "randomBytes", count)
        if state.randomBytesResult then return state.randomBytesResult end
        return DriverMock.ok(("a5"):rep(count))
    end
    return driver
end

return DriverMock
