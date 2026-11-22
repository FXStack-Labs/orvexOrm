-- core/introspect.lua
-- ORM.introspect: the columns of an existing table, read through the adapter's dialect
-- (information_schema, the table name bound; plan 2.0 J8) and mapped to model field
-- types. A composite primary key is reported. On PostgreSQL, a `string` column under a
-- plain unique index compares with case (ADR 0007): it is read as `exact_string`, so the
-- model compares it like its index does (a caseSensitive column, which MySQL reads back
-- through its utf8mb4_bin collation), and it is listed in details.caseSensitiveUnique.

local Helpers = OrvexHelpers or require("utils.helpers")
local Logger  = OrvexLogger or require("utils.logger")
local Dialect = OrvexDialect or require("database.dialect")
local Step    = OrvexMigrationStep or require("core.migration.step")

---@class OrvexIntrospection
---@field columns OrvexColumnInfo[] the normalized columns, in table order
---@field primaryKey string[] the primary key columns, in table column order
---@field compositeKey boolean the primary key has more than one column
---@field caseSensitiveUnique string[] PostgreSQL: string columns under a plain unique index, read as exact_string

---@class OrvexIntrospectModule
local Introspect = {}

--- Model field type of each logical column type (OrvexColumnInfo.type). Anything else
--- (time, year, uuid, set, enum, text, binary...) is read as a string.
---@type table<string, OrvexFieldType>
local FIELD_TYPES = {
    integer = "number", bigInteger = "number",
    float = "float", double = "float", decimal = "float",
    boolean = "boolean", json = "json",
    date = "date", datetime = "datetime", timestamp = "timestamp",
    string = "string",
}
local DEFAULT_PRIMARY_KEY = "id"
local CASE_SENSITIVE_UNIQUE = "%s.%s is under a plain unique index, which compares with case: read as exact_string "
    .. "(index LOWER(%s) instead for a case-insensitive column)"

--- A binary collation (utf8mb4_bin) compares with case: the column is an exact_string.
---@param info OrvexColumnInfo
---@return boolean
local function hasBinaryCollation(info)
    return type(info.collation) == "string" and info.collation:lower():match("_bin$") ~= nil
end

---@param info OrvexColumnInfo
---@return OrvexFieldType
function Introspect.fieldType(info)
    local fieldType = FIELD_TYPES[info.type] or "string"
    if fieldType == "string" and info.type == "string" and hasBinaryCollation(info) then return "exact_string" end
    return fieldType
end

--- String columns a plain unique index covers, on a dialect that lowers its indexes.
---@param adapter OrvexAdapter
---@param d OrvexDialect
---@param tableName string
---@return string[]
local function plainUniqueColumns(adapter, d, tableName)
    if not (d.capabilities.loweredStringIndexes and type(d.plainUniqueColumnsQuery) == "function") then return {} end
    local sql, params, read = d:plainUniqueColumnsQuery(tableName)
    Logger.query(sql, params)
    return read(adapter:execute(sql, params) or {})
end

--- Reads as exact_string the `string` columns a plain unique index covers: that index
--- compares with case, and a model comparing without case would find rows the index
--- tells apart. Logged at info level (ORM.introspect and ORM.fromTable call it at will).
---@param tableName string
---@param fields table<string, OrvexFieldType>
---@param columns string[]
---@return string[] reported
local function markCaseSensitive(tableName, fields, columns)
    local reported = {}
    for _, name in ipairs(columns) do
        if fields[name] == "string" then
            reported[#reported + 1] = name
            fields[name] = "exact_string"
            Logger.info(CASE_SENSITIVE_UNIQUE:format(tableName, name, name), { table = tableName, column = name })
        end
    end
    return reported
end

--- Fields, primary key and details of an existing table.
---@param tableName string
---@param adapter OrvexAdapter
---@return table<string, OrvexFieldType> fields
---@return string primaryKey the first primary key column, "id" when there is none
---@return OrvexIntrospection details
function Introspect.run(tableName, adapter)
    Helpers.assertSafeIdentifier(tableName)
    Step.ensureServerVariant(adapter)
    local d = adapter.dialect or Dialect.default()
    local sql, params, read = d:columnsQuery(tableName)
    Logger.query(sql, params)
    local columns = read(adapter:execute(sql, params) or {})
    Helpers.ensure(#columns > 0, ("Table '%s' not found or empty"):format(tableName))

    local fields, primaryKey = {}, {}
    for _, info in ipairs(columns) do
        fields[info.name] = Introspect.fieldType(info)
        if info.primary then primaryKey[#primaryKey + 1] = info.name end
    end
    local details = {
        columns = columns,
        primaryKey = primaryKey,
        compositeKey = #primaryKey > 1,
        caseSensitiveUnique = markCaseSensitive(tableName, fields, plainUniqueColumns(adapter, d, tableName)),
    }
    return fields, primaryKey[1] or DEFAULT_PRIMARY_KEY, details
end

OrvexIntrospect = Introspect
return Introspect
