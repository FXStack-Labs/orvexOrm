-- core/query.lua
-- Pure SQL statement builder. Returns { sql = "...", params = { ... } }, no database call.
-- Query.with(dialect, columns?) binds the statements to a dialect (plan 2.0 J7) and,
-- optionally, to a table's declared columns (case-insensitive equality on `string`
-- columns, values normalised to their type): see core/query/statements.lua. The module
-- functions (Query.insert, Query.update...) are those of the default dialect, untyped.

local Helpers = OrvexHelpers or require("utils.helpers")
local Dialect = OrvexDialect or require("database.dialect")
local Statements = OrvexQueryStatements or require("core.query.statements")

local sortedKeys = Helpers.sortedKeys
local table_concat = table.concat

---@class OrvexQueryResult
---@field sql string
---@field params any[]

---@class OrvexBoundQuery
---@field dialect OrvexDialect
---@field insert fun(tableName: string, data: table, opts?: { returning?: string }): OrvexQueryResult
---@field insertMany fun(tableName: string, rows: table[]): OrvexQueryResult
---@field select fun(tableName: string, where: table, columns?: string, limit?: integer): OrvexQueryResult
---@field update fun(tableName: string, data: table, where: table, nullColumns?: string[]): OrvexQueryResult
---@field delete fun(tableName: string, where: table): OrvexQueryResult
---@field restore fun(tableName: string, where: table, extraSet?: table): OrvexQueryResult
---@field upsert fun(tableName: string, data: table, updateFields?: table, conflict?: string[]): OrvexQueryResult
---@field increment fun(tableName: string, column: string, amount: number, where: table, nullColumns?: string[], extraSet?: table): OrvexQueryResult
---@field decrement fun(tableName: string, column: string, amount: number, where: table, nullColumns?: string[], extraSet?: table): OrvexQueryResult
---@field selectJoin fun(relatedTable: string, pivotTable: string, pivotOtherKey: string, relatedPK: string, pivotForeignKey: string, foreignValue: any): OrvexQueryResult
---@field writtenTables fun(sql: string): string[]|nil

---@class OrvexQuery: OrvexBoundQuery
local Query = {}

-- ─── Binding ──────────────────────────────────────────────────────

--- Untyped bound queries, one per dialect object (a server variant is its own object).
local untyped = setmetatable({}, { __mode = "k" })

---@param d OrvexDialect
---@param columns? OrvexQueryColumns
---@return OrvexBoundQuery
local function bind(d, columns)
    local bound = Statements.build(d, columns)
    bound.dialect = d
    --- Tables a statement may modify, for cache invalidation: an empty list for a read,
    --- nil when it cannot tell (callers must then flush every cached entry).
    function bound.writtenTables(sql) return d:writtenTables(sql) end
    return bound
end

--- Statements of `dialect` (an OrvexDialect, a dialect name, or nil for the default).
--- With `columns`, they know the declared column types and the primary key of a table:
--- build one per model, they are not cached.
---@param dialect? OrvexDialect|string
---@param columns? OrvexQueryColumns
---@return OrvexBoundQuery
function Query.with(dialect, columns)
    local d = Dialect.resolve(dialect)
    if columns then return bind(d, columns) end
    local bound = untyped[d]
    if not bound then
        bound = bind(d)
        untyped[d] = bound
    end
    return bound
end

--- Statements typed by `columns`, in the dialect `currentDialect()` returns at each use:
--- Adapter:useServer() replaces adapter.dialect after ORM.ready(), and a model declared
--- at resource load must then write with the server variant. One bound query is kept
--- per dialect object.
---@param currentDialect fun(): OrvexDialect|string|nil
---@param columns OrvexQueryColumns
---@return OrvexBoundQuery
function Query.following(currentDialect, columns)
    local perDialect = setmetatable({}, { __mode = "k" })
    local function current()
        local key = currentDialect() or Dialect.default()
        local bound = perDialect[key]
        if not bound then
            bound = Query.with(key, columns)
            perDialect[key] = bound
        end
        return bound
    end
    return setmetatable({}, {
        __index = function(_, key) return current()[key] end,
        __newindex = function() error("[OrvexORM] bound statements are read-only", 2) end,
    })
end

-- ─── Batching (dialect-free) ──────────────────────────────────────

--- Splits `rows` into groups that share the same key set, in first-seen
--- order, so each group is one insertMany that drops no column.
---@param rows table[]
---@return table[][]
function Query.groupByKeySet(rows)
    local groups, bySignature = {}, {}
    for _, row in ipairs(rows) do
        local signature = table_concat(sortedKeys(row), ",")
        local group = bySignature[signature]
        if not group then
            group = {}
            bySignature[signature] = group
            groups[#groups + 1] = group
        end
        group[#group + 1] = row
    end
    return groups
end

--- Rows per multi-row INSERT. MySQL and PostgreSQL refuse a statement with more than
--- MAX_PLACEHOLDERS placeholders, and a huge VALUES list can exceed max_allowed_packet:
--- insertBatches splits below both.
Query.MAX_INSERT_ROWS = 1000
local MAX_PLACEHOLDERS = 65535

---@param group table[] rows sharing one key set
---@param rowsPerSlice integer
---@param out table[][] appended in place
local function appendSlices(group, rowsPerSlice, out)
    for first = 1, #group, rowsPerSlice do
        out[#out + 1] = table.move(group, first, math.min(first + rowsPerSlice - 1, #group), 1, {})
    end
end

--- `groupByKeySet(rows)`, with each group split into insertMany-sized slices: at most
--- `Query.MAX_INSERT_ROWS` rows and `maxPlaceholders` (default 65535) values per slice.
---@param rows table[]
---@param maxPlaceholders? integer
---@return table[][]
function Query.insertBatches(rows, maxPlaceholders)
    maxPlaceholders = maxPlaceholders or MAX_PLACEHOLDERS
    local slices = {}
    for _, group in ipairs(Query.groupByKeySet(rows)) do
        local columns = math.max(#sortedKeys(group[1]), 1)
        local rowsPerSlice = math.max(math.min(Query.MAX_INSERT_ROWS, maxPlaceholders // columns), 1)
        appendSlices(group, rowsPerSlice, slices)
    end
    return slices
end

--- Name of the method that applies `op`: increment or decrement.
---@param op "+"|"-"
---@return "increment"|"decrement"
function Query.adjustMethod(op)
    return op == "+" and "increment" or "decrement"
end

-- ─── Default dialect ──────────────────────────────────────────────

for name, fn in pairs(Query.with(Dialect.default())) do
    if type(fn) == "function" then Query[name] = fn end
end

OrvexQuery = Query
return Query
