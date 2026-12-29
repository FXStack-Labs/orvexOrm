-- core/migration/columns.lua
-- Column descriptions of Model.sync(): each model field becomes an OrvexColumnSpec,
-- which the adapter's dialect turns into its CREATE TABLE (plan 2.0 J8).

local Helpers = OrvexHelpers or require("utils.helpers")
local Dialect = OrvexDialect or require("database.dialect")
local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure

---@alias OrvexColumnDef { type: string, length?: number, nullable?: boolean, default?: any, primary?: boolean, unique?: boolean, autoIncrement?: boolean, unsigned?: boolean }

--- Column type (OrvexColumnSpec) of each model field type. `exact_string` is a `string`
--- column declared caseSensitive; an unknown type falls back to `text`.
---@type table<string, string>
local FIELD_COLUMN_TYPES = {
    string       = "string",
    exact_string = "string",
    number       = "integer",
    float        = "double",
    boolean      = "boolean",
    json         = "json",
    auto         = "text",
    date         = "date",
    datetime     = "datetime",
    timestamp    = "timestamp",
}
local FALLBACK_COLUMN_TYPE = "text"

--- VARCHAR length accepted by MySQL (the smallest of the dialects' limits).
local MAX_VARCHAR_LENGTH = 65535
local VARCHAR_LENGTH_MESSAGE = "VARCHAR length must be an integer between 1 and 65535"

---@param length any
---@return boolean
local function isVarcharLength(length)
    return type(length) == "number" and length % 1 == 0 and length >= 1 and length <= MAX_VARCHAR_LENGTH
end

-- ─── Field -> column description ────────────────────────────────────

---@param fieldType any
---@return OrvexColumnSpec base { type, caseSensitive? }
local function baseSpec(fieldType)
    return {
        type = FIELD_COLUMN_TYPES[fieldType] or FALLBACK_COLUMN_TYPE,
        caseSensitive = fieldType == "exact_string" or nil,
    }
end

--- Column description of one model field. Only `isPrimaryKey` makes the column part of
--- the primary key: `primary = true` in a definition only makes it NOT NULL, as in 1.x.
--- A `number` primary key given as a type name is auto-incremented.
---@param name string
---@param def string|OrvexColumnDef|any
---@param isPrimaryKey? boolean
---@return OrvexColumnSpec
local function fieldSpec(name, def, isPrimaryKey)
    assertId(name)
    local spec = baseSpec(type(def) == "table" and def.type or def)
    spec.name = name
    spec.primary = isPrimaryKey or nil
    if type(def) ~= "table" then
        spec.nullable = not isPrimaryKey
        spec.autoIncrement = (isPrimaryKey and def == "number") or nil
        return spec
    end
    if def.length and spec.type == "string" then
        ensure(isVarcharLength(def.length), ("column '%s': %s"):format(name, VARCHAR_LENGTH_MESSAGE))
        spec.length = def.length
    end
    spec.nullable = def.nullable
    if spec.nullable == nil then spec.nullable = not (isPrimaryKey or def.primary) end
    spec.default, spec.unique = def.default, def.unique
    spec.autoIncrement, spec.unsigned = def.autoIncrement, def.unsigned
    return spec
end

--- Column descriptions of a model, primary key first when it is not declared (an
--- unsigned auto-increment column, like TableBuilder:id()), then the fields by name.
---@param fields table<string, OrvexFieldType|OrvexColumnDef>
---@param primaryKey string
---@return OrvexColumnSpec[]
local function modelSpecs(fields, primaryKey)
    assertId(primaryKey)
    local specs = {}
    if fields[primaryKey] == nil then specs[1] = { name = primaryKey, type = "increments" } end
    for _, name in ipairs(Helpers.sortedKeys(fields)) do
        specs[#specs + 1] = fieldSpec(name, fields[name], name == primaryKey)
    end
    return specs
end

-- ─── SQL through the dialect ────────────────────────────────────────

--- Definition of one model column in `dialect` (MySQL by default).
---@param name string
---@param def string|OrvexColumnDef
---@param isPrimaryKey? boolean
---@param dialect? OrvexDialect
---@return string sql
local function columnToSQL(name, def, isPrimaryKey, dialect)
    return Dialect.resolve(dialect):columnDefinition(fieldSpec(name, def, isPrimaryKey))
end

--- Statements of Model.sync() in `dialect` (MySQL by default): CREATE TABLE IF NOT
--- EXISTS, then on PostgreSQL the LOWER() indexes of its unique `string` columns.
---@param tableName string
---@param fields table<string, OrvexFieldType|OrvexColumnDef>
---@param primaryKey string
---@param dialect? OrvexDialect
---@param indexNames? OrvexIndexNames names the database already has (PostgreSQL)
---@return string[] statements
local function generateCreateSQL(tableName, fields, primaryKey, dialect, indexNames)
    assertId(tableName)
    return Dialect.resolve(dialect):createTable(tableName, modelSpecs(fields, primaryKey), nil, nil, indexNames)
end

---@class OrvexMigrationColumnsModule
local Columns = {
    FIELD_COLUMN_TYPES     = FIELD_COLUMN_TYPES,
    VARCHAR_LENGTH_MESSAGE = VARCHAR_LENGTH_MESSAGE,
    isVarcharLength        = isVarcharLength,
    fieldSpec              = fieldSpec,
    modelSpecs             = modelSpecs,
    columnToSQL            = columnToSQL,
    generateCreateSQL      = generateCreateSQL,
}

OrvexMigrationColumns = Columns
return Columns
