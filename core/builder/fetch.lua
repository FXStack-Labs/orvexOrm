-- core/builder/fetch.lua
-- Terminal reads of the query builder: the cached SELECT, row wrapping,
-- get / first / exists / pluck / keyBy / pluckKeyed, count and the SUM / AVG / MIN / MAX aggregates.

local Helpers    = OrvexHelpers or require("utils.helpers")
local CacheLib   = OrvexCache or require("utils.cache")
local Conditions = OrvexBuilderConditions or require("core.builder.conditions")
local Profiler   = OrvexProfiler or require("utils.profiler")

local assertId = Helpers.assertSafeIdentifier
local unqualified = Conditions.unqualified

---@class OrvexBuilderFetch
---@field methods table<string, function> installed on the Builder class
local Fetch = {}

--- The Builder class, set by `Fetch.bind`: `Builder.fetchRows` and
--- `Builder.wrapRows` are looked up at call time.
---@type OrvexBuilder
local Builder

---@param class OrvexBuilder
function Fetch.bind(class)
    Builder = class
end

--- Runs `FN(column)` over the rows the query would return (paging is
--- ignored). Over a derived table (grouped, DISTINCT or HAVING query), the
--- column is read from the derived table, where MySQL names a
--- `table.column` result after the bare column.
---@param self OrvexBuilder
---@param fn "SUM"|"AVG"|"MIN"|"MAX"
---@param column string
---@return any
local function aggregate(self, fn, column)
    assertId(column)
    local d = self._dialect
    local sql, params = self:_buildAggregateSQL(
        ("%s(%s) AS val"):format(fn, d:quoteId(column)),
        ("%s(%s) AS val"):format(fn, d:quoteId("t." .. unqualified(column))))
    local rows = self:_cachedExecute(sql, params)
    return rows[1] and rows[1].val
end

--- MIN / MAX also apply to text columns: only a canonical decimal string
--- is converted to a number.
---@param value any
---@return any
local function numericIfDecimal(value)
    if type(value) == "string" and Conditions.isCanonicalDecimal(value) then return tonumber(value) end
    return value
end

---@class OrvexBuilder
local Methods = {}
Fetch.methods = Methods

--- Read-through SELECT shared by the builder and the model's fast path.
--- Only statements that reach the driver are logged: cache hits stay quiet.
---@param cache? OrvexCache
---@param adapter OrvexAdapter
---@param sql string
---@param params any[]
---@return table[] rows
---@return boolean shared true when the rows live in the cache
function Methods.fetchRows(cache, adapter, sql, params)
    if not (cache and cache:isEnabled()) then
        return adapter:execute(sql, params) or {}, false
    end

    local cacheKey = CacheLib.makeKey(sql, params, adapter.cacheScope)
    local cached, hit = cache:get(cacheKey)
    if hit then return cached or {}, true end

    -- The driver call yields: a write may invalidate the table meanwhile,
    -- and the snapshot then keeps these pre-write rows out of the cache.
    local snapshot = cacheKey and cache:snapshot(cacheKey)
    local rows = adapter:execute(sql, params) or {}
    if not snapshot then return rows, false end
    return rows, cache:setIfFresh(cacheKey, rows, snapshot)
end

--- Wraps every row. Shared rows live in the cache, so deep copies are
--- wrapped: wrapping decodes JSON fields and attaches a metatable in place,
--- and a driver may return JSON columns already decoded as tables, which a
--- caller editing `instance.meta.level` would otherwise change in the cache.
---@param rows table[]
---@param shared boolean
---@param wrapFn fun(row: table): OrvexInstance
--- `wrapFn` is the model's own (decoding, no user hook): the loop never
--- yields and shows as orvexorm:hydrate in a profile.
---@return OrvexInstance[]
Methods.wrapRows = Profiler.wrap(Profiler.HYDRATE, function(rows, shared, wrapFn)
    local results = {}
    for i, row in ipairs(rows) do
        results[i] = wrapFn(shared and Helpers.deepCopy(row) or row)
    end
    return results
end)

---@private
function Methods:_cachedExecute(sql, params)
    return Builder.fetchRows(self._cache, self._adapter, sql, params)
end

---@return OrvexInstance[]
function Methods:get()
    local sql, params = self:_buildSQL()
    local rows, shared = self:_cachedExecute(sql, params)
    if self._wrapFn then
        return Builder.wrapRows(rows, shared, self._wrapFn)
    end
    return rows
end

