-- core/builder.lua
-- Query builder entry point: the Builder class, its constructor and limits.
-- The methods live in core/builder/*.lua and are installed here:
-- where.lua (WHERE conditions), clauses.lua (select, joins, order, paging),
-- sql.lua (SQL assembly), fetch.lua (terminal reads), scan.lua (chunk, paginate).

local Helpers    = OrvexHelpers or require("utils.helpers")
local Dialect    = OrvexDialect or require("database.dialect")
local Conditions = OrvexBuilderConditions or require("core.builder.conditions")
local Where      = OrvexBuilderWhere or require("core.builder.where")
local Clauses    = OrvexBuilderClauses or require("core.builder.clauses")
local SQL        = OrvexBuilderSQL or require("core.builder.sql")
local Fetch      = OrvexBuilderFetch or require("core.builder.fetch")
local Scan       = OrvexBuilderScan or require("core.builder.scan")

local assertId = Helpers.assertSafeIdentifier

---@alias OrvexWhereOperator "="|"!="|"<>"|">"|"<"|">="|"<="|"LIKE"|"NOT LIKE"|"IN"|"NOT IN"|"BETWEEN"|"IS"|"IS NOT"

---@alias OrvexWhereValue string|number|boolean|OrvexOpMarker

---@class OrvexWhereEntry
---@field clause string
---@field params any[]
---@field or_flag? boolean

---@class OrvexBuilder
---@field MAX_PER_PAGE integer paginate() perPage ceiling (default 1000)
---@field MAX_IN_VALUES integer whereIn/whereNotIn list ceiling (default 10000)
---@field private _table string
---@field private _tableAlias? string FROM alias set by `_as`
---@field private _adapter OrvexAdapter
---@field private _dialect OrvexDialect SQL dialect of the adapter (the default one without adapter)
---@field private _wrapFn? fun(row: table): OrvexInstance
---@field private _selects string
---@field private _distinct boolean
---@field private _constraints OrvexWhereEntry[] always AND-ed in front of the user conditions
---@field private _wheres OrvexWhereEntry[] user conditions
---@field private _joins string[]
---@field private _groupBy? string
---@field private _having? string
---@field private _havingParams any[]
---@field private _orderBy? string
---@field private _orderParams? any[] params of an orderByRaw, bound after the WHERE / HAVING ones
---@field private _orderColumn? string column of the last orderBy, for the paging tie-breaker (nil after orderByRaw)
---@field private _orderDirection? "ASC"|"DESC"
---@field private _primaryKey? string unique key that makes OFFSET paging deterministic
---@field private _limit? integer
---@field private _offset? integer
---@field private _lock? boolean SELECT ... FOR UPDATE (lockForUpdate, interactive transactions only)
---@field private _cache? OrvexCache
---@field private _fields? table<string, OrvexFieldType> declared column types, checked against where values
local Builder = {}
Builder.__index = Builder

--- Operator condition for table-form where: `{ money = Builder.op(">", 100) }`
--- (also ORM.op). A plain table value is never read as an operator.
Builder.op = Helpers.op

--- Upper bounds on caller-supplied sizes. Values often come from client net
--- events, so an unbounded perPage or IN list would let a player make the
--- server load or build arbitrarily large queries. Raise them on purpose if
--- a trusted use needs more. Both are read at call time.
Builder.MAX_PER_PAGE = 1000
Builder.MAX_IN_VALUES = 10000

--- Where value type checks, shared with the model's write paths.
Builder.checkWhereType = Conditions.checkWhereType
Builder.declaredType = Conditions.declaredType
--- Alias of `Helpers.isCallable` (function or __call table), kept for callers of the builder.
Builder.isCallable = Conditions.isCallable

---@param tableName string
---@param adapter OrvexAdapter
---@param wrapFn? fun(row: table): OrvexInstance
---@param cache? OrvexCache
---@param primaryKey? string orders chunk() / paginate() when no order makes them deterministic
---@param fields? table<string, OrvexFieldType> declared column types: where values must match them
---@return OrvexBuilder
function Builder.new(tableName, adapter, wrapFn, cache, primaryKey, fields)
    assertId(tableName)
    local self = setmetatable({}, Builder)
    self._table     = tableName
    self._adapter   = adapter
    self._dialect   = (type(adapter) == "table" and adapter.dialect) or Dialect.default()
    self._wrapFn    = wrapFn
    self._selects   = "*"
    self._distinct  = false
    self._constraints = {}
    self._wheres    = {}
    self._joins     = {}
    self._groupBy   = nil
    self._having    = nil
    self._havingParams = {}
    self._orderBy   = nil
    self._limit     = nil
    self._offset    = nil
    self._cache     = cache
    self._primaryKey = primaryKey
    self._fields    = fields
    return self
end

--- Independent copy: conditions added to the clone do not leak back.
---@return OrvexBuilder
function Builder:clone()
    local copy = setmetatable(Helpers.shallowCopy(self), Builder)
    copy._constraints  = Helpers.shallowCopy(self._constraints)
    copy._wheres       = Helpers.shallowCopy(self._wheres)
    copy._joins        = Helpers.shallowCopy(self._joins)
    copy._havingParams = Helpers.shallowCopy(self._havingParams)
    return copy
end

--- Internal: names the FROM table `alias` (`FROM t AS alias`), so that a
--- correlated subquery over the outer query's own table stays correlated.
--- Qualified columns of this builder must then use the alias.
---@private
---@param alias string
---@return OrvexBuilder
function Builder:_as(alias)
    assertId(alias)
    self._tableAlias = alias
    return self
end

-- ─── Methods of the sub-modules ───────────────────────────────────

for _, part in ipairs({ Where, Clauses, SQL, Fetch, Scan }) do
    if part.bind then part.bind(Builder) end
    for name, method in pairs(part.methods) do
        Builder[name] = method
    end
end

OrvexBuilder = Builder
return Builder
