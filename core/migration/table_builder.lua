-- core/migration/table_builder.lua
-- TableBuilder: the columns, indexes and foreign keys declared inside
-- schema:create() and schema:table().

local Helpers = OrvexHelpers or require("utils.helpers")
local Columns = OrvexMigrationColumns or require("core.migration.columns")
local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure

local isVarcharLength        = Columns.isVarcharLength
local VARCHAR_LENGTH_MESSAGE = Columns.VARCHAR_LENGTH_MESSAGE

local VALID_FK_ACTIONS = { CASCADE = true, RESTRICT = true, ["SET NULL"] = true, ["NO ACTION"] = true, ["SET DEFAULT"] = true }

---@class OrvexColumnSQL
---@field name string
---@field sql string
---@field primary? boolean

---@class OrvexTableBuilder
---@field private _columns OrvexColumnSQL[]
---@field private _dropColumns string[]
---@field private _renames { from: string, to: string }[]
---@field private _indexes { name: string, columns: string[], unique: boolean }[]
---@field private _foreignKeys { column: string, refTable: string, refColumn: string, onDelete?: string, onUpdate?: string }[]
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

--- Appends a column whose SQL is "`name` <definition>".
---@param self OrvexTableBuilder
---@param name string already validated
---@param definition string
---@param primary? boolean
---@return OrvexTableBuilder
local function pushColumn(self, name, definition, primary)
    self._columns[#self._columns + 1] = {
        name    = name,
        primary = primary,
        sql     = ("`%s` %s"):format(name, definition),
    }
    return self
end

--- Validates `name`, then appends its column.
---@param self OrvexTableBuilder
---@param name string
---@param definition string
---@return OrvexTableBuilder
local function addColumn(self, name, definition)
    assertId(name)
    return pushColumn(self, name, definition)
end

-- ─── Column types ───────────────────────────────────────────────────

---@param name string
---@param length? number
---@return OrvexTableBuilder
function TableBuilder:string(name, length)
    assertId(name)
    ensure(not length or isVarcharLength(length), VARCHAR_LENGTH_MESSAGE)
    local colType = length and ("VARCHAR(%d)"):format(length) or "VARCHAR(255)"
    return pushColumn(self, name, colType .. " NULL DEFAULT NULL")
end

---@class OrvexIntegerOpts
---@field unsigned? boolean required for a foreign key to t:id() (INT UNSIGNED)

---@param self OrvexTableBuilder
---@param name string
---@param sqlType "INT"|"BIGINT"
---@param opts? OrvexIntegerOpts
local function addInteger(self, name, sqlType, opts)
    local unsigned = opts and opts.unsigned and " UNSIGNED" or ""
    return addColumn(self, name, ("%s%s NULL DEFAULT NULL"):format(sqlType, unsigned))
end

---@param name string
---@param opts? OrvexIntegerOpts
---@return OrvexTableBuilder
function TableBuilder:integer(name, opts)
    return addInteger(self, name, "INT", opts)
end

---@param name string
---@param opts? OrvexIntegerOpts
---@return OrvexTableBuilder
function TableBuilder:bigInteger(name, opts)
    return addInteger(self, name, "BIGINT", opts)
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:boolean(name)
    return addColumn(self, name, "TINYINT(1) NULL DEFAULT 0")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:text(name)
    return addColumn(self, name, "TEXT NULL")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:json(name)
    return addColumn(self, name, "JSON NULL")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:float(name)
    return addColumn(self, name, "FLOAT NULL DEFAULT NULL")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:double(name)
    return addColumn(self, name, "DOUBLE NULL DEFAULT NULL")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:date(name)
    return addColumn(self, name, "DATE NULL DEFAULT NULL")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:datetime(name)
    return addColumn(self, name, "DATETIME NULL DEFAULT NULL")
end

---@param name string
---@return OrvexTableBuilder
function TableBuilder:timestamp(name)
    return addColumn(self, name, "TIMESTAMP NULL DEFAULT CURRENT_TIMESTAMP")
end

---@param name? string
---@return OrvexTableBuilder
function TableBuilder:id(name)
    name = name or "id"
    assertId(name)
    return pushColumn(self, name, "INT UNSIGNED NOT NULL AUTO_INCREMENT", true)
end

---@param name string
---@param length? number
---@return OrvexTableBuilder
function TableBuilder:primaryString(name, length)
    length = length or 60
    assertId(name)
    ensure(isVarcharLength(length), VARCHAR_LENGTH_MESSAGE)
    return pushColumn(self, name, ("VARCHAR(%d) NOT NULL"):format(length), true)
end

---@param name string
---@param values string[]
---@return OrvexTableBuilder
function TableBuilder:enum(name, values)
    assertId(name)
    ensure(type(values) == "table" and #values > 0, "enum requires at least one value")
    local quoted = {}
    for _, v in ipairs(values) do
        quoted[#quoted + 1] = Helpers.quoteLiteral(v)
    end
    return pushColumn(self, name, ("ENUM(%s) NULL DEFAULT NULL"):format(table.concat(quoted, ", ")))
end

---@return OrvexTableBuilder
function TableBuilder:softDeletes()
    return pushColumn(self, "deleted_at", "DATETIME NULL DEFAULT NULL")
end

--- No CURRENT_TIMESTAMP default or ON UPDATE: MySQL would fill them in the
--- session time zone, while the ORM stamps them in UTC (Helpers.nowUtc),
--- and one table would mix both clocks.
---@return OrvexTableBuilder
function TableBuilder:timestamps()
    pushColumn(self, "created_at", "DATETIME NULL DEFAULT NULL")
    return pushColumn(self, "updated_at", "DATETIME NULL DEFAULT NULL")
end

-- ─── Indexes and foreign keys ───────────────────────────────────────

---@param self OrvexTableBuilder
---@param columns string|string[]
---@param indexName? string
---@param prefix string default name prefix
---@param unique boolean
---@return OrvexTableBuilder
local function addIndex(self, columns, indexName, prefix, unique)
    if type(columns) == "string" then columns = { columns } end
    indexName = indexName or (prefix .. table.concat(columns, "_"))
    assertId(indexName)
    for _, column in ipairs(columns) do assertId(column) end
    self._indexes[#self._indexes + 1] = {
        name = indexName,
        columns = columns,
        unique = unique,
    }
    return self
end

---@param columns string|string[]
---@param indexName? string
---@return OrvexTableBuilder
function TableBuilder:unique(columns, indexName)
    return addIndex(self, columns, indexName, "uq_", true)
end

---@param columns string|string[]
---@param indexName? string
---@return OrvexTableBuilder
function TableBuilder:index(columns, indexName)
    return addIndex(self, columns, indexName, "idx_", false)
end

---@param column string
---@param refTable string
---@param refColumn string
---@param opts? { onDelete?: string, onUpdate?: string }
---@return OrvexTableBuilder
function TableBuilder:foreignKey(column, refTable, refColumn, opts)
    opts = opts or {}
    assertId(column)
    assertId(refTable)
    assertId(refColumn)
    local onDelete = (opts.onDelete or "CASCADE"):upper()
    local onUpdate = (opts.onUpdate or "CASCADE"):upper()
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
