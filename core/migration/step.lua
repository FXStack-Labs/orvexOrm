-- core/migration/step.lua
-- Runs one migration step (`up` or `down`) on an adapter, in its dialect (plan 2.0 J8):
--   * the server variant is asked before the DDL (MariaDB < 10.5.2 has no RENAME COLUMN),
--     from the info cached by ORM.ready() or by info() once a connection is open;
--   * the schema builder may read the existing columns of a table (LOWER() indexes on
--     PostgreSQL), before any statement of the step runs;
--   * on a dialect with transactional DDL (PostgreSQL) and an atomic driver, every
--     statement of the step goes in one batch: a failure applies none of them. MySQL
--     and MariaDB commit each DDL statement implicitly, so they run one by one.

local Logger   = OrvexLogger or require("utils.logger")
local Dialect  = OrvexDialect or require("database.dialect")
local Schema   = OrvexMigrationSchema or require("core.migration.schema_builder")
local Tracking = OrvexMigrationTracking or require("core.migration.tracking")

local SchemaBuilder = Schema.SchemaBuilder
local hasFullResult = Tracking.hasFullResult

---@class OrvexMigrationStepModule
local Step = {}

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

--- Gives the adapter the server variant its DDL depends on, once it is known. Adapters
--- without useServer, drivers without info() (1.x AutoDriver, doubles) and adapters that
--- know it are left as is; an info() without a flavor (no connection yet, no ping) leaves
--- the adapter as is too, so a variant without its engine is never installed.
---@param adapter OrvexAdapter
function Step.ensureServerVariant(adapter)
    local driver, dialect = adapter.driver, adapter.dialect
    if type(adapter.useServer) ~= "function" or type(dialect) ~= "table" or dialect.flavor ~= nil then return end
    if type(driver) ~= "table" or type(driver.info) ~= "function" then return end
    local info = serverInfo(driver)
    if type(info) == "table" and info.dialect ~= nil and info.flavor ~= nil then adapter:useServer(info) end
end

--- Reader of the existing columns of a table, through the adapter.
---@param adapter OrvexAdapter
---@param dialect OrvexDialect
---@return fun(tableName: string): OrvexColumnInfo[]
local function columnReader(adapter, dialect)
    return function(tableName)
        local sql, params, read = dialect:columnsQuery(tableName)
        Logger.query(sql, params)
        return read(adapter:execute(sql, params) or {})
    end
end

--- Statements of `step`, in the adapter's dialect.
---@param step fun(schema: OrvexSchemaBuilder)
---@param adapter OrvexAdapter
---@return OrvexSchemaStatement[]
function Step.build(step, adapter)
    local dialect = adapter.dialect or Dialect.default()
    local sb = SchemaBuilder.new(dialect, { columnInfo = columnReader(adapter, dialect) })
    step(sb)
    return sb:toSQL()
end

---@param statements OrvexSchemaStatement[]
---@return boolean
local function allStrings(statements)
    for _, statement in ipairs(statements) do
        if type(statement) ~= "string" then return false end
    end
    return true
end

--- Whether the step can run as one atomic batch on this adapter.
---@param adapter OrvexAdapter
---@param statements OrvexSchemaStatement[]
---@return boolean
local function atomic(adapter, statements)
    local dialect = adapter.dialect
    return #statements > 0 and type(dialect) == "table" and dialect.capabilities.transactionalDDL
        and type(adapter.transaction) == "function" and type(adapter.driver) == "table"
        and type(adapter.driver.transaction) == "function" and allStrings(statements)
end

---@param adapter OrvexAdapter
---@param statements string[]
local function runBatch(adapter, statements)
    local queries = {}
    for i, sql in ipairs(statements) do
        Logger.query(sql, {})
        queries[i] = { query = sql, values = {} }
    end
    local success, _, cause = adapter:transaction(queries)
    if not success then error(("statement failed, nothing was applied: %s"):format(tostring(cause)), 0) end
end

--- Runs one statement. A driver error is raised as is (its code tells a timeout); a 1.x
--- driver that swallows the error answers nil (oxmysql), which raises too.
---@param adapter OrvexAdapter
---@param sql string
local function runOne(adapter, sql)
    Logger.query(sql, {})
    local method = hasFullResult(adapter) and adapter.run or adapter.scalar
    if method(adapter, sql, {}) == nil then
        error(("statement failed (driver returned no result): %s"):format(sql), 0)
    end
end

--- Runs every statement of `step`. A statement that is a function is resolved when its
--- turn comes (it may read what the previous ones changed). `opts.transaction = false`
--- runs them one by one on PostgreSQL too (CREATE INDEX CONCURRENTLY, VACUUM).
---@param step fun(schema: OrvexSchemaBuilder)
---@param adapter OrvexAdapter
---@param opts? { transaction?: boolean }
function Step.run(step, adapter, opts)
    local statements = Step.build(step, adapter)
    local inTransaction = not (opts and opts.transaction == false)
    if inTransaction and atomic(adapter, statements) then return runBatch(adapter, statements) end
    for _, statement in ipairs(statements) do
        runOne(adapter, type(statement) == "function" and statement(adapter) or statement)
    end
end

OrvexMigrationStep = Step
return Step
