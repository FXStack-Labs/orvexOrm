-- core/builder/where.lua
-- WHERE conditions of the query builder: where / orWhere, constraints,
-- column comparisons, IN lists and subqueries, BETWEEN, LIKE, NULL, EXISTS.

local Helpers    = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local Conditions = OrvexBuilderConditions or require("core.builder.conditions")

local assertId = Helpers.assertSafeIdentifier
local assertOp = Helpers.assertValidOperator
local ensure   = Helpers.ensure
local ensureBindable = BoundValues.ensureBindable
local ensureBindableParams = BoundValues.ensureBindableParams
local unqualified = Conditions.unqualified

---@class OrvexBuilderWhere
---@field methods table<string, function> installed on the Builder class
local Where = {}

--- The Builder class, set by `Where.bind`: its limits and type checks are
--- read at call time, so a value changed at startup is honoured.
---@type OrvexBuilder
local Builder

---@param class OrvexBuilder
function Where.bind(class)
    Builder = class
end

-- ─── Building blocks ──────────────────────────────────────────────

---@param self OrvexBuilder
---@param field string
---@return OrvexFieldType|nil
local function declaredType(self, field)
    return Builder.declaredType(self._fields, field, self._table, self._tableAlias)
end

---@param self OrvexBuilder
---@param field string
---@param operator string
---@param value any
---@return string clause
---@return any[] params
function Where.buildCondition(self, field, operator, value)
    assertId(field)
    ensure(type(operator) == "string", ("Invalid SQL operator: '%s'"):format(tostring(operator)))
    local op = operator:upper()
    assertOp(op)
    local fieldType = declaredType(self, field)
    local target = { dialect = self._dialect, declaredType = fieldType, primaryKey = self._primaryKey }
    local clause, params = Conditions.conditionSQL(target, field, op, value, Builder.MAX_IN_VALUES)
    Builder.checkWhereType(unqualified(field), op, value, fieldType, ("where('%s', '%s')"):format(field, op))
    return clause, params
end

local buildCondition = Where.buildCondition

--- Equality on `field`, or the condition of an ORM.op marker. Any other
--- table is refused: it is usually data a client shaped as `{ op, value }`.
---@param self OrvexBuilder
---@param field string
---@param value any
---@return string clause
---@return any[] params
local function equalityOrMarker(self, field, value)
    if Helpers.isOp(value) then
        return buildCondition(self, field, value.operator, value.value)
    end
    ensure(type(value) ~= "table" or Helpers.isNull(value),
        ("where('%s'): a plain table is not a value; build operator conditions with ORM.op(operator, value)")
            :format(field))
    return buildCondition(self, field, "=", value)
end

