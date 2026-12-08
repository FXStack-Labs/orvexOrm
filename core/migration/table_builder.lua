-- core/migration/table_builder.lua
-- TableBuilder: the columns, indexes and foreign keys declared inside
-- schema:create() and schema:table(). It only records descriptions
-- (OrvexColumnSpec, OrvexIndexSpec, OrvexForeignKeySpec): the dialect of the
-- schema builder turns them into SQL (plan 2.0 J8).

local Helpers = OrvexHelpers or require("utils.helpers")
local Columns = OrvexMigrationColumns or require("core.migration.columns")
local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure

local isVarcharLength        = Columns.isVarcharLength
local VARCHAR_LENGTH_MESSAGE = Columns.VARCHAR_LENGTH_MESSAGE

local VALID_FK_ACTIONS = { CASCADE = true, RESTRICT = true, ["SET NULL"] = true, ["NO ACTION"] = true, ["SET DEFAULT"] = true }
local DEFAULT_PRIMARY_STRING_LENGTH = 60

---@class OrvexTableBuilder
---@field _columns OrvexColumnSpec[] in declaration order
---@field _dropColumns string[]
---@field _renames { from: string, to: string }[]
---@field _indexes OrvexIndexSpec[]
---@field _foreignKeys OrvexForeignKeySpec[]
local TableBuilder = {}
TableBuilder.__index = TableBuilder

function TableBuilder.new()
    return setmetatable({
        _columns     = {},
        _dropColumns = {},
        _renames     = {},
        _indexes     = {},
        _foreignKeys = {},
    }, TableBuilder)
end

