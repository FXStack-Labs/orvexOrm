-- core/migration.lua
-- Migration runner: migrate, rollback and sync, in the dialect of the adapter (plan 2.0
-- J8). DDL generation lives in core/migration/schema_builder.lua, the step runner
-- (server variant, atomic batch on PostgreSQL) in core/migration/step.lua, the tracking
-- table in core/migration/tracking.lua.

local Helpers  = OrvexHelpers or require("utils.helpers")
local Schema   = OrvexMigrationSchema or require("core.migration.schema_builder")
local Tracking = OrvexMigrationTracking or require("core.migration.tracking")
local Step     = OrvexMigrationStep or require("core.migration.step")
local Dialect  = OrvexDialect or require("database.dialect")
local ensure   = Helpers.ensure

local SchemaBuilder   = Schema.SchemaBuilder
local runIdempotentWrite = Tracking.runIdempotentWrite
local readRecords     = Tracking.readRecords
local highestBatch    = Tracking.highestBatch
local isOwnedBy       = Tracking.isOwnedBy
local LEGACY_RESOURCE = Tracking.LEGACY_RESOURCE

--- Errors after which a statement may still have been applied by the server (timeout,
--- COMMIT_UNKNOWN, DRIVER_UNRESPONSIVE): the reservation of the migration is kept.
local outcomeUnknown = Tracking.outcomeUnknown

local NIL_HOLE = "[OrvexORM] the migration list has a nil hole: a listed migration is nil (is its file loaded?)"

---@class OrvexMigration
---@field name string
---@field up fun(schema: OrvexSchemaBuilder)
---@field down fun(schema: OrvexSchemaBuilder)
---@field transaction? boolean false: on PostgreSQL, run the statements one by one instead of in one transaction

---@class OrvexMigrationRunner
local Migration = {}

Migration.TRACKING_TABLE = "orvex_migrations"

---@param migrations OrvexMigration[]
---@return table<string, OrvexMigration>
local function indexByName(migrations)
    local byName = {}
    for _, mig in ipairs(migrations) do byName[mig.name] = mig end
    return byName
end

--- Resource the caller runs in: FiveM gives every resource its own copy of
--- this module (lib/import.lua), so GetCurrentResourceName() names the caller.
---@return string
local function currentResourceName()
    if type(GetCurrentResourceName) == "function" then
        return GetCurrentResourceName() or LEGACY_RESOURCE
    end
    return LEGACY_RESOURCE
end

-- ─── migrate / rollback ─────────────────────────────────────────────

--- Checks the list before anything runs: a nil in it (a migration file not
--- loaded) would skip the migrations after it, a nil name would crash the
--- lookups, a duplicate would run `up` twice, and a missing `down` would
--- only show up at rollback time.
---@param migrations OrvexMigration[]
local function validateMigrations(migrations)
    ensure(type(migrations) == "table", "[OrvexORM] migrations must be an array")
    ensure(not Helpers.hasArrayHole(migrations), NIL_HOLE)
    local seen = {}
    for index, mig in ipairs(migrations) do
        local label = ("[OrvexORM] Migration #%d"):format(index)
        ensure(type(mig) == "table", ("%s must be a table"):format(label))
        ensure(type(mig.name) == "string" and mig.name ~= "", ("%s needs a non-empty string name"):format(label))
        ensure(not seen[mig.name], ("%s: the name '%s' is listed twice"):format(label, mig.name))
        ensure(type(mig.up) == "function", ("%s ('%s') needs an up function"):format(label, mig.name))
        ensure(type(mig.down) == "function", ("%s ('%s') needs a down function"):format(label, mig.name))
        ensure(mig.transaction == nil or type(mig.transaction) == "boolean",
            ("%s ('%s'): transaction must be a boolean"):format(label, mig.name))
        seen[mig.name] = true
    end
end

--- Runs one schema step (`up` or `down`) of `mig` and every statement it produces
--- (core/migration/step.lua).
---@param mig OrvexMigration
---@param step fun(schema: OrvexSchemaBuilder)
---@param adapter OrvexAdapter
local function runSchemaStep(mig, step, adapter)
    return Step.run(step, adapter, { transaction = mig.transaction })
end

--- Raises the error of a failed migration step. MySQL DDL is not
--- transactional: statements that ran before the failure stay applied; on
--- PostgreSQL the step runs in one batch and nothing of it is applied.
---@param action string "Migration" or "Rollback"
---@param doneVerb string past tense of the action, e.g. "applied"
---@param mig OrvexMigration
---@param doneCount number
---@param err any
local function raiseStepFailure(action, doneVerb, mig, doneCount, err)
    error(("[OrvexORM] %s of migration '%s' failed (%d migration(s) %s before it): %s"):format(
        action, mig.name, doneCount, doneVerb, tostring(err)
    ), 0)
