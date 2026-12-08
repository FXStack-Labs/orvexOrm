-- database/adapter.lua

-- luacheck: read globals GetConvarInt GetGameTimer

local Helpers = OrvexHelpers or require("utils.helpers")
local Dialect = OrvexDialect or require("database.dialect")
local Logger = OrvexLogger or require("utils.logger")

---@class OrvexAdapterOptions
---@field allowNonAtomicTransactions? boolean run transactions query by query when the driver has no :transaction()
---@field dialect? OrvexDialect|string SQL dialect; by default driver:dialectName(), or mysql for a custom driver without it

--- Every statement goes through one of the methods below, which log it (Logger.query, debug
--- mode only) and time it (Logger.slowQuery past orvex_slow_query_ms): callers never log a
--- statement themselves.
---@class OrvexAdapter
---@field driver OrvexDriver
---@field allowNonAtomicTransactions boolean
---@field dialect OrvexDialect the only source of the SQL dialect (plan 2.0 §2.6)
---@field cacheScope string scope of the cache keys of this adapter (one database's rows never served to another)
---@field interactive? boolean internal: set by core/interactive.lua on the adapter bound to a session
local Adapter = {}
Adapter.__index = Adapter

local RUN_REQUIRED = "[OrvexORM] this driver has no :run(sql, params, opts): implement it to return an "
    .. "OrvexResult ({ rows, affectedRows, insertId, ... }), or use OrvexDriver.new()"

--- Statements slower than this many ms are logged (0: off, the default).
local SLOW_QUERY_CONVAR = "orvex_slow_query_ms"

local NON_ATOMIC_REFUSED = "[OrvexORM] this driver has no :transaction(), so a transaction cannot be atomic. "
    .. "Implement driver:transaction(queries), or accept partial commits explicitly with "
    .. "Adapter.new(driver, { allowNonAtomicTransactions = true })"

--- Threads running an ORM.interactive function (core/interactive.lua marks them): a pool
--- statement sent from one of them runs outside that transaction.
local interactiveThreads = setmetatable({}, { __mode = "k" })

local OUTSIDE_SESSION = "[OrvexORM] statement sent on the pool from inside ORM.interactive: it runs outside "
    .. "the interactive transaction (use tx:model(M) or tx:query)"

---@param thread thread
---@param active boolean
function Adapter.markInteractiveThread(thread, active)
    interactiveThreads[thread] = active or nil
end

--- Debug mode only: warns when a pool statement leaves from a thread whose interactive
--- transaction is open. It may wait on the transaction's locks, and it is not rolled back.
---@param adapter OrvexAdapter
---@param sql string
local function warnOutsideSession(adapter, sql)
    if adapter.interactive or not Logger.isEnabled() then return end
    local thread = coroutine.running()
    if thread and interactiveThreads[thread] then
        Logger.warn(OUTSIDE_SESSION, { sql = Logger.excerpt(sql) })
    end
end

--- Each adapter tags its cache keys with its own scope: two databases with the same
--- tables never share cached rows through a shared cache.
local lastCacheScope = 0

---@param driver OrvexDriver
---@param opts? OrvexAdapterOptions
---@return OrvexAdapter
function Adapter.new(driver, opts)
    Helpers.ensure(driver, "Adapter requires a driver")
    lastCacheScope = lastCacheScope + 1
    Helpers.ensure(driver.execute, "Driver must implement :execute()")
    Helpers.ensure(driver.scalar, "Driver must implement :scalar()")
    local dialect = opts and opts.dialect
    return setmetatable({
        driver = driver,
        allowNonAtomicTransactions = (opts and opts.allowNonAtomicTransactions) == true,
        dialect = dialect ~= nil and Dialect.resolve(dialect) or Dialect.forDriver(driver),
        cacheScope = tostring(lastCacheScope),
    }, Adapter)
end

--- Records the server behind the driver (OrvexDriver:info(), read by ORM.ready): the
--- dialect then knows the engine and version its DDL depends on (MariaDB 10.4...).
---@param info { dialect: string, flavor?: string, serverVersion?: string }
function Adapter:useServer(info)
    local server = Dialect.forServer(info)
    Helpers.ensure(server.name == self.dialect.name, ("the adapter speaks %s but the server is %s")
        :format(self.dialect.name, server.name))
    self.dialect = server
end

--- Server info of the driver: the info cached by ORM.ready() (driver.serverInfo), else
--- info(). A pool whose first connection is not open yet reports no flavor: a ping opens
--- one, then info() is read again.
---@param driver table
---@return table|nil
local function serverInfo(driver)
    local info = driver.serverInfo or driver:info()
    if type(info) == "table" and info.flavor == nil and type(driver.ping) == "function" then
        driver:ping()
        info = driver:info()
    end
    return info
end

--- Gives `adapter` the server variant its SQL depends on (MariaDB < 10.5.2 DDL, JSON
--- columns read from their json_valid() check), once it is known. Adapters without
--- useServer, drivers without info() (custom drivers, doubles) and adapters that know it
--- are left as is; an info() without a flavor (no connection yet, no ping) leaves the
--- adapter as is too, so a variant without its engine is never installed. A plain
--- function, not a method: it also takes adapter doubles.
---@param adapter OrvexAdapter
function Adapter.ensureServerVariant(adapter)
    local driver, dialect = adapter.driver, adapter.dialect
    if type(adapter.useServer) ~= "function" or type(dialect) ~= "table" or dialect.flavor ~= nil then return end
    if type(driver) ~= "table" or type(driver.info) ~= "function" then return end
    local info = serverInfo(driver)
    if type(info) == "table" and info.dialect ~= nil and info.flavor ~= nil then adapter:useServer(info) end
end

-- ─── Slow query log ───────────────────────────────────────────────

--- orvex_slow_query_ms as last read, and the os.time() second of that read: the convar
--- is read at most once per second, so a statement does not pay a native call (a change
--- applies within a second). os.time() is plain Lua, not a native.
local slowQueryCache = { thresholdMs = 0, readAt = nil }

---@return integer
local function slowQueryThreshold()
    local second = os.time()
    if slowQueryCache.readAt == second then return slowQueryCache.thresholdMs end
    local thresholdMs = type(GetConvarInt) == "function" and GetConvarInt(SLOW_QUERY_CONVAR, 0) or 0
    slowQueryCache = { thresholdMs = thresholdMs, readAt = second }
    return thresholdMs
end

--- Milliseconds of wall time on FXServer (GetGameTimer); CPU time elsewhere.
---@return number
local function nowMs()
    if type(GetGameTimer) == "function" then return GetGameTimer() end
    return os.clock() * 1000
end

--- Runs `fn(...)` and logs it when it reaches orvex_slow_query_ms, failed or not. The
--- results, or the error, pass through unchanged.
---@param sql string statement quoted in the log (an excerpt, never its params)
---@param queries? integer statements of a transaction
---@param fn function
---@return any ...
local function timed(sql, queries, fn, ...)
    local threshold = slowQueryThreshold()
    if threshold <= 0 then return fn(...) end
    local startedAt = nowMs()
    local outcome = table.pack(pcall(fn, ...))
    local durationMs = nowMs() - startedAt
    if durationMs >= threshold then
        Logger.slowQuery(sql, durationMs, threshold, { failed = not outcome[1] or nil, queries = queries })
    end
    if not outcome[1] then error(outcome[2], 0) end
    return table.unpack(outcome, 2, outcome.n)
end

-- ─── Statements ───────────────────────────────────────────────────

--- Full result of one statement (OrvexDriver:run). A custom driver needs a :run() of
--- its own; execute() and scalar() alone keep their 1.x shapes but give no OrvexResult.
---@param query string
---@param params any[]
---@param opts? { columns?: boolean, insertIdColumn?: string, timeoutMs?: integer }
---@return OrvexResult
function Adapter:run(query, params, opts)
    Helpers.ensure(self.driver.run, RUN_REQUIRED)
    Logger.query(query, params)
    warnOutsideSession(self, query)
    return timed(query, nil, self.driver.run, self.driver, query, params, opts)
end

---@param query string
---@param params any[]
---@return table[]
function Adapter:execute(query, params)
    Logger.query(query, params)
    warnOutsideSession(self, query)
    return timed(query, nil, self.driver.execute, self.driver, query, params)
end

---@param query string
---@param params any[]
---@return any
function Adapter:scalar(query, params)
    Logger.query(query, params)
    warnOutsideSession(self, query)
    return timed(query, nil, self.driver.scalar, self.driver, query, params)
end

--- Delegates to driver:transaction(). A driver without it is refused unless the
--- adapter opts in with `allowNonAtomicTransactions = true`: the queries then run
--- one by one and are NOT atomic. A failing query does not roll back the ones
--- before it: the second result then reports that part of the batch was
--- committed, so the caller can drop what it cached for those tables.
---@param queries OrvexTransactionQuery[]
---@return boolean success
---@return boolean partiallyCommitted false on success or when nothing was committed
---@return string? cause the failing query index and driver error (OrvexDriver, non-atomic fallback)
---@return OrvexDbError? err the typed error of the failing query (OrvexDriver)
function Adapter:transaction(queries)
    -- Refused here, before timed(): the error points at the caller whatever the convar.
    if not self.driver.transaction and not self.allowNonAtomicTransactions then
        error(NON_ATOMIC_REFUSED, 2)
    end
    for _, q in ipairs(queries) do Logger.query(q.query, q.values) end
    local first = queries[1]
    warnOutsideSession(self, first and first.query or "")
    return timed(first and first.query or "", #queries, self._transaction, self, queries)
end

---@param queries OrvexTransactionQuery[]
---@return boolean success
---@return boolean partiallyCommitted
---@return string? cause
---@return OrvexDbError? err the typed error of the failing statement (OrvexDriver)
function Adapter:_transaction(queries)
    if self.driver.transaction then
        local success, partiallyCommitted, cause, err = self.driver:transaction(queries)
        return success, partiallyCommitted == true, cause, err
    end
    for index, q in ipairs(queries) do
        local ok, err = pcall(self.driver.scalar, self.driver, q.query, q.values)
        if not ok then
            return false, index > 1, string.format("query %d failed: %s", index, tostring(err))
        end
    end
    return true, false
end

OrvexAdapter = Adapter
return Adapter
