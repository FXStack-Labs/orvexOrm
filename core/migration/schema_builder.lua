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

---@class OrvexSchemaBuilder
---@field private _statements OrvexSchemaStatement[] in call order
---@field private _dialect OrvexDialect
---@field private _columnInfo? fun(tableName: string): OrvexColumnInfo[]
local SchemaBuilder = {}
SchemaBuilder.__index = SchemaBuilder

--- Builder of the statements of one step, in `dialect` (MySQL by default; ORM.schema()
--- and the migration runner give the adapter's).
---@param dialect? OrvexDialect|string
---@param opts? OrvexSchemaBuilderOpts
---@return OrvexSchemaBuilder
function SchemaBuilder.new(dialect, opts)
    return setmetatable({
        _statements = {},
        _dialect = Dialect.resolve(dialect),
        _columnInfo = opts and opts.columnInfo,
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

---@param callback fun(table: OrvexTableBuilder)
---@return OrvexTableBuilder
local function buildTable(callback)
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
    local tb = buildTable(callback)
    ensureSinglePrimary(tableName, tb)
    self:_pushAll(self._dialect:createTable(tableName, tb._columns, tb._indexes, tb._foreignKeys))
end

---@param tableName string
function SchemaBuilder:drop(tableName)
    assertId(tableName)
    self:_push(self._dialect:dropTable(tableName, false))
end

---@param tableName string
function SchemaBuilder:dropIfExists(tableName)
    assertId(tableName)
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

--- Types and primary key of the existing columns, renames applied, for a dialect that
--- indexes string columns on LOWER() (OrvexPostgresAlterOps.columnTypes / primaryKey).
---@param self OrvexSchemaBuilder
---@param tableName string
---@param tb OrvexTableBuilder
---@return table<string, string>|nil columnTypes
---@return string[]|nil primaryKey
local function existingColumnTypes(self, tableName, tb)
    if not (self._columnInfo and self._dialect.capabilities.loweredStringIndexes and indexesExistingColumns(tb)) then
        return nil, nil
    end
    local types, primaryKey = {}, {}
    for _, info in ipairs(self._columnInfo(tableName) or {}) do
        types[info.name] = info.type
        if info.primary then primaryKey[#primaryKey + 1] = info.name end
    end
    for _, rename in ipairs(tb._renames) do types[rename.to] = types[rename.from] end
    return types, primaryKey
end

---@param tableName string
---@param callback fun(table: OrvexTableBuilder)
function SchemaBuilder:table(tableName, callback)
    assertId(tableName)
    local tb = buildTable(callback)
    local columnTypes, primaryKey = existingColumnTypes(self, tableName, tb)
    self:_pushAll(self._dialect:alterTable(tableName, {
        addColumns = tb._columns,
        dropColumns = tb._dropColumns,
        renames = tb._renames,
        indexes = tb._indexes,
        foreignKeys = tb._foreignKeys,
        columnTypes = columnTypes,
        primaryKey = primaryKey,
    }))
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
