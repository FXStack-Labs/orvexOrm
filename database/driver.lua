-- database/driver.lua
-- OrvexDriver: Lua facade of the driver bundled in the orvexorm resource (plan §2.5).
-- Every call goes through an export of orvexorm, read again at each call (FiveM drops the
-- proxy on restart), and answers an envelope { ok, value | error } (ADR 0010). Failures
-- are raised as tables { code, message, ... } whose tostring is "[OrvexORM] CODE: message".
-- A database call (query, batch, ping, session) yields, so it must run in a thread: outside
-- one it raises THREAD_REQUIRED before reaching the driver. An export whose answer is already
-- there (info, stats, randomBytes) does not yield. A Lua watchdog
-- (database/driver_await.lua) releases the thread if the driver never answers.

-- luacheck: read globals GetConvarInt GetConvar Wait

local Helpers = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local Result = OrvexResult or require("database.result")
local Await = OrvexDriverAwait or require("database.driver_await")
local Dialect = OrvexDialect or require("database.dialect")
local Logger = OrvexLogger or require("utils.logger")

local RESOURCE = "orvexorm"
local MAX_SAFE_INTEGER = 9007199254740991
--- Placeholders MySQL accepts in one statement (MAX_PARAMS of driver/src/fivem/params.ts).
local MAX_PARAMS = 65535
local DEFAULT_QUERY_TIMEOUT_MS = 60000
--- The queries of a batch share this many times the query timeout (driver/src/batch.ts).
local BATCH_TIMEOUT_FACTOR = 2
--- Driver defaults (acquireTimeout of the connection string, orvex_boot_wait_ms).
local ACQUIRE_TIMEOUT_MS = 10000
local DEFAULT_BOOT_WAIT_MS = 60000
--- Deadline of the calls that do not run a query (info, stats) and of a COM_PING.
local SHORT_CALL_MS = 10000
local WATCHDOG_MARGIN_MS = 5000
local READY_POLL_MS = 250
local WITH_COLUMNS = { columns = true } -- execute/scalar: the column names tell a result set

local THREAD_REQUIRED = "database calls yield and must run inside Citizen.CreateThread, "
    .. "an event handler or another thread"
local NOT_LOADED = "the orvexorm driver is not loaded: check that orvexorm is started before this resource, "
    .. "that the server runs FXServer 12913 or newer with Node 22 (node_version '22'), and read the server "
    .. "console for an [OrvexORM] driver error"
local UNRESPONSIVE = "the orvexorm driver did not answer within %d ms (resource stopped or stuck)"
local STOPPED = "the orvexorm resource stopped while this call was waiting"

--- Exports served by the pool. They answer later (a promise), so they need a thread: outside
--- one they are refused before the call, which would otherwise run the statement or open the
--- session anyway. Their answer tells that the boot wait is over.
local POOL_EXPORTS = {
    query = true, batch = true, ping = true, begin = true, sessionQuery = true, commit = true, rollback = true,
}

--- Ping failures ORM.ready() waits through: the database or the driver is still starting.
local READY_RETRY = {
    CONNECT_FAILED = true, CONNECT_TIMEOUT = true, CONNECTION_LOST = true, POOL_TIMEOUT = true,
    POOL_BUSY = true, DRIVER_NOT_LOADED = true, DRIVER_UNRESPONSIVE = true,
}

---@class OrvexDriver
---@field resource string
---@field serverInfo table|nil cached by ready()
---@field _limits table|nil { acquireTimeoutMs, queryTimeoutMs, transactionTimeoutMs } reported by info()
---@field _answered boolean the pool answered at least once (boot wait is over)
---@field _stops integer|nil restarts of the driver resource seen when _answered and _limits were kept
local Driver = {}
Driver.__index = Driver

-- ─── Typed errors ─────────────────────────────────────────────────

