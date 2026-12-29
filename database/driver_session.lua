-- database/driver_session.lua
-- Interactive sessions of the bundled driver (plan J10, ADR 0006): begin, sessionQuery,
-- commit and rollback on OrvexDriver, and Driver:session(id), a driver bound to one session
-- that an Adapter can carry (models bound with tx:model run their statements through it).
-- Each call is awaited under the watchdog of database/driver_await.lua, with a deadline
-- built on the session time limit (orvex_transaction_timeout) instead of the pool wait.

local Driver = OrvexDriver or require("database.driver")
local Result = OrvexResult or require("database.result")

local DEFAULT_TRANSACTION_TIMEOUT_MS = 30000
--- What the driver allows ROLLBACK and COMMIT when queries have no time limit (sessions.ts).
local STATEMENT_TIMEOUT_MS = 30000
--- The driver waits this long for a cancelled query before it rolls back (command-cycle.ts).
local CANCEL_GRACE_MS = 5000
local WATCHDOG_MARGIN_MS = Driver.WATCHDOG_MARGIN_MS
local BEGIN_KEYS = { isolation = true, readOnly = true, timeoutMs = true }
local convarInt, wireOptions = Driver._convarInt, Driver._wireOptions

local function raise(code, message)
    error(Driver.newError(code, message), 0)
end

--- The session time limit the driver applies (info() limits, else the convar).
---@return integer
function Driver:_transactionTimeout()
    self:_forgetStaleAnswers()
    local limits = self._limits
    if type(limits) == "table" and limits.transactionTimeoutMs then return limits.transactionTimeoutMs end
    return convarInt("orvex_transaction_timeout", DEFAULT_TRANSACTION_TIMEOUT_MS)
end

--- Time the driver may take for START TRANSACTION, COMMIT or ROLLBACK.
---@return integer
function Driver:_statementTimeout()
    local _, queryMs = self:_bounds()
    return queryMs > 0 and queryMs or STATEMENT_TIMEOUT_MS
end

--- Checks the session options and returns what goes on the wire. `alsoAccepted` names the
--- options the caller took out before (ORM.interactive: "retries"), for the error message.
---@param opts? { isolation?: string, readOnly?: boolean, timeoutMs?: integer }
---@param alsoAccepted? string
---@return table|nil
local function beginOptions(opts, alsoAccepted)
    if opts == nil then return nil end
    if type(opts) ~= "table" then raise("PARAMS_INVALID", "interactive options must be a table") end
    for key in pairs(opts) do
        if not BEGIN_KEYS[key] then
            raise("PARAMS_INVALID", ("unknown option (expected isolation, readOnly, timeoutMs%s)")
                :format(alsoAccepted and ", " .. alsoAccepted or ""))
        end
    end
    if opts.isolation ~= nil and type(opts.isolation) ~= "string" then
        raise("PARAMS_INVALID", "opts.isolation must be a string such as \"SERIALIZABLE\"")
    end
    if opts.readOnly ~= nil and type(opts.readOnly) ~= "boolean" then
        raise("PARAMS_INVALID", "opts.readOnly must be a boolean")
    end
    if opts.timeoutMs ~= nil and (math.type(opts.timeoutMs) ~= "integer" or opts.timeoutMs <= 0) then
        raise("PARAMS_INVALID", "opts.timeoutMs must be a positive integer (ms)")
    end
    if next(opts) == nil then return nil end
    return { isolation = opts.isolation, readOnly = opts.readOnly, timeoutMs = opts.timeoutMs }
end
Driver.beginOptions = beginOptions

--- Opens a session on a pinned connection. Waits for a slot of the resource's quota, then
--- for a pooled connection.
---@param opts? { isolation?: string, readOnly?: boolean, timeoutMs?: integer }
---@return string sessionId
function Driver:begin(opts)
    local wire = beginOptions(opts)
    local acquireMs = self:_bounds()
    local deadline = self:_deadline(acquireMs + 2 * self:_statementTimeout())
    return self:_call("begin", table.pack(wire), deadline).sessionId
end