end

--- Raises when `record` belongs to another resource.
---@param record OrvexMigrationRecord
---@param resource string
---@param migByName table<string, OrvexMigration>
local function ensureOwnedBy(record, resource, migByName)
    if isOwnedBy(record, resource, migByName) then return end
    error(("[OrvexORM] Migration '%s' is already recorded by resource '%s': migration names are shared by every resource on the database, prefix them with your resource name"):format(
        record.name, record.resource
    ), 0)
end

---@param records OrvexMigrationRecord[]
---@return table<string, OrvexMigrationRecord>
local function indexRecordsByName(records)
    local byName = {}
    for _, record in ipairs(records) do byName[record.name] = record end
    return byName
end

--- Raised for a row whose `up` did not reach its end: the next migrations may need what it
--- was creating, and running it again could fail half-way.
local NEVER_FINISHED = "[OrvexORM] migration '%s' was started but never finished (another migrate() may be running "
    .. "it, or the server stopped during its up): check the schema, then %s"

--- What to do about a row that is not finished, in the SQL of the adapter's dialect.
---@param adapter OrvexAdapter
---@return string
local function repairHint(adapter)
    return ("delete its row from orvex_migrations to run it again, or, if it is complete, "
        .. "UPDATE orvex_migrations SET finished = %s for it"):format(Tracking.trackingOf(adapter).finishedLiteral)
end

---@param adapter OrvexAdapter
---@param record OrvexMigrationRecord
local function ensureFinished(adapter, record)
    if record.finished then return end
    error(NEVER_FINISHED:format(record.name, repairHint(adapter)), 0)
end

