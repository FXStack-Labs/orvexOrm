-- core/migration/step.lua
-- Runs one migration step (`up` or `down`) on an adapter, in its dialect (plan 2.0 J8):
--   * the server variant is asked before the DDL (MariaDB < 10.5.2 has no RENAME COLUMN),
--     from the info cached by ORM.ready() or by info() once a connection is open;
--   * the schema builder may read the existing columns of a table (LOWER() indexes on
--     PostgreSQL) and the owner of an index name, before any statement of the step runs;
--   * on a dialect with transactional DDL (PostgreSQL) and an atomic driver, every
--     statement of the step goes in one batch: a failure applies none of them. MySQL
--     and MariaDB commit each DDL statement implicitly, so they run one by one.

local Adapter  = OrvexAdapter or require("database.adapter")
local Dialect  = OrvexDialect or require("database.dialect")
local Schema   = OrvexMigrationSchema or require("core.migration.schema_builder")
local Tracking = OrvexMigrationTracking or require("core.migration.tracking")

local SchemaBuilder = Schema.SchemaBuilder
local hasFullResult = Tracking.hasFullResult

---@class OrvexMigrationStepModule
local Step = {}

--- Gives the adapter the server variant its DDL depends on (database/adapter.lua).
Step.ensureServerVariant = Adapter.ensureServerVariant

--- Reader of the existing columns of a table, through the adapter.
---@param adapter OrvexAdapter
---@param dialect OrvexDialect
---@return fun(tableName: string): OrvexColumnInfo[]
local function columnReader(adapter, dialect)
    return function(tableName)
        local sql, params, read = dialect:columnsQuery(tableName)
        return read(adapter:execute(sql, params) or {})
    end
end

--- Reader of the owner of an index name, on a dialect where index names are global to the
--- schema (PostgreSQL), nil on the others.
---@param adapter OrvexAdapter
---@param dialect OrvexDialect
---@return nil|fun(name: string): OrvexIndexOwner|nil
function Step.indexOwnerReader(adapter, dialect)
    if not dialect.indexOwnerQuery then return nil end
    return function(name)
        local sql, params, read = dialect:indexOwnerQuery(name)
        return read(adapter:execute(sql, params) or {})
    end
end

--- Statements of `step`, in the adapter's dialect.
---@param step fun(schema: OrvexSchemaBuilder)
---@param adapter OrvexAdapter
---@return OrvexSchemaStatement[]
function Step.build(step, adapter)
    local dialect = adapter.dialect or Dialect.default()
    local sb = SchemaBuilder.new(dialect, {
        columnInfo = columnReader(adapter, dialect),
        indexOwner = Step.indexOwnerReader(adapter, dialect),
    })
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
        queries[i] = { query = sql, values = {} }
    end
    local success, _, cause = adapter:transaction(queries)
    if not success then error(("statement failed, nothing was applied: %s"):format(tostring(cause)), 0) end
end

--- Runs one statement. A driver error is raised as is (its code tells a timeout); a custom
--- driver that swallows the error answers nil, which raises too.
---@param adapter OrvexAdapter
---@param sql string
local function runOne(adapter, sql)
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
