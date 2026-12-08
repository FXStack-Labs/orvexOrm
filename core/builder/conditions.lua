-- core/builder/conditions.lua
-- Pure helpers of the query builder: argument validation, declared column
-- types checked against where values, and the SQL of a single condition.

local Helpers   = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local Validator = OrvexValidator or require("utils.validator")
local Typed     = OrvexQueryTyped or require("core.query.typed")

local ensure = Helpers.ensure
local ensureBindable = BoundValues.ensureBindable
local isBindable = BoundValues.isBindable

---@class OrvexBuilderConditions
local Conditions = {}

-- ─── Argument validation ──────────────────────────────────────────

---@param n any
---@param label string
---@return integer
function Conditions.toNonNegativeInteger(n, label)
    local number = tonumber(n)
    local integer = number and math.tointeger(number)
    ensure(integer and integer >= 0, label .. " must be a non-negative integer")
    return integer
end

---@param n any
---@param label string
---@return integer
function Conditions.toPositiveInteger(n, label)
    local integer = Conditions.toNonNegativeInteger(n, label)
    ensure(integer >= 1, label .. " must be >= 1")
    return integer
end

--- Alias of `Helpers.isCallable` (a function, or a table with a __call metamethod).
Conditions.isCallable = Helpers.isCallable

--- Raises unless `text` is a non-empty string: SQL text inserted as it is.
--- The message is formatted only on failure (whereRaw runs on hot paths).
---@param text any
---@param label string e.g. "whereRaw(clause)"
function Conditions.ensureSqlText(text, label)
    if type(text) == "string" and text:find("%S") ~= nil then return end
    Helpers.raise(("%s requires a non-empty SQL string, got %s")
        :format(label, type(text) == "string" and "''" or type(text)))
end

---@param direction? string
---@param method string
---@return "ASC"|"DESC"
function Conditions.normalizeDirection(direction, method)
    direction = type(direction) == "string" and direction:upper() or direction or "ASC"
    ensure(direction == "ASC" or direction == "DESC", method .. " direction must be ASC or DESC")
    return direction
end

---@param column string
---@return string
function Conditions.unqualified(column)
    return column:match("([^.]+)$")
end

-- ─── Declared column types ────────────────────────────────────────

--- Operators whose value is not compared as the column's type: a LIKE
--- pattern is a string whatever the column, IS only takes NULL.
local UNTYPED_OPERATORS = { LIKE = true, ["NOT LIKE"] = true, IS = true, ["IS NOT"] = true }

--- Operators whose value is an array of values.
local LIST_OPERATORS = { IN = true, ["NOT IN"] = true, BETWEEN = true, ["NOT BETWEEN"] = true }

local SCALAR_TYPES = { string = true, number = true, boolean = true }

--- A decimal string the text protocol may return for a numeric column:
--- optional minus, no leading zero (but "0" and "0.x"), optional fraction.
--- Hexadecimal, exponents, padding and leading zeros ("0612...") are text.
---@param value string
---@return boolean
function Conditions.isCanonicalDecimal(value)
    local integerPart = value:match("^%-?(%d+)$") or value:match("^%-?(%d+)%.%d+$")
    if not integerPart then return false end
    return integerPart == "0" or integerPart:sub(1, 1) ~= "0"
end

---@param field string
---@param value any
---@param fieldType OrvexFieldType
---@param label string
local function checkScalarType(field, value, fieldType, label)
    -- Other values (tables, functions...) are refused by the bindability
    -- checks, with a message about the value itself.
    if not SCALAR_TYPES[type(value)] or fieldType == "json" then return end
    if fieldType == "boolean" and (value == 0 or value == 1) then return end
    -- Keys read back from the database (BIGINT / DECIMAL through the text
    -- protocol) arrive as decimal strings: MySQL converts the value, not
    -- the column, so they compare as the number they spell.
    local numeric = fieldType == "number" or fieldType == "float"
    if numeric and type(value) == "string" and Conditions.isCanonicalDecimal(value) then return end
    local ok, err = Validator.checkType(field, value, fieldType)
    ensure(ok, ("%s: %s"):format(label, err))
end

--- Refuses a where value whose type differs from the column's declared
--- type: MySQL would convert instead of comparing (`code = 0` matches every
--- non-numeric VARCHAR). string / date / datetime / timestamp columns take
--- strings, number / float numbers (or canonical decimal strings), boolean
--- booleans (or 0 / 1); auto and json columns, undeclared columns, LIKE and
--- IS are not checked.
---@param field string unqualified column name
---@param operator string upper-case operator
---@param value any a scalar, or the array of IN / BETWEEN
---@param fieldType? OrvexFieldType
---@param label string
function Conditions.checkWhereType(field, operator, value, fieldType, label)
    if fieldType == nil or UNTYPED_OPERATORS[operator] then return end
    if LIST_OPERATORS[operator] and type(value) == "table" then
        for _, element in ipairs(value) do checkScalarType(field, element, fieldType, label) end
        return
    end
    checkScalarType(field, value, fieldType, label)
