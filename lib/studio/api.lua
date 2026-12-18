-- lib/studio/api.lua
-- Studio API: the route handlers (tables, schema, count, rows, insert, update,
-- delete, connection, queries) and the route table. Queries go through the ORM's default
-- adapter and its dialect (lib/studio/db.lua), so the Studio speaks MySQL, MariaDB
-- and PostgreSQL like the ORM itself; the SQL is built in lib/studio/statements.lua.

local Errors     = OrvexErrors or require("utils.errors")
local Logger     = OrvexLogger or require("utils.logger")
local Db         = OrvexStudioDb or require("lib.studio.db")
local Schema     = OrvexStudioSchema or require("lib.studio.schema")
local Statements = OrvexStudioStatements or require("lib.studio.statements")

local DEFAULT_PAGE_SIZE = 25
local MAX_PAGE_SIZE = 100
--- Beyond it the OFFSET leaves the exact integer range of the bridge.
local MAX_PAGE = 1000000000
--- Characters of SQL the query log shows, after masking.
local QUERY_SQL_CHARS = 300

local function validationError(message)
    error(Errors.new("VALIDATION_ERROR", message), 0)
end

local function rowNotFound()
    error(Errors.new("NOT_FOUND", "No row matches the primary key"), 0)
end

--- The dialect, the quoted table name and the introspected table. The name passes the
--- allowlist before any query, so a refused name sends nothing.
---@return OrvexDialect d
---@return string quotedTable
---@return OrvexStudioTable tableInfo
local function openTable(tableName)
    if not Statements.isSafeName(tableName) then validationError("Invalid table name") end
    local d = Db.dialect()
    local tableInfo = Schema.load(d, tableName)
    return d, Statements.tableName(d, tableInfo), tableInfo
end

---@return integer count
local function countRows(quotedTable, whereClause, whereParams)
    local row = Db.firstRow("SELECT COUNT(*) AS cnt FROM " .. quotedTable .. (whereClause or ""), whereParams)
    return row and tonumber(row.cnt) or 0
end

-- ─── Read handlers ─────────────────────────────────────────────────

local function apiTables()
    local sql, params, read = Db.dialect():listTablesQuery()
    return { tables = read(Db.rows(sql, params)) }
end

local function apiSchema(tableName)
    local _, _, tableInfo = openTable(tableName)
    return { schema = Schema.describe(tableInfo), primaryKey = tableInfo.primaryKey }
end

--- Like every table route: a base table the introspection lists, never a view nor a
--- catalog relation reached through search_path.
local function apiCount(tableName)
    local _, quotedTable = openTable(tableName)
    return { count = countRows(quotedTable) }
end

---@return integer page
---@return integer perPage
local function parsePagination(params)
    local page = tonumber(params.page) or 1
    local perPage = tonumber(params.perPage) or DEFAULT_PAGE_SIZE
    page, perPage = math.tointeger(page), math.tointeger(math.min(MAX_PAGE_SIZE, perPage))
    if not page or page < 1 or page > MAX_PAGE then validationError("Page must be a positive integer") end
    if not perPage or perPage < 1 then validationError("Page size must be a positive integer") end
    return page, perPage
end

