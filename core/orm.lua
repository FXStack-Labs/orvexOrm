-- core/orm.lua

-- luacheck: read globals GetResourceMetadata

local ModelFactory  = OrvexModelFactory or require("core.model")
local Adapter       = OrvexAdapter or require("database.adapter")
local OrvexDriverLib = OrvexDriver or require("database.driver")
local Transaction   = OrvexTransaction or require("core.transaction")
local Cache         = OrvexCache or require("utils.cache")
local Migration     = OrvexMigration or require("core.migration")
local Logger        = OrvexLogger or require("utils.logger")
local Helpers       = OrvexHelpers or require("utils.helpers")
local BoundValues   = OrvexBoundValues or require("utils.bound_values")
local Introspect    = OrvexIntrospect or require("core.introspect")
local Interactive   = OrvexInteractive or require("core.interactive")
local Shutdown      = OrvexShutdown or require("core.shutdown")

---@class OrvexORM
local ORM = {}

--- Name of the resource that ships the ORM. Not GetCurrentResourceName():
--- lib/import.lua runs this file inside consumer resources too.
local ORVEX_RESOURCE = "orvexorm"

--- fxmanifest.lua is the single source of the version. Outside FiveM
--- (tests, tooling) there is no resource metadata, hence the fallback.
---@return string
local function resourceVersion()
    if type(GetResourceMetadata) ~= "function" then
        return "dev"
    end
    return GetResourceMetadata(ORVEX_RESOURCE, "version", 0) or "dev"
end

ORM.version = resourceVersion()

--- Bridge to the driver bundled in orvexorm: the default adapter's driver, also the one
--- ORM.ready() waits on and whose server info it caches.
local bridgeDriver = OrvexDriverLib.new()

---@type OrvexAdapter
local defaultAdapter = Adapter.new(bridgeDriver)

---@type OrvexCache
local globalCache = Cache.new({ ttl = 60, enabled = false })

local ADAPTER_REQUIRED = "[OrvexORM] %s: adapter must be an OrvexAdapter"

--- `adapter`, or the default adapter when it is nil or false. Anything else that is not
--- a table raises here, at the call, instead of at the first query.
---@param adapter any
---@param caller string
---@return OrvexAdapter
local function adapterOrDefault(adapter, caller)
    local chosen = adapter or defaultAdapter
    Helpers.ensure(type(chosen) == "table", ADAPTER_REQUIRED:format(caller))
    return chosen
end

