-- core/orm.lua

-- luacheck: read globals GetResourceMetadata

local ModelFactory  = OrvexModelFactory or require("core.model")
local Adapter       = OrvexAdapter or require("database.adapter")
local MySQLDriver   = OrvexMySQLDriver or require("database.mysql")
local OrvexDriverLib = OrvexDriver or require("database.driver")
local Transaction   = OrvexTransaction or require("core.transaction")
local Cache         = OrvexCache or require("utils.cache")
local Migration     = OrvexMigration or require("core.migration")
local Logger        = OrvexLogger or require("utils.logger")
local Helpers       = OrvexHelpers or require("utils.helpers")
local BoundValues   = OrvexBoundValues or require("utils.bound_values")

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

---@type OrvexAdapter
local defaultAdapter = Adapter.new(MySQLDriver.new())

--- Bridge to the driver bundled in orvexorm, for ORM.ready(). The default adapter keeps
--- the 1.x AutoDriver until the switch (plan J9); Adapter.new(OrvexDriver.new()) opts in.
local bridgeDriver = OrvexDriverLib.new()

---@type OrvexCache
local globalCache = Cache.new({ ttl = 60, enabled = false })

--- Operator condition for a table-form where:
--- `User.findAll({ money = ORM.op(">", 1000) })`. Only values built here
--- are read as operators; any other table value raises, so data shaped
--- like `{ "LIKE", "%" }` (e.g. a client's net-event argument) can never
--- turn an equality into another comparison.
ORM.op = Helpers.op

--- Escapes `%`, `_` and `\` so client text matches literally in a LIKE
--- pattern: `whereLike("name", "%" .. ORM.escapeLike(search) .. "%")`.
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
    local adapter = opts.adapter or defaultAdapter
    local cache = opts.cache or globalCache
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
--- whether a failed commit still applied some queries, then the cause.
---@param adapterOrFn fun(tx: OrvexTransaction)
---@param adapter? OrvexAdapter
---@return boolean success
---@return boolean partiallyCommitted
---@return string? cause
---@overload fun(adapter?: OrvexAdapter): OrvexTransaction
function ORM.transaction(adapterOrFn, adapter)
    if type(adapterOrFn) == "function" then
        local tx = Transaction.new(adapter or defaultAdapter, globalCache)
        adapterOrFn(tx)
        return tx:commit()
    end

    return Transaction.new(adapterOrFn or defaultAdapter, globalCache)
end

---@param opts? { ttl?: number }
function ORM.enableCache(opts)
    opts = opts or {}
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
    defaultAdapter = adapter
end

--- Runs a raw statement, then invalidates what it may have written even
--- when the driver raises: the server may have applied it before the error.
--- Params must be strings, booleans or finite numbers, without nil holes.
---@param method "execute"|"scalar"
---@param sql string
---@param params any[]
---@return any
local function runRaw(method, sql, params)
    BoundValues.ensureBindableParams(params, method == "execute" and "ORM.raw()" or "ORM.rawExec()")
    Logger.query(sql, params)
    local ok, result = pcall(defaultAdapter[method], defaultAdapter, sql, params)
    Transaction.invalidateWritten(globalCache, sql, defaultAdapter.dialect)
    if not ok then error(result, 0) end
    return result
end

--- Raw SQL bypasses the models, so a write invalidates the shared cache
--- for the table it names, or flushes it when the table cannot be told.
---@param sql string
---@param params? any[]
---@return table[] rows
function ORM.raw(sql, params)
    return runRaw("execute", sql, params or {}) or {}
end

--- See `ORM.raw` for the cache invalidation.
---@param sql string
---@param params? any[]
---@return any
function ORM.rawExec(sql, params)
    return runRaw("scalar", sql, params or {})
end

--- Waits until the bundled driver reaches the database (boot wait), checks that its
--- dialect matches the connection string, and caches its info. Call it in a thread
--- before the first query or migration. Raises a typed error (CONNECT_TIMEOUT,
--- AUTH_FAILED, CONFIG_INVALID...) when the database is not usable.
--- Until the switch (plan J9) the server variant (MariaDB 10.4...) is only known after
--- ORM.ready(), and only by the default adapter when it runs on the bundled driver
--- (ORM.setAdapter(OrvexAdapter.new(OrvexDriver.new()))): the 1.x AutoDriver may reach
--- another server (mysql_connection_string), and other adapters call useServer themselves.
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

--- Value written as binary (BLOB / bytea): raw bytes do not survive the FiveM bridge.
--- Until the 2.0 switch (J9) only the bundled driver accepts it
--- (ORM.setAdapter(OrvexAdapter.new(OrvexDriver.new()))); the AutoDriver refuses it.
ORM.binary = OrvexDriverLib.binary

---@param enabled boolean
function ORM.debug(enabled)
    Logger.setEnabled(enabled)
end

---@type OrvexMigration[]
local registeredMigrations = {}

---@param migrations OrvexMigration[]
function ORM.migrations(migrations)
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
    return runMigrations(Migration.migrate, adapter or defaultAdapter)
end

---@param adapter? OrvexAdapter
---@return number count
function ORM.rollback(adapter)
    return runMigrations(Migration.rollback, adapter or defaultAdapter)
end

---@return OrvexSchemaBuilder
function ORM.schema()
    return Migration.SchemaBuilder.new()
end

---@param fn fun(orm: OrvexORM)
function ORM.seed(fn)
    Logger.info("Running seed...")
    fn(ORM)
    Logger.info("Seed complete.")
end

-- ─── MySQL type -> OrvexFieldType mapping ─────────────────────────

local mysqlTypeMap = {
    int       = "number",
    bigint    = "number",
    tinyint   = "number",
    smallint  = "number",
    mediumint = "number",
    float     = "float",
    double    = "float",
    decimal   = "float",
    varchar   = "string",
    char      = "string",
    text      = "string",
    tinytext  = "string",
    mediumtext = "string",
    longtext  = "string",
    enum      = "string",
    set       = "string",
    date      = "date",
    datetime  = "datetime",
    timestamp = "timestamp",
    time      = "string",
    year      = "string",
    json      = "json",
    blob      = "string",
    tinyblob  = "string",
    mediumblob = "string",
    longblob  = "string",
    boolean   = "boolean",
    bool      = "boolean",
    bit       = "boolean",
}

---@param mysqlType string
---@return string baseType
local function parseBaseType(mysqlType)
    local base = mysqlType:lower():match("^(%a+)")
    return base or "string"
end

---@param tableName string
---@param adapter? OrvexAdapter
---@return table<string, OrvexFieldType> fields
---@return string primaryKey
function ORM.introspect(tableName, adapter)
    adapter = adapter or defaultAdapter
    Helpers.assertSafeIdentifier(tableName)
    local sql = "DESCRIBE `" .. tableName .. "`"
    Logger.query(sql, {})
    local rows = adapter:execute(sql, {})
    Helpers.ensure(rows and #rows > 0, ("Table '%s' not found or empty"):format(tableName))

    local fields = {}
    local pk = "id"

    for _, row in ipairs(rows) do
        local fieldName = row.Field
        local fieldType = row.Type
        local key = row.Key

        local baseType = parseBaseType(fieldType)
        local orvexType = mysqlTypeMap[baseType] or "string"

        -- tinyint(1) is typically used as boolean in MySQL
        if baseType == "tinyint" and fieldType:match("%(1%)") then
            orvexType = "boolean"
        end

        fields[fieldName] = orvexType

        if key == "PRI" then
            pk = fieldName
        end
    end

    return fields, pk
end

---@param tableName string
---@param opts? OrvexModelOpts
---@return OrvexModel
function ORM.fromTable(tableName, opts)
    -- Copy: the detected primary key must not leak into the caller's opts.
    opts = Helpers.shallowCopy(opts or {})
    local adapter = opts.adapter or defaultAdapter
    local fields, pk = ORM.introspect(tableName, adapter)
    opts.primaryKey = opts.primaryKey or pk
    return ORM.model(tableName, fields, opts)
end

---@return fun(tableName: string, fields: table<string, OrvexFieldType>, opts?: OrvexModelOpts): OrvexModel model
---@return fun(sql: string, params?: any[]): table[] raw
---@return fun(adapter?: OrvexAdapter): number migrate
---@return (fun(fn: fun(tx: OrvexTransaction), adapter?: OrvexAdapter): boolean)|(fun(adapter?: OrvexAdapter): OrvexTransaction) transaction
function ORM.unpack()
    return ORM.model, ORM.raw, ORM.migrate, ORM.transaction
end

OrvexORM = ORM
return ORM
