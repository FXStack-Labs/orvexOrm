-- core/model/write.lua
-- Write helpers shared by the model class and its instances.

local Validator = OrvexValidator or require("utils.validator")
local Helpers   = OrvexHelpers or require("utils.helpers")
local Logger    = OrvexLogger or require("utils.logger")
local Query     = OrvexQuery or require("core.query")
local Builder   = OrvexBuilder or require("core.builder")

---@class OrvexModelWrite
local Write = {}

--- Drivers report UPDATE / DELETE results as a number (oxmysql update,
--- mysql-async execute) or as a result table (raw oxmysql query).
---@param result any
---@return integer
function Write.affectedRows(result)
    if type(result) == "number" then return result end
    if type(result) == "table" and type(result.affectedRows) == "number" then
        return result.affectedRows
    end
    return 0
end

--- Runs a write and returns the driver's result. The table's cache is
--- invalidated whatever the outcome: a driver error raised after the
--- server applied the statement (timeout, connection reset) must not
--- leave stale rows. A nil result means the driver swallowed the error
--- (oxmysql exports, mysql-async), so it raises too.
---@param adapter OrvexAdapter
---@param cache OrvexCache
---@param tableName string
---@param q OrvexQueryResult
---@return any result
function Write.execute(adapter, cache, tableName, q)
    Logger.query(q.sql, q.params)
    local ok, result = pcall(adapter.scalar, adapter, q.sql, q.params)
    cache:invalidateTable(tableName)
    if not ok then error(result, 0) end
    if result == nil then
        error(("[OrvexORM] write on '%s' failed: the driver returned no result"):format(tableName), 0)
    end
    return result
end

--- Runs a write, invalidates the table's cache and returns the affected rows.
---@param adapter OrvexAdapter
---@param cache OrvexCache
---@param tableName string
---@param q OrvexQueryResult
---@return integer affected
function Write.run(adapter, cache, tableName, q)
    return Write.affectedRows(Write.execute(adapter, cache, tableName, q))
end

--- `{ updated_at = now }` for the writes that do not go through update()
--- (soft delete, restore, increment), nil when timestamps are off. The
--- schema leaves the column without ON UPDATE: the ORM stamps it in UTC.
---@param timestamps boolean
---@return table<string, string>|nil
function Write.touchStamp(timestamps)
    if not timestamps then return nil end
    return { updated_at = Helpers.nowUtc() }
end

--- A copy of `row` without its ORM.NULL values: what an instance holds
--- once those columns are NULL in the database (a nil column).
---@param row table<string, any>
---@return table<string, any>
function Write.withoutNulls(row)
    local out = {}
    for k, v in pairs(row) do
        if not Helpers.isNull(v) then out[k] = v end
    end
    return out
end

--- Raises the first validation error, located at the caller's line.
---@param data table<string, any>
---@param fields table<string, OrvexFieldType>
function Write.validate(data, fields)
    local ok, err = Validator.validate(data, fields)
    if not ok then Helpers.raise(err) end
end

--- Refuses where values whose type differs from their column's declared
--- type (see `Builder.checkWhereType`): ORM.op markers are checked on their
--- value, IN / BETWEEN on each element. Anything but a table is left to the
--- caller's own checks.
---@param where any
---@param fields table<string, OrvexFieldType>
---@param tableName string keys may be qualified by it
---@param method string
function Write.checkWhereTypes(where, fields, tableName, method)
    if type(where) ~= "table" then return end
    for k, v in pairs(where) do
        local operator, value = "=", v
        if Helpers.isOp(v) then operator, value = v.operator, v.value end
        local fieldType = type(k) == "string" and Builder.declaredType(fields, k, tableName) or nil
        Builder.checkWhereType(tostring(k):match("([^.]+)$"), operator, value, fieldType,
            ("%s where '%s'"):format(method, tostring(k)))
    end
end

--- Refuses caller data that sets a column the ORM manages: deleted_at
--- always (it is what delete() / restore() write), created_at / updated_at
--- unless the model sets `allowManagedColumns = true`. Hooks run after this
--- check and may still set them.
---@param data any the caller's row; anything but a table is left to the write
---@param schema OrvexSchema
---@param method string
function Write.refuseManagedColumns(data, schema, method)
    if type(data) ~= "table" then return end
    for _, column in ipairs(Helpers.sortedKeys(schema.managedColumns)) do
        if data[column] ~= nil then
            if schema.managedColumns[column] == "softDelete" then
                Helpers.raise(("%s(): '%s' is managed by soft delete, use delete() / restore() instead")
                    :format(method, column))
            elseif not schema.allowManagedColumns then
                Helpers.raise(("%s(): '%s' is stamped by the ORM (timestamps = true); "
                    .. "set allowManagedColumns = true on the model to write it yourself"):format(method, column))
            end
        end
    end
end

--- Queues one multi-row INSERT per group (insertMany needs rows that
--- share their columns, see `Query.groupByKeySet`).
---@param tx OrvexTransaction
---@param tableName string
---@param groups table[][] encoded rows grouped by key set
function Write.queueInsertGroups(tx, tableName, groups)
    for _, group in ipairs(groups) do
        local q = Query.insertMany(tableName, group)
        tx:addRaw(q.sql, q.params)
    end
end

OrvexModelWrite = Write
return Write
