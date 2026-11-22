-- lib/studio/schema.lua
-- What the Studio knows of a table: its columns read through the dialect's normalized
-- introspection (information_schema, the table name bound; plan 2.0 J11), the shape
-- sent to the browser, the column and primary key checks done before any statement,
-- and how values are shown (dates, binary) and bound (booleans on PostgreSQL).

local Errors = OrvexErrors or require("utils.errors")
local Db     = OrvexStudioDb or require("lib.studio.db")

---@class OrvexStudioSchemaModule
local Schema = {}

---@class OrvexStudioTable
---@field name string
---@field columns OrvexColumnInfo[] in table order
---@field byName table<string, OrvexColumnInfo>
---@field primaryKey string[] primary key columns, in table order
---@field schema? string schema the introspection read the table in (PostgreSQL)

local MS_PER_SECOND = 1000
local DATE_FORMAT = "%Y-%m-%d"
local DATETIME_FORMAT = "%Y-%m-%d %H:%M:%S"
local TEMPORAL_FORMATS = { date = DATE_FORMAT, datetime = DATETIME_FORMAT, timestamp = DATETIME_FORMAT }
--- Declared type given to dialect:normalizeParam (booleans and integers differ on PostgreSQL).
local PARAM_TYPES = { boolean = "boolean", integer = "integer", bigInteger = "bigInteger" }

local function validationError(message)
    error(Errors.new("VALIDATION_ERROR", message), 0)
end

-- ─── Introspection ────────────────────────────────────────────────

--- The table's columns; NOT_FOUND when it has none (no such table in the schema).
---@param d OrvexDialect
---@param tableName string checked against the identifier allowlist by the caller
---@return OrvexStudioTable
function Schema.load(d, tableName)
    local sql, params, read = d:columnsQuery(tableName)
    local rows = Db.rows(sql, params)
    local columns = read(rows)
    if #columns == 0 then error(Errors.new("NOT_FOUND", "Table not found"), 0) end
    local byName, primaryKey = {}, {}
    for _, column in ipairs(columns) do
        byName[column.name] = column
        if column.primary then primaryKey[#primaryKey + 1] = column.name end
    end
    return { name = tableName, columns = columns, byName = byName, primaryKey = primaryKey, schema = rows[1].table_schema }
end

--- The browser's view of the columns: no charset, collation, comment nor expression text.
---@param tableInfo OrvexStudioTable
---@return table[]
function Schema.describe(tableInfo)
    local described = {}
    for index, column in ipairs(tableInfo.columns) do
        described[index] = {
            name = column.name, rawType = column.rawType, type = column.type,
            nullable = column.nullable == true, default = column.default,
            defaultIsExpression = column.defaultIsExpression == true,
            primary = column.primary == true, autoIncrement = column.autoIncrement == true,
            generated = column.generationExpression ~= nil, enumValues = column.enumValues,
        }
    end
    return described
end

-- ─── Checks ───────────────────────────────────────────────────────

---@param tableInfo OrvexStudioTable
---@param name any
---@return OrvexColumnInfo
function Schema.column(tableInfo, name)
    local column = type(name) == "string" and tableInfo.byName[name] or nil
    if not column then validationError(("Unknown column: %s"):format(tostring(name))) end
    return column
end

--- A column the Studio may write: binary values do not survive the JSON round trip, and
--- the database computes a generated column itself.
---@param tableInfo OrvexStudioTable
---@param name any
---@return OrvexColumnInfo
function Schema.writableColumn(tableInfo, name)
    local column = Schema.column(tableInfo, name)
    if column.type == "binary" then validationError(("Binary column %s cannot be edited in the Studio"):format(name)) end
    if column.generationExpression ~= nil then
        validationError(("Generated column %s cannot be edited in the Studio"):format(name))
    end
    return column
end

--- `pk` must name exactly the table's primary key columns: a partial key, an extra
--- column or a table without a primary key could otherwise match several rows.
---@param tableInfo OrvexStudioTable
---@param pk table<string, any>
function Schema.requireExactPrimaryKey(tableInfo, pk)
    if #tableInfo.primaryKey == 0 then validationError("This table has no primary key: rows cannot be edited") end
    -- The browser only sees "[binary, N bytes]": it cannot send the key back.
    for _, name in ipairs(tableInfo.primaryKey) do
        if tableInfo.byName[name].type == "binary" then
            validationError("Rows keyed by a binary column cannot be edited in the Studio")
        end
    end
    local given = 0
    for name in pairs(pk) do
        given = given + 1
        local column = tableInfo.byName[name]
        if not (column and column.primary) then validationError("The key must be the table's primary key") end
    end
    if given ~= #tableInfo.primaryKey then validationError("The key must name every primary key column") end
end

-- ─── Values ───────────────────────────────────────────────────────

--- A value from the browser, as the dialect binds it for the column (0 / 1 for a
--- boolean column become booleans on PostgreSQL).
---@param d OrvexDialect
---@param column OrvexColumnInfo
---@param value any
---@return any
function Schema.bindValue(d, column, value)
    return d:normalizeParam(value, PARAM_TYPES[column.type])
end

--- Dates arrive in ms (ADR 0007): shown as text in the server's local time, the
--- driver's default zone, and written back in the same form.
---@param format string
---@param ms number
---@return string
local function formatTemporal(format, ms)
    local seconds = math.floor(ms / MS_PER_SECOND)
    local text = os.date(format, seconds)
    local fraction = math.floor(ms - seconds * MS_PER_SECOND)
    if format ~= DATE_FORMAT and fraction > 0 then text = text .. (".%03d"):format(fraction) end
    return text
end

---@param column OrvexColumnInfo
---@param value any
---@return any
local function presentValue(column, value)
    local format = TEMPORAL_FORMATS[column.type]
    if format and type(value) == "number" then return formatTemporal(format, value) end
    if column.type == "binary" and type(value) == "string" then return ("[binary, %d bytes]"):format(#value) end
    return value
end

--- Rows as the browser shows them; columns the introspection does not know are kept.
---@param tableInfo OrvexStudioTable
---@param rows table[]
---@return table[]
function Schema.presentRows(tableInfo, rows)
    local presented = {}
    for index, row in ipairs(rows) do
        local copy = {}
        for name, value in pairs(row) do
            local column = tableInfo.byName[name]
            copy[name] = column and presentValue(column, value) or value
        end
        presented[index] = copy
    end
    return presented
end

OrvexStudioSchema = Schema
return Schema