--- Runs one statement inside the session.
---@param sessionId string
---@param sql string
---@param params? any[]
---@param opts? { columns?: boolean, insertIdColumn?: string, timeoutMs?: integer }
---@return OrvexResult
function Driver:sessionQuery(sessionId, sql, params, opts)
    if type(sql) ~= "string" then raise("PARAMS_INVALID", "sql must be a string") end
    local wire, n = Driver.ensureBindableParams(params)
    local deadline = self:_transactionTimeout() + CANCEL_GRACE_MS + WATCHDOG_MARGIN_MS
    local args = table.pack(sessionId, sql, wire, n, wireOptions(opts))
    return Result.fromWire(self:_call("sessionQuery", args, deadline, sql))
end

---@param sessionId string
---@return true
function Driver:commit(sessionId)
    self:_call("commit", table.pack(sessionId), self:_statementTimeout() + WATCHDOG_MARGIN_MS)
    return true
end

--- Idempotent: true when the session had already ended (committed, rolled back, expired).
---@param sessionId string
---@return boolean alreadyClosed
function Driver:rollback(sessionId)
    local deadline = self:_statementTimeout() + CANCEL_GRACE_MS + WATCHDOG_MARGIN_MS
    return self:_call("rollback", table.pack(sessionId), deadline).alreadyClosed == true
end

-- ─── A driver bound to one session ───────────────────────────────

---@class OrvexSessionDriver: OrvexDriver
---@field _parent OrvexDriver
---@field _sessionId string
---@field _state { open: boolean, outcomeUnknown?: any, partialBatch?: any, raised?: table<table, true> } shared with the interactive transaction
local SessionDriver = setmetatable({}, { __index = Driver })
SessionDriver.__index = SessionDriver

local FINISHED = "this interactive transaction is finished: use the tx only inside its ORM.interactive function"

--- Every statement (run, execute, scalar) goes through the session.
--- A COMMIT_UNKNOWN answer (a statement committed implicitly, as DDL does on MySQL) is
--- kept in the state: the interactive transaction raises it even if fn caught it.
--- Every typed error it raises is noted in state.raised (weak keys): the interactive
--- transaction only retries a DEADLOCK or a SERIALIZATION_FAILURE its own session raised,
--- never one a pool query run from fn raised after the session failed.
function SessionDriver:run(sql, params, opts)
    local state = self._state
    if not state.open then raise("SESSION_NOT_FOUND", FINISHED) end
    if state.partialBatch then error(state.partialBatch, 0) end
    local ok, result = pcall(self._parent.sessionQuery, self._parent, self._sessionId, sql, params, opts)
    if ok then return result end
    local code = Driver.errorCode(result)
    if code == "COMMIT_UNKNOWN" then state.outcomeUnknown = result end
    if code and state.raised then state.raised[result] = true end
    error(result, 0)
end

--- A batch inside a transaction (createMany, nested writes): its queries run one after the
--- other in the session. A failure after the first one makes the whole transaction refuse
--- anything but a rollback (state.partialBatch), even when the driver never saw the query
--- (SESSION_BUSY, refused params): fn may catch the error, and half a batch would commit.
--- Returns the same values as Driver:transaction, the typed error (OrvexDbError) 4th.
function SessionDriver:transaction(queries)
    for index, q in ipairs(queries) do
        local ok, err = pcall(self.run, self, q.query, q.values)
        if not ok then
            local typed = Driver.errorCode(err) ~= nil
            local code = typed and err.code or "INTERNAL_ERROR"
            local message = typed and err.message or tostring(err)
            if index > 1 then
                self._state.partialBatch = Driver.newError("TX_ABORTED",
                    ("a batch stopped at its query %d: the transaction can only be rolled back"):format(index))
            end
            return false, false, ("query %d failed: %s: %s"):format(index, code, message), typed and err or nil
        end
    end
    return true, false
end

function SessionDriver:dialectName()
    return self._parent:dialectName()
end

--- A driver whose statements run in `sessionId` while `state.open` holds.
---@param sessionId string
---@param state { open: boolean }
---@return OrvexSessionDriver
function Driver:session(sessionId, state)
    return setmetatable({
        _parent = self, _sessionId = sessionId, _state = state, resource = self.resource,
        _answered = true, _stops = self._stops,
    }, SessionDriver)
end

OrvexDriver = Driver
return Driver
