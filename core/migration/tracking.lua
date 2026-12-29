-- core/migration/tracking.lua
-- The orvex_migrations tracking table: creation, reads and checked writes, in the SQL
-- of the adapter's dialect (database/dialects/*_schema.lua, TRACKING).

local Dialect = OrvexDialect or require("database.dialect")
local Driver = OrvexDriver or require("database.driver")

-- ─── Tracking table ─────────────────────────────────────────────────
-- orvex_migrations is shared by every resource on the database. Each row
-- records the resource that applied it; rows written before that column
-- existed keep LEGACY_RESOURCE and belong to whichever caller lists them.
-- Names stay globally unique (UNIQUE name): that constraint is the lock of the
-- runner, a name already recorded by another resource is rejected instead of
-- being silently skipped, and a concurrent INSERT of the same name fails.
-- `finished` is false from the reservation to the end of `up`. Its default is true: rows
-- written before the column existed, or by an older version, count as finished.

local LEGACY_RESOURCE = ""

--- Tracking SQL of the adapter's dialect (MySQL for an adapter without one).
---@param adapter OrvexAdapter
---@return table tracking createTableSQL, recordSQL, unrecordSQL, setBatchSQL, ...
local function trackingOf(adapter)
    return (adapter.dialect or Dialect.default()).tracking
end

--- Whether the adapter's driver answers with a full result and raises its errors
--- (OrvexDriver:run): a write then never depends on the 1.x scalar() answer, whose
--- INSERT answer is the insert id (none on PostgreSQL without RETURNING).
---@param adapter OrvexAdapter
---@return boolean
local function hasFullResult(adapter)
    return type(adapter.driver) == "table" and adapter.driver.run ~= nil and type(adapter.run) == "function"
end

--- Errors after which a statement may still have been applied by the server (or still
--- be running): it is neither retried nor taken as not applied.
local outcomeUnknown = Driver.isOutcomeUnknown

--- Sends a write. A custom driver that swallows the error and returns nil fails too.
---@param adapter OrvexAdapter
---@param sql string
---@param params any[]
---@return boolean ok
---@return any result the driver result, or the error as raised (typed errors kept)
local function tryWrite(adapter, sql, params)
    local method = hasFullResult(adapter) and adapter.run or adapter.scalar
    local ok, result = pcall(method, adapter, sql, params)
    if ok and result == nil then return false, "driver returned no result" end
    return ok, result
end

--- A typed driver error keeps its code (and fields), so the caller still tells a timeout
--- or a lost commit apart; any other error becomes a string.
---@param failureMessage string
---@param err any
local function raiseWriteFailure(failureMessage, err)
    if Driver.errorCode(err) then
        error(Driver.newError(err.code, ("%s: %s"):format(failureMessage, err.message), err), 0)
    end
    error(("[OrvexORM] %s: %s"):format(failureMessage, tostring(err)), 0)
end

--- Runs a write and raises when the driver fails, including when a custom driver
--- swallows the error and returns nil.
---@param adapter OrvexAdapter
---@param sql string
---@param params any[]
---@param failureMessage string
---@return any result the driver result (an OrvexResult with a full-result driver)
local function runCheckedWrite(adapter, sql, params, failureMessage)
    local ok, result = tryWrite(adapter, sql, params)
    if not ok then raiseWriteFailure(failureMessage, result) end
    return result
end

--- Runs a CREATE ... IF NOT EXISTS, sent once more when it fails. On PostgreSQL, IF NOT
--- EXISTS is not atomic: a session creating the same table or index at the same moment
--- makes it fail on a unique violation of the catalog, and the second try then finds the
--- object. A timeout or a lost answer is not retried (the first one may still run).
---@param adapter OrvexAdapter
---@param sql string
---@param failureMessage string
---@param params? any[]
---@return any result
local function runIdempotentWrite(adapter, sql, failureMessage, params)
    params = params or {}
    local ok, result = tryWrite(adapter, sql, params)
    if not ok and not outcomeUnknown(result) then ok, result = tryWrite(adapter, sql, params) end
    if not ok then raiseWriteFailure(failureMessage, result) end
    return result
end

---@param adapter OrvexAdapter
---@param existsSQL string
---@return boolean
local function hasColumn(adapter, existsSQL)
    local rows = adapter:execute(existsSQL, {})
    return rows ~= nil and rows[1] ~= nil
end

--- Adds a column missing from a table created by an older version. A concurrent caller may
--- add it between the check and the ALTER: its failure is ignored when the column exists
--- afterwards. When that second check fails too, the ALTER's error is raised.
---@param adapter OrvexAdapter
---@param column string
---@param existsSQL string
---@param addSQL string
local function ensureColumn(adapter, column, existsSQL, addSQL)
    if hasColumn(adapter, existsSQL) then return end
    local ok, err = pcall(runCheckedWrite, adapter, addSQL, {},
        ("cannot add the %s column to orvex_migrations"):format(column))
    if ok then return end
    local checked, found = pcall(hasColumn, adapter, existsSQL)
    if not (checked and found) then error(err, 0) end
