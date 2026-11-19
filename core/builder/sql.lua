-- core/builder/sql.lua
-- SQL assembly of the query builder: WHERE (constraints first), FROM and
-- joins, GROUP BY / HAVING, paging, and the count / aggregate wrappers.

local Helpers = OrvexHelpers or require("utils.helpers")

local quoteId  = Helpers.quoteId
local quoteColumnList = Helpers.quoteColumnList

--- MySQL has no "OFFSET without LIMIT": the documented idiom is the largest
--- BIGINT UNSIGNED value as LIMIT.
local UNBOUNDED_LIMIT = "18446744073709551615"

---@class OrvexBuilderSQL
---@field methods table<string, function> installed on the Builder class
local SQL = {}

---@param entries OrvexWhereEntry[]
---@param params any[] appended in place
---@return string
local function joinConditions(entries, params)
    local parts = {}
    for i, w in ipairs(entries) do
        if i == 1 then
            parts[1] = w.clause
        else
            parts[#parts + 1] = (w.or_flag and "OR " or "AND ") .. w.clause
        end
        for _, p in ipairs(w.params) do
            params[#params + 1] = p
        end
    end
    return table.concat(parts, " ")
end

---@class OrvexBuilder
local Methods = {}
SQL.methods = Methods

--- Builds `WHERE c1 AND c2 AND (user conditions)`; the user conditions are
--- only parenthesised when constraints exist and there is more than one.
---@private
---@return string clause starts with " WHERE " or is empty
---@return any[] params
function Methods:_buildWhere()
    local params = {}
    local constraints = joinConditions(self._constraints, params)
    local userConditions = joinConditions(self._wheres, params)

    if constraints == "" and userConditions == "" then
        return "", params
    end
    if constraints == "" then
        return " WHERE " .. userConditions, params
    end
    if userConditions == "" then
        return " WHERE " .. constraints, params
    end
    if #self._wheres > 1 then
        userConditions = "(" .. userConditions .. ")"
    end
    return " WHERE " .. constraints .. " AND " .. userConditions, params
end

--- FROM, joins, WHERE, GROUP BY and HAVING: everything but the select list
--- and the paging clauses.
---@private
---@return string sql starts with " FROM "
---@return any[] params
function Methods:_buildBody()
    local from = quoteId(self._table)
    if self._tableAlias then from = from .. " AS " .. quoteId(self._tableAlias) end
    local parts = { " FROM " .. from }

    for _, j in ipairs(self._joins) do
        parts[#parts + 1] = " " .. j
    end

    local whereSQL, params = self:_buildWhere()
    parts[#parts + 1] = whereSQL

    if self._groupBy then
        parts[#parts + 1] = " GROUP BY " .. quoteColumnList(self._groupBy)
    end

    if self._having then
        parts[#parts + 1] = " HAVING " .. self._having
        for _, p in ipairs(self._havingParams) do
            params[#params + 1] = p
        end
    end

    return table.concat(parts), params
end

---@private
---@return string
function Methods:_buildPaging()
    local parts = {}
    if self._orderBy then
        parts[#parts + 1] = " ORDER BY " .. self._orderBy
    end
    if self._limit then
        parts[#parts + 1] = " LIMIT " .. self._limit
    elseif self._offset then
        parts[#parts + 1] = " LIMIT " .. UNBOUNDED_LIMIT
    end
    if self._offset then
        parts[#parts + 1] = " OFFSET " .. self._offset
    end
    return table.concat(parts)
end

---@private
---@param selectExpr string
---@return string
function Methods:_selectClause(selectExpr)
    local keyword = self._distinct and "SELECT DISTINCT " or "SELECT "
    return keyword .. quoteColumnList(selectExpr)
end

---@private
---@param selectExpr? string
---@return string sql
---@return any[] params
function Methods:_buildSQL(selectExpr)
    local body, params = self:_buildBody()
    return self:_selectClause(selectExpr or self:_defaultSelect()) .. body .. self:_buildPaging(), params
end

--- A model query wraps every row as an instance of its own table, keyed by
--- the row's primary key. With joins, `*` would let a joined table's
--- same-named column (`id`...) overwrite it, and the instance's writes
--- would hit another row: the default select becomes `table`.*.
---@private
---@return string
function Methods:_defaultSelect()
    if self._selects == "*" and self._wrapFn and #self._joins > 0 then
        return self._table .. ".*"
    end
    return self._selects
end

--- Select list of the derived table a count wraps. A `*` select would
--- copy same-named columns of joined tables into it, which MySQL rejects
--- (duplicate column name): it becomes the group-by columns, or the main
--- table's columns.
---@private
---@return string
function Methods:_countedSelect()
    if self._selects ~= "*" then return self._selects end
    return self._groupBy or (self._table .. ".*")
end

--- DISTINCT, GROUP BY and HAVING change what a "row" is: counts and
--- aggregates then run over the query as a derived table.
---@private
---@return boolean
function Methods:_reshapesRows()
    return self._distinct or self._groupBy ~= nil or self._having ~= nil
end

--- `fnExpr` computed over the rows the query would return, ignoring
--- ORDER BY / LIMIT / OFFSET. Over a derived table (see `_reshapesRows`),
--- columns must be qualified with its alias `t`.
---@private
---@param directExpr string select expression over the query's own table
---@param derivedExpr string the same expression over the derived table `t`
---@return string sql
---@return any[] params
function Methods:_buildAggregateSQL(directExpr, derivedExpr)
    local body, params = self:_buildBody()
    if not self:_reshapesRows() then
        return "SELECT " .. directExpr .. body, params
    end
    local inner = self:_selectClause(self:_countedSelect()) .. body
    return "SELECT " .. derivedExpr .. " FROM (" .. inner .. ") AS t", params
end

---@private
---@return string sql
---@return any[] params
function Methods:_buildCountSQL()
    return self:_buildAggregateSQL("COUNT(*) AS cnt", "COUNT(*) AS cnt")
end

---@return string sql
---@return any[] params
function Methods:toSQL()
    return self:_buildSQL()
end

OrvexBuilderSQL = SQL
return SQL