--- Metatable of OrvexDbError (fields in lib/types/orvexorm.d.lua).
local DbError = {}
DbError.__index = DbError
DbError.__tostring = function(err) return ("[OrvexORM] %s: %s"):format(err.code, err.message) end

local WIRE_FIELDS = { "dbMessage", "sqlState", "dbCode", "constraint", "index", "retryable" }

---@param code string
---@param message string
---@param extra? table wire error fields
---@return OrvexDbError
function Driver.newError(code, message, extra)
    local err = { code = code, message = message, retryable = false }
    for _, field in ipairs(WIRE_FIELDS) do
        if extra and extra[field] ~= nil then err[field] = extra[field] end
    end
    return setmetatable(err, DbError)
end

local function raise(code, message, extra)
    error(Driver.newError(code, message, extra), 0)
end

---@param err any
---@return string|nil
function Driver.errorCode(err)
    if getmetatable(err) == DbError then return err.code end
    return nil
end

--- True for a driver QUERY_TIMEOUT: the server may still finish the statement.
---@param err any
---@return boolean
function Driver.isQueryTimeout(err)
    return Driver.errorCode(err) == "QUERY_TIMEOUT"
end

--- Errors after which a statement may still have been applied by the server (or still
--- be running): it is neither retried nor compensated, nor taken as not applied.
local OUTCOME_UNKNOWN = { QUERY_TIMEOUT = true, COMMIT_UNKNOWN = true, DRIVER_UNRESPONSIVE = true }

---@param err any
---@return boolean
function Driver.isOutcomeUnknown(err)
    return OUTCOME_UNKNOWN[Driver.errorCode(err)] == true
end

Driver.binary = Result.binary

-- ─── Params on the wire ───────────────────────────────────────────

---@param value any
---@param position integer
---@return any
local function toWireValue(value, position)
    if value == nil or Helpers.isNull(value) then return nil end
    local kind = type(value)
    if kind == "number" then
        local outside = math.type(value) == "integer" and (value > MAX_SAFE_INTEGER or value < -MAX_SAFE_INTEGER)
        return outside and tostring(value) or value
    end
    if kind == "string" or kind == "boolean" then return value end
    if Result.isBinary(value) then return value end
    raise("PARAMS_INVALID", ("params[%d] must be a string, number, boolean, ORM.NULL or ORM.binary(), got %s")
        :format(position, kind), { index = position })
end

--- Copies params for the bridge: integers beyond ±2^53 become strings (msgpack would round
--- them), ORM.NULL and holes become NULL, and n is the highest index, sent explicitly.
---@param params any[]|nil
---@return table wire, integer n
function Driver.ensureBindableParams(params)
    if params == nil then return {}, 0 end
    if type(params) ~= "table" then raise("PARAMS_INVALID", ("params must be a table, got %s"):format(type(params))) end
    local n = 0
    for key in pairs(params) do
        if math.type(key) ~= "integer" or key < 1 then raise("PARAMS_INVALID", BoundValues.NAMED_PARAMS_REFUSED) end
        if key > MAX_PARAMS then
            raise("PARAMS_INVALID", ("at most %d params per statement"):format(MAX_PARAMS))
        end
        if key > n then n = key end
    end
    local wire = {}
    for position = 1, n do wire[position] = toWireValue(params[position], position) end
    return wire, n
end

-- ─── Awaiting an export ──────────────────────────────────────────

local function convarInt(name, default)
    if type(GetConvarInt) ~= "function" then return default end
    return GetConvarInt(name, default)
end
Driver._convarInt = convarInt
Driver.WATCHDOG_MARGIN_MS = WATCHDOG_MARGIN_MS

local function isYieldError(err)
    local message = tostring(err)
    return message:find("yield", 1, true) ~= nil or message:find("scheduler", 1, true) ~= nil
end

