-- core/migration/tracking.lua
-- The orvex_migrations tracking table: creation, reads and checked writes.

local Logger = OrvexLogger or require("utils.logger")

-- ─── Tracking table ─────────────────────────────────────────────────
-- orvex_migrations is shared by every resource on the database. Each row
-- records the resource that applied it; rows written before that column
-- existed keep LEGACY_RESOURCE and belong to whichever caller lists them.
-- Names stay globally unique (UNIQUE `name`), so a name already recorded by
-- another resource is rejected instead of being silently skipped.

local LEGACY_RESOURCE = ""

local TRACKING_TABLE_SQL = [[CREATE TABLE IF NOT EXISTS `orvex_migrations` (
  `id` INT UNSIGNED NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(255) NOT NULL,
  `resource` VARCHAR(255) NOT NULL DEFAULT '',
  `batch` INT NOT NULL DEFAULT 1,
  `executed_at` TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4]]

local RESOURCE_COLUMN_EXISTS_SQL = "SELECT COLUMN_NAME FROM information_schema.COLUMNS "
    .. "WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'orvex_migrations' AND COLUMN_NAME = 'resource'"

local ADD_RESOURCE_COLUMN_SQL = "ALTER TABLE `orvex_migrations` ADD COLUMN `resource` VARCHAR(255) NOT NULL DEFAULT '' AFTER `name`"

local RECORD_SQL = "INSERT INTO orvex_migrations (name, batch, resource) VALUES (?, ?, ?)"
local UNRECORD_SQL = "DELETE FROM orvex_migrations WHERE name = ? AND resource = ?"
local SET_BATCH_SQL = "UPDATE orvex_migrations SET batch = ? WHERE name = ? AND resource = ? AND batch = ?"

--- Runs a write and raises when the driver fails, including when it
--- swallows the error and returns nil (oxmysql).
---@param adapter OrvexAdapter
---@param sql string
---@param params any[]
---@param failureMessage string
---@return any result the driver result
local function runCheckedWrite(adapter, sql, params, failureMessage)
    Logger.query(sql, params)
    local ok, result = pcall(adapter.scalar, adapter, sql, params)
    if not ok or result == nil then
        error(("[OrvexORM] %s: %s"):format(failureMessage, ok and "driver returned no result" or tostring(result)), 0)
    end
    return result
end

---@param adapter OrvexAdapter
---@return boolean
local function hasResourceColumn(adapter)
    Logger.query(RESOURCE_COLUMN_EXISTS_SQL, {})
    local rows = adapter:execute(RESOURCE_COLUMN_EXISTS_SQL, {})
    return rows ~= nil and rows[1] ~= nil
end

--- Creates orvex_migrations, and adds the `resource` column to a table
--- created by an older version. A concurrent caller may add the column
--- between the check and the ALTER: its failure is ignored when the column
--- exists afterwards.
---@param adapter OrvexAdapter
local function ensureTrackingTable(adapter)
    runCheckedWrite(adapter, TRACKING_TABLE_SQL, {}, "cannot create the orvex_migrations table")
    if hasResourceColumn(adapter) then return end
    local ok, err = pcall(runCheckedWrite, adapter, ADD_RESOURCE_COLUMN_SQL, {},
        "cannot add the resource column to orvex_migrations")
    if not ok and not hasResourceColumn(adapter) then error(err, 0) end
end

---@class OrvexMigrationRecord
---@field id number
---@field name string
---@field batch number
---@field resource string

local READ_RECORDS_SQL = "SELECT id, name, batch, resource FROM orvex_migrations ORDER BY id"

--- Every tracking row, oldest first.
---@param adapter OrvexAdapter
---@return OrvexMigrationRecord[]
local function readRecords(adapter)
    Logger.query(READ_RECORDS_SQL, {})
    local rows = adapter:execute(READ_RECORDS_SQL, {}) or {}
    local records = {}
    for i, row in ipairs(rows) do
        records[i] = {
            id = tonumber(row.id) or i,
            name = row.name,
            batch = tonumber(row.batch) or 0,
            resource = row.resource or LEGACY_RESOURCE,
        }
    end
    return records
end

---@param adapter OrvexAdapter
---@return table<string, boolean>
local function getApplied(adapter)
    local applied = {}
    for _, record in ipairs(readRecords(adapter)) do applied[record.name] = true end
    return applied
end

---@param records OrvexMigrationRecord[]
---@return number
local function highestBatch(records)
    local batch = 0
    for _, record in ipairs(records) do
        if record.batch > batch then batch = record.batch end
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
---@param record OrvexMigrationRecord
---@param resource string
---@param migByName table<string, OrvexMigration>
---@return boolean
local function isOwnedBy(record, resource, migByName)
    if record.resource == resource then return true end
    return record.resource == LEGACY_RESOURCE and migByName[record.name] ~= nil
end

---@class OrvexMigrationTrackingModule
local Tracking = {
    LEGACY_RESOURCE     = LEGACY_RESOURCE,
    TRACKING_TABLE_SQL  = TRACKING_TABLE_SQL,
    RECORD_SQL          = RECORD_SQL,
    UNRECORD_SQL        = UNRECORD_SQL,
    SET_BATCH_SQL       = SET_BATCH_SQL,
    runCheckedWrite     = runCheckedWrite,
    ensureTrackingTable = ensureTrackingTable,
    readRecords         = readRecords,
    getApplied          = getApplied,
    highestBatch        = highestBatch,
    getCurrentBatch     = getCurrentBatch,
    isOwnedBy           = isOwnedBy,
}

OrvexMigrationTracking = Tracking
return Tracking
