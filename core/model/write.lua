-- core/model/write.lua
-- Write helpers shared by the model class and its instances.

local Validator = OrvexValidator or require("utils.validator")
local Helpers   = OrvexHelpers or require("utils.helpers")
local Query     = OrvexQuery or require("core.query")
local Builder   = OrvexBuilder or require("core.builder")
local Dialect   = OrvexDialect or require("database.dialect")

---@class OrvexModelWrite
local Write = {}

--- Drivers report UPDATE / DELETE results as a number (scalar()) or as a result
--- table ({ affectedRows }, execute() or run()).
---@param result any
---@return integer
function Write.affectedRows(result)
    if type(result) == "number" then return result end
    if type(result) == "table" and type(result.affectedRows) == "number" then
        return result.affectedRows
    end
    return 0
end

--- Whether the adapter's driver answers with a full result and raises its errors
--- (OrvexDriver:run): a write then never depends on the 1.x scalar() answer.
---@param adapter OrvexAdapter
---@return boolean
local function hasFullResult(adapter)
    return type(adapter.driver) == "table" and adapter.driver.run ~= nil and type(adapter.run) == "function"
end

--- Sends a write and returns its answer. The table's cache is invalidated whatever the
--- outcome: a driver error raised after the server applied the statement (timeout,
--- connection reset) must not leave stale rows. A 1.x driver answers through scalar();
--- its nil answer means it swallowed the error, so it raises.
---@param adapter OrvexAdapter
---@param cache OrvexCache
---@param tableName string
---@param q OrvexQueryResult
---@param opts? { insertIdColumn?: string }
---@return any result an OrvexResult for a full-result driver, the scalar() answer otherwise
local function send(adapter, cache, tableName, q, opts)
    local full = hasFullResult(adapter)
    local ok, result
    if full then
        ok, result = pcall(adapter.run, adapter, q.sql, q.params, opts)
    else
        ok, result = pcall(adapter.scalar, adapter, q.sql, q.params)
    end
    cache:invalidateTable(tableName)
    if not ok then error(result, 0) end
    if result == nil then
        error(("[OrvexORM] write on '%s' failed: the driver returned no result"):format(tableName), 0)
    end
    return result
end

--- Runs an INSERT and returns the generated id, nil when there is none (0 or no
--- RETURNING row). On a dialect with RETURNING (PostgreSQL) the statement ends with the
--- dialect's returningClause(primaryKey), and the driver reads the id from that column.
---@param adapter OrvexAdapter
---@param cache OrvexCache
---@param tableName string
---@param q OrvexQueryResult
---@param primaryKey string
---@return integer|string|nil insertId
function Write.insert(adapter, cache, tableName, q, primaryKey)
    local result = send(adapter, cache, tableName, q, { insertIdColumn = primaryKey })
    if type(result) ~= "table" then result = { insertId = result } end
    local d = adapter.dialect or Dialect.default()
    return d:readInsertId(result, primaryKey)
end

--- Runs a write, invalidates the table's cache and returns the affected rows.
---@param adapter OrvexAdapter
---@param cache OrvexCache
---@param tableName string
---@param q OrvexQueryResult
---@return integer affected
function Write.run(adapter, cache, tableName, q)
    return Write.affectedRows(send(adapter, cache, tableName, q))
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
--- check and may still set them. Data that is not a table is refused here, with
--- the method's name, before any hook or statement.
---@param data any the caller's row
---@param schema OrvexSchema
---@param method string
function Write.refuseManagedColumns(data, schema, method)
    if type(data) ~= "table" then
        Helpers.raise(("%s() requires a data table, got %s"):format(method, type(data)))
    end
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
--- share their columns, see `Query.groupByKeySet`). The statements are
--- generated here for a known table: they are queued without checking
--- their params or lexing their SQL again, as tx:addRaw would.
---@param tx OrvexTransaction
---@param tableName string
---@param groups table[][] encoded rows grouped by key set
---@param query? OrvexBoundQuery statements of the model (default: the untyped default dialect)
function Write.queueInsertGroups(tx, tableName, groups, query)
    local insertMany = (query or Query).insertMany
    for _, group in ipairs(groups) do
        local q = insertMany(tableName, group)
        tx:_queueGenerated(q.sql, q.params, tableName)
    end
end

OrvexModelWrite = Write
return Write