local function apiRows(tableName, params)
    local page, perPage = parsePagination(params)
    local d, quotedTable, tableInfo = openTable(tableName)
    local orderClause = Statements.order(d, tableInfo, params)
    local whereClause, whereParams = Statements.filter(d, tableInfo, params)

    local selectParams = { table.unpack(whereParams) }
    selectParams[#selectParams + 1] = perPage
    selectParams[#selectParams + 1] = (page - 1) * perPage
    local rows = Db.rows("SELECT * FROM " .. quotedTable .. whereClause .. orderClause .. " LIMIT ? OFFSET ?", selectParams)
    local total = countRows(quotedTable, whereClause, whereParams)
    return { rows = Schema.presentRows(tableInfo, rows), total = total, page = page, perPage = perPage }
end

-- ─── Write handlers ────────────────────────────────────────────────

-- The insert body is either the row itself, or { data = row, nulls = {...} }.
-- A legacy row cannot hold a table value, so a table `data` is unambiguous.
local function insertPayload(body)
    if type(body.data) == "table" then return body.data, body.nulls end
    return body, nil
end

local function apiInsert(tableName, body)
    if type(body) ~= "table" then validationError("Missing JSON body") end
    local d, quotedTable, tableInfo = openTable(tableName)
    local data, nulls = insertPayload(body)
    local write = Statements.columnWrites(d, tableInfo, data, nulls)
    local placeholders = {}
    for index = 1, #write.columns do placeholders[index] = write.isNull[index] and "NULL" or "?" end

    local sql = "INSERT INTO " .. quotedTable .. " (" .. table.concat(write.columns, ", ") .. ") VALUES ("
        .. table.concat(placeholders, ", ") .. ")" .. Statements.returning(d, tableInfo)
    return { success = true, insertId = Db.insert(sql, write.values) }
end

local function apiUpdate(tableName, body)
    if type(body) ~= "table" or body.pk == nil or body.data == nil then validationError("Missing pk or data") end
    local d, quotedTable, tableInfo = openTable(tableName)
    local whereClause, keyValues = Statements.primaryKeyMatch(d, tableInfo, body)
    local write = Statements.columnWrites(d, tableInfo, body.data, body.nulls)
    local setClauses = {}
    for index, column in ipairs(write.columns) do
        setClauses[index] = column .. (write.isNull[index] and " = NULL" or " = ?")
    end
    local params = write.values
    for _, value in ipairs(keyValues) do params[#params + 1] = value end

    -- affectedRows counts the rows found (plan 2.0 §2.2): 0 means no such row.
    local sql = "UPDATE " .. quotedTable .. " SET " .. table.concat(setClauses, ", ") .. " WHERE " .. whereClause
    local affected = Db.writeOneRow(d, sql, params)
    if affected == 0 then rowNotFound() end
    return { success = true, affectedRows = affected }
end

local function apiDelete(tableName, body)
    if type(body) ~= "table" or body.pk == nil then validationError("Missing primary key") end
    local d, quotedTable, tableInfo = openTable(tableName)
    local whereClause, keyValues = Statements.primaryKeyMatch(d, tableInfo, body)
    local affected = Db.writeOneRow(d, "DELETE FROM " .. quotedTable .. " WHERE " .. whereClause, keyValues)
    if affected == 0 then rowNotFound() end
    return { success = true, affectedRows = affected }
end

local function apiConnection()
    return { connected = true, dialect = Db.adapter().dialect.name }
end

-- ─── Query log ─────────────────────────────────────────────────────

--- The statements the driver kept during this Studio session, newest first: resource,
--- SQL (credential literals masked, cut to QUERY_SQL_CHARS), duration, rows, error code.
--- Never a param: the driver keeps none. available = false with a driver that keeps no log.
local function apiQueries()
    local slowQueryMs = type(GetConvarInt) == "function" and GetConvarInt("orvex_slow_query_ms", 0) or 0
    local log = Db.queryLog("read")
    if log == nil then return { available = false, active = false, slowQueryMs = slowQueryMs, entries = {} } end
    local entries = {}
    for index, entry in ipairs(log.entries or {}) do
        entries[index] = {
            at = entry.at,
            resource = tostring(entry.resource),
            sql = Logger.excerpt(entry.sql or "", QUERY_SQL_CHARS),
            durationMs = entry.durationMs,
            rows = entry.rows,
            affectedRows = entry.affectedRows,
            error = entry.error,
        }
    end
    return { available = true, active = log.active == true, capacity = log.capacity, slowQueryMs = slowQueryMs,
        entries = entries }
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
    { pattern = "^/api/queries$", methods = { GET = function() return apiQueries() end } },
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
    return Statements.sortedKeys(route.methods)
end

---@class OrvexStudioApiModule
local Api = {
    findRoute      = findRoute,
    allowedMethods = allowedMethods,
}

OrvexStudioApi = Api
return Api
