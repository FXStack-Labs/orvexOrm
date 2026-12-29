-- core/migration/schema_builder.lua
-- SchemaBuilder: the statements of a migration's up/down in the SQL of its dialect
-- (plan 2.0 J8). TableBuilder records column descriptions; the dialect renders them
-- as CREATE TABLE, ALTER TABLE, CREATE INDEX and DROP TABLE.
-- A statement is a string, or a function(adapter) -> string that the migration runner
-- calls when it gets there: the MySQL dialect returns one to rename a column on
-- MariaDB < 10.5.2, which has to read the column first (CHANGE COLUMN).

local Helpers      = OrvexHelpers or require("utils.helpers")
local Dialect      = OrvexDialect or require("database.dialect")
local Columns      = OrvexMigrationColumns or require("core.migration.columns")
local TableBuilder = OrvexMigrationTableBuilder or require("core.migration.table_builder")
local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure

---@alias OrvexSchemaStatement string|fun(adapter: OrvexAdapter): string

---@class OrvexSchemaBuilderOpts
---@field columnInfo? fun(tableName: string): OrvexColumnInfo[] columns of an existing table (the
--- migration runner reads them), so that an index on an existing `string` column is built on
--- LOWER() on PostgreSQL; without it, such an index stays on the plain column
---@field indexOwner? fun(name: string): OrvexIndexOwner|nil index that has a name in the database, so
--- that a default index name used by another table is not taken (PostgreSQL)

---@class OrvexSchemaBuilder
---@field private _statements OrvexSchemaStatement[] in call order
---@field private _dialect OrvexDialect
---@field private _columnInfo? fun(tableName: string): OrvexColumnInfo[]
---@field private _indexNames? OrvexIndexNames on a dialect whose index names are global to the schema
---@field private _declared table<string, OrvexDeclaredTable> tables this step's own calls changed
local SchemaBuilder = {}
SchemaBuilder.__index = SchemaBuilder