---@param self OrvexBuilder
---@param orFlag boolean
---@param clause string
---@param params any[]
local function pushWhere(self, orFlag, clause, params)
    self._wheres[#self._wheres + 1] = { clause = clause, params = params, or_flag = orFlag or nil }
    return self
end

---@param self OrvexBuilder
---@param clause string
---@param params any[]
---@return OrvexBuilder
function Where.andWhere(self, clause, params)
    return pushWhere(self, false, clause, params)
end

local andWhere = Where.andWhere

---@param method string
---@param field string
---@param value any
local function ensureValueGiven(method, field, value)
    ensure(value ~= nil, ("%s('%s'): value is nil, use whereNull() / whereNotNull() for NULL checks")
        :format(method, field))
end

--- Shared implementation of where() / orWhere(). The argument count tells
--- `where(field, value)` apart from `where(field, operator, nil)`: an explicit
--- nil value is an error rather than a silent `field = operator`.
---@param self OrvexBuilder
---@param method string
---@param orFlag? boolean
---@param field string|table
---@param ... any operator?, value
---@return OrvexBuilder
local function addWhere(self, method, orFlag, field, ...)
    local argc = select("#", ...)

    if type(field) == "table" then
        Helpers.refuseEmptyWhere(field, method)
        for _, k in ipairs(Helpers.sortedKeys(field)) do
            pushWhere(self, orFlag, equalityOrMarker(self, k, field[k]))
        end
        return self
    end

    ensure(type(field) == "string" and argc >= 1, ("Invalid %s() arguments"):format(method))

    if argc == 1 then
        local value = ...
        ensureValueGiven(method, field, value)
        return pushWhere(self, orFlag, equalityOrMarker(self, field, value))
    end

    local operator, value = ...
    ensureValueGiven(method, field, value)
    return pushWhere(self, orFlag, buildCondition(self, field, operator, value))
end

--- Values are always bound as placeholders: a string is never read as a
--- subquery, since whereIn values often come from client net events. Use
--- whereInSub() / whereNotInSub() for a subquery.
---@param self OrvexBuilder
---@param method string
---@param operator "IN"|"NOT IN"
---@param column string
---@param values any[]
local function addIn(self, method, operator, column, values)
    assertId(column)
    ensure(type(values) == "table",
        ("%s('%s') requires an array of values, got %s (use %sSub() for a subquery)")
            :format(method, column, type(values), method))
    ensure(#values > 0, method .. " requires a non-empty array")
    return andWhere(self, buildCondition(self, column, operator, values))
end

--- The subquery is inserted verbatim: NEVER interpolate user input into it,
--- always pass values through `subParams`.
---@param self OrvexBuilder
---@param method string
---@param operator "IN"|"NOT IN"
---@param column string
---@param subSQL string
---@param subParams? any[]
local function addInSub(self, method, operator, column, subSQL, subParams)
    assertId(column)
    ensure(type(subSQL) == "string", ("%s('%s') requires a SQL string"):format(method, column))
    local params = ensureBindableParams(subParams or {}, ("%s('%s')"):format(method, column))
    return andWhere(self, self._dialect:quoteId(column) .. " " .. operator .. " (" .. subSQL .. ")", params)
end

---@param self OrvexBuilder
---@param operator "BETWEEN"|"NOT BETWEEN"
local function addBetween(self, operator, column, min, max)
    assertId(column)
    ensureBindable(min, ("%s('%s') min"):format(operator, column))
    ensureBindable(max, ("%s('%s') max"):format(operator, column))
    local fieldType = declaredType(self, column)
    Builder.checkWhereType(unqualified(column), operator, { min, max }, fieldType, ("%s('%s')"):format(operator, column))
    local d = self._dialect
    return andWhere(self, d:quoteId(column) .. " " .. operator .. " ? AND ?",
        { d:normalizeParam(min, fieldType), d:normalizeParam(max, fieldType) })
end

--- Operators that compare two columns; IN, BETWEEN or IS would build
--- malformed SQL.
local COLUMN_OPERATORS = { ["="] = true, ["!="] = true, ["<>"] = true,
    [">"] = true, ["<"] = true, [">="] = true, ["<="] = true }

-- ─── Chainable methods ────────────────────────────────────────────

---@class OrvexBuilder
local Methods = {}
Where.methods = Methods

---@param field string|table<string, OrvexWhereValue>
---@param operator? OrvexWhereOperator|any
---@param value? any
---@return OrvexBuilder
function Methods:where(field, ...)
    return addWhere(self, "where", false, field, ...)
end

---@param field string|table<string, OrvexWhereValue>
---@param operator? OrvexWhereOperator|any
---@param value? any
---@return OrvexBuilder
function Methods:orWhere(field, ...)
    return addWhere(self, "orWhere", true, field, ...)
end

--- Registers every condition added by `apply` as a constraint: constraints
--- are AND-ed in front of the user conditions, which are parenthesised, so
--- an orWhere can never bypass them (soft delete, whereHas correlation...).
---@param apply fun(builder: OrvexBuilder)
---@return OrvexBuilder
function Methods:constrain(apply)
    local userWheres = self._wheres
    self._wheres = self._constraints
    local ok, err = pcall(apply, self)
    self._wheres = userWheres
    if not ok then error(err, 0) end
    return self
end

--- Compares two columns: `whereColumn(a, b)` or `whereColumn(a, op, b)`.
---@param first string
---@param operator "="|"!="|"<>"|">"|"<"|">="|"<="|string
---@param second? string
---@return OrvexBuilder
function Methods:whereColumn(first, operator, second)
    if second == nil then
        operator, second = "=", operator
    end
    assertId(first)
    assertId(second)
    ensure(COLUMN_OPERATORS[operator],
        ("whereColumn(): '%s' is not a comparison operator (=, !=, <>, >, <, >=, <=)"):format(tostring(operator)))
    local d = self._dialect
    return andWhere(self, d:quoteId(first) .. " " .. operator .. " " .. d:quoteId(second), {})
end

--- Escape hatch for conditions the builder cannot express.
--- The clause is inserted verbatim: NEVER interpolate user input into it,
--- always pass values through `params`.
---@param clause string
---@param params? any[]
---@return OrvexBuilder
function Methods:whereRaw(clause, params)
    Conditions.ensureSqlText(clause, "whereRaw()")
    return andWhere(self, "(" .. clause .. ")", ensureBindableParams(params or {}, "whereRaw()"))
end

---@param column string
---@param values any[]
---@return OrvexBuilder
function Methods:whereIn(column, values)
    return addIn(self, "whereIn", "IN", column, values)
end

---@param column string
---@param values any[]
---@return OrvexBuilder
function Methods:whereNotIn(column, values)
    return addIn(self, "whereNotIn", "NOT IN", column, values)
end

--- `column IN (subSQL)`.
---@param column string
---@param subSQL string
---@param subParams? any[]
---@return OrvexBuilder
function Methods:whereInSub(column, subSQL, subParams)
    return addInSub(self, "whereInSub", "IN", column, subSQL, subParams)
end

--- `column NOT IN (subSQL)`.
---@param column string
---@param subSQL string
---@param subParams? any[]
---@return OrvexBuilder
function Methods:whereNotInSub(column, subSQL, subParams)
    return addInSub(self, "whereNotInSub", "NOT IN", column, subSQL, subParams)
end

---@param column string
---@param min any
---@param max any
---@return OrvexBuilder
function Methods:whereBetween(column, min, max)
    return addBetween(self, "BETWEEN", column, min, max)
end

---@param column string
---@param min any
---@param max any
---@return OrvexBuilder
function Methods:whereNotBetween(column, min, max)
    return addBetween(self, "NOT BETWEEN", column, min, max)
end

---@param column string
---@param pattern string
---@return OrvexBuilder
function Methods:whereLike(column, pattern)
    return andWhere(self, buildCondition(self, column, "LIKE", pattern))
end

---@param column string
---@return OrvexBuilder
function Methods:whereNull(column)
    return andWhere(self, buildCondition(self, column, "IS", "NULL"))
end

---@param column string
---@return OrvexBuilder
function Methods:whereNotNull(column)
    return andWhere(self, buildCondition(self, column, "IS NOT", "NULL"))
end

---@param subSQL string
---@param subParams? any[]
---@return OrvexBuilder
function Methods:whereExists(subSQL, subParams)
    Conditions.ensureSqlText(subSQL, "whereExists()")
    return andWhere(self, "EXISTS (" .. subSQL .. ")", ensureBindableParams(subParams or {}, "whereExists()"))
end

OrvexBuilderWhere = Where
return Where
