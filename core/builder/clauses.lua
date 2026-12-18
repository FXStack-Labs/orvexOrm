-- core/builder/clauses.lua
-- Chainable clauses of the query builder besides WHERE: select list,
-- joins, GROUP BY / HAVING, ordering, LIMIT / OFFSET and cursors.

local Helpers    = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local Conditions = OrvexBuilderConditions or require("core.builder.conditions")
local Where      = OrvexBuilderWhere or require("core.builder.where")

local assertId = Helpers.assertSafeIdentifier
local ensure   = Helpers.ensure
local ensureBindable = BoundValues.ensureBindable
local ensureBindableParams = BoundValues.ensureBindableParams
local toNonNegativeInteger = Conditions.toNonNegativeInteger
local normalizeDirection = Conditions.normalizeDirection

---@class OrvexBuilderClauses
---@field methods table<string, function> installed on the Builder class
local Clauses = {}

--- Sets the ORDER BY, remembering its column and direction for the paging
--- tie-breaker. A caller's order puts NULL first in ASC and last in DESC on every
--- dialect (MySQL's order, `NULLS FIRST / LAST` on PostgreSQL). A keyset order
--- (`keyset`: cursors, chunkById, the primary key of a page) skips that clause: its
--- column is filtered by `>` / `<` or is a key, so it holds no NULL, and the plain
--- order keeps the column's index usable on PostgreSQL.
---@param self OrvexBuilder
---@param column string
---@param direction "ASC"|"DESC"
---@param keyset? boolean
---@return OrvexBuilder
function Clauses.setOrder(self, column, direction, keyset)
    assertId(column)
    local d = self._dialect
    self._orderBy = d:quoteId(column) .. " " .. direction .. (keyset and "" or d:orderNulls(direction))
    self._orderParams = nil
    self._orderColumn = column
    self._orderDirection = direction
    return self
end

local setOrder = Clauses.setOrder

---@param self OrvexBuilder
---@param kind "LEFT"|"INNER"|"RIGHT"
local function addJoin(self, kind, joinTable, col1, col2)
    assertId(joinTable)
    assertId(col1)
    assertId(col2)
    local d = self._dialect
    self._joins[#self._joins + 1] = ("%s JOIN %s ON %s = %s"):format(
        kind, d:quoteId(joinTable), d:quoteId(col1), d:quoteId(col2)
    )
    return self
end

---@param self OrvexBuilder
---@param method string
---@param ascendingOp ">"|"<"
---@param descendingOp ">"|"<"
local function addCursor(self, method, column, value, direction, ascendingOp, descendingOp)
    direction = normalizeDirection(direction, method)
    local op = direction == "DESC" and descendingOp or ascendingOp
    local clause, params = Where.buildCondition(self, column, op, value)
    -- A constraint, like chunkById's key: an orWhere cannot bypass it.
    self:constrain(function(q) Where.andWhere(q, clause, params) end)
    return setOrder(self, column, direction, true)
end

-- ─── Chainable methods ────────────────────────────────────────────

---@class OrvexBuilder
local Methods = {}
Clauses.methods = Methods

---@param columns string
---@return OrvexBuilder
function Methods:select(columns)
    Conditions.ensureSqlText(columns, "select()")
    self._selects = columns
    return self
end

---@return OrvexBuilder
function Methods:distinct()
    self._distinct = true
    return self
end

---@param joinTable string
---@param col1 string
---@param col2 string
---@return OrvexBuilder
function Methods:leftJoin(joinTable, col1, col2)
    return addJoin(self, "LEFT", joinTable, col1, col2)
end

---@param joinTable string
---@param col1 string
---@param col2 string
---@return OrvexBuilder
function Methods:innerJoin(joinTable, col1, col2)
    return addJoin(self, "INNER", joinTable, col1, col2)
end

---@param joinTable string
---@param col1 string
---@param col2 string
---@return OrvexBuilder
function Methods:rightJoin(joinTable, col1, col2)
    return addJoin(self, "RIGHT", joinTable, col1, col2)
end

--- Comma-separated GROUP BY list. Like select(), plain column names are
--- quoted and any other entry (expressions, functions) is inserted verbatim:
--- the string must NEVER come from client input. nil or false removes the GROUP BY.
---@param columns? string
---@return OrvexBuilder
function Methods:groupBy(columns)
    if columns then Conditions.ensureSqlText(columns, "groupBy()") end
    self._groupBy = columns or nil
    return self
end

--- HAVING condition with `?` placeholders bound to the varargs. The clause
--- is inserted verbatim: NEVER interpolate user input into it. A second
--- call is AND-ed with the first (`(a) AND (b)`), its params appended.
---@param clause string
---@param ... any
---@return OrvexBuilder
function Methods:having(clause, ...)
    ensure(type(clause) == "string", ("having() requires a SQL string, got %s"):format(type(clause)))
    local packed = table.pack(...)
    local params = Helpers.shallowCopy(self._havingParams)
    for i = 1, packed.n do
        ensureBindable(packed[i], ("having() param %d"):format(i))
        params[#params + 1] = packed[i]
    end
    self._having = self._having and ("(%s) AND (%s)"):format(self._having, clause) or clause
    self._havingParams = params
    return self
end

---@param column string
---@param direction? "ASC"|"DESC"
---@return OrvexBuilder
function Methods:orderBy(column, direction)
    return setOrder(self, column, normalizeDirection(direction, "orderBy"))
end

--- ORDER BY expression the column methods cannot write (`FIELD(status, ?, ?)`,
--- `CASE ... END`), with `?` placeholders bound to `params`. Like whereRaw, the
--- text is inserted as it is: NEVER build it from client input. It replaces any
--- previous order, and a later orderBy, cursor or chunkById replaces it.
--- paginate() and chunk() add the primary key after it to break ties.
---@param sql string
---@param params? any[]
---@return OrvexBuilder
function Methods:orderByRaw(sql, params)
    Conditions.ensureSqlText(sql, "orderByRaw()")
    params = Helpers.shallowCopy(ensureBindableParams(params or {}, "orderByRaw()"))
    self._orderBy = sql
    self._orderParams = #params > 0 and params or nil
    self._orderColumn = nil
    self._orderDirection = nil
    return self
end

---@param column string
---@return OrvexBuilder
function Methods:orderByDesc(column)
    return setOrder(self, column, "DESC")
end

---@param column string
---@return OrvexBuilder
function Methods:orderByAsc(column)
    return setOrder(self, column, "ASC")
end

---@param column? string
---@return OrvexBuilder
function Methods:latest(column)
    return setOrder(self, column or "created_at", "DESC")
end

---@param column? string
---@return OrvexBuilder
function Methods:oldest(column)
    return setOrder(self, column or "created_at", "ASC")
end

--- Accepts integral numbers or numeric strings; anything else raises, so
--- client input can never reach the SQL text.
---@param n integer
---@return OrvexBuilder
function Methods:limit(n)
    self._limit = toNonNegativeInteger(n, "limit")
    return self
end

---@param n integer
---@return OrvexBuilder
function Methods:offset(n)
    self._offset = toNonNegativeInteger(n, "offset")
    return self
end

---@param column string
---@param value any
---@param direction? "ASC"|"DESC"
---@return OrvexBuilder
function Methods:after(column, value, direction)
    return addCursor(self, "after", column, value, direction, ">", "<")
end

---@param column string
---@param value any
---@param direction? "ASC"|"DESC"
---@return OrvexBuilder
function Methods:before(column, value, direction)
    return addCursor(self, "before", column, value, direction, "<", ">")
end

local LOCK_OUTSIDE = "[OrvexORM] lockForUpdate() works only inside ORM.interactive, on a model bound with "
    .. "tx:model(Model): a lock taken outside a transaction ends with the statement"

--- Locks the rows read (SELECT ... FOR UPDATE) until the interactive transaction ends.
--- Only on a model bound with tx:model: the shared pool has no transaction to hold the lock.
---@return OrvexBuilder
function Methods:lockForUpdate()
    Helpers.ensure(type(self._adapter) == "table" and self._adapter.interactive == true, LOCK_OUTSIDE)
    self._lock = true
    return self
end

OrvexBuilderClauses = Clauses
return Clauses