end

--- Creates orvex_migrations (sent again once when a concurrent caller created it at
--- the same moment), and adds the `resource` and `finished` columns to a table created by
--- an older version.
---@param adapter OrvexAdapter
local function ensureTrackingTable(adapter)
    local tracking = trackingOf(adapter)
    runIdempotentWrite(adapter, tracking.createTableSQL, "cannot create the orvex_migrations table")
    ensureColumn(adapter, "resource", tracking.resourceColumnExistsSQL, tracking.addResourceColumnSQL)
    ensureColumn(adapter, "finished", tracking.finishedColumnExistsSQL, tracking.addFinishedColumnSQL)
end

---@class OrvexMigrationRecord
---@field id number
---@field name string
---@field batch number
---@field resource string
---@field finished boolean false from the reservation to the end of `up`

--- A missing value (a row read from an older table) counts as finished.
---@param value any 0 / 1 or a boolean
---@return boolean
local function isFinished(value)
    return not (value == false or tonumber(value) == 0)
end

--- Every tracking row, oldest first.
---@param adapter OrvexAdapter
---@return OrvexMigrationRecord[]
local function readRecords(adapter)
    local sql = trackingOf(adapter).readRecordsSQL
    local rows = adapter:execute(sql, {}) or {}
    local records = {}
    for i, row in ipairs(rows) do
        records[i] = {
            id = tonumber(row.id) or i,
            name = row.name,
            batch = tonumber(row.batch) or 0,
            resource = row.resource or LEGACY_RESOURCE,
            finished = isFinished(row.finished),
        }
    end
    return records
end

--- Reserves `name` for `resource` in `batch` (INSERT; fails when the name is recorded).
---@param adapter OrvexAdapter
---@param name string
---@param batch integer
---@param resource string
---@param failureMessage string
local function record(adapter, name, batch, resource, failureMessage)
    return runCheckedWrite(adapter, trackingOf(adapter).recordSQL, { name, batch, resource }, failureMessage)
end

--- Marks a reserved migration as finished; sent again once when it fails (same outcome).
---@param adapter OrvexAdapter
---@param name string
---@param resource string
---@param failureMessage string
local function finish(adapter, name, resource, failureMessage)
    return runIdempotentWrite(adapter, trackingOf(adapter).finishSQL, failureMessage, { name, resource })
end

---@param adapter OrvexAdapter
---@param name string
---@param resource string
---@param failureMessage string
local function unrecord(adapter, name, resource, failureMessage)
    return runCheckedWrite(adapter, trackingOf(adapter).unrecordSQL, { name, resource }, failureMessage)
end

--- Moves a row from batch `from` to batch `to`; the answer tells whether it matched.
---@param adapter OrvexAdapter
---@param name string
---@param resource string
---@param from integer
---@param to integer
---@param failureMessage string
local function setBatch(adapter, name, resource, from, to, failureMessage)
    return runCheckedWrite(adapter, trackingOf(adapter).setBatchSQL, { to, name, resource, from }, failureMessage)
end

--- Names of the migrations whose `up` ran to its end.
---@param adapter OrvexAdapter
---@return table<string, boolean>
local function getApplied(adapter)
    local applied = {}
    for _, row in ipairs(readRecords(adapter)) do applied[row.name] = row.finished or nil end
    return applied
end

---@param records OrvexMigrationRecord[]
---@return number
local function highestBatch(records)
    local batch = 0
    for _, row in ipairs(records) do
        if row.batch > batch then batch = row.batch end
    end
    return batch
end

--- Highest batch number recorded by any resource.
---@param adapter OrvexAdapter
---@return number
local function getCurrentBatch(adapter)
    return highestBatch(readRecords(adapter))
end

--- A row belongs to `resource`, or is a legacy row listed by the caller.
---@param row OrvexMigrationRecord
---@param resource string
---@param migByName table<string, OrvexMigration>
---@return boolean
local function isOwnedBy(row, resource, migByName)
    if row.resource == resource then return true end
    return row.resource == LEGACY_RESOURCE and migByName[row.name] ~= nil
end

---@class OrvexMigrationTrackingModule
local Tracking = {
    LEGACY_RESOURCE     = LEGACY_RESOURCE,
    trackingOf          = trackingOf,
    hasFullResult       = hasFullResult,
    outcomeUnknown      = outcomeUnknown,
    runCheckedWrite     = runCheckedWrite,
    runIdempotentWrite  = runIdempotentWrite,
    ensureTrackingTable = ensureTrackingTable,
    readRecords         = readRecords,
    record              = record,
    finish              = finish,
    unrecord            = unrecord,
    setBatch            = setBatch,
    getApplied          = getApplied,
    highestBatch        = highestBatch,
    getCurrentBatch     = getCurrentBatch,
    isOwnedBy           = isOwnedBy,
}

OrvexMigrationTracking = Tracking
return Tracking
