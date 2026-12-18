-- core/builder/scan.lua
-- Multi-query reads of the query builder: OFFSET and keyset chunking, and
-- pagination, all with a deterministic order.

local Helpers    = OrvexHelpers or require("utils.helpers")
local Conditions = OrvexBuilderConditions or require("core.builder.conditions")
local Clauses    = OrvexBuilderClauses or require("core.builder.clauses")

local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure
local toPositiveInteger = Conditions.toPositiveInteger
local unqualified = Conditions.unqualified
local setOrder = Clauses.setOrder

---@class OrvexBuilderScan
---@field methods table<string, function> installed on the Builder class
local Scan = {}

--- The Builder class, set by `Scan.bind`: `Builder.MAX_PER_PAGE` is read at
--- call time, so a value changed at startup is honoured.
---@type OrvexBuilder
local Builder

---@param class OrvexBuilder
function Scan.bind(class)
    Builder = class
end

--- Without a total order, MySQL may return rows in a different order for
--- each OFFSET page, repeating or skipping rows. Pages are ordered by the
--- primary key, or by it after the caller's order (column or orderByRaw) to
--- break ties. Grouped,
--- DISTINCT and HAVING queries keep their own order: MySQL rejects an ORDER BY
--- on a column outside the GROUP BY or the select list (errors 1055 and 3065).
---@param self OrvexBuilder a clone the paging owns
---@return OrvexBuilder
local function withStableOrder(self)
    local pk = self._primaryKey
    if not pk or self:_reshapesRows() then return self end
    local qualifiedKey = self._table .. "." .. pk
    local column = self._orderColumn
    if not self._orderBy then return setOrder(self, qualifiedKey, "ASC", true) end
    if column ~= pk and column ~= qualifiedKey then
        local direction = self._orderDirection or "ASC"
        self._orderBy = self._orderBy .. ", " .. self._dialect:quoteId(qualifiedKey) .. " " .. direction
    end
    return self
end

--- Checked before the first page: on an empty table a missing callback would
--- otherwise go unnoticed until the table has rows.
---@param callback any
---@param method string
local function ensureCallback(callback, method)
    if Helpers.isCallable(callback) then return end
    Helpers.raise(("%s(size, callback): callback must be a function"):format(method))
end

--- A limit set on the builder bounds the whole scan: `remaining` rows are
--- still to read (nil: no limit).
---@param size integer
---@param remaining? integer
---@return integer
local function pageSize(size, remaining)
    if remaining and remaining < size then return remaining end
    return size
end

---@class OrvexBuilder
local Methods = {}
Scan.methods = Methods

--- Scans run on uncached clones: caching every chunk of a full-table scan
--- would only evict useful entries.
---@private
---@return OrvexBuilder
function Methods:_scanner()
    local scanner = self:clone()
    scanner._cache = nil
    return scanner
end

--- OFFSET-based chunking. Prefer chunkById on large tables: each chunk
--- makes MySQL skip every previous row. A limit set on the builder caps
--- the total number of rows scanned.
---@param size integer
---@param callback fun(rows: OrvexInstance[], chunkIndex: integer): boolean?
function Methods:chunk(size, callback)
    size = toPositiveInteger(size, "chunk size")
    ensureCallback(callback, "chunk")
    local scanner = withStableOrder(self:_scanner())
    local chunkIndex = 0
    local currentOffset = self._offset or 0
    local remaining = self._limit

    while remaining ~= 0 do
        local limit = pageSize(size, remaining)
        scanner._limit = limit
        scanner._offset = currentOffset
        local results = scanner:get()

        if #results == 0 then break end

        chunkIndex = chunkIndex + 1
        local shouldContinue = callback(results, chunkIndex)
        if shouldContinue == false then break end
        if #results < limit then break end

        currentOffset = currentOffset + limit
        if remaining then remaining = remaining - limit end
    end
end

--- One keyset page: rows after `lastKey` (all rows when nil), by `column`.
---@param self OrvexBuilder
---@param column string
---@param lastKey any
---@param limit integer
---@return OrvexInstance[]
local function keysetPage(self, column, lastKey, limit)
    local page = self:_scanner()
    if lastKey ~= nil then
        page:constrain(function(q) q:where(column, ">", lastKey) end)
    end
    setOrder(page, column, "ASC", true)
    page._limit = limit
    return page:get()
end

--- Keyset chunking: `WHERE column > lastKey ORDER BY column LIMIT size`.
--- Constant cost per chunk whatever the table size. `column` must be unique
--- and present in the selected columns. A limit set on the builder caps
--- the total number of rows scanned; an offset is refused (keyset pages
--- do not skip rows).
---@param size integer
---@param callback fun(rows: OrvexInstance[], chunkIndex: integer): boolean?
---@param column? string defaults to "id"
function Methods:chunkById(size, callback, column)
    size = toPositiveInteger(size, "chunkById size")
    ensureCallback(callback, "chunkById")
    ensure(self._offset == nil, "chunkById() cannot be combined with offset(): use where(column, '>', key) instead")
    column = column or "id"
    assertId(column)
    local key = unqualified(column)
    local lastKey = nil
    local chunkIndex = 0
    local remaining = self._limit

    while remaining ~= 0 do
        local limit = pageSize(size, remaining)
        local results = keysetPage(self, column, lastKey, limit)

        if #results == 0 then break end

        chunkIndex = chunkIndex + 1
        if callback(results, chunkIndex) == false then break end
        if #results < limit then break end
        if remaining then remaining = remaining - limit end

        lastKey = results[#results][key]
        ensure(lastKey ~= nil, ("chunkById: column '%s' is missing from the results"):format(key))
    end
end

---@param page integer
---@param perPage? integer
---@return table
function Methods:paginate(page, perPage)
    page = toPositiveInteger(page or 1, "Page")
    perPage = toPositiveInteger(perPage or 15, "perPage")
    ensure(perPage <= Builder.MAX_PER_PAGE,
        ("paginate(): perPage must be at most %d (Builder.MAX_PER_PAGE), got %d")
            :format(Builder.MAX_PER_PAGE, perPage))
    -- Lua integers wrap: a huge page would give a negative (or zero) OFFSET.
    ensure(page - 1 <= math.maxinteger // perPage,
        ("paginate(): page %d is too large for perPage %d"):format(page, perPage))

    local total = self:count()

    local pageQuery = withStableOrder(self:clone())
    pageQuery._limit = perPage
    pageQuery._offset = (page - 1) * perPage
    local data = pageQuery:get()

    local lastPage = math.ceil(total / perPage)
    if lastPage < 1 then lastPage = 1 end

    return {
        data     = data,
        total    = total,
        page     = page,
        perPage  = perPage,
        lastPage = lastPage,
    }
end

OrvexBuilderScan = Scan
return Scan