--- Runs on a clone: the builder keeps no LIMIT and can be reused.
---@return OrvexInstance|nil
function Methods:first()
    local probe = self:clone()
    probe._limit = 1
    return probe:get()[1]
end

---@return integer
function Methods:count()
    local sql, params = self:_buildCountSQL()
    local rows = self:_cachedExecute(sql, params)
    if rows[1] then return tonumber(rows[1].cnt) or 0 end
    return 0
end

--- SUM / AVG are numeric: MySQL may return them as strings through the
--- text protocol, hence the tonumber().
---@param column string
---@return number
function Methods:sum(column)
    local value = aggregate(self, "SUM", column)
    return tonumber(value) or value or 0
end

---@param column string
---@return number
function Methods:avg(column)
    local value = aggregate(self, "AVG", column)
    return tonumber(value) or value or 0
end

---@param column string
---@return any
function Methods:min(column)
    return numericIfDecimal(aggregate(self, "MIN", column))
end

---@param column string
---@return any
function Methods:max(column)
    return numericIfDecimal(aggregate(self, "MAX", column))
end

--- MySQL names a `table.column` result after the bare column. The column
--- is always quoted, so a keyword-like name (CURRENT_USER) or a numeric
--- one is read as a column, never as a function or a literal.
---@param column string
---@return any[]
function Methods:pluck(column)
    assertId(column)
    local sql, params = self:_buildSQL(self._dialect:quoteId(column))
    local rows = self:_cachedExecute(sql, params)

    local key = unqualified(column)
    local values = {}
    for i, row in ipairs(rows) do
        values[i] = row[key]
    end
    return values
end

--- Key of the n-th row, read under the bare column name. A NULL key or a
--- column the query does not select is refused: the row would be lost.
---@param row table
---@param n integer
---@param key string bare column name
---@param method string call shown in the error, e.g. "keyBy('job')"
---@return any
local function rowKey(row, n, key, method)
    local value = row[key]
    if value == nil then
        Helpers.raise(("%s: row %d has no value for '%s' (NULL, or a column the query does not select)")
            :format(method, n, key))
    end
    return value
end

--- Rows (instances on a model query) keyed by `column`; the last row wins on a
--- duplicate key. Keys are the values the driver returns.
---@param column string
---@return table<any, OrvexInstance>
function Methods:keyBy(column)
    assertId(column)
    local key = unqualified(column)
    local method = ("keyBy('%s')"):format(column)
    local byKey = {}
    for n, row in ipairs(self:get()) do
        byKey[rowKey(row, n, key, method)] = row
    end
    return byKey
end

--- `valueColumn` keyed by `keyColumn`, two columns read in one SELECT; the last
--- row wins on a duplicate key and a NULL value leaves its key absent. Both are
--- read back under their bare name: two columns sharing it are refused.
---@param valueColumn string
---@param keyColumn string
---@return table<any, any>
function Methods:pluckKeyed(valueColumn, keyColumn)
    assertId(valueColumn)
    assertId(keyColumn)
    local valueName, keyName = unqualified(valueColumn), unqualified(keyColumn)
    local method = ("pluckKeyed('%s', '%s')"):format(valueColumn, keyColumn)
    local d = self._dialect
    local selectExpr = d:quoteId(keyColumn)
    if valueColumn ~= keyColumn then
        Helpers.ensure(valueName ~= keyName, ("%s: both come back as '%s' and the row keeps only one of them, "
            .. "select them under aliases and use keyBy instead"):format(method, keyName))
        selectExpr = selectExpr .. ", " .. d:quoteId(valueColumn)
    end
    local sql, params = self:_buildSQL(selectExpr)
    local rows = self:_cachedExecute(sql, params)

    local byKey = {}
    for n, row in ipairs(rows) do
        byKey[rowKey(row, n, keyName, method)] = row[valueName]
    end
    return byKey
end

--- The order does not change whether a row exists, and it may name a column
--- the probe's `SELECT 1` no longer has (outside the DISTINCT list, a select
--- alias): it is dropped, unless rows are locked (FOR UPDATE keeps the order).
---@return boolean
function Methods:exists()
    local probe = self:clone()
    probe._limit = 1
    if not probe._lock then probe._orderBy, probe._orderParams = nil, nil end
    local sql, params = probe:_buildSQL("1")
    local rows = self:_cachedExecute(sql, params)
    return #rows > 0
end

OrvexBuilderFetch = Fetch
return Fetch
