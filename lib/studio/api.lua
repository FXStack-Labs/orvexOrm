-- lib/studio/api.lua
-- Studio API: request validation, the route handlers (tables, schema,
-- count, rows, insert, update, delete, connection) and the route table.
-- Queries go through the ORM adapter, so the Studio works with both
-- oxmysql and mysql-async (same auto-detection as the ORM itself).

local Errors     = OrvexErrors or require("utils.errors")
local Helpers    = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local StudioJson = OrvexStudioJson or require("lib.studio.json")

local isArray = StudioJson.isArray

local DEFAULT_PAGE_SIZE = 25
local MAX_PAGE_SIZE = 100
local MAX_FILTER_VALUE_LENGTH = 512

-- ─── SQL safe identifier ───────────────────────────────────────────

local function safeName(name)
    if type(name) ~= "string" or not name:match("^[%w_]+$") then return nil end
    return "`" .. name .. "`"
end

-- ─── DB query helpers ──────────────────────────────────────────────

local function dbCall(operation, sql, params)
    local ok, result = pcall(operation, sql, params or {})
    if ok then return result end
    error(Errors.new("INTERNAL_ERROR", tostring(result)))
end

local function dbQuery(sql, params)
    return dbCall(OrvexORM.raw, sql, params)
end

local function dbFirstRow(sql, params)
    local result = dbQuery(sql, params)
    if type(result) == "table" and result[1] then return result[1] end
    return result
end

local function dbExecute(sql, params)
    return dbCall(OrvexORM.rawExec, sql, params)
end

-- ─── Request validation ────────────────────────────────────────────

local function validationError(message)
    error(Errors.new("VALIDATION_ERROR", message))
end

local function requireTableName(tableName)
    local tn = safeName(tableName)
    if not tn then validationError("Invalid table name") end
    return tn
end

local function requireColumnName(name)
    local column = safeName(name)
    if not column then validationError(string.format("Unsupported column name: %s", tostring(name))) end
    return column
end

-- Only JSON scalars are bound: a table would let the driver expand it
-- into `key` = value pairs or a list. JSON null decodes to nil, so NULL
-- is written through the explicit `nulls` list instead.
local function requireScalar(value, label)
    if not BoundValues.isBindable(value) then
        validationError(label .. " must be a string, number or boolean")
    end
end

local function requireObject(value, message)
    if type(value) ~= "table" or (next(value) ~= nil and isArray(value)) then validationError(message) end
end

local function sortedKeys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

-- ─── Read handlers ─────────────────────────────────────────────────