--- Operator condition for a table-form where:
--- `User.findAll({ money = ORM.op(">", 1000) })`. Only values built here
--- are read as operators; any other table value raises, so data shaped
--- like `{ "LIKE", "%" }` (e.g. a client's net-event argument) can never
--- turn an equality into another comparison.
ORM.op = Helpers.op

--- Escapes `!`, `%` and `_` (prefixing them with `!`, the escape character the builder
--- declares) so client text matches literally in a LIKE pattern:
--- `whereLike("name", "%" .. ORM.escapeLike(search) .. "%")`.
ORM.escapeLike = Helpers.escapeLike

--- Write value that sets a column to SQL NULL:
--- `User.update({ job = ORM.NULL }, { id = 1 })`. Refused in a where.
ORM.NULL = Helpers.NULL

---@param tableName string
---@param fields table<string, OrvexFieldType>
---@param opts? OrvexModelOpts
---@return OrvexModel
function ORM.model(tableName, fields, opts)
    opts = opts or {}
    Helpers.ensure(type(opts) == "table",
        ("[OrvexORM] ORM.model('%s'): opts must be a table"):format(tostring(tableName)))
    local adapter = adapterOrDefault(opts.adapter, "ORM.model")
    local cache = opts.cache or globalCache
    local invalidates = opts.invalidates or {}
    local badInvalidates = ("[OrvexORM] ORM.model('%s'): opts.invalidates must list table names")
        :format(tostring(tableName))
    -- A string or a nil hole would register nothing past it, without a word.
    Helpers.ensure(type(invalidates) == "table" and not Helpers.hasArrayHole(invalidates), badInvalidates)
    for _, dependent in ipairs(invalidates) do
        Helpers.ensure(type(dependent) == "string", badInvalidates)
        cache:addDependent(tableName, dependent)
    end
    return ModelFactory.new(tableName, fields, adapter, opts, cache)
end

--- If a function is passed, it is called with the transaction and auto-committed.
--- On error, the transaction is not committed and the error is re-raised.
--- After a successful commit, the shared model cache drops the entries of
--- every table the transaction wrote (all entries for raw statements whose
--- tables cannot be told). Models built with their own `opts.cache` are
--- not covered: call `Model.flushCache()` on them.
--- Without a function, returns the transaction to fill and `commit()`.
--- With a function, returns what `commit()` returns: success, then
--- whether a failed commit still applied some queries, then the cause,
--- then the typed error of the failing statement (bundled driver).
--- The function does not need to call `tx:commit()`: it is committed once it
--- returns. A successful commit empties the list, so the automatic commit then
--- sends only the queries added since (none: it returns true, false).
---@param adapterOrFn fun(tx: OrvexTransaction)
---@param adapter? OrvexAdapter
---@return boolean success
---@return boolean partiallyCommitted
---@return string? cause
---@return OrvexDbError? err the typed error of the failing statement (bundled driver)
---@overload fun(adapter?: OrvexAdapter): OrvexTransaction
function ORM.transaction(adapterOrFn, adapter)
    if type(adapterOrFn) == "function" then
        local tx = Transaction.new(adapterOrDefault(adapter, "ORM.transaction"), globalCache)
        adapterOrFn(tx)
        return tx:commit()
    end

    return Transaction.new(adapterOrDefault(adapterOrFn, "ORM.transaction"), globalCache)
end

--- Interactive transaction: fn(tx) reads, decides and writes on one connection, then it
--- commits. `tx:query(sql, params)` runs a statement, `tx:model(Model)` gives the model bound
--- to the transaction (and `:lockForUpdate()` on its queries locks the rows read).
--- Returns true and fn's value once committed, or false and the cause when nothing was
--- written (Lua error in fn, failing query, no session slot, COMMIT refused). Raises
--- COMMIT_UNKNOWN when the outcome of the COMMIT is unknown, or when a statement committed
--- the transaction by itself (DDL on MySQL / MariaDB), even if fn caught that error. The session is rolled back
--- by the driver past opts.timeoutMs (orvex_transaction_timeout at most, 30 s by default)
--- and when the calling resource stops. opts.retries (0 to 10, 0 by default) runs fn again in a
--- new session after a DEADLOCK or a SERIALIZATION_FAILURE, never after another error.
---@param fn fun(tx: OrvexInteractiveTx): any
---@param opts? { isolation?: "READ UNCOMMITTED"|"READ COMMITTED"|"REPEATABLE READ"|"SERIALIZABLE", readOnly?: boolean, timeoutMs?: integer, retries?: integer }
---@return boolean ok
---@return any valueOrCause
function ORM.interactive(fn, opts)
    return Interactive.run(defaultAdapter, globalCache, fn, opts)
end

---@param opts? { ttl?: number }
function ORM.enableCache(opts)
    opts = opts or {}
    -- A string (a convar read with GetConvar) would only fail at the next cached read.
    Helpers.ensure(opts.ttl == nil or (type(opts.ttl) == "number" and opts.ttl == opts.ttl),
        "[OrvexORM] ORM.enableCache: ttl must be a number of seconds")
    if opts.ttl then
        globalCache._ttl = opts.ttl
    end
    globalCache:setEnabled(true)
end

function ORM.disableCache()
    globalCache:setEnabled(false)
end

function ORM.flushCache()
    globalCache:flush()
end

---@return OrvexCacheStats
function ORM.cacheStats()
    return globalCache:stats()
end

---@param adapter OrvexAdapter
function ORM.setAdapter(adapter)
    Helpers.ensure(type(adapter) == "table", ADAPTER_REQUIRED:format("ORM.setAdapter(adapter)"))
    defaultAdapter = adapter
end

--- The default adapter (the one ORM.setAdapter replaced, or the bundled driver's), and
--- through it `adapter.dialect`. The Studio reads its dialect here (ADR 0002).
---@return OrvexAdapter
function ORM.getAdapter()
    return defaultAdapter
end

local RAW_SCALAR_NEEDS_RUN = "[OrvexORM] ORM.rawScalar() needs :run() on the default adapter%s (the column "
    .. "names tell the first column): it has none"
local RAW_SCALAR_NO_COLUMNS = "[OrvexORM] ORM.rawScalar(): the driver did not return the column names, so "
    .. "the first column cannot be told; use ORM.rawSingle() and read the column by name"
local RAW_SCALAR_DUPLICATE = "[OrvexORM] ORM.rawScalar(): the first column \"%s\" is not the only one with that "
    .. "name, so the row may hold another column's value; give it a unique alias (SELECT a.id AS aid, b.id ...)"

--- Runs a raw statement, then invalidates what it may have written even
--- when the driver raises: the server may have applied it before the error.
--- Params must be strings, booleans or finite numbers, without nil holes.
---@param caller string name quoted by the param errors ("ORM.raw()")
---@param sql string
---@param params? any[] nil for none
---@param call fun(adapter: OrvexAdapter, params: any[]): any runs the statement on the default adapter
---@return any
local function runRaw(caller, sql, params, call)
    params = params or {}
    BoundValues.ensureBindableParams(params, caller)
    local adapter = defaultAdapter
    local ok, result = pcall(call, adapter, params)
    -- SQL that is not a string never ran: the driver's PARAMS_INVALID is raised as is.
    if type(sql) == "string" then Transaction.invalidateWritten(globalCache, sql, adapter.dialect) end
    if not ok then error(result, 0) end
    return result
end

--- Raw SQL bypasses the models, so a write invalidates the shared cache
--- for the table it names, or flushes it when the table cannot be told.
---@param sql string
---@param params? any[]
---@return table[] rows
function ORM.raw(sql, params)
    return runRaw("ORM.raw()", sql, params, function(adapter, p)
        return adapter:execute(sql, p)
    end) or {}
end

--- See `ORM.raw` for the cache invalidation.
---@param sql string
---@param params? any[]
---@return any
function ORM.rawExec(sql, params)
    return runRaw("ORM.rawExec()", sql, params, function(adapter, p)
        return adapter:scalar(sql, p)
    end)
end

--- The first row of a raw statement, or nil when it answers none (a write answers none).
--- See `ORM.raw` for the cache invalidation.
---@param sql string
---@param params? any[]
---@return table|nil row
function ORM.rawSingle(sql, params)
    local rows = runRaw("ORM.rawSingle()", sql, params, function(adapter, p)
        return adapter:execute(sql, p)
    end)
    return type(rows) == "table" and rows[1] or nil
end

--- Refuses, before anything runs, an adapter that cannot give the column names: a plain
--- adapter table without :run(), or an Adapter whose driver has none (Adapter:run always
--- exists and would only raise once called).
---@param adapter OrvexAdapter
local function ensureRawScalarRuns(adapter)
    if getmetatable(adapter) == Adapter then
        local driver = adapter.driver
        Helpers.ensure(type(driver) == "table" and type(driver.run) == "function",
            RAW_SCALAR_NEEDS_RUN:format("'s driver"))
        return
    end
    Helpers.ensure(type(adapter.run) == "function", RAW_SCALAR_NEEDS_RUN:format(""))
end

--- The first column of the first row of a raw statement, in the order of its SELECT, or nil
--- when there is no row or the value is NULL (a NULL column is an absent key). Needs an
--- adapter with :run() that returns the column names (the bundled driver does). See
--- `ORM.raw` for the cache invalidation.
---@param sql string
---@param params? any[]
---@return any
function ORM.rawScalar(sql, params)
    ensureRawScalarRuns(defaultAdapter)
    local result = runRaw("ORM.rawScalar()", sql, params, function(adapter, p)
        return adapter:run(sql, p, { columns = true })
    end)
    local first = type(result) == "table" and type(result.rows) == "table" and result.rows[1] or nil
    if first == nil then return nil end
    local columns = result.columns
    Helpers.ensure(type(columns) == "table" and columns[1] ~= nil, RAW_SCALAR_NO_COLUMNS)
    -- Rows are keyed by column name: a later column with the same name may have replaced the first one's value.
    for i = 2, #columns do
        if columns[i] == columns[1] then error(RAW_SCALAR_DUPLICATE:format(tostring(columns[1])), 0) end
    end
    return first[columns[1]]
end

--- Waits until the bundled driver reaches the database (boot wait), checks that its
--- dialect matches the connection string, and caches its info. Call it in a thread
--- before the first query or migration. Raises a typed error (CONNECT_TIMEOUT,
--- AUTH_FAILED, CONFIG_INVALID...) when the database is not usable.
--- The default adapter then knows the server variant (MariaDB 10.4...) when it runs on the
--- bundled driver; a custom adapter (ORM.setAdapter) calls adapter:useServer itself.
---@param timeoutMs? integer orvex_boot_wait_ms + 5 s by default
---@return table info { version, dialect, flavor, serverVersion, ready, tls }
function ORM.ready(timeoutMs)
    local info = bridgeDriver:ready(timeoutMs)
    local dialect = defaultAdapter.dialect
    local onBundledDriver = type(defaultAdapter.driver) == "table" and defaultAdapter.driver.dialectName ~= nil
    if onBundledDriver and dialect and dialect.name == info.dialect and defaultAdapter.useServer then
        defaultAdapter:useServer(info)
    else
        Logger.info("ORM.ready: the default adapter keeps its dialect without the server variant", {
            adapterDialect = dialect and dialect.name, serverDialect = info.dialect, bundledDriver = onBundledDriver,
        })
    end
    return info
end

--- Dialect chosen by the connection string scheme ("mysql" or "postgres"), without
--- touching the database.
---@return "mysql"|"postgres"
function ORM.dialect()
    return OrvexDriverLib.dialectFromConvar()
end

--- Driver info cached by the last successful ORM.ready(), or nil.
---@return table|nil
function ORM.serverInfo()
    return bridgeDriver.serverInfo
end

--- Calls `method` on the default adapter's driver. An adapter installed by ORM.setAdapter
--- may wrap a driver without it: the error names the missing method.
---@param method "stats"|"ping"
---@return any
local function callDriver(method)
    local driver = defaultAdapter.driver
    if type(driver) ~= "table" or type(driver[method]) ~= "function" then
        Helpers.raise(("[OrvexORM] ORM.%s(): the default adapter's driver has no :%s() "
            .. "(custom adapter set by ORM.setAdapter)"):format(method, method))
    end
    return driver[method](driver)
end

--- Pool statistics of the default adapter's driver (pool, sessions, counters, errors,
--- latencies, time per resource). Answered at once, without a database round trip: it
--- does not yield and may run outside a thread.
---@return table stats
function ORM.stats()
    return callDriver("stats")
end

--- Round trip to the database on a pool connection (COM_PING on MySQL / MariaDB, a Sync
--- message on PostgreSQL). It yields: call it in a thread. Raises a typed
--- error when the database does not answer.
---@return { latencyMs: number }
function ORM.ping()
    return callDriver("ping")
end

---@type OrvexShutdownRegistry
local shutdownCallbacks = Shutdown.new()

--- Runs `fn` in its own thread when txAdmin announces the server shutdown
--- (txAdmin:events:serverShuttingDown from its resource `monitor`), once. `info.delayMs` is
--- the delay txAdmin gave before the kill, `info.budgetMs` the time to finish in:
--- opts.budgetMs capped to 80 % of the delay, which is also the default. A callback still
--- running after its budget is logged, so is a failing one. Registered after the announcement,
--- `fn` runs at once with the delay left (a warning says so when none is left). Without
--- txAdmin, it never runs. It runs no query itself.
---@param fn fun(info: OrvexShutdownInfo)
---@param opts? { budgetMs?: integer }
function ORM.onShutdown(fn, opts)
    shutdownCallbacks:add(fn, opts)
end

--- Value written as binary (BLOB / bytea): raw bytes do not survive the FiveM bridge.
ORM.binary = OrvexDriverLib.binary

--- Debug mode of this resource: SQL lines (never the param values). The convar
--- orvex_debug, when set, wins over it (utils/logger.lua).
---@param enabled boolean
function ORM.debug(enabled)
    Logger.setEnabled(enabled)
end

---@type OrvexMigration[]
local registeredMigrations = {}

--- Checked before anything is registered: a nil in the list (a migration file not
--- loaded) or a single migration passed alone would register nothing past it, without
--- a word.
---@param migrations OrvexMigration[]
function ORM.migrations(migrations)
    local notAList = "[OrvexORM] ORM.migrations(list): expected an array of migrations"
    Helpers.ensure(type(migrations) == "table", notAList)
    Helpers.ensure(not Helpers.hasArrayHole(migrations),
        "[OrvexORM] ORM.migrations(list): the list has a nil hole: a listed migration is nil (is its file loaded?)")
    Helpers.ensure(next(migrations) == nil or migrations[1] ~= nil, notAList)
    for _, mig in ipairs(migrations) do
        registeredMigrations[#registeredMigrations + 1] = mig
    end
end

--- Migrations change table shapes and may rewrite data: the shared cache
--- is flushed once the run ends, including when it fails partway.
---@param run fun(migrations: OrvexMigration[], adapter: OrvexAdapter): number
---@param adapter OrvexAdapter
---@return number count
local function runMigrations(run, adapter)
    local ok, result = pcall(run, registeredMigrations, adapter)
    globalCache:flush()
    if not ok then error(result, 0) end
    return result
end

---@param adapter? OrvexAdapter
---@return number count
function ORM.migrate(adapter)
    return runMigrations(Migration.migrate, adapterOrDefault(adapter, "ORM.migrate"))
end

---@param adapter? OrvexAdapter
---@return number count
function ORM.rollback(adapter)
    return runMigrations(Migration.rollback, adapterOrDefault(adapter, "ORM.rollback"))
end

--- Schema builder in the dialect of the default adapter (its statements can be printed
--- with toSQL(); migrations get theirs from the runner).
---@return OrvexSchemaBuilder
function ORM.schema()
    return Migration.SchemaBuilder.new(defaultAdapter.dialect)
end

---@param fn fun(orm: OrvexORM)
function ORM.seed(fn)
    Helpers.ensure(Helpers.isCallable(fn), "[OrvexORM] ORM.seed(fn): fn must be a function")
    Logger.info("Running seed...")
    fn(ORM)
    Logger.info("Seed complete.")
end

-- ─── Introspection ─────────────────────────────────────────────────

--- Columns of an existing table, through the adapter's dialect (information_schema,
--- table name bound): the model field types, the primary key (its first column, "id"
--- when there is none) and the details (normalized columns, every key column,
--- compositeKey, and on PostgreSQL the string columns under a case-sensitive unique index).
---@param tableName string
---@param adapter? OrvexAdapter
---@return table<string, OrvexFieldType> fields
---@return string primaryKey
---@return OrvexIntrospection details
function ORM.introspect(tableName, adapter)
    return Introspect.run(tableName, adapterOrDefault(adapter, "ORM.introspect"))
end

--- A model of an existing table. A composite primary key needs `opts.primaryKey`: a
--- model reads and writes rows by one key column.
---@param tableName string
---@param opts? OrvexModelOpts
---@return OrvexModel
function ORM.fromTable(tableName, opts)
    opts = opts or {}
    Helpers.ensure(type(opts) == "table",
        ("[OrvexORM] ORM.fromTable('%s'): opts must be a table"):format(tostring(tableName)))
    -- Copy: the detected primary key must not leak into the caller's opts.
    opts = Helpers.shallowCopy(opts)
    local adapter = adapterOrDefault(opts.adapter, "ORM.fromTable")
    local fields, pk, details = ORM.introspect(tableName, adapter)
    Helpers.ensure(opts.primaryKey or not details.compositeKey,
        ("[OrvexORM] table '%s' has a composite primary key (%s): pass opts.primaryKey to ORM.fromTable")
            :format(tableName, table.concat(details.primaryKey, ", ")))
    opts.primaryKey = opts.primaryKey or pk
    return ORM.model(tableName, fields, opts)
end

---@return fun(tableName: string, fields: table<string, OrvexFieldType>, opts?: OrvexModelOpts): OrvexModel model
---@return fun(sql: string, params?: any[]): table[] raw
---@return fun(adapter?: OrvexAdapter): number migrate
---@return (fun(fn: fun(tx: OrvexTransaction), adapter?: OrvexAdapter): boolean, boolean, string?, OrvexDbError?)|(fun(adapter?: OrvexAdapter): OrvexTransaction) transaction
function ORM.unpack()
    return ORM.model, ORM.raw, ORM.migrate, ORM.transaction
end

OrvexORM = ORM
return ORM
