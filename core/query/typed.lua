-- core/query/typed.lua
-- Column-typed SQL shared by core/query.lua and the query builder (plan 2.0 J7, ADR 0007):
-- an equality on a declared `string` column goes through the dialect (LOWER() on
-- PostgreSQL, unchanged on MySQL whose collations already ignore case), and every bound
-- value is normalised to its column's declared type (0 / 1 for a boolean column).

---@class OrvexQueryTyped
local Typed = {}

--- `?, ?, ?` lists by length: short IN lists of the same size come back often. Only
--- those are kept: a client could otherwise grow the cache with every length up to
--- Builder.MAX_IN_VALUES.
local MAX_CACHED_PLACEHOLDERS = 64
---@type table<integer, string>
local placeholderLists = {}

---@param count integer
---@return string
local function placeholders(count)
    local list = placeholderLists[count]
    if list then return list end
    list = string.rep("?, ", count):sub(1, -3)
    if count <= MAX_CACHED_PLACEHOLDERS then placeholderLists[count] = list end
    return list
end

--- Operators the dialects compare without case (Dialect:stringEquals).
local FOLDED_OPERATORS = { ["="] = true, ["!="] = true, ["<>"] = true, IN = true, ["NOT IN"] = true }

---@param column string unqualified column
---@param primaryKey? string|string[]
---@return boolean
local function isPrimary(column, primaryKey)
    if type(primaryKey) ~= "table" then return column == primaryKey end
    for _, name in ipairs(primaryKey) do
        if name == column then return true end
    end
    return false
end

---@param value any a scalar, or the array of an IN list
---@return boolean
local function isText(value)
    if type(value) == "string" then return true end
    if type(value) ~= "table" or #value == 0 then return false end
    for _, element in ipairs(value) do
        if type(element) ~= "string" then return false end
    end
    return true
end

--- Whether `column op value` ignores case: a declared `string` column outside the primary
--- key (primary keys stay case-sensitive), compared with text by =, !=, <>, IN or NOT IN.
---@param declaredType? string
---@param column string unqualified column
---@param primaryKey? string|string[]
---@param op string upper-case operator
---@param value any
---@return boolean
function Typed.foldsCase(declaredType, column, primaryKey, op, value)
    return declaredType == "string" and FOLDED_OPERATORS[op] == true and isText(value)
        and not isPrimary(column, primaryKey)
end

--- `col op ?`, or the dialect's case-insensitive comparison.
---@param d OrvexDialect
---@param quoted string quoted column
---@param op string upper-case operator
---@param folds boolean
---@return string
function Typed.comparison(d, quoted, op, folds)
    if folds then return d:stringEquals(quoted, op) end
    return quoted .. " " .. op .. " ?"
end

--- `col IN (?, ?)`, or the dialect's case-insensitive list.
---@param d OrvexDialect
---@param quoted string quoted column
---@param op "IN"|"NOT IN"
---@param count integer
---@param folds boolean
---@return string
function Typed.inList(d, quoted, op, count, folds)
    if folds then return d:stringEquals(quoted, op, count) end
    return quoted .. " " .. op .. " (" .. placeholders(count) .. ")"
end

--- `value` as the dialect binds it for a column of `declaredType` (PostgreSQL refuses
--- boolean = integer). Binary markers and other values go through unchanged.
---@param d OrvexDialect
---@param value any
---@param declaredType? string
---@return any
function Typed.param(d, value, declaredType)
    if declaredType == nil then return value end
    return d:normalizeParam(value, declaredType)
end

--- Copy of an IN / BETWEEN list with each element normalised to `declaredType`.
---@param d OrvexDialect
---@param values any[]
---@param declaredType? string
---@return any[]
function Typed.params(d, values, declaredType)
    if declaredType == nil then return values end
    local out = {}
    for i, value in ipairs(values) do out[i] = d:normalizeParam(value, declaredType) end
    return out
end

OrvexQueryTyped = Typed
return Typed
