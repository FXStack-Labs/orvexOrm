-- core/query/statements.lua
-- The statements of core/query.lua for one dialect (plan 2.0 J7): INSERT (RETURNING,
-- DEFAULT VALUES), SELECT, UPDATE, DELETE, restore, upsert with a conflict target,
-- increment / decrement and the pivot join. Pure functions, no database call. With the
-- declared column types of a model, equalities on `string` columns ignore case and values
-- are normalised to their column's type (core/query/typed.lua).

local Helpers = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local Typed = OrvexQueryTyped or require("core.query.typed")
local Profiler = OrvexProfiler or require("utils.profiler")

local assertId = Helpers.assertSafeIdentifier
local sortedKeys = Helpers.sortedKeys
local isBindable = BoundValues.isBindable
local isBinary = BoundValues.isBinary
local table_concat = table.concat

---@class OrvexQueryColumns
---@field types? table<string, string> declared column types (OrvexFieldType)
---@field primaryKey? string|string[] primary key column(s): case-sensitive, default upsert target

---@class OrvexQueryStatements
local Statements = {}

---@param keys string[]
local function validateKeys(keys)
    for _, k in ipairs(keys) do assertId(k) end
end

--- Where clauses here are equalities only: every value must be a scalar the driver binds
--- as data. A table (often a client's net-event argument) or an ORM.op marker is refused.
---@param method string
---@param keys string[]
---@param where table<string, any>
local function checkWhereValues(method, keys, where)
    -- Messages are formatted only on failure: this runs for every where key.
    for _, k in ipairs(keys) do
        local value = where[k]
        if Helpers.isOp(value) then
            Helpers.raise(("%s where '%s': only equality is supported here, use Model.query():where() for ORM.op "
                .. "conditions"):format(method, k))
        end
        if not isBindable(value) then BoundValues.ensureBindable(value, ("%s where '%s'"):format(method, k)) end
    end
end

---@param method string
---@param where table<string, any>
---@return string[] keys
local function whereKeysOf(method, where)
    if type(where) ~= "table" then Helpers.raise(method .. " requires at least one WHERE condition") end
    local keys = sortedKeys(where)
    validateKeys(keys)
    if #keys == 0 then Helpers.raise(method .. " requires at least one WHERE condition") end
    checkWhereValues(method, keys, where)
    return keys
end

--- The message is formatted only on failure: this runs for every statement.
---@param method string e.g. "insert"
---@param tableName string
---@param data any
local function ensureDataTable(method, tableName, data)
    if type(data) == "table" then return end
    Helpers.raise(("%s('%s') requires a data table, got %s"):format(method, tableName, type(data)))
end

--- Every row of a multi-row INSERT must have the same columns (see Query.groupByKeySet).
---@param rows table[]
---@return string[] keys
local function sharedKeys(rows)
    local keys = sortedKeys(rows[1])
    local signature = table_concat(keys, ",")
    for i = 2, #rows do
        if table_concat(sortedKeys(rows[i]), ",") ~= signature then
            Helpers.raise(("insertMany: row %d has a different key set than row 1 (group rows with "
                .. "Query.groupByKeySet)"):format(i))
        end
    end
    return keys
end

---@param list string[]
---@return table<string, boolean>
local function asSet(list)
    local set = {}
    for _, name in ipairs(list or {}) do set[name] = true end
    return set
end

---@param primaryKey? string|string[]
---@return string[]|nil
local function keyList(primaryKey)
    if type(primaryKey) == "string" then return { primaryKey } end
    return primaryKey
end

--- Raises unless `conflict` is nil or a non-empty array of column names. A string, a
--- keyed table or a list with a nil hole would iterate as a shorter target (ipairs) and
--- silently change the upsert.
---@param conflict any
---@param label string e.g. "upsert('players')"
function Statements.checkConflict(conflict, label)
    if conflict == nil then return end
    if type(conflict) == "table" and #conflict > 0 and Helpers.isDenseArray(conflict) then return end
    Helpers.raise(('%s: conflict must be a non-empty array of column names, e.g. { conflict = { "identifier" } }')
        :format(label))
end

--- An explicit target without the primary key must not come with the key in the data: on
--- MySQL any unique key fires the update (a client-sent id would rewrite another row),
--- on PostgreSQL the key would be updated on the row the target found.
---@param label string
---@param inserted table<string, boolean>
---@param target string[]
---@param primaryKey? string|string[]
local function refusePrimaryKeyOutsideTarget(label, inserted, target, primaryKey)
    local targeted = asSet(target)
    for _, column in ipairs(keyList(primaryKey) or {}) do
        Helpers.ensure(not inserted[column] or targeted[column], ("%s: the data carries the primary key '%s' but the "
            .. "conflict target does not; remove it from the data or add it to conflict"):format(label, column))
    end
end

--- Statement builders bound to `d` and, optionally, to the declared columns of a table.
---@param d OrvexDialect
---@param columns? OrvexQueryColumns
---@return table statements insert, insertMany, select, update, delete, restore, upsert, increment, decrement, selectJoin
function Statements.build(d, columns)
    local types = columns and columns.types or {}
    local primaryKey = columns and columns.primaryKey

    local function q(name) return d:quoteId(name) end

    local function columnList(keys)
        local quoted = {}
        for i, k in ipairs(keys) do quoted[i] = q(k) end
        return table_concat(quoted, ", ")
    end

    --- `NULL` for ORM.NULL, otherwise `?` with the value (or binary marker) appended.
    --- The label is formatted only for a value that fails the fast check.
    local function dataPlaceholder(label, column, value, params)
        if Helpers.isNull(value) then return "NULL" end
        if not (isBinary(value) or isBindable(value)) then
            BoundValues.ensureWritable(value, ("%s column '%s'"):format(label, column))
        end
        params[#params + 1] = Typed.param(d, value, types[column])
        return "?"
    end

    local function valuesTuple(label, keys, row, params)
        local parts = {}
        for i, k in ipairs(keys) do parts[i] = dataPlaceholder(label, k, row[k], params) end
        return "(" .. table_concat(parts, ", ") .. ")"
    end

    local function assignments(label, keys, values, params)
        local parts = {}
        for i, k in ipairs(keys) do parts[i] = q(k) .. " = " .. dataPlaceholder(label, k, values[k], params) end
        return parts
    end

    --- The declared column behind a where key: `c`, or `t.c` when t is the statement's
    --- own table (as the builder reads it). A key qualified by another table is untyped.
    ---@param tableName string
    ---@param key string
    ---@return string|nil column
    local function ownColumn(tableName, key)
        local qualifier, column = key:match("^([^.]+)%.([^.]+)$")
        if not qualifier then return key end
        if qualifier == tableName then return column end
        return nil
    end

    --- `col = ?` per key, case-insensitive on a declared string column (ADR 0007).
    local function equalities(tableName, keys, values, params)
        local parts = {}
        for i, k in ipairs(keys) do
            local value = values[k]
            local column = ownColumn(tableName, k)
            local declared = column and types[column]
            parts[i] = Typed.comparison(d, q(k), "=", Typed.foldsCase(declared, column or k, primaryKey, "=", value))
            params[#params + 1] = Typed.param(d, value, declared)
        end
        return parts
    end

    local function whereClause(tableName, keys, where, params, nullColumns)
        local parts = equalities(tableName, keys, where, params)
        for _, column in ipairs(nullColumns or {}) do
            assertId(column)
            parts[#parts + 1] = q(column) .. " IS NULL"
        end
        return " WHERE " .. table_concat(parts, " AND ")
    end

    local function extraAssignments(label, extraSet, params)
        if not extraSet then return "" end
        local keys = sortedKeys(extraSet)
        validateKeys(keys)
        local parts = assignments(label, keys, extraSet, params)
        if #parts == 0 then return "" end
        return ", " .. table_concat(parts, ", ")
    end

    local S = {}

    ---@param tableName string
    ---@param data table<string, any>
    ---@param opts? { returning?: string } column read back by RETURNING (PostgreSQL)
    ---@return OrvexQueryResult
    function S.insert(tableName, data, opts)
        assertId(tableName)
        ensureDataTable("insert", tableName, data)
        local keys = sortedKeys(data)
        validateKeys(keys)
        local params = {}
        local body
        if #keys == 0 then
            body = d:emptyInsertValues()
        else
            body = "(" .. columnList(keys) .. ") VALUES "
                .. valuesTuple(("insert('%s')"):format(tableName), keys, data, params)
        end
        local returning = opts and opts.returning and d:returningClause(opts.returning) or ""
        return { sql = "INSERT INTO " .. q(tableName) .. " " .. body .. returning, params = params }
    end

    ---@param tableName string
    ---@param rows table[]
    ---@return OrvexQueryResult
    function S.insertMany(tableName, rows)
        assertId(tableName)
        Helpers.ensure(#rows > 0, "insertMany requires at least one row")
        local keys = sharedKeys(rows)
        validateKeys(keys)
        local label = ("insertMany('%s')"):format(tableName)
        local tuples, params = {}, {}
        for i, row in ipairs(rows) do tuples[i] = valuesTuple(label, keys, row, params) end
        return {
            sql = "INSERT INTO " .. q(tableName) .. " (" .. columnList(keys) .. ") VALUES " .. table_concat(tuples, ", "),
            params = params,
        }
    end

    ---@param tableName string
    ---@param where table<string, any>
    ---@param selectColumns? string
    ---@param limit? integer
    ---@return OrvexQueryResult
    function S.select(tableName, where, selectColumns, limit)
        assertId(tableName)
        if type(where) ~= "table" then
            Helpers.raise(("select('%s') requires a where table ({} for every row), got %s")
                :format(tableName, type(where)))
        end
        local keys = sortedKeys(where)
        validateKeys(keys)
        checkWhereValues("select", keys, where)
        if limit ~= nil and not (math.type(limit) == "integer" and limit > 0) then
            Helpers.raise(("select limit must be a positive integer, got '%s'"):format(tostring(limit)))
        end
        local sql = "SELECT " .. d:quoteColumnList(selectColumns or "*") .. " FROM " .. q(tableName)
        local params = {}
        if #keys > 0 then sql = sql .. " WHERE " .. table_concat(equalities(tableName, keys, where, params), " AND ") end
        return { sql = sql .. d:limitOffset(limit), params = params }
    end

    ---@param tableName string
    ---@param data table<string, any>
    ---@param where table<string, any>
    ---@param nullColumns? string[] columns that must also be NULL, e.g. { "deleted_at" }
    ---@return OrvexQueryResult
    function S.update(tableName, data, where, nullColumns)
        assertId(tableName)
        ensureDataTable("update", tableName, data)
        local setKeys = sortedKeys(data)
        validateKeys(setKeys)
        if #setKeys == 0 then
            Helpers.raise(("update('%s') requires at least one column to set"):format(tableName))
        end
        local whereKeys = whereKeysOf("update", where)
        local params = {}
        local setParts = assignments(("update('%s')"):format(tableName), setKeys, data, params)
        return {
            sql = "UPDATE " .. q(tableName) .. " SET " .. table_concat(setParts, ", ")
                .. whereClause(tableName, whereKeys, where, params, nullColumns),
            params = params,
        }
    end

    ---@param tableName string
    ---@param where table<string, any>
    ---@return OrvexQueryResult
    function S.delete(tableName, where)
        assertId(tableName)
        local keys = whereKeysOf("delete", where)
        local params = {}
        return {
            sql = "DELETE FROM " .. q(tableName) .. " WHERE "
                .. table_concat(equalities(tableName, keys, where, params), " AND "),
            params = params,
        }
    end

    --- Clears `deleted_at` on the soft-deleted rows matching `where` (live rows untouched).
    ---@param tableName string
    ---@param where table<string, any>
    ---@param extraSet? table<string, any> other columns to set, e.g. { updated_at = now }
    ---@return OrvexQueryResult
    function S.restore(tableName, where, extraSet)
        assertId(tableName)
        local keys = whereKeysOf("restore", where)
        local params = {}
        local extra = extraAssignments(("restore('%s')"):format(tableName), extraSet, params)
        local clauses = equalities(tableName, keys, where, params)
        local deletedAt = q("deleted_at")
        clauses[#clauses + 1] = deletedAt .. " IS NOT NULL"
        return {
            sql = "UPDATE " .. q(tableName) .. " SET " .. deletedAt .. " = NULL" .. extra
                .. " WHERE " .. table_concat(clauses, " AND "),
            params = params,
        }
    end

    --- INSERT or update on conflict (ADR 0008). The conflict target defaults to the
    --- primary key; its columns are never updated. MySQL reacts to any unique key, so the
    --- target only removes columns from the update there; PostgreSQL requires it.
    ---@param tableName string
    ---@param data table<string, any>
    ---@param updateFields? table<string, any> columns updated on conflict (default: every inserted one)
    ---@param conflict? string[] conflict target
    ---@return OrvexQueryResult
    function S.upsert(tableName, data, updateFields, conflict)
        assertId(tableName)
        ensureDataTable("upsert", tableName, data)
        local label = ("upsert('%s')"):format(tableName)
        Statements.checkConflict(conflict, label)
        local keys = sortedKeys(data)
        validateKeys(keys)
        local target = conflict or keyList(primaryKey)
        if target then validateKeys(target) end
        local inserted = asSet(keys)
        if conflict then refusePrimaryKeyOutsideTarget(label, inserted, conflict, primaryKey) end
        if d.capabilities.upsertConflictTarget and target then
            for _, column in ipairs(target) do
                Helpers.ensure(inserted[column], ("upsert('%s') on %s: the conflict target '%s' must be one of the "
                    .. "inserted columns; pass { conflict = { \"column\" } } to target another unique key")
                    :format(tableName, d.name, column))
            end
        end
        local updateKeys = updateFields and sortedKeys(updateFields) or keys
        if updateFields then validateKeys(updateKeys) end
        local excluded = asSet(target)
        local kept = {}
        for _, k in ipairs(updateKeys) do
            if not excluded[k] then kept[#kept + 1] = k end
        end
        local params = {}
        local values = valuesTuple(label, keys, data, params)
        return { sql = d:upsert(tableName, keys, values, kept, target, types, primaryKey), params = params }
    end

    ---@param tableName string
    ---@param column string
    ---@param op "+"|"-"
    ---@param amount number
    ---@param where table<string, any>
    ---@param nullColumns? string[]
    ---@param extraSet? table<string, any>
    ---@return OrvexQueryResult
    local function adjust(tableName, column, op, amount, where, nullColumns, extraSet)
        assertId(tableName)
        assertId(column)
        local method = op == "+" and "increment" or "decrement"
        if not Helpers.isFiniteNumber(amount) then
            Helpers.raise(("%s('%s'): the amount must be a finite number, got %s")
                :format(method, column, tostring(amount)))
        end
        local whereKeys = whereKeysOf(method, where)
        local params = { amount }
        local target = q(column)
        local extra = extraAssignments(("%s('%s')"):format(method, tableName), extraSet, params)
        return {
            sql = "UPDATE " .. q(tableName) .. " SET " .. target .. " = " .. target .. " " .. op .. " ?" .. extra
                .. whereClause(tableName, whereKeys, where, params, nullColumns),
            params = params,
        }
    end

    function S.increment(tableName, column, amount, where, nullColumns, extraSet)
        return adjust(tableName, column, "+", amount, where, nullColumns, extraSet)
    end

    function S.decrement(tableName, column, amount, where, nullColumns, extraSet)
        return adjust(tableName, column, "-", amount, where, nullColumns, extraSet)
    end

    ---@return OrvexQueryResult
    function S.selectJoin(relatedTable, pivotTable, pivotOtherKey, relatedPK, pivotForeignKey, foreignValue)
        for _, name in ipairs({ relatedTable, pivotTable, pivotOtherKey, relatedPK, pivotForeignKey }) do assertId(name) end
        BoundValues.ensureBindable(foreignValue, "selectJoin foreign key")
        local related, pivot = q(relatedTable), q(pivotTable)
        return {
            sql = "SELECT " .. related .. ".* FROM " .. related
                .. " INNER JOIN " .. pivot
                .. " ON " .. pivot .. "." .. q(pivotOtherKey) .. " = " .. related .. "." .. q(relatedPK)
                .. " WHERE " .. pivot .. "." .. q(pivotForeignKey) .. " = ?",
            params = { foreignValue },
        }
    end

    -- Pure string building: every statement shows as orvexorm:sql in a profile.
    return Profiler.wrapAll(Profiler.SQL, S)
end

OrvexQueryStatements = Statements
return Statements