--- Migrations of the list not recorded yet. Raises, before anything runs,
--- when a name is already recorded by another resource, or was never finished.
---@param adapter OrvexAdapter
---@param migrations OrvexMigration[]
---@param records OrvexMigrationRecord[]
---@param resource string
---@return OrvexMigration[]
local function pendingMigrations(adapter, migrations, records, resource)
    local migByName = indexByName(migrations)
    local recordByName = indexRecordsByName(records)

    local pending = {}
    for _, mig in ipairs(migrations) do
        local record = recordByName[mig.name]
        if record then
            ensureOwnedBy(record, resource, migByName)
            ensureFinished(adapter, record)
        else
            pending[#pending + 1] = mig
        end
    end
    return pending
end

--- Raised when the reservation INSERT failed although a row of the same
--- resource exists: a concurrent migrate() may hold it, or the INSERT timed
--- out and was applied anyway. Either way `up` may not have run.
local RESERVATION_UNCONFIRMED = "[OrvexORM] migration '%s' is recorded but its run could not be confirmed "
    .. "(another migrate() may be running it, or the reservation timed out): check it and delete its tracking row to retry"

--- Raised when the reservation INSERT timed out (or got no answer) before its
--- row was seen: MySQL may still write it, and a late row would mark as
--- applied a migration whose `up` never ran.
local RESERVATION_TIMED_OUT = "[OrvexORM] the reservation of migration '%s' timed out and may still be written, "
    .. "so it was not run (%d migration(s) applied before it): if its tracking row appears, delete it before retrying"

--- Raised when `up` timed out: MySQL may still be running its DDL, so the
--- reservation is kept, not finished, and the next start does not replay it.
local UP_TIMED_OUT = "[OrvexORM] migration '%s' timed out and may still be running on the database server "
    .. "(%d migration(s) applied before it): its tracking row is kept, check the schema, then %s: %s"

--- Reserves `mig` by writing its tracking row before `up` runs: the UNIQUE
--- name makes the INSERT of a concurrent caller fail, so `up` runs once.
--- Raises when the INSERT failed: the error names the owning resource when
--- another one recorded the name, and asks for a manual check when the row
--- belongs to the caller's resource, since this call cannot tell whether
--- `up` ran. When the rows cannot be read back, the INSERT's own error is
--- raised (as a timed out reservation when its outcome is unknown).
---@param adapter OrvexAdapter
---@param mig OrvexMigration
---@param batch number
---@param resource string
---@param migByName table<string, OrvexMigration>
---@param applied number migrations applied before this one
local function reserveMigration(adapter, mig, batch, resource, migByName, applied)
    local ok, err = pcall(Tracking.record, adapter, mig.name, batch, resource,
        ("migration '%s' could not be recorded, so it was not run (%d migration(s) applied before it)"):format(mig.name, applied))
    if ok then return end
    local read, records = pcall(readRecords, adapter)
    local record = read and indexRecordsByName(records)[mig.name] or nil
    if not record and outcomeUnknown(err) then
        error(RESERVATION_TIMED_OUT:format(mig.name, applied), 0)
    end
    if not record then error(err, 0) end
    ensureOwnedBy(record, resource, migByName)
    error(RESERVATION_UNCONFIRMED:format(mig.name), 0)
end

--- Deletes the row reserved for a migration whose `up` failed.
---@param adapter OrvexAdapter
---@param mig OrvexMigration
---@param resource string
---@return string|nil err why the row could not be deleted
local function releaseReservation(adapter, mig, resource)
    local ok, err = pcall(Tracking.unrecord, adapter, mig.name, resource,
        ("the tracking row of migration '%s' could not be removed, delete it before retrying"):format(mig.name))
    return not ok and tostring(err) or nil
end

--- Runs `up` on a reserved migration, then marks its row as finished. On failure, releases
--- the reservation and raises; when the outcome is unknown (timeout, commit lost), keeps it
--- and raises.
---@param adapter OrvexAdapter
---@param mig OrvexMigration
---@param resource string
---@param applied number
local function applyReserved(adapter, mig, resource, applied)
    local ok, err = pcall(runSchemaStep, mig, mig.up, adapter)
    if ok then
        Tracking.finish(adapter, mig.name, resource,
            ("migration '%s' was applied but could not be marked as finished, UPDATE orvex_migrations SET finished = %s for it")
                :format(mig.name, Tracking.trackingOf(adapter).finishedLiteral))
        return
    end
    if outcomeUnknown(err) then
        error(UP_TIMED_OUT:format(mig.name, applied, repairHint(adapter), tostring(err)), 0)
    end
    local releaseErr = releaseReservation(adapter, mig, resource)
    if releaseErr then err = ("%s; %s"):format(tostring(err), releaseErr) end
    raiseStepFailure("Migration", "applied", mig, applied, err)
end

--- Applies pending migrations in order, in a new batch recorded for
--- `resource`. Each migration is recorded before its `up` runs, so a
--- concurrent migrate() cannot run it twice: the caller that loses the
--- race raises without running it. On the first failing `up` its row is
--- removed, the following ones are not run, and an error naming it is
--- raised; an `up` that times out keeps its row, since MySQL may still be
--- running it. A migration whose row cannot be written raises without
--- running. A listed migration that was started and never finished (another
--- migrate() is running it, or the server stopped) raises before anything runs.
---@param migrations OrvexMigration[]
---@param adapter OrvexAdapter
---@param resource? string defaults to GetCurrentResourceName()
---@return number count applied migrations
function Migration.migrate(migrations, adapter, resource)
    validateMigrations(migrations)
    resource = resource or currentResourceName()
    -- The tracking table query opens a connection first: a cold pool then knows its server.
    Migration.ensureTrackingTable(adapter)
    Step.ensureServerVariant(adapter)
    local records = readRecords(adapter)
    local pending = pendingMigrations(adapter, migrations, records, resource)
    local migByName = indexByName(migrations)
    -- Resources calling migrate() at the same instant may share a batch
    -- number. Harmless, since rollback only touches the caller's rows.
    local batch = highestBatch(records) + 1

    for index, mig in ipairs(pending) do
        local applied = index - 1
        reserveMigration(adapter, mig, batch, resource, migByName, applied)
        applyReserved(adapter, mig, resource, applied)
    end
    return #pending
end

--- Caller's last batch, newest first: rows it owns, listed in `migrations`.
---@param records OrvexMigrationRecord[]
---@param migByName table<string, OrvexMigration>
---@param resource string
---@return OrvexMigrationRecord[]
local function lastOwnedBatch(records, migByName, resource)
    local owned = {}
    for _, record in ipairs(records) do
        if migByName[record.name] and isOwnedBy(record, resource, migByName) then owned[#owned + 1] = record end
    end
    local batch = highestBatch(owned)
    local lastBatch = {}
    for i = #owned, 1, -1 do
        if owned[i].batch == batch then lastBatch[#lastBatch + 1] = owned[i] end
    end
    return lastBatch
end

---@param result any driver result of an UPDATE
---@return boolean
local function changedRows(result)
    local count = type(result) == "table" and result.affectedRows or result
    if type(count) ~= "number" then return true end
    return count > 0
end

--- Claims a row before its `down` runs by negating its batch: only one
--- concurrent caller's UPDATE matches the original batch.
---@param adapter OrvexAdapter
---@param record OrvexMigrationRecord
---@return boolean claimed false when another caller claimed it first
local function claimRecord(adapter, record)
    return changedRows(Tracking.setBatch(adapter, record.name, record.resource, record.batch, -record.batch,
        ("migration '%s' could not be claimed for rollback"):format(record.name)))
end

--- Gives a claimed row its batch back after a failed `down`.
---@param adapter OrvexAdapter
---@param record OrvexMigrationRecord
---@return string|nil err why the batch could not be restored
local function restoreClaim(adapter, record)
    local ok, err = pcall(Tracking.setBatch, adapter, record.name, record.resource, -record.batch, record.batch,
        ("the batch of migration '%s' could not be restored, set it back to %d"):format(record.name, record.batch))
    return not ok and tostring(err) or nil
end

--- Added to the error of a `down` whose outcome is unknown (timeout, COMMIT_UNKNOWN,
--- DRIVER_UNRESPONSIVE): its batch is restored, but the database may still run it.
local DOWN_MAY_STILL_RUN = "its down may still be running on the database server, "
    .. "check the schema before retrying: %s"

--- Runs `down` on a claimed row; on failure, restores the row and raises.
---@param adapter OrvexAdapter
---@param mig OrvexMigration
---@param record OrvexMigrationRecord
---@param rolledBack number
local function rollBackClaimed(adapter, mig, record, rolledBack)
    local ok, err = pcall(runSchemaStep, mig, mig.down, adapter)
    if ok then return end
    if outcomeUnknown(err) then err = DOWN_MAY_STILL_RUN:format(tostring(err)) end
    local restoreErr = restoreClaim(adapter, record)
    if restoreErr then err = ("%s; %s"):format(tostring(err), restoreErr) end
    raiseStepFailure("Rollback", "rolled back", mig, rolledBack, err)
end

--- Rolls back the caller's last batch, newest first. Only migrations listed
--- in `migrations` and recorded for `resource` (or legacy rows) are
--- touched. Each row is claimed before its `down` runs, so a concurrent
--- rollback() cannot run it twice: the caller that loses the race stops
--- there. A failed `down` keeps its migration recorded and raises.
---@param migrations OrvexMigration[]
---@param adapter OrvexAdapter
---@param resource? string defaults to GetCurrentResourceName()
---@return number count rolled back migrations
function Migration.rollback(migrations, adapter, resource)
    validateMigrations(migrations)
    resource = resource or currentResourceName()
    -- The tracking table query opens a connection first: a cold pool then knows its server.
    Migration.ensureTrackingTable(adapter)
    Step.ensureServerVariant(adapter)
    local migByName = indexByName(migrations)
    local toRollBack = lastOwnedBatch(readRecords(adapter), migByName, resource)

    for index, record in ipairs(toRollBack) do
        local rolledBack = index - 1
        local mig = migByName[record.name]
        ensureFinished(adapter, record)
        if not claimRecord(adapter, record) then return rolledBack end
        rollBackClaimed(adapter, mig, record, rolledBack)
        Tracking.unrecord(adapter, record.name, record.resource,
            ("migration '%s' was rolled back but its tracking row could not be deleted (%d migration(s) rolled back before it)"):format(mig.name, rolledBack)
        )
    end
    return #toRollBack
end

--- Creates the table of a model when it does not exist, in the adapter's dialect: the
--- CREATE TABLE IF NOT EXISTS, then on PostgreSQL the LOWER() index of each unique
--- `string` field (CREATE INDEX IF NOT EXISTS, so it can run at every start). A statement
--- that loses a race with another resource syncing the same table is sent again once.
---@param tableName string
---@param fields table<string, OrvexFieldType|OrvexColumnDef>
---@param primaryKey string
---@param adapter OrvexAdapter
function Migration.sync(tableName, fields, primaryKey, adapter)
    local dialect = adapter.dialect or Dialect.default()
    local names = dialect.newIndexNames and dialect:newIndexNames(Step.indexOwnerReader(adapter, dialect)) or nil
    for _, sql in ipairs(Migration.generateCreateSQL(tableName, fields, primaryKey, dialect, names)) do
        runIdempotentWrite(adapter, sql, ("Model.sync('%s') could not create the table"):format(tableName))
    end
end

Migration.columnToSQL         = Schema.columnToSQL
Migration.generateCreateSQL   = Schema.generateCreateSQL
Migration.SchemaBuilder       = SchemaBuilder
Migration.TableBuilder        = Schema.TableBuilder
Migration.FIELD_COLUMN_TYPES  = Schema.FIELD_COLUMN_TYPES
Migration.ensureTrackingTable = Tracking.ensureTrackingTable
Migration.getApplied          = Tracking.getApplied
Migration.getCurrentBatch     = Tracking.getCurrentBatch

OrvexMigration = Migration
return Migration