--- Runs fn; outside a thread, the cryptic yield failure becomes THREAD_REQUIRED. A call
--- whose answer is already there (info, stats, randomBytes) never yields and stays valid
--- outside a thread; the pool exports never get here outside one (Driver:_call).
local function runYielding(fn, ...)
    if coroutine.isyieldable() then return fn(...) end
    local outcome = table.pack(pcall(fn, ...))
    if outcome[1] then return table.unpack(outcome, 2, outcome.n) end
    if getmetatable(outcome[2]) ~= DbError and isYieldError(outcome[2]) then raise("THREAD_REQUIRED", THREAD_REQUIRED) end
    error(outcome[2], 0)
end

local TIMED_OUT, RESOURCE_STOPPED, nowMs = Await.TIMED_OUT, Await.RESOURCE_STOPPED, Await.nowMs
local awaitExport = Await.call

-- ─── Calls ────────────────────────────────────────────────────────

local function raiseInvokeError(err)
    if getmetatable(err) == DbError then error(err, 0) end
    local text = tostring(err)
    if text:find("No such export", 1, true) then raise("DRIVER_NOT_LOADED", NOT_LOADED) end
    if isYieldError(text) then raise("THREAD_REQUIRED", THREAD_REQUIRED) end
    raise("INTERNAL_ERROR", "the orvexorm driver call failed: " .. text:sub(1, 200))
end

--- The SQL a timeout error names: the statement, or the failing query of a batch.
---@alias OrvexTimeoutSql string|fun(wire: table): string|nil

--- The value of a success envelope; a failure envelope is raised as a typed error.
---@param sql? OrvexTimeoutSql
local function unwrap(envelope, sql)
    if type(envelope) ~= "table" or envelope.ok == nil then
        raise("INTERNAL_ERROR", "the orvexorm driver answered without an envelope")
    end
    if envelope.ok then return envelope.value end
    local wire = type(envelope.error) == "table" and envelope.error or {}
    local message = tostring(wire.message or "unknown driver error")
    local named = type(sql) == "function" and sql(wire) or sql
    if wire.code == "QUERY_TIMEOUT" and type(named) == "string" then message = message .. ": " .. Logger.excerpt(named) end
    raise(wire.code or "INTERNAL_ERROR", message, wire)
end

---@param name string
---@param args table packed arguments
---@param deadlineMs integer
---@param sql? OrvexTimeoutSql named in a timeout error
---@return any
function Driver:_call(name, args, deadlineMs, sql)
    if POOL_EXPORTS[name] and not Await.canWait() then raise("THREAD_REQUIRED", THREAD_REQUIRED) end
    self:_forgetStaleAnswers()
    local outcome = runYielding(awaitExport, self.resource, name, args, deadlineMs)
    if outcome == TIMED_OUT then raise("DRIVER_UNRESPONSIVE", UNRESPONSIVE:format(deadlineMs)) end
    if outcome == RESOURCE_STOPPED then raise("DRIVER_UNRESPONSIVE", STOPPED) end
    if not outcome.ok then raiseInvokeError(outcome.value) end
    local value = unwrap(outcome.value, sql)
    if POOL_EXPORTS[name] then self._answered = true end
    return value
end

--- After a real restart of the driver resource, what the old driver answered no longer
--- holds: the new one reads its convars again and its pool waits for its boot.
function Driver:_forgetStaleAnswers()
    local stops = Await.stopCount(self.resource)
    if self._stops == stops then return end
    self._stops, self._answered, self._limits = stops, false, nil
end

local function connectionString()
    if type(GetConvar) ~= "function" then return "" end
    local text = GetConvar("orvex_connection_string", "")
    if text:match("^%s*$") then text = GetConvar("mysql_connection_string", "") end
    return text
end

--- acquireTimeout of the connection string (URL or key=value form), until info() tells.
local function acquireTimeoutFromConvar()
    local value = tonumber(connectionString():lower():match("acquiretimeout%s*=%s*(%d+)"))
    return math.max(ACQUIRE_TIMEOUT_MS, value or 0)
end

