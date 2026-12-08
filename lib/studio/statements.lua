-- lib/studio/statements.lua
-- SQL of the Studio routes, in the dialect of the default adapter (plan 2.0 J11).
-- Identifiers pass the `^[%w_]+$` allowlist, then dialect:quoteId; column names must
-- also exist in the introspected table. Every value is bound, never spliced.

local Errors      = OrvexErrors or require("utils.errors")
local Helpers     = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local StudioJson  = OrvexStudioJson or require("lib.studio.json")
local Schema      = OrvexStudioSchema or require("lib.studio.schema")

local isArray = StudioJson.isArray

---@class OrvexStudioStatementsModule
local Statements = {}

local MAX_FILTER_VALUE_LENGTH = 512
local FILTER_OPERATORS = {
    ["="] = true, ["!="] = true, [">"] = true, ["<"] = true, [">="] = true, ["<="] = true, ["LIKE"] = true,
}
local EQUALITY_OPERATORS = { ["="] = true, ["!="] = true }
local NULL_FILTER_OPERATORS = { ["IS NULL"] = true, ["IS NOT NULL"] = true }
--- Logical column types compared as text without case (ADR 0007), like the MySQL
--- collations do for VARCHAR, CHAR and TEXT.
local TEXT_TYPES = { string = true, text = true }
--- Raw types of a `string` column that are not character data: PostgreSQL has no lower(uuid).
local NOT_CHARACTER_RAW_TYPES = { uuid = true }
--- Logical types that are neither sorted nor compared (=, <, >): PostgreSQL's json has no
--- ordering nor equality, and a binary value would be readable byte by byte through
--- repeated filters while the Studio only shows its size. LIKE still searches the text
--- of a JSON column; IS NULL works on every column.
local NOT_COMPARABLE_TYPES = { json = "JSON", binary = "Binary" }

local function validationError(message)
    error(Errors.new("VALIDATION_ERROR", message), 0)
end

-- ─── Identifiers ──────────────────────────────────────────────────

---@param name any
---@return boolean
function Statements.isSafeName(name)
    return type(name) == "string" and name:match("^[%w_]+$") ~= nil
end

--- The quoted table name; the allowlist stays in front of the dialect's quoting. On
--- PostgreSQL the name is qualified by the schema the introspection read it in: an
--- unqualified name resolves through search_path, where pg_catalog and pg_temp come first.
---@param d OrvexDialect
---@param tableInfo OrvexStudioTable
---@return string
function Statements.tableName(d, tableInfo)
    if not Statements.isSafeName(tableInfo.name) then validationError("Invalid table name") end
    local schema = tableInfo.schema
    if schema == nil then return d:quoteId(tableInfo.name) end
    if not Statements.isSafeName(schema) then validationError("Unsupported schema name") end
    return d:quoteId(schema) .. "." .. d:quoteId(tableInfo.name)
end

---@param d OrvexDialect
---@param column OrvexColumnInfo
---@return string
local function quoteColumn(d, column)
    if not Statements.isSafeName(column.name) then validationError(("Unsupported column name: %s"):format(column.name)) end
    return d:quoteId(column.name)
end

---@param map table
---@return string[]
local function sortedKeys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end
Statements.sortedKeys = sortedKeys

-- Only JSON scalars are bound: a table would let the driver expand it into a list.
-- JSON null decodes to nil, so NULL is written through the explicit `nulls` list.
local function requireScalar(value, label)
    if not BoundValues.isBindable(value) then validationError(label .. " must be a string, number or boolean") end
end

local function requireObject(value, message)
    if type(value) ~= "table" or (next(value) ~= nil and isArray(value)) then validationError(message) end
end

-- ─── Reads ────────────────────────────────────────────────────────

---@param column OrvexColumnInfo
---@param what string "sorted" or "compared"
local function requireComparable(column, what)
    local label = NOT_COMPARABLE_TYPES[column.type]
    if label then validationError(("%s column %s cannot be %s in the Studio"):format(label, column.name, what)) end
end

--- `=` / `!=` without case: a text column, not one whose raw type holds no characters.
---@param column OrvexColumnInfo
---@return boolean
local function foldsCase(column)
    local rawBase = tostring(column.rawType or ""):lower():match("^[%a ]+") or ""
    return TEXT_TYPES[column.type] == true and not NOT_CHARACTER_RAW_TYPES[rawBase]
end

---@param d OrvexDialect
---@param tableInfo OrvexStudioTable
---@param params table
---@return string clause " ORDER BY ...", or "" without a sort
function Statements.order(d, tableInfo, params)
    if not params.sort then return "" end
    local info = Schema.column(tableInfo, params.sort)
    requireComparable(info, "sorted")
    local column = quoteColumn(d, info)
    local direction = params.dir == "desc" and "DESC" or "ASC"
    return " ORDER BY " .. column .. " " .. direction .. d:orderNulls(direction)