--- Validates the name of `spec`, then appends it.
---@param self OrvexTableBuilder
---@param spec OrvexColumnSpec
---@return OrvexTableBuilder
local function addColumn(self, spec)
    assertId(spec.name)
    self._columns[#self._columns + 1] = spec
    return self
end

--- Raises unless `opts` is nil, false (`cond and { ... }`) or a table.
---@param opts any
---@param method string
local function ensureOptions(opts, method)
    ensure(not opts or type(opts) == "table",
        ("[OrvexORM] %s: opts must be a table, got %s"):format(method, type(opts)))
end

---@param opts any
---@param key string
---@param method string
---@return boolean|nil
local function booleanOption(opts, key, method)
    ensureOptions(opts, method)
    if not opts or opts[key] == nil then return nil end
    ensure(type(opts[key]) == "boolean", ("%s must be a boolean, got %s"):format(key, type(opts[key])))
    return opts[key]
end

-- ─── Column types ───────────────────────────────────────────────────

---@class OrvexStringOpts
---@field caseSensitive? boolean compared with its case: utf8mb4_bin on MySQL, no LOWER() on PostgreSQL

---@param name string
---@param length? number 255 by default
---@param opts? OrvexStringOpts
---@return OrvexTableBuilder
function TableBuilder:string(name, length, opts)
    ensure(not length or isVarcharLength(length), VARCHAR_LENGTH_MESSAGE)
    return addColumn(self, { name = name, type = "string", length = length,
        caseSensitive = booleanOption(opts, "caseSensitive", "t:string") })
end

---@class OrvexIntegerOpts
---@field unsigned? boolean required for a foreign key to t:id() (INT UNSIGNED)

---@param name string
---@param opts? OrvexIntegerOpts
---@return OrvexTableBuilder
function TableBuilder:integer(name, opts)
    ensureOptions(opts, "t:integer")
    return addColumn(self, { name = name, type = "integer", unsigned = opts and opts.unsigned and true or nil })
end

---@param name string
---@param opts? OrvexIntegerOpts
---@return OrvexTableBuilder
function TableBuilder:bigInteger(name, opts)
    ensureOptions(opts, "t:bigInteger")
    return addColumn(self, { name = name, type = "bigInteger", unsigned = opts and opts.unsigned and true or nil })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:boolean(name)
    return addColumn(self, { name = name, type = "boolean", default = false })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:text(name)
    return addColumn(self, { name = name, type = "text" })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:json(name)
    return addColumn(self, { name = name, type = "json" })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:float(name)
    return addColumn(self, { name = name, type = "float" })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:double(name)
    return addColumn(self, { name = name, type = "double" })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:date(name)
    return addColumn(self, { name = name, type = "date" })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:datetime(name)
    return addColumn(self, { name = name, type = "datetime" })
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:timestamp(name)
    return addColumn(self, { name = name, type = "timestamp", default = { expression = "CURRENT_TIMESTAMP" } })
end

--- Binary column: BLOB on MySQL / MariaDB, BYTEA on PostgreSQL. Write it with ORM.binary().
---@param name string
---@return OrvexTableBuilder
function TableBuilder:binary(name)
    return addColumn(self, { name = name, type = "binary" })
end

--- Unsigned auto-increment primary key: INT UNSIGNED AUTO_INCREMENT on MySQL,
--- INTEGER GENERATED BY DEFAULT AS IDENTITY on PostgreSQL.
---@param name? string
---@return OrvexTableBuilder
function TableBuilder:id(name)
    return addColumn(self, { name = name or "id", type = "increments" })
end

---@param name string
---@param length? number 60 by default
---@return OrvexTableBuilder
function TableBuilder:primaryString(name, length)
    length = length or DEFAULT_PRIMARY_STRING_LENGTH
    ensure(isVarcharLength(length), VARCHAR_LENGTH_MESSAGE)
    return addColumn(self, { name = name, type = "string", length = length, primary = true })
end

--- ENUM on MySQL / MariaDB; VARCHAR with a CHECK (col IN (...)) on PostgreSQL, which
--- compares its values with their case.
---@param name string
---@param values string[]
---@return OrvexTableBuilder
function TableBuilder:enum(name, values)
    ensure(type(values) == "table" and #values > 0, "enum requires at least one value")
    -- The dialects read the values with ipairs: those after a nil would be dropped.
    ensure(not Helpers.hasArrayHole(values),
        ("[OrvexORM] enum('%s'): the values have a nil hole"):format(tostring(name)))
    return addColumn(self, { name = name, type = "enum", enumValues = values })
end

---@return OrvexTableBuilder
function TableBuilder:softDeletes()
    return addColumn(self, { name = "deleted_at", type = "datetime" })
end

--- No CURRENT_TIMESTAMP default or ON UPDATE: the server would fill them in the
--- session time zone, while the ORM stamps them in UTC (Helpers.nowUtc),
--- and one table would mix both clocks.
---@return OrvexTableBuilder
function TableBuilder:timestamps()
    addColumn(self, { name = "created_at", type = "datetime" })
    return addColumn(self, { name = "updated_at", type = "datetime" })
end

-- ─── Indexes and foreign keys ───────────────────────────────────────

---@class OrvexIndexOpts
---@field caseSensitive? boolean PostgreSQL: index the plain column, without LOWER()

---@param self OrvexTableBuilder
---@param columns string|string[]
---@param indexName? string the dialect names it when nil
---@param unique boolean
---@param opts? OrvexIndexOpts
---@return OrvexTableBuilder
local function addIndex(self, columns, indexName, unique, opts)
    local method = unique and "t:unique" or "t:index"
    if type(columns) == "string" then columns = { columns } end
    ensure(type(columns) == "table" and #columns > 0, "an index needs at least one column")
    -- The dialects read the columns with ipairs: those after a nil would be dropped.
    ensure(not Helpers.hasArrayHole(columns), ("[OrvexORM] %s: the index columns have a nil hole"):format(method))
    if indexName ~= nil then assertId(indexName) end
    for _, column in ipairs(columns) do assertId(column) end
    self._indexes[#self._indexes + 1] = {
        name = indexName,
        columns = columns,
        unique = unique,
        caseSensitive = booleanOption(opts, "caseSensitive", method),
    }
    return self
end

--- Unique index, named uq_<cols> on MySQL and <table>_<cols>_key on PostgreSQL by default.
---@param columns string|string[]
---@param indexName? string
---@param opts? OrvexIndexOpts
---@return OrvexTableBuilder
function TableBuilder:unique(columns, indexName, opts)
    return addIndex(self, columns, indexName, true, opts)
end

--- Index, named idx_<cols> on MySQL and <table>_<cols>_idx on PostgreSQL by default.
---@param columns string|string[]
---@param indexName? string
---@param opts? OrvexIndexOpts
---@return OrvexTableBuilder
function TableBuilder:index(columns, indexName, opts)
    return addIndex(self, columns, indexName, false, opts)
end

---@param column string
---@param refTable string
---@param refColumn string
---@param opts? { onDelete?: string, onUpdate?: string }
---@return OrvexTableBuilder
function TableBuilder:foreignKey(column, refTable, refColumn, opts)
    ensureOptions(opts, "t:foreignKey")
    opts = opts or {}
    assertId(column)
    assertId(refTable)
    assertId(refColumn)
    local onDelete = opts.onDelete or "CASCADE"
    local onUpdate = opts.onUpdate or "CASCADE"
    ensure(type(onDelete) == "string", ("[OrvexORM] t:foreignKey: onDelete must be a string, got %s"):format(type(onDelete)))
    ensure(type(onUpdate) == "string", ("[OrvexORM] t:foreignKey: onUpdate must be a string, got %s"):format(type(onUpdate)))
    onDelete, onUpdate = onDelete:upper(), onUpdate:upper()
    ensure(VALID_FK_ACTIONS[onDelete], ("Invalid ON DELETE action: '%s'"):format(onDelete))
    ensure(VALID_FK_ACTIONS[onUpdate], ("Invalid ON UPDATE action: '%s'"):format(onUpdate))
    self._foreignKeys[#self._foreignKeys + 1] = {
        column    = column,
        refTable  = refTable,
        refColumn = refColumn,
        onDelete  = onDelete,
        onUpdate  = onUpdate,
    }
    return self
end

-- ─── Column changes (schema:table() only) ───────────────────────────

---@param name string
---@return OrvexTableBuilder
function TableBuilder:dropColumn(name)
    assertId(name)
    self._dropColumns[#self._dropColumns + 1] = name
    return self
end

---@param from string
---@param to string
---@return OrvexTableBuilder
function TableBuilder:renameColumn(from, to)
    assertId(from)
    assertId(to)
    self._renames[#self._renames + 1] = { from = from, to = to }
    return self
end

OrvexMigrationTableBuilder = TableBuilder
return TableBuilder