--- The driver's effective bounds: those info() reported, else read from the convars.
---@return integer acquireTimeoutMs, integer queryTimeoutMs
function Driver:_bounds()
    self:_forgetStaleAnswers()
    local limits = self._limits
    if type(limits) == "table" and limits.acquireTimeoutMs and limits.queryTimeoutMs then
        return limits.acquireTimeoutMs, limits.queryTimeoutMs
    end
    return acquireTimeoutFromConvar(), convarInt("orvex_query_timeout", DEFAULT_QUERY_TIMEOUT_MS)
end

--- workMs + pool wait (boot wait until the driver first answered) + margin; 0 = no watchdog.
---@param workMs integer
---@return integer
function Driver:_deadline(workMs)
    if workMs <= 0 then return 0 end
    local acquireMs = self:_bounds()
    local waitMs = self._answered and acquireMs
        or math.max(acquireMs, convarInt("orvex_boot_wait_ms", DEFAULT_BOOT_WAIT_MS))
    return workMs + waitMs + WATCHDOG_MARGIN_MS
end

--- The query timeout of one call: opts can lower the convar, never raise it (the driver caps it).
---@param opts? table
---@return integer
function Driver:_queryTimeout(opts)
    local _, convarMs = self:_bounds()
    local requested = opts and opts.timeoutMs
    if requested == nil then return convarMs end
    if math.type(requested) ~= "integer" or requested <= 0 then
        raise("PARAMS_INVALID", "opts.timeoutMs must be a positive integer (ms); 0 is only allowed through the convar")
    end
    return convarMs > 0 and math.min(requested, convarMs) or requested
end

--- Only the options set: an empty Lua table would reach the driver as an empty array.
local function wireOptions(opts)
    if type(opts) ~= "table" or next(opts) == nil then return nil end
    return { columns = opts.columns, insertIdColumn = opts.insertIdColumn, timeoutMs = opts.timeoutMs }
end
Driver._wireOptions = wireOptions

---@param opts? { resource?: string } the resource that runs the driver (orvexorm)
---@return OrvexDriver
function Driver.new(opts)
    return setmetatable({ resource = opts and opts.resource or RESOURCE, _answered = false }, Driver)
end

--- Runs one statement and returns the full result.
---@param sql string
---@param params? any[]
---@param opts? { columns?: boolean, insertIdColumn?: string, timeoutMs?: integer }
---@return OrvexResult
function Driver:run(sql, params, opts)
    if type(sql) ~= "string" then raise("PARAMS_INVALID", "sql must be a string") end
    local wire, n = Driver.ensureBindableParams(params)
    local deadline = self:_deadline(self:_queryTimeout(opts))
    local args = table.pack(sql, wire, n, wireOptions(opts))
    local result = Result.fromWire(self:_call("query", args, deadline, sql))
    self:_recordTiming(result.durationMs, result.waitMs)
    return result
end

--- Keeps the split of the last statement or batch this thread ran, for the slow query log
--- (Adapter, orvex_slow_query_ms). Keyed by thread: another thread may run on this driver
--- while this one waits for the bridge. A session driver keeps none (Driver:session).
---@param dbMs number|nil time on the connection, measured by the driver
---@param poolWaitMs number|nil wait for a free connection
function Driver:_recordTiming(dbMs, poolWaitMs)
    local timings = rawget(self, "_timings")
    if timings == nil then
        timings = setmetatable({}, { __mode = "k" })
        self._timings = timings
    end
    timings[coroutine.running()] = dbMs ~= nil and { dbMs = dbMs, poolWaitMs = poolWaitMs } or nil
end

--- The split _recordTiming kept for this thread, then forgets it; nil when none.
---@return { dbMs: number, poolWaitMs: number|nil }|nil
function Driver:_takeTiming()
    local timings = rawget(self, "_timings")
    if timings == nil then return nil end
    local thread = coroutine.running()
    local timing = timings[thread]
    timings[thread] = nil
    return timing
end