end

--- Declared type of `field` when it is a column of `tableName` (unqualified,
--- or qualified by the table or its alias).
---@param fields? table<string, OrvexFieldType>
---@param field string
---@param tableName string
---@param alias? string
---@return OrvexFieldType|nil
function Conditions.declaredType(fields, field, tableName, alias)
    if not fields then return nil end
    local qualifier, column = field:match("^([^.]+)%.([^.]+)$")
    if not qualifier then return fields[field] end
    if qualifier ~= tableName and qualifier ~= alias then return nil end
    return fields[column]
end

-- ─── SQL of a single condition ────────────────────────────────────

--- Copy of an IN / BETWEEN array whose elements are all bindable. A nil
--- hole is refused: ipairs stops at it, so the values after it would be
--- silently dropped (`#` may stop at the hole too, so the keys are counted).
--- The label of an element is only formatted for a value that is refused.
---@param field string
---@param op string
---@param values any[]
---@return any[]
local function bindableList(field, op, values)
    local list = {}
    for i, element in ipairs(values) do
        if not isBindable(element) then
            ensureBindable(element, ("%s('%s') element %d"):format(op, field, i))
        end
        list[i] = element
    end
    ensure(not Helpers.hasArrayHole(values), ("%s('%s'): the array has a nil hole"):format(op, field))
    return list
end

---@class OrvexConditionColumn
---@field dialect OrvexDialect
---@field declaredType? string declared type of the column, when known
---@field primaryKey? string primary key of the builder's table (stays case-sensitive)

---@param target OrvexConditionColumn
---@param column string quoted column
---@param field string
---@param op "IN"|"NOT IN"
---@param value any
---@param maxInValues integer current `Builder.MAX_IN_VALUES`
---@return string clause
---@return any[] params
local function inSQL(target, column, field, op, value, maxInValues)
    ensure(type(value) == "table" and #value > 0, op .. " requires a non-empty array")
    ensure(#value <= maxInValues,
        ("%s('%s') accepts at most %d values (Builder.MAX_IN_VALUES), got %d")
            :format(op, field, maxInValues, #value))
    local list = bindableList(field, op, value)
    local folds = Typed.foldsCase(target.declaredType, Conditions.unqualified(field), target.primaryKey, op, list)
    return Typed.inList(target.dialect, column, op, #list, folds), Typed.params(target.dialect, list, target.declaredType)
end

--- SQL and params of `field op value`, the operator already validated, in the dialect of
--- `target`: LIKE is case-insensitive (ILIKE on PostgreSQL, on a text cast for a column
--- not declared `string`), equality on a declared `string` column too (ADR 0007), an
--- `exact_string` column keeps the case, values normalised to the declared type.
---@param target OrvexConditionColumn
---@param field string
---@param op string upper-case, valid operator
---@param value any
---@param maxInValues integer current `Builder.MAX_IN_VALUES`
---@return string clause
---@return any[] params
function Conditions.conditionSQL(target, field, op, value, maxInValues)
    local d = target.dialect
    local column = d:quoteId(field)

    if op == "IN" or op == "NOT IN" then
        return inSQL(target, column, field, op, value, maxInValues)
    elseif op == "BETWEEN" then
        ensure(type(value) == "table" and #value == 2, "BETWEEN requires a table with 2 values")
        return column .. " BETWEEN ? AND ?", Typed.params(d, bindableList(field, op, value), target.declaredType)
    elseif op == "IS" or op == "IS NOT" then
        ensure(value == "NULL", "IS/IS NOT only supports NULL (use whereNull / whereNotNull)")
        return column .. " " .. op .. " NULL", {}
    end
    ensureBindable(value, ("where('%s', '%s')"):format(field, op))
    if op == "LIKE" or op == "NOT LIKE" then
        return d:likeClause(column, op == "NOT LIKE", target.declaredType), { value }
    end
    local folds = Typed.foldsCase(target.declaredType, Conditions.unqualified(field), target.primaryKey, op, value)
    return Typed.comparison(d, column, op, folds), { Typed.param(d, value, target.declaredType) }
end

OrvexBuilderConditions = Conditions
return Conditions