end

---@param d OrvexDialect
---@param tableInfo OrvexStudioTable
---@param params table
---@return string clause " WHERE ...", or "" without a filter
---@return any[] values the bound filter value, if any
function Statements.filter(d, tableInfo, params)
    if not params.filter_col then return "", {} end
    local info = Schema.column(tableInfo, params.filter_col)
    local column = quoteColumn(d, info)
    local op = params.filter_op
    if NULL_FILTER_OPERATORS[op] then return " WHERE " .. column .. " " .. op, {} end
    if not FILTER_OPERATORS[op] then validationError("Unsupported filter operator") end
    if op ~= "LIKE" or info.type == "binary" then requireComparable(info, "compared") end
    local value = params.filter_val or ""
    if type(value) ~= "string" then validationError("Invalid filter value") end
    if #value > MAX_FILTER_VALUE_LENGTH then validationError("Filter value is too long") end
    -- LIKE is a "contains" search without case: the text is escaped so % _ and ! match literally.
    if op == "LIKE" then return " WHERE " .. d:textContains(column), { "%" .. Helpers.escapeLike(value) .. "%" } end
    if EQUALITY_OPERATORS[op] and foldsCase(info) then return " WHERE " .. d:stringEquals(column, op), { value } end
    return " WHERE " .. column .. " " .. op .. " ?", { Schema.bindValue(d, info, value) }
end

-- ─── Writes ───────────────────────────────────────────────────────

---@class StudioColumnWrite
---@field columns string[] quoted column names
---@field values any[] bound values, one per entry of `columns` that is not NULL
---@field isNull boolean[] true where the column is written as NULL

--- Reads `data` (column -> scalar) and `nulls` (list of column names) into one ordered
--- list of columns of the table; NULL columns are written literally, unbound.
---@param d OrvexDialect
---@param tableInfo OrvexStudioTable
---@return StudioColumnWrite
function Statements.columnWrites(d, tableInfo, data, nulls)
    requireObject(data, "Row data must be an object of columns")
    -- JSON null decodes to nil: a hole would end ipairs early, whatever border # picks.
    if nulls ~= nil and (type(nulls) ~= "table" or not isArray(nulls) or Helpers.hasArrayHole(nulls)) then
        validationError("nulls must be a list of column names")
    end
    local write = { columns = {}, values = {}, isNull = {} }
    for _, name in ipairs(sortedKeys(data)) do
        requireScalar(data[name], "Column values")
        local info = Schema.writableColumn(tableInfo, name)
        write.columns[#write.columns + 1] = quoteColumn(d, info)
        write.isNull[#write.columns] = false
        write.values[#write.values + 1] = Schema.bindValue(d, info, data[name])
    end
    local listed = {}
    for _, name in ipairs(nulls or {}) do
        if data[name] ~= nil then validationError("A column cannot be both set and NULL") end
        -- A repeated column would reach the database as invalid SQL (a 500).
        if listed[name] then validationError("A column cannot be listed twice in nulls") end
        listed[name] = true
        write.columns[#write.columns + 1] = quoteColumn(d, Schema.writableColumn(tableInfo, name))
        write.isNull[#write.columns] = true
    end
    if #write.columns == 0 then validationError("No valid columns") end
    return write
end

--- `pk` is a column name with `pkValue`, or an object of every primary key column ->
--- value. It must name exactly the table's primary key (checked on the server).
---@param d OrvexDialect
---@param tableInfo OrvexStudioTable
---@param body table
---@return string clause `"a" = ? AND "b" = ?`
---@return any[] values
function Statements.primaryKeyMatch(d, tableInfo, body)
    local pk = body.pk
    if type(pk) == "string" then pk = { [pk] = body.pkValue } end
    requireObject(pk, "Invalid primary key")
    if next(pk) == nil then validationError("Missing primary key value") end
    for name in pairs(pk) do
        if not Statements.isSafeName(name) then validationError("Invalid primary key") end
    end
    Schema.requireExactPrimaryKey(tableInfo, pk)
    local conditions, values = {}, {}
    for _, name in ipairs(sortedKeys(pk)) do
        requireScalar(pk[name], "The primary key value")
        local info = tableInfo.byName[name]
        conditions[#conditions + 1] = quoteColumn(d, info) .. " = ?"
        values[#values + 1] = Schema.bindValue(d, info, pk[name])
    end
    return table.concat(conditions, " AND "), values
end

--- RETURNING of the generated id, on a dialect that has it and a one-column key.
---@param d OrvexDialect
---@param tableInfo OrvexStudioTable
---@return string
function Statements.returning(d, tableInfo)
    if not d.capabilities.returning or #tableInfo.primaryKey ~= 1 then return "" end
    return d:returningClause(tableInfo.primaryKey[1])
end

OrvexStudioStatements = Statements
return Statements