--- Whether a statement answered rows (a read, a RETURNING): the column names tell (PostgreSQL
--- answers [] without a result set, MySQL none for an OK packet), else the dialect's lexer.
function Driver:_answeredRows(result, sql)
    if #result.rows > 0 then return true end
    if type(result.columns) == "table" then return #result.columns > 0 end
    return Dialect.get(self:dialectName()):isReadStatement(sql)
end

--- Adapter contract kept from 1.x: the rows of a statement that answers some, else the
--- write result ({ affectedRows, insertId, changedRows }).
function Driver:execute(sql, params)
    local result = self:run(sql, params, WITH_COLUMNS)
    if self:_answeredRows(result, sql) then return result.rows end
    return { affectedRows = result.affectedRows, insertId = result.insertId, changedRows = result.changedRows }
end

--- Adapter contract kept from 1.x: the id of an INSERT (insertId, else the first column of
--- its RETURNING row), the rows of a statement that answers some, else the rows found.
function Driver:scalar(sql, params)
    local result = self:run(sql, params, WITH_COLUMNS)
    local first = result.rows[1]
    if Dialect.get(self:dialectName()):sqlVerb(sql) == "INSERT" then
        if result.insertId ~= nil or first == nil then return result.insertId end
        return first[result.columns and result.columns[1] or next(first)]
    end
    if self:_answeredRows(result, sql) then return result.rows end
    return result.affectedRows
end

--- Atomic batch: every query or none. Returns one result per query.
---@param queries OrvexTransactionQuery[]
---@return OrvexResult[]
function Driver:batch(queries)
    local wire = {}
    for index, q in ipairs(queries) do
        local ok, params, n = pcall(Driver.ensureBindableParams, q.values)
        if not ok then
            -- index is the query of the batch (Driver:transaction), as the driver reports it.
            local err = getmetatable(params) == DbError and params or Driver.newError("PARAMS_INVALID", tostring(params))
            raise(err.code, ("query %d: %s"):format(index, err.message), { index = index })
        end
        wire[index] = { sql = q.query, params = params, n = n }
    end
    -- The queries share BATCH_TIMEOUT_FACTOR x the timeout; START TRANSACTION and COMMIT one each.
    local _, timeoutMs = self:_bounds()
    local deadline = self:_deadline(timeoutMs * (BATCH_TIMEOUT_FACTOR + 2))
    local function failingSql(err) return err.index and queries[err.index] and queries[err.index].query end
    local value = self:_call("batch", table.pack(wire), deadline, failingSql)
    local results = {}
    local dbMs = 0
    for index, item in ipairs(value.results or {}) do
        results[index] = Result.fromWire(item)
        dbMs = dbMs and results[index].durationMs and dbMs + results[index].durationMs
    end
    -- The queries of a batch share one connection: its pool wait is counted once.
    self:_recordTiming(results[1] and dbMs or nil, results[1] and results[1].waitMs)
    return results
end

--- Adapter contract kept from 1.x: a failing query returns false and its cause (nothing
--- is committed), then its typed error; any other failure (COMMIT_UNKNOWN, connection)
--- is raised.
---@param queries OrvexTransactionQuery[]
---@return boolean success, boolean partiallyCommitted, string? cause, OrvexDbError? err
function Driver:transaction(queries)
    local ok, err = pcall(self.batch, self, queries)
    if ok then return true, false end
    if getmetatable(err) == DbError and err.index then
        return false, false, ("query %d failed: %s: %s"):format(err.index, err.code, err.message), err
    end
    error(err, 0)
end

--- Also remembers the driver's effective timeouts for the watchdog, and ends the boot wait
--- once the pool has booted (info.ready).
function Driver:info()
    local info = self:_call("info", table.pack(), SHORT_CALL_MS)
    if type(info) == "table" then
        if type(info.limits) == "table" then self._limits = info.limits end
        if info.ready == true then self._answered = true end
    end
    return info
end

