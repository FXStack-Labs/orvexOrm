-- core/interactive.lua
-- ORM.interactive(fn, opts) (plan J10, ADR 0006, decision §8): fn(tx) reads, decides and
-- writes on one pinned connection, then the transaction commits. Returns (true, value) after
-- the commit, or (false, cause) when nothing was written: a Lua error in fn, a failing query
-- (the session is then aborted), a begin that found no slot, a COMMIT the server refused.
-- A commit whose outcome is unknown is raised as COMMIT_UNKNOWN. Models bound with
-- tx:model(M) run their statements in the session and skip the cache; what they and
-- tx:query write is invalidated once the commit succeeds (or may have succeeded).
-- opts.retries (0 by default) runs fn again in a new session after a DEADLOCK or a
-- SERIALIZATION_FAILURE answered by this session (a statement or the COMMIT), once it is
-- rolled back: the server undid what the session wrote. Never after any other error, nor
-- after one a pool query run from fn raised. What fn writes outside tx (unbound models, raw
-- queries, ORM.transaction) is not undone and is written again by each attempt.

local Adapter = OrvexAdapter or require("database.adapter")
local Driver  = OrvexDriver or require("database.driver")
local Query   = OrvexQuery or require("core.query")
local Logger  = OrvexLogger or require("utils.logger")
local Helpers = OrvexHelpers or require("utils.helpers")
local ModelFactory = OrvexModelFactory or require("core.model")
-- Adds begin / sessionQuery / commit / rollback / session to OrvexDriver.
if not Driver.session then require("database.driver_session") end

---@class OrvexInteractiveModule
local Interactive = {}

local NESTED = "[OrvexORM] already inside ORM.interactive in this thread: use the tx you have"
local NEEDS_SESSIONS = "[OrvexORM] ORM.interactive needs a driver with sessions (driver:begin), "
    .. "such as the bundled OrvexDriver"
local COMMIT_UNANSWERED = "the driver did not answer the COMMIT: the transaction may or may not have been written; "
    .. "check before retrying"
local OTHER_ADAPTER = "[OrvexORM] tx:model(M): '%s' belongs to another adapter than this transaction's: "
    .. "its statements cannot run in this session (open an ORM.interactive on its adapter)"
--- Failures the caller must see as errors, not as a rolled back transaction.
local RAISED_AT_BEGIN = { THREAD_REQUIRED = true, PARAMS_INVALID = true }
--- Failures after which the server has rolled the whole transaction back by itself, and
--- running it again from the start may succeed. LOCK_TIMEOUT is not one: MySQL only undoes
--- the waiting statement (innodb_rollback_on_timeout=OFF).
local RETRIED = { DEADLOCK = true, SERIALIZATION_FAILURE = true }
local MAX_RETRIES = 10
--- Pause before retry n: half of min(BASE * 2^(n-1), CAP) plus a random part up to the other half.
local RETRY_BASE_MS = 25
local RETRY_CAP_MS = 1000

--- Threads running an interactive transaction.
local active = setmetatable({}, { __mode = "k" })

-- ─── Cache stand-in of the bound models ──────────────────────────

--- Reads miss (a transaction must see its own writes and take its locks); invalidations are
--- recorded and applied to the real cache after the commit.
---@class OrvexTxCache
local Recorder = {}
Recorder.__index = Recorder

function Recorder.new(cache) return setmetatable({ _cache = cache, _tables = {}, _all = false }, Recorder) end
-- Methods without state are plain functions: called with `:`, they ignore their receiver.
function Recorder.isEnabled() return false end
function Recorder.get() return nil, false end
function Recorder.set() end
function Recorder.snapshot() return { tables = {}, generations = {}, epoch = 0 } end
function Recorder.setIfFresh() return false end
function Recorder:invalidateTable(name) self._tables[name] = true end
function Recorder:invalidate() self._all = true end
function Recorder:invalidatePrefix() self._all = true end
function Recorder:flush() self._all = true end
function Recorder.purgeExpired() return 0 end
function Recorder.setEnabled() end
function Recorder.size() return 0 end

function Recorder:apply()
    if not self._cache then return end
    if self._all then
        self._cache:flush()
        return
    end
    for name in pairs(self._tables) do self._cache:invalidateTable(name) end
end

-- ─── The tx object ────────────────────────────────────────────────

---@class OrvexInteractiveTx
---@field private _adapter OrvexAdapter bound to the session
---@field private _origin OrvexAdapter the adapter the transaction was opened on
---@field private _state { open: boolean }
---@field private _recorders table<table, OrvexTxCache>
---@field private _cache? OrvexCache cache of tx:query writes
---@field private _models table<OrvexModel, OrvexModel>
local Tx = {}
Tx.__index = Tx