--- Builder of the statements of one step, in `dialect` (MySQL by default; ORM.schema()
--- and the migration runner give the adapter's).
---@param dialect? OrvexDialect|string
---@param opts? OrvexSchemaBuilderOpts
---@return OrvexSchemaBuilder
function SchemaBuilder.new(dialect, opts)
    local d = Dialect.resolve(dialect)
    return setmetatable({
        _statements = {},
        _dialect = d,
        _indexNames = d.newIndexNames and d:newIndexNames(opts and opts.indexOwner) or nil,
        _columnInfo = opts and opts.columnInfo,
        _declared = {},
    }, SchemaBuilder)
end

---@param statement OrvexSchemaStatement
function SchemaBuilder:_push(statement)
    self._statements[#self._statements + 1] = statement
end

---@param statements OrvexSchemaStatement[]
function SchemaBuilder:_pushAll(statements)
    for _, statement in ipairs(statements) do self:_push(statement) end
end

-- ─── Columns declared by the step itself ───────────────────────────
-- The database is read before any statement of the step runs: a column created or added
-- by an earlier create()/table() call of the same step is not there yet. Those calls are
-- kept and replayed over what the database says, so that an index on such a column still
-- uses LOWER() on PostgreSQL.

---@class OrvexDeclaredTable
---@field created boolean create() made it in this step: the database has nothing to tell
---@field calls OrvexTableBuilder[] the step's create()/table() calls on it, in order

---@param spec OrvexColumnSpec
---@return boolean
local function isPrimarySpec(spec)
    return spec.primary == true or spec.type == "increments" or spec.type == "bigIncrements"
end

--- Applies the columns one call adds, drops and renames to `types` / `primary`; a
--- caseSensitive string is no `string` for the LOWER() indexes.
---@param types table<string, string>
---@param primary table<string, boolean>
---@param tb OrvexTableBuilder
local function applyCall(types, primary, tb)
    for _, spec in ipairs(tb._columns) do
        types[spec.name] = spec.caseSensitive and "exact_string" or spec.type
        primary[spec.name] = isPrimarySpec(spec) or nil
    end
    for _, name in ipairs(tb._dropColumns) do types[name], primary[name] = nil, nil end
    for _, rename in ipairs(tb._renames) do
        types[rename.to], types[rename.from] = types[rename.from], nil
        primary[rename.to], primary[rename.from] = primary[rename.from], nil
    end
end

---@param method string
---@param tableName string
---@param callback fun(table: OrvexTableBuilder)
---@return OrvexTableBuilder
local function buildTable(method, tableName, callback)
    ensure(Helpers.isCallable(callback),
        ("[OrvexORM] schema:%s('%s', callback): callback must be a function"):format(method, tableName))
    local tb = TableBuilder.new()
    callback(tb)
    return tb
end

--- One primary column per create(): a composite key goes through schema:raw().
---@param tableName string
---@param tb OrvexTableBuilder
local function ensureSinglePrimary(tableName, tb)
    local primary
    for _, spec in ipairs(tb._columns) do
        if spec.primary or spec.type == "increments" or spec.type == "bigIncrements" then
            ensure(primary == nil, ("[OrvexORM] create('%s'): only one primary column is supported, got '%s' and '%s'")
                :format(tableName, tostring(primary), spec.name))
            primary = spec.name
        end
    end
end

---@param tableName string
---@param callback fun(table: OrvexTableBuilder)
function SchemaBuilder:create(tableName, callback)
    assertId(tableName)
    local tb = buildTable("create", tableName, callback)
    ensureSinglePrimary(tableName, tb)
    self:_pushAll(self._dialect:createTable(tableName, tb._columns, tb._indexes, tb._foreignKeys, self._indexNames))
    self._declared[tableName] = { created = true, calls = { tb } }
end

---@param tableName string
function SchemaBuilder:_forget(tableName)
    self._declared[tableName] = nil
    if self._indexNames then self._indexNames:dropTable(tableName) end
end

---@param tableName string
function SchemaBuilder:drop(tableName)
    assertId(tableName)
    self:_forget(tableName)
    self:_push(self._dialect:dropTable(tableName, false))
end

---@param tableName string
function SchemaBuilder:dropIfExists(tableName)
    assertId(tableName)
    self:_forget(tableName)
    self:_push(self._dialect:dropTable(tableName, true))
end

-- ─── table(): column types of the existing table ────────────────────

--- Whether an index of `tb` names a column the same call does not add.
---@param tb OrvexTableBuilder
---@return boolean
local function indexesExistingColumns(tb)
    local added = {}
    for _, spec in ipairs(tb._columns) do added[spec.name] = true end
    for _, index in ipairs(tb._indexes) do
        for _, column in ipairs(index.columns) do
            if not added[column] then return true end
        end
    end
    return false
end

--- Types and primary key of the columns the table has when this call runs: those read
--- from the database (unless create() made the table in this step), then the step's
--- earlier calls replayed, then the renames of this call. Only for a dialect that indexes
--- string columns on LOWER() (OrvexPostgresAlterOps.columnTypes / primaryKey).
---@param self OrvexSchemaBuilder
---@param tableName string
---@param tb OrvexTableBuilder
---@return table<string, string>|nil columnTypes
---@return string[]|nil primaryKey
local function existingColumnTypes(self, tableName, tb)
    local declared = self._declared[tableName]
    if not (self._dialect.capabilities.loweredStringIndexes and indexesExistingColumns(tb)) then return nil, nil end
    if not (self._columnInfo or declared) then return nil, nil end
    local types, primary = {}, {}
    if not (declared and declared.created) and self._columnInfo then
        for _, info in ipairs(self._columnInfo(tableName) or {}) do
            types[info.name] = info.type
            primary[info.name] = info.primary or nil
        end
    end
    for _, call in ipairs(declared and declared.calls or {}) do applyCall(types, primary, call) end
    for _, rename in ipairs(tb._renames) do
        types[rename.to] = types[rename.from]
        primary[rename.to], primary[rename.from] = primary[rename.from], nil
    end
    local primaryKey = {}
    for name in pairs(primary) do primaryKey[#primaryKey + 1] = name end
    table.sort(primaryKey)
    return types, primaryKey
end

---@param tableName string
---@param callback fun(table: OrvexTableBuilder)
function SchemaBuilder:table(tableName, callback)
    assertId(tableName)
    local tb = buildTable("table", tableName, callback)
    local columnTypes, primaryKey = existingColumnTypes(self, tableName, tb)
    self:_pushAll(self._dialect:alterTable(tableName, {
        addColumns = tb._columns,
        dropColumns = tb._dropColumns,
        renames = tb._renames,
        indexes = tb._indexes,
        foreignKeys = tb._foreignKeys,
        columnTypes = columnTypes,
        primaryKey = primaryKey,
        indexNames = self._indexNames,
    }))
    local declared = self._declared[tableName] or { created = false, calls = {} }
    declared.calls[#declared.calls + 1] = tb
    self._declared[tableName] = declared
end

-- ─── raw() ──────────────────────────────────────────────────────────

--- Raw SQL, run as is: a string, or a table of SQL per dialect
--- (`{ mysql = "...", postgres = "..." }`), where the key of the server variant
--- (`mariadb`) wins over the dialect's. A table without SQL for the dialect is refused.
---@param sql string|table<string, string>
function SchemaBuilder:raw(sql)
    if type(sql) == "string" then return self:_push(sql) end
    ensure(type(sql) == "table", ("[OrvexORM] schema:raw() takes a string or a table of SQL per dialect, got %s")
        :format(type(sql)))
    local d = self._dialect
    local chosen = (d.flavor and sql[d.flavor]) or sql[d.name]
    ensure(type(chosen) == "string", ("[OrvexORM] schema:raw() has no SQL for the %s dialect"):format(d.name))
    self:_push(chosen)
end

--- The statements, in call order: strings, and functions(adapter) the runner resolves.
---@return OrvexSchemaStatement[]
function SchemaBuilder:toSQL()
    return table.move(self._statements, 1, #self._statements, 1, {})
end

---@class OrvexMigrationSchemaModule
local Schema = {
    FIELD_COLUMN_TYPES = Columns.FIELD_COLUMN_TYPES,
    columnToSQL        = Columns.columnToSQL,
    generateCreateSQL  = Columns.generateCreateSQL,
    SchemaBuilder      = SchemaBuilder,
    TableBuilder       = TableBuilder,
}

OrvexMigrationSchema = Schema
return Schema