function Driver:stats() return self:_call("stats", table.pack(), SHORT_CALL_MS) end

function Driver:ping() return self:_call("ping", table.pack(), self:_deadline(SHORT_CALL_MS)) end

--- Cryptographically secure random bytes as hex (node:crypto), for the Studio CSP nonce
--- pool on hosts without /dev/urandom. Not a database call: a short deadline, no boot wait.
--- byteCount is a positive integer, at most 4096: the driver answers PARAMS_INVALID beyond.
---@param byteCount integer
---@return string hex `byteCount * 2` hex characters
function Driver:randomBytes(byteCount)
    if math.type(byteCount) ~= "integer" or byteCount < 1 then
        raise("PARAMS_INVALID", "byteCount must be a positive integer")
    end
    return self:_call("randomBytes", table.pack(byteCount), SHORT_CALL_MS)
end

--- Query log of the Studio, kept by the driver while a Studio session runs: "start" (with
--- its lifetime in ms) opens a fresh one, "stop" forgets it, "read" returns it. Only the
--- resource that runs the driver may call it (PERMISSION_DENIED otherwise). Not a database
--- call: a short deadline, no thread needed.
---@param command "start"|"stop"|"read"
---@param lifetimeMs? integer for "start"
---@return { active: boolean, capacity: integer, entries: table[] }
function Driver:queryLog(command, lifetimeMs)
    return self:_call("queryLog", table.pack(command, lifetimeMs), SHORT_CALL_MS)
end

-- ─── Dialect and readiness ────────────────────────────────────────

--- Dialect named by the connection string convar, read synchronously (no database needed).
---@return "mysql"|"postgres"
function Driver.dialectFromConvar()
    return Dialect.fromConnectionString(connectionString()).name
end

--- Dialect of this driver, for Adapter.new (database/dialect.lua: Dialect.forDriver).
---@return "mysql"|"postgres"
function Driver:dialectName()
    return self.dialectFromConvar()
end

--- Pings until the database answers (or timeoutMs), checks the dialect, caches the info.
--- timeoutMs may be a numeric string (a GetConvar value), as Lua arithmetic always allowed.
---@param timeoutMs? number|string boot wait + 5 s by default
---@return table info { version, dialect, flavor, serverVersion, ready, tls, limits }
function Driver:ready(timeoutMs)
    local requested = timeoutMs
    timeoutMs = tonumber(timeoutMs or (convarInt("orvex_boot_wait_ms", DEFAULT_BOOT_WAIT_MS) + WATCHDOG_MARGIN_MS))
    Helpers.ensure(timeoutMs ~= nil,
        ("ready: timeoutMs must be a number of milliseconds, got %s"):format(type(requested)))
    -- Whole milliseconds: Lua 5.4 refuses a float with no integer representation in "%d".
    local whole = math.tointeger(math.ceil(timeoutMs))
    Helpers.ensure(whole ~= nil, ("ready: timeoutMs must be a finite number of milliseconds, got %s"):format(timeoutMs))
    timeoutMs = whole
    local deadline = nowMs() + timeoutMs
    while true do
        local ok, err = pcall(self._call, self, "ping", table.pack(), math.max(1, deadline - nowMs()))
        if ok then break end
        local code = Driver.errorCode(err)
        if not READY_RETRY[code] then error(err, 0) end
        if nowMs() + READY_POLL_MS >= deadline then
            raise("CONNECT_TIMEOUT", ("the database was not ready within %d ms (last: %s)"):format(timeoutMs, code),
                { retryable = true })
        end
        Wait(READY_POLL_MS)
    end
    local info = self:info()
    local expected = Driver.dialectFromConvar()
    if info.dialect ~= expected then
        raise("CONFIG_INVALID", ("the connection string asks for %s but the running driver uses %s: run `restart orvexorm`")
            :format(expected, tostring(info.dialect)))
    end
    self.serverInfo = info
    return info
end

OrvexDriver = Driver
return Driver