local function apiTables()
    local rows = dbQuery("SHOW TABLES")
    local tables = {}
    for _, row in ipairs(rows) do
        for _, v in pairs(row) do
            tables[#tables + 1] = v
            break
        end
    end
    return { tables = tables }
end

local function apiSchema(tableName)
    local rows = dbQuery("DESCRIBE " .. requireTableName(tableName))
    if type(rows) ~= "table" or #rows == 0 then error(Errors.new("NOT_FOUND", "Table not found")) end
    return { schema = rows }
end

local function apiCount(tableName)
    local row = dbFirstRow("SELECT COUNT(*) as cnt FROM " .. requireTableName(tableName))
    local cnt = row and (row.cnt or row["COUNT(*)"]) or 0
    return { count = tonumber(cnt) or 0 }
end

local FILTER_OPERATORS = {
    ["="] = true, ["!="] = true, [">"] = true, ["<"] = true, [">="] = true, ["<="] = true, ["LIKE"] = true,
}
local NULL_FILTER_OPERATORS = { ["IS NULL"] = true, ["IS NOT NULL"] = true }

---@return string clause the ORDER BY clause, or "" when no sort is requested
local function buildOrder(params)
    if not params.sort then return "" end
    local column = requireColumnName(params.sort)
    return " ORDER BY " .. column .. " " .. (params.dir == "desc" and "DESC" or "ASC")
end

---@return string clause the WHERE clause, or "" when no filter is requested
---@return any[] params the bound filter value, if any
local function buildFilter(params)
    if not params.filter_col then return "", {} end
    local column = requireColumnName(params.filter_col)
    local op = params.filter_op
    if NULL_FILTER_OPERATORS[op] then return " WHERE " .. column .. " " .. op, {} end
    if not FILTER_OPERATORS[op] then validationError("Unsupported filter operator") end
    local value = params.filter_val or ""
    if #value > MAX_FILTER_VALUE_LENGTH then validationError("Filter value is too long") end
    -- LIKE is a "contains" search: the text is escaped so % _ and ! match literally.
    if op == "LIKE" then
        return " WHERE " .. column .. " LIKE ? ESCAPE '" .. Helpers.LIKE_ESCAPE_CHAR .. "'",
            { "%" .. Helpers.escapeLike(value) .. "%" }
    end
    return " WHERE " .. column .. " " .. op .. " ?", { value }
end

---@return integer page
---@return integer perPage
local function parsePagination(params)
    local page = tonumber(params.page) or 1
    local perPage = tonumber(params.perPage) or DEFAULT_PAGE_SIZE
    if page < 1 or page % 1 ~= 0 then validationError("Page must be a positive integer") end
    if perPage < 1 or perPage % 1 ~= 0 then validationError("Page size must be a positive integer") end
    return page, math.min(MAX_PAGE_SIZE, perPage)
end

local function apiRows(tableName, params)
    local tn = requireTableName(tableName)
    local page, perPage = parsePagination(params)
    local orderClause = buildOrder(params)
    local whereClause, whereParams = buildFilter(params)

    local selectParams = { table.unpack(whereParams) }
    selectParams[#selectParams + 1] = perPage
    selectParams[#selectParams + 1] = (page - 1) * perPage
    local rows = dbQuery("SELECT * FROM " .. tn .. whereClause .. orderClause .. " LIMIT ? OFFSET ?", selectParams)

    local countRow = dbFirstRow("SELECT COUNT(*) as cnt FROM " .. tn .. whereClause, whereParams)
    local total = countRow and (tonumber(countRow.cnt) or tonumber(countRow["COUNT(*)"])) or 0

    return { rows = rows, total = total, page = page, perPage = perPage }
end

-- ─── Write payloads ────────────────────────────────────────────────

---@class StudioColumnWrite
---@field columns string[] quoted column names
---@field values any[] bound values, one per entry of `columns` that is not NULL
---@field isNull boolean[] true where the column is written as NULL

-- Reads `data` (column -> scalar) and `nulls` (list of column names) into
-- one ordered list of columns; NULL columns are written literally, unbound.
---@return StudioColumnWrite
local function columnWrites(data, nulls)
    requireObject(data, "Row data must be an object of columns")
    if nulls ~= nil and (type(nulls) ~= "table" or not isArray(nulls)) then
        validationError("nulls must be a list of column names")
    end
    local write = { columns = {}, values = {}, isNull = {} }
    for _, name in ipairs(sortedKeys(data)) do
        requireScalar(data[name], "Column values")
        write.columns[#write.columns + 1] = requireColumnName(name)
        write.isNull[#write.columns] = false
        write.values[#write.values + 1] = data[name]
    end
    for _, name in ipairs(nulls or {}) do
        if data[name] ~= nil then validationError("A column cannot be both set and NULL") end
        write.columns[#write.columns + 1] = requireColumnName(name)
        write.isNull[#write.columns] = true
    end
    if #write.columns == 0 then validationError("No valid columns") end
    return write
end

-- `pk` is either a column name with `pkValue`, or an object of every
-- primary key column -> value for a composite key.
---@return string clause "`a` = ? AND `b` = ?"
---@return any[] values
local function primaryKeyMatch(body)
    local pk = body.pk
    if type(pk) == "string" then pk = { [pk] = body.pkValue } end
    requireObject(pk, "Invalid primary key")
    if next(pk) == nil then validationError("Missing primary key value") end
    local conditions, values = {}, {}
    for _, name in ipairs(sortedKeys(pk)) do
        local column = safeName(name)
        if not column then validationError("Invalid primary key") end
        requireScalar(pk[name], "The primary key value")
        conditions[#conditions + 1] = column .. " = ?"
        values[#values + 1] = pk[name]
    end
    return table.concat(conditions, " AND "), values
end

local function appendAll(target, source)
    for _, value in ipairs(source) do target[#target + 1] = value end
    return target
end

local function rowNotFound()
    error(Errors.new("NOT_FOUND", "No row matches the primary key"))
end

local function rowExists(tn, whereClause, keyValues)
    local rows = dbQuery("SELECT 1 FROM " .. tn .. " WHERE " .. whereClause .. " LIMIT 1", keyValues)
    return type(rows) == "table" and rows[1] ~= nil
end

-- The insert body is either the row itself, or { data = row, nulls = {...} }.
-- A legacy row cannot hold a table value, so a table `data` is unambiguous.
local function insertPayload(body)
    if type(body.data) == "table" then return body.data, body.nulls end
    return body, nil
end

-- ─── Write handlers ────────────────────────────────────────────────

local function apiInsert(tableName, body)
    local tn = requireTableName(tableName)
    if type(body) ~= "table" then validationError("Missing JSON body") end

    local write = columnWrites(insertPayload(body))
    local placeholders = {}
    for index = 1, #write.columns do placeholders[index] = write.isNull[index] and "NULL" or "?" end

    local sql = "INSERT INTO " .. tn .. " (" .. table.concat(write.columns, ", ") .. ") VALUES (" .. table.concat(placeholders, ", ") .. ")"
    local id = dbExecute(sql, write.values)
    return { success = true, insertId = id }
end

local function apiUpdate(tableName, body)
    local tn = requireTableName(tableName)
    if type(body) ~= "table" or body.pk == nil or body.data == nil then validationError("Missing pk or data") end

    local whereClause, keyValues = primaryKeyMatch(body)
    local write = columnWrites(body.data, body.nulls)
    local setClauses = {}
    for index, column in ipairs(write.columns) do
        setClauses[index] = column .. (write.isNull[index] and " = NULL" or " = ?")
    end

    local sql = "UPDATE " .. tn .. " SET " .. table.concat(setClauses, ", ") .. " WHERE " .. whereClause .. " LIMIT 1"
    local affected = dbExecute(sql, appendAll(write.values, keyValues))
    -- Some drivers count changed rows, not matched ones: an UPDATE that writes
    -- the values already stored reports 0, so probe before calling it missing.
    if affected == 0 and not rowExists(tn, whereClause, keyValues) then rowNotFound() end
    return { success = true, affectedRows = affected }
end

local function apiDelete(tableName, body)
    local tn = requireTableName(tableName)
    if type(body) ~= "table" or body.pk == nil then validationError("Missing primary key") end

    local whereClause, keyValues = primaryKeyMatch(body)
    local affected = dbExecute("DELETE FROM " .. tn .. " WHERE " .. whereClause .. " LIMIT 1", keyValues)
    if affected == 0 then rowNotFound() end
    return { success = true, affectedRows = affected }
end

local function apiConnection()
    return { connected = true }
end

-- ─── Routes ────────────────────────────────────────────────────────

-- Each handler receives (tableName, params, body); tableName is the route capture.
local API_ROUTES = {
    { pattern = "^/api/tables$", methods = { GET = function() return apiTables() end } },
    { pattern = "^/api/tables/([^/]+)/schema$", methods = { GET = function(tn) return apiSchema(tn) end } },
    { pattern = "^/api/tables/([^/]+)/count$", methods = { GET = function(tn) return apiCount(tn) end } },
    { pattern = "^/api/tables/([^/]+)/rows$", methods = {
        GET = function(tn, params) return apiRows(tn, params) end,
        POST = function(tn, _, body) return apiInsert(tn, body) end,
        PUT = function(tn, _, body) return apiUpdate(tn, body) end,
        DELETE = function(tn, _, body) return apiDelete(tn, body) end,
    } },
    { pattern = "^/api/connection$", methods = { GET = function() return apiConnection() end } },
}

---@return table|nil route
---@return string|nil tableName the table capture; the whole path on routes without one
local function findRoute(path)
    for _, route in ipairs(API_ROUTES) do
        local matched = path:match(route.pattern)
        if matched then return route, matched end
    end
    return nil, nil
end

---@return string[] methods the route's methods, sorted, for the Allow header
local function allowedMethods(route)
    return sortedKeys(route.methods)
end

---@class OrvexStudioApiModule
local Api = {
    findRoute      = findRoute,
    allowedMethods = allowedMethods,
}

OrvexStudioApi = Api
return Api