---@param self OrvexInteractiveTx
---@param cache? OrvexCache
---@return OrvexTxCache
local function recorderFor(self, cache)
    local key = cache or self
    local recorder = self._recorders[key]
    if not recorder then
        recorder = Recorder.new(cache)
        self._recorders[key] = recorder
    end
    return recorder
end

--- Runs one statement in the transaction: NEVER interpolate user input into it.
---@param sql string
---@param params? any[]
---@param opts? { columns?: boolean, insertIdColumn?: string, timeoutMs?: integer }
---@return OrvexResult
function Tx:query(sql, params, opts)
    Helpers.ensure(self._state.open, "[OrvexORM] this interactive transaction is finished: "
        .. "use the tx only inside its ORM.interactive function")
    -- SQL that is not a string never runs: the driver raises PARAMS_INVALID.
    if type(sql) == "string" then
        local recorder = recorderFor(self, self._cache)
        local tables = Query.with(self._adapter.dialect).writtenTables(sql)
        if tables then
            for _, name in ipairs(tables) do recorder:invalidateTable(name) end
        else
            recorder:flush()
        end
    end
    return self._adapter:run(sql, params or {}, opts)
end

--- The model `M` bound to this transaction: same fields, hooks, scopes and relations, its
--- statements in the session, no cache reads. Its related models (include, whereHas) are
--- bound to the transaction too.
--- Stand-in of a related model of another adapter: binding the source model works, using
--- that relation inside the transaction raises.
---@param related OrvexModel
---@return table
local function refusedRelated(related)
    local message = OTHER_ADAPTER:format(tostring(related._tableName))
    return setmetatable({}, { __index = function() error(message, 2) end })
end

---@param M OrvexModel
---@return OrvexModel
function Tx:model(M)
    Helpers.ensure(type(M) == "table" and M._definition, "[OrvexORM] tx:model(M): M must be a model of ORM.model")
    -- Already bound to this transaction (a value tx:model returned): nothing to bind.
    if M._adapter == self._adapter then return M end
    Helpers.ensure(M._adapter == self._origin, OTHER_ADAPTER:format(tostring(M._tableName)))
    local bound = self._models[M]
    if not bound then
        bound = ModelFactory.bind(M, self._adapter, recorderFor(self, M._cache))
        self._models[M] = bound
        ModelFactory.bindRelations(bound, function(related)
            if related._adapter ~= self._origin then return refusedRelated(related) end
            return self:model(related)
        end)
    end
    return bound
end

---@return boolean
function Tx:isOpen()
    return self._state.open
end

function Tx:_invalidate()
    for _, recorder in pairs(self._recorders) do recorder:apply() end
end

-- ─── Running a transaction ───────────────────────────────────────

--- true once the driver confirmed the session is rolled back (or had already ended).
local function rollBack(driver, sessionId)
    local ok, err = pcall(driver.rollback, driver, sessionId)
    if not ok then Logger.warn("[OrvexORM] interactive rollback failed", { cause = tostring(err) }) end
    return ok
end

--- After fn returned: COMMIT. An unknown outcome is raised, a refused one returned, with
--- whether the session is known to be over without a write (the driver ends it after a
--- server error answering the COMMIT) and whether the refusal may be retried.
local function finish(tx, driver, sessionId, value)
    local ok, err = Adapter.reportingPcall(driver.commit, driver, sessionId)
    if ok then
        tx:_invalidate()
        return true, value
    end
    local code = Driver.errorCode(err)
    if code == "COMMIT_UNKNOWN" or code == "DRIVER_UNRESPONSIVE" then
        tx:_invalidate()
        if code == "COMMIT_UNKNOWN" then error(err, 0) end
        error(Driver.newError("COMMIT_UNKNOWN", COMMIT_UNANSWERED), 0)
    end
    -- An aborted session, or one whose query still runs in another thread (SESSION_BUSY),
    -- refused the COMMIT and is still open: roll it back (the driver interrupts that query).
    local closed = true
    if code == "TX_ABORTED" or code == "SESSION_BUSY" then closed = rollBack(driver, sessionId) end
    Logger.warn("[OrvexORM] interactive transaction not committed", { cause = tostring(err) })
    return false, err, closed, RETRIED[code] == true
end

