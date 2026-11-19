-- core/query.lua
-- Pure SQL query builder. Returns { sql = "...", params = { ... } }.
-- Every function is stateless -- no side-effects, no database calls.

local Helpers = OrvexHelpers or require("utils.helpers")

local assertId = Helpers.assertSafeIdentifier
local quoteId = Helpers.quoteId
local sortedKeys = Helpers.sortedKeys
local table_concat = table.concat

---@param keys string[]
local function validateKeys(keys)
    for _, k in ipairs(keys) do
        assertId(k)
    end
end

---@param keys string[]
---@return string
local function columnList(keys)
    local quoted = {}
    for i, k in ipairs(keys) do
        quoted[i] = quoteId(k)
    end
    return table_concat(quoted, ", ")
end

--- Builds `` `k` = ? `` for each key and appends the matching values.
---@param keys string[]
---@param values table<string, any>
---@param params any[] appended in place
---@return string[]
local function equalities(keys, values, params)
    local parts = {}
    for i, k in ipairs(keys) do
        parts[i] = quoteId(k) .. " = ?"
        params[#params + 1] = values[k]
    end
    return parts
end

--- A written value as SQL: `NULL` for ORM.NULL, otherwise `?` with the
--- value appended to `params`. Like a where value, it must be a scalar the
--- driver binds as data (a table or NaN is refused before reaching it).
---@param label string e.g. "update('users')"
---@param column string
---@param value any
---@param params any[] appended in place
---@return string
local function dataPlaceholder(label, column, value, params)
    if Helpers.isNull(value) then return "NULL" end
    Helpers.ensureBindable(value, ("%s column '%s'"):format(label, column))
    params[#params + 1] = value
    return "?"
end

--- `(?, NULL, ...)`: one placeholder per key of `row`, in `keys` order.
---@param label string
---@param keys string[]
---@param row table<string, any>
---@param params any[] appended in place
---@return string
local function valuesTuple(label, keys, row, params)
    local parts = {}
    for i, k in ipairs(keys) do
        parts[i] = dataPlaceholder(label, k, row[k], params)
    end
    return "(" .. table_concat(parts, ", ") .. ")"
end

--- `` `k` = ? `` (or `` = NULL``) for each written column.
---@param label string
---@param keys string[]
---@param values table<string, any>
---@param params any[] appended in place
---@return string[]
local function assignments(label, keys, values, params)
    local parts = {}
    for i, k in ipairs(keys) do
        parts[i] = quoteId(k) .. " = " .. dataPlaceholder(label, k, values[k], params)
    end
    return parts
end

--- Where clauses here are equalities only: every value must be a scalar
--- the driver binds as data. A table (often a client's net-event argument)
--- or an ORM.op marker is refused before any SQL reaches the driver.
---@param method string
---@param keys string[]
---@param where table<string, any>
local function checkWhereValues(method, keys, where)
    for _, k in ipairs(keys) do
        local value = where[k]
        Helpers.ensure(not Helpers.isOp(value),
            ("%s where '%s': only equality is supported here, use Model.query():where() for ORM.op conditions")
                :format(method, k))
        Helpers.ensureBindable(value, ("%s where '%s'"):format(method, k))
    end
end

--- ` WHERE ...`: one equality per key (values appended to `params`),
--- then `col IS NULL` for each of `nullColumns` (the soft delete scope).
---@param keys string[]
---@param where table<string, any>
---@param params any[] appended in place
---@param nullColumns? string[]
---@return string
local function whereClause(keys, where, params, nullColumns)
    local parts = equalities(keys, where, params)
    for _, column in ipairs(nullColumns or {}) do
        assertId(column)
        parts[#parts + 1] = quoteId(column) .. " IS NULL"
    end
    return " WHERE " .. table_concat(parts, " AND ")
end

--- `` , `k` = ?`` for each extra SET column (e.g. updated_at stamped by
--- the ORM), values appended to `params`.
---@param label string
---@param extraSet? table<string, any>
---@param params any[] appended in place
---@return string
local function extraAssignments(label, extraSet, params)
    if not extraSet then return "" end
    local keys = sortedKeys(extraSet)
    validateKeys(keys)
    local parts = assignments(label, keys, extraSet, params)
    if #parts == 0 then return "" end
    return ", " .. table_concat(parts, ", ")
end

---@param method string
---@param where table<string, any>
---@return string[] keys
local function whereKeysOf(method, where)
    local keys = sortedKeys(where)
    validateKeys(keys)
    Helpers.ensure(#keys > 0, method .. " requires at least one WHERE condition")
    checkWhereValues(method, keys, where)
    return keys
end

--- Every row of a multi-row INSERT must have the same columns: the column
--- list comes from the first row (see `Query.groupByKeySet`).
---@param rows table[]
---@return string[] keys
local function sharedKeys(rows)
    local keys = sortedKeys(rows[1])
    local signature = table_concat(keys, ",")
    for i = 2, #rows do
        Helpers.ensure(table_concat(sortedKeys(rows[i]), ",") == signature,
            ("insertMany: row %d has a different key set than row 1 (group rows with Query.groupByKeySet)"):format(i))
    end
    return keys
end

---@class OrvexQueryResult
---@field sql string
---@field params any[]

---@class OrvexQuery
local Query = {}

---@param table_name string
---@param data table<string, any>
---@return OrvexQueryResult
function Query.insert(table_name, data)
    assertId(table_name)
    local keys = sortedKeys(data)
    validateKeys(keys)
    local params = {}
    local values = valuesTuple(("insert('%s')"):format(table_name), keys, data, params)

    return {
        sql = "INSERT INTO " .. quoteId(table_name) .. " (" .. columnList(keys) .. ") VALUES " .. values,
        params = params,
    }
end

---@param table_name string
---@param rows table[]
---@return OrvexQueryResult
function Query.insertMany(table_name, rows)
    assertId(table_name)
    Helpers.ensure(#rows > 0, "insertMany requires at least one row")
    local keys = sharedKeys(rows)
    validateKeys(keys)
    local label = ("insertMany('%s')"):format(table_name)

    local valueParts = {}
    local params = {}
    for ri, row in ipairs(rows) do
        valueParts[ri] = valuesTuple(label, keys, row, params)
    end

    return {
        sql = "INSERT INTO " .. quoteId(table_name) .. " (" .. columnList(keys) .. ") VALUES " .. table_concat(valueParts, ", "),
        params = params,
    }
end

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

--- Rows per multi-row INSERT. MySQL refuses a prepared statement with more
--- than MAX_PLACEHOLDERS placeholders, and a huge VALUES list can exceed
--- max_allowed_packet: insertBatches splits below both.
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

--- `groupByKeySet(rows)`, with each group split into insertMany-sized
--- slices: at most `Query.MAX_INSERT_ROWS` rows and `maxPlaceholders`
--- (default 65535) bound values per slice.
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

---@param limit any
---@return string
local function limitClause(limit)
    if limit == nil then return "" end
    Helpers.ensure(math.type(limit) == "integer" and limit > 0,
        ("select limit must be a positive integer, got '%s'"):format(tostring(limit)))
    return " LIMIT " .. limit
end

---@param table_name string
---@param where table<string, any>
---@param columns? string
---@param limit? integer
---@return OrvexQueryResult
function Query.select(table_name, where, columns, limit)
    assertId(table_name)
    local keys = sortedKeys(where)
    validateKeys(keys)
    checkWhereValues("select", keys, where)

    local sql = "SELECT " .. Helpers.quoteColumnList(columns or "*") .. " FROM " .. quoteId(table_name)
    local params = {}
    if #keys > 0 then
        sql = sql .. " WHERE " .. table_concat(equalities(keys, where, params), " AND ")
    end
    return { sql = sql .. limitClause(limit), params = params }
end

---@param table_name string
---@param data table<string, any>
---@param where table<string, any>
---@param nullColumns? string[] columns that must also be NULL, e.g. { "deleted_at" }
---@return OrvexQueryResult
function Query.update(table_name, data, where, nullColumns)
    assertId(table_name)
    local setKeys   = sortedKeys(data)
    validateKeys(setKeys)
    Helpers.ensure(#setKeys > 0, ("update('%s') requires at least one column to set"):format(table_name))
    local whereKeys = whereKeysOf("update", where)

    local params = {}
    local setParts = assignments(("update('%s')"):format(table_name), setKeys, data, params)

    return {
        sql = "UPDATE " .. quoteId(table_name) .. " SET " .. table_concat(setParts, ", ")
            .. whereClause(whereKeys, where, params, nullColumns),
        params = params,
    }
end

---@param table_name string
---@param where table<string, any>
---@return OrvexQueryResult
function Query.delete(table_name, where)
    assertId(table_name)
    local keys = whereKeysOf("delete", where)

    local params = {}
    local clauses = equalities(keys, where, params)

    return {
        sql = "DELETE FROM " .. quoteId(table_name) .. " WHERE " .. table_concat(clauses, " AND "),
        params = params,
    }
end

--- Clears `deleted_at` on the soft-deleted rows matching `where`: live
--- rows are left alone (`deleted_at IS NOT NULL`).
---@param table_name string
---@param where table<string, any>
---@param extraSet? table<string, any> other columns to set, e.g. { updated_at = now }
---@return OrvexQueryResult
function Query.restore(table_name, where, extraSet)
    assertId(table_name)
    local keys = whereKeysOf("restore", where)

    local params = {}
    local extra = extraAssignments(("restore('%s')"):format(table_name), extraSet, params)
    local clauses = equalities(keys, where, params)
    clauses[#clauses + 1] = "`deleted_at` IS NOT NULL"

    return {
        sql = "UPDATE " .. quoteId(table_name) .. " SET `deleted_at` = NULL" .. extra
            .. " WHERE " .. table_concat(clauses, " AND "),
        params = params,
    }
end

---@param table_name string
---@param data table<string, any>
---@param updateFields? table<string, any>
---@return OrvexQueryResult
function Query.upsert(table_name, data, updateFields)
    assertId(table_name)
    local keys = sortedKeys(data)
    validateKeys(keys)
    local params = {}
    local values = valuesTuple(("upsert('%s')"):format(table_name), keys, data, params)

    local upsertKeys = updateFields and sortedKeys(updateFields) or keys
    if updateFields then validateKeys(upsertKeys) end
    local updates = {}
    for i, k in ipairs(upsertKeys) do
        local column = quoteId(k)
        updates[i] = column .. " = VALUES(" .. column .. ")"
    end

    return {
        sql = "INSERT INTO " .. quoteId(table_name) .. " (" .. columnList(keys) .. ") VALUES " .. values
            .. " ON DUPLICATE KEY UPDATE " .. table_concat(updates, ", "),
        params = params,
    }
end

---@param relatedTable string
---@param pivotTable string
---@param pivotOtherKey string
---@param relatedPK string
---@param pivotForeignKey string
---@param foreignValue any
---@return OrvexQueryResult
function Query.selectJoin(relatedTable, pivotTable, pivotOtherKey, relatedPK, pivotForeignKey, foreignValue)
    assertId(relatedTable)
    assertId(pivotTable)
    assertId(pivotOtherKey)
    assertId(relatedPK)
    assertId(pivotForeignKey)
    Helpers.ensureBindable(foreignValue, "selectJoin foreign key")
    local related, pivot = quoteId(relatedTable), quoteId(pivotTable)
    return {
        sql = "SELECT " .. related .. ".* FROM " .. related ..
              " INNER JOIN " .. pivot ..
              " ON " .. pivot .. "." .. quoteId(pivotOtherKey) .. " = " .. related .. "." .. quoteId(relatedPK) ..
              " WHERE " .. pivot .. "." .. quoteId(pivotForeignKey) .. " = ?",
        params = { foreignValue },
    }
end

--- Name of the method that applies `op`: Query.increment or Query.decrement.
---@param op "+"|"-"
---@return "increment"|"decrement"
function Query.adjustMethod(op)
    return op == "+" and "increment" or "decrement"
end

---@param table_name string
---@param column string
---@param op "+"|"-"
---@param amount number
---@param where table<string, any>
---@param nullColumns? string[]
---@param extraSet? table<string, any>
---@return OrvexQueryResult
local function buildAdjust(table_name, column, op, amount, where, nullColumns, extraSet)
    assertId(table_name)
    assertId(column)
    local method = Query.adjustMethod(op)
    Helpers.ensure(Helpers.isFiniteNumber(amount),
        ("%s('%s'): the amount must be a finite number, got %s"):format(method, column, tostring(amount)))
    local whereKeys = whereKeysOf(method, where)
    local params = { amount }
    local target = quoteId(column)
    local extra = extraAssignments(("%s('%s')"):format(method, table_name), extraSet, params)
    return {
        sql = "UPDATE " .. quoteId(table_name) .. " SET " .. target .. " = " .. target .. " " .. op .. " ?" .. extra
            .. whereClause(whereKeys, where, params, nullColumns),
        params = params,
    }
end

---@param nullColumns? string[] columns that must also be NULL, e.g. { "deleted_at" }
---@param extraSet? table<string, any> other columns to set, e.g. { updated_at = now }
function Query.increment(table_name, column, amount, where, nullColumns, extraSet)
    return buildAdjust(table_name, column, "+", amount, where, nullColumns, extraSet)
end

---@param nullColumns? string[] columns that must also be NULL, e.g. { "deleted_at" }
---@param extraSet? table<string, any> other columns to set, e.g. { updated_at = now }
function Query.decrement(table_name, column, amount, where, nullColumns, extraSet)
    return buildAdjust(table_name, column, "-", amount, where, nullColumns, extraSet)
end

-- ─── Written tables (cache invalidation) ───────────────────────────

--- `WITH cte AS (...) UPDATE / DELETE / INSERT ...` writes: such a
--- statement cannot be attributed to a table.
---@param upper string
---@return boolean
local function hasWriteVerb(upper)
    for _, verb in ipairs({ "INSERT", "UPDATE", "DELETE", "REPLACE" }) do
        if upper:find("%f[%w]" .. verb .. "%f[%W]") then return true end
    end
    return false
end

local IDENTIFIER = "([%w_$`%.]+)"

--- Single-table write forms, matched against the upper-cased statement.
local WRITE_FORMS = {
    "^INSERT%s+INTO%s+" .. IDENTIFIER,
    "^INSERT%s+IGNORE%s+INTO%s+" .. IDENTIFIER,
    "^REPLACE%s+INTO%s+" .. IDENTIFIER,
    "^DELETE%s+FROM%s+" .. IDENTIFIER,
    "^TRUNCATE%s+TABLE%s+" .. IDENTIFIER,
    "^TRUNCATE%s+" .. IDENTIFIER,
}

---@param identifier string e.g. users, `users`, `db`.`users`
---@return string
local function bareTableName(identifier)
    local name = identifier:gsub("`", "")
    return name:match("([^%.]+)$") or name
end

--- The table of `UPDATE <table> SET`, or nil for a multi-table UPDATE.
---@param upper string
---@param original string
---@return string|nil
local function updatedTable(upper, original)
    local first, last = upper:find("^UPDATE%s+")
    local setAt = upper:find("%sSET%s", last)
    if not first or not setAt then return nil end
    local target = upper:sub(last + 1, setAt - 1)
    if target:find(",", 1, true) or target:find("%f[%w]JOIN%f[%W]") then return nil end
    local identifier = original:sub(last + 1, setAt - 1):match("^" .. IDENTIFIER .. "%s*$")
    return identifier and bareTableName(identifier) or nil
end

---@param upper string
---@return boolean
local function isMultiTableDelete(upper)
    return upper:find("^DELETE") ~= nil
        and (upper:find("%f[%w]JOIN%f[%W]") ~= nil or upper:find("%f[%w]USING%f[%W]") ~= nil)
end

--- Tables a statement may modify, for cache invalidation: an empty list
--- for a read, nil when it cannot tell (DDL, procedures, joins, several
--- statements), in which case callers must flush every cached entry.
---@param sql string
---@return string[]|nil
function Query.writtenTables(sql)
    local statement = sql:gsub("^%s+", ""):gsub("[%s;]+$", "")
    if statement:find(";", 1, true) then return nil end

    local upper = statement:upper()
    local verb = Helpers.sqlVerb(statement)
    if verb == "WITH" then
        return not hasWriteVerb(upper) and {} or nil
    end
    if Helpers.isReadVerb(verb) then return {} end

    local updated = updatedTable(upper, statement)
    if updated then return { updated } end
    if isMultiTableDelete(upper) then return nil end

    for _, form in ipairs(WRITE_FORMS) do
        local start, finish = upper:find(form)
        if start then
            local identifier = statement:sub(start, finish):match(IDENTIFIER .. "$")
            return { bareTableName(identifier) }
        end
    end
    return nil
end

OrvexQuery = Query
return Query