--- Splits opts into the session options and the number of retries, then checks the session
--- options the way driver:begin does (Driver.beginOptions).
---@param opts? table
---@return table|nil sessionOpts
---@return integer retries
local function readOptions(opts)
    if type(opts) ~= "table" then
        Driver.beginOptions(opts)
        return opts, 0
    end
    local sessionOpts = {}
    for key, value in pairs(opts) do
        if key ~= "retries" then sessionOpts[key] = value end
    end
    Driver.beginOptions(sessionOpts, "retries")
    local retries = opts.retries
    if retries == nil then return sessionOpts, 0 end
    if math.type(retries) ~= "integer" or retries < 0 or retries > MAX_RETRIES then
        error(Driver.newError("PARAMS_INVALID",
            ("opts.retries must be an integer from 0 to %d"):format(MAX_RETRIES)), 0)
    end
    return sessionOpts, retries
end

--- Pause before retry `n` (from 1): exponential, capped, half of it random so that the
--- transactions that collided do not start again at the same instant.
---@param n integer
---@return integer ms
local function retryDelay(n)
    local ceiling = math.min(RETRY_BASE_MS << (n - 1), RETRY_CAP_MS)
    local half = ceiling // 2
    return half + math.random(0, ceiling - half)
end

--- True when `cause` is an error this session raised (or one retyped from it, such as the
--- error of a nested write): a pool query's error with the same code is not.
---@param state { raised: table<table, true> }
---@param cause any
---@return boolean
local function raisedBy(state, cause)
    if type(cause) ~= "table" then return false end
    if state.raised[cause] then return true end
    local origin = rawget(cause, "_origin")
    return origin ~= nil and state.raised[origin] == true
end

--- One attempt: a session, fn, then COMMIT. Returns (ok, valueOrCause, closed, retryable):
--- closed is true when a failed attempt's session is known to be rolled back, retryable when
--- the cause is a DEADLOCK or SERIALIZATION_FAILURE this session answered.
local function attempt(adapter, cache, fn, sessionOpts, thread)
    local driver = adapter.driver
    local began, sessionId = Adapter.reportingPcall(driver.begin, driver, sessionOpts)
    if not began then
        if RAISED_AT_BEGIN[Driver.errorCode(sessionId)] then error(sessionId, 0) end
        return false, sessionId, true
    end
    local state = { open = true, raised = setmetatable({}, { __mode = "k" }) }
    local bound = Adapter.new(driver:session(sessionId, state), { dialect = adapter.dialect })
    bound.interactive = true
    local tx = setmetatable({
        _adapter = bound, _origin = adapter, _state = state, _recorders = {}, _cache = cache, _models = {},
    }, Tx)

    active[thread] = true
    Adapter.markInteractiveThread(thread, true)
    local outcome = table.pack(pcall(fn, tx))
    active[thread] = nil
    Adapter.markInteractiveThread(thread, false)
    state.open = false
    if state.outcomeUnknown ~= nil then
        -- A statement ended the transaction (implicit commit): what ran before it is written.
        rollBack(driver, sessionId)
        tx:_invalidate()
        error(state.outcomeUnknown, 0)
    end
    if not outcome[1] then
        local closed = rollBack(driver, sessionId)
        Logger.warn("[OrvexORM] interactive transaction rolled back", { cause = tostring(outcome[2]) })
        local cause = outcome[2]
        return false, cause, closed, RETRIED[Driver.errorCode(cause)] == true and raisedBy(state, cause)
    end
    if state.partialBatch ~= nil then
        local closed = rollBack(driver, sessionId)
        Logger.warn("[OrvexORM] interactive transaction not committed", { cause = tostring(state.partialBatch) })
        return false, state.partialBatch, closed, false
    end
    return finish(tx, driver, sessionId, outcome[2])
end

---@param adapter OrvexAdapter
---@param cache? OrvexCache invalidated after the commit for what tx:query writes
---@param fn fun(tx: OrvexInteractiveTx): any
---@param opts? { isolation?: string, readOnly?: boolean, timeoutMs?: integer, retries?: integer }
---@return boolean ok
---@return any valueOrCause
function Interactive.run(adapter, cache, fn, opts)
    Helpers.ensure(type(fn) == "function", "[OrvexORM] ORM.interactive(fn, opts): fn must be a function")
    local driver = adapter.driver
    Helpers.ensure(type(driver) == "table" and driver.begin and driver.session, NEEDS_SESSIONS)
    local sessionOpts, retries = readOptions(opts)
    local thread = coroutine.running()
    Helpers.ensure(not active[thread], NESTED)

    local tries = 0
    while true do
        local ok, result, closed, retryable = attempt(adapter, cache, fn, sessionOpts, thread)
        if ok or tries >= retries or not retryable or not closed then return ok, result end
        tries = tries + 1
        Logger.warn("[OrvexORM] interactive transaction retried", {
            code = Driver.errorCode(result), attempt = tries + 1, attempts = retries + 1,
        })
        Wait(retryDelay(tries))
    end
end

OrvexInteractive = Interactive
return Interactive
