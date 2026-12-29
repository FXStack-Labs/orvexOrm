-- core/model/nested.lua
-- Nested writes: `Model.createWith(data)` creates a row and the rows of
-- its hasOne / hasMany / belongsToMany relations.

local Query       = OrvexQuery or require("core.query")
local Helpers     = OrvexHelpers or require("utils.helpers")
local Relations   = OrvexRelations or require("core.relations")
local Transaction = OrvexTransaction or require("core.transaction")
local Write       = OrvexModelWrite or require("core.model.write")
local Driver      = OrvexDriver or require("database.driver")

local ensure = Helpers.ensure

---@class OrvexModelNested
local Nested = {}

-- ─── Pure helpers ──────────────────────────────────────────────────

--- Nested data of a relation as an array of rows (hasOne takes one row). A hasMany or
--- belongsToMany list must be an array: ipairs would silently skip the rows after a nil
--- hole and every non-integer key (an object passed instead of a list).
---@param relName string
---@param rel OrvexRelationDef
---@param relData any
---@return table[]
local function nestedRows(relName, rel, relData)
    ensure(type(relData) == "table", rel.type .. " nested data must be a table")
    if rel.type == Relations.HAS_ONE then return { relData } end
    if Helpers.isDenseArray(relData) then return relData end
    ensure(not Helpers.hasArrayHole(relData),
        ("createWith: '%s' nested rows have a nil hole"):format(relName))
    Helpers.raise(("createWith: '%s' nested rows must be an array of rows (%s), not an object")
        :format(relName, rel.type))
end

---@param tx OrvexTransaction
---@param targetTable string
---@param rows table[] encoded rows
---@param query? OrvexBoundQuery statements of the target model (typed values)
local function queueInserts(tx, targetTable, rows, query)
    Write.queueInsertGroups(tx, targetTable, Query.insertBatches(rows), query)
end

--- The row was just created, so a DELETE that matches nothing (or that
--- the driver reports as failed) leaves it in the database.
---@param entry { model: OrvexModel, key: any }
local function deleteCreated(entry)
    local model = entry.model
    local q = model._query.delete(model._tableName, { [model._primaryKey] = entry.key })
    local affected = Write.run(model._adapter, model._cache, model._tableName, q)
    if affected == 0 then error("the DELETE matched no row", 0) end
end

--- Compensates a failed nested write: the transaction cannot include the
--- rows whose generated id it needs, so they are deleted, newest first.
--- Every delete is attempted; the ones that fail are reported, as is a row
--- created without a key (no generated id), which no DELETE can target.
---@param created { model: OrvexModel, key: any }[]
---@return string[] leftovers `table#key: error` of the rows still in the database
local function removeCreated(created)
    local leftovers = {}
    for i = #created, 1, -1 do
        local entry = created[i]
        local ok, err = false, "no key, cannot be removed"
        if entry.key ~= nil then ok, err = pcall(deleteCreated, entry) end
        if not ok then
            leftovers[#leftovers + 1] = ("%s#%s: %s")
                :format(entry.model._tableName, tostring(entry.key), tostring(err))
        end
    end
    return leftovers
end

---@param created { model: OrvexModel, key: any }[]
---@return string `table#key` of every created row, comma separated
local function createdRowsText(created)
    local names = {}
    for _, entry in ipairs(created) do
        names[#names + 1] = ("%s#%s"):format(entry.model._tableName, tostring(entry.key))
    end
    return table.concat(names, ", ")
end

--- After a partial commit (the adapter's non-atomic fallback), the nested rows already
--- committed stay in the database: the message must not say that nothing was written.
local PARTIALLY_COMMITTED = "part of the nested rows may have been committed (non-atomic transaction) "
    .. "and remain in the database"

---@param tableName string
---@param cause any
---@param leftovers string[]
---@param partial? { model: OrvexModel, key: any }[] the created rows, when the nested write partially committed
---@return string
local function nestedFailureMessage(tableName, cause, leftovers, partial)
    if partial then
        if #leftovers == 0 then
            return ("[OrvexORM] createWith('%s'): %s; created rows removed (%s): %s")
                :format(tableName, PARTIALLY_COMMITTED, createdRowsText(partial), tostring(cause))
        end
        return ("[OrvexORM] createWith('%s'): %s: %s; these created rows could not be removed: %s")
            :format(tableName, PARTIALLY_COMMITTED, tostring(cause), table.concat(leftovers, "; "))
    end
    if #leftovers == 0 then
        return ("[OrvexORM] createWith('%s'): nested rows were not written, created rows removed: %s")
            :format(tableName, tostring(cause))
    end
    return ("[OrvexORM] createWith('%s'): nested rows were not written: %s; these created rows could not be removed: %s")
        :format(tableName, tostring(cause), table.concat(leftovers, "; "))
end

--- The driver error with the same code and fields and a message that tells what
--- happened to the created rows, so the caller still compares err.code.
---@param err OrvexDbError
---@param message string
---@return OrvexDbError
local function retypedError(err, message)
    local retyped = Driver.newError(err.code, message, err)
    -- The error it was made from: ORM.interactive retries a DEADLOCK its session raised.
    rawset(retyped, "_origin", rawget(err, "_origin") or err)
    return retyped
end

--- Wraps an error raised by tx:commit itself. A failing statement that the batch reported
--- (tx:commit returning false) was rolled back, so its outcome is known even for a timeout.
local COMMIT_RAISED = {}
--- Wraps the cause of a commit that failed after applying part of the batch (non-atomic).
local PARTIAL_COMMIT = {}

---@param failure any what writeNested raised
---@return any cause the error to report
---@return boolean commitRaised true when tx:commit raised it
---@return boolean partial true when the failed commit still applied some statements
local function unwrapFailure(failure)
    if type(failure) == "table" and rawget(failure, COMMIT_RAISED) then return failure.cause, true, false end
    if type(failure) == "table" and rawget(failure, PARTIAL_COMMIT) then return failure.cause, false, true end
    return failure, false, false
end

--- Raises the failure of the nested transaction. An unknown outcome raised by the commit
--- (COMMIT_UNKNOWN, DRIVER_UNRESPONSIVE, QUERY_TIMEOUT outside a batch statement) leaves the
--- created rows in place: the nested rows may have been committed, and deleting their parent
--- would orphan them. Any other failure, a statement the batch rolled back included, removes
--- the created rows first; after a partial commit (non-atomic transaction), the message says
--- that some nested rows may remain. A typed driver error keeps its code.
---@param tableName string
---@param failure any what writeNested, or the creation of the parent, raised
---@param created OrvexCreatedRows
local function raiseNestedFailure(tableName, failure, created)
    local cause, commitRaised, partial = unwrapFailure(failure)
    if commitRaised and Driver.isOutcomeUnknown(cause) then
        error(retypedError(cause, ("createWith('%s'): the outcome of the nested rows is unknown (%s); "
            .. "these created rows were kept: %s"):format(tableName, cause.message, createdRowsText(created))), 0)
    end
    local message = nestedFailureMessage(tableName, cause, removeCreated(created), partial and created or nil)
    if created.pending and Driver.isOutcomeUnknown(cause) then
        message = ("%s; a row of '%s' may also have been written (no answer to its INSERT)")
            :format(message, created.pending)
    end
    if Driver.errorCode(cause) ~= nil then error(retypedError(cause, (message:gsub("^%[OrvexORM%] ", ""))), 0) end
    error(message, 3)
end

--- The rows created before the nested transaction, in order, for their compensation.
--- `pending` names the table of an INSERT sent and not confirmed yet.
---@class OrvexCreatedRows
---@field [integer] { model: OrvexModel, key: any }
---@field pending? string

--- model.create(data), recorded in `created` before the afterCreate hooks: a failing hook
--- leaves a row to remove.
---@param model OrvexModel
---@param data table<string, any>
---@param created OrvexCreatedRows
---@return OrvexInstance
local function createRecorded(model, data, created)
    created.pending = model._tableName
    local instance = model._create(data, function(key)
        created.pending = nil
        created[#created + 1] = { model = model, key = key }
    end)
    return instance
end

-- ─── Installation ──────────────────────────────────────────────────

---@param M OrvexModel
---@param ctx OrvexInstanceContext
function Nested.install(M, ctx)
    local relations, primaryKey = ctx.relations, ctx.primaryKey

    ---@param data table<string, any>
    ---@return table mainData
    ---@return table<string, any> nestedData keyed by relation name
    local function splitNestedData(data)
        local mainData, nestedData = {}, {}
        for k, v in pairs(data) do
            if relations[k] then
                nestedData[k] = v
            else
                mainData[k] = v
            end
        end
        return mainData, nestedData
    end

    --- The nested rows are written in one transaction, which a single database can run.
    ---@param adapter? OrvexAdapter the one of the relations already read
    ---@param other OrvexAdapter
    ---@return OrvexAdapter
    local function sameDatabase(adapter, other)
        if adapter == nil or adapter == other then return other end
        ensure(adapter.driver == other.driver, ("createWith('%s'): the nested rows belong to two databases, "
            .. "which no transaction covers: write one of the relations separately"):format(ctx.tableName))
        return adapter
    end

    --- Validates every nested row up front so invalid data writes nothing.
    --- belongsTo entries are ignored, as they always were.
    ---@param nestedData table<string, any>
    ---@return OrvexAdapter adapter the database of the nested rows
    local function validateNested(nestedData)
        local adapter
        for relName, relData in pairs(nestedData) do
            local rel = relations[relName]
            if rel.type ~= Relations.BELONGS_TO then
                local rows = nestedRows(relName, rel, relData)
                if #rows > 0 then adapter = sameDatabase(adapter, rel.model._adapter) end
                for _, row in ipairs(rows) do
                    Write.refuseManagedColumns(row, rel.model._schema, "createWith")
                end
                rel.model._prepareInsertRows(rows)
            end
        end
        return adapter or ctx.adapter
    end

    --- The parent value the nested rows of `rel` link to. Without it (no generated id, a
    --- local key missing from the data) they would be written without their foreign key:
    --- the nested write fails instead, which removes the created rows.
    ---@param instance OrvexInstance
    ---@param relName string
    ---@param rel OrvexRelationDef
    ---@return any
    local function parentKeyOf(instance, relName, rel)
        local column = rel.localKey or primaryKey
        local key = instance[column]
        if key == nil then
            error(("the created '%s' row has no '%s' value to link its '%s' rows")
                :format(ctx.tableName, column, relName), 0)
        end
        return key
    end

    --- Child rows go through the child model's beforeCreate hooks once the
    --- foreign key is set, as create() would.
    ---@param tx OrvexTransaction
    ---@param instance OrvexInstance
    ---@param relName string
    ---@param rel OrvexRelationDef
    ---@param relData any
    ---@return table[] rows the rows queued, for afterBulkCreate
    local function queueChildRows(tx, instance, relName, rel, relData)
        local childRows = nestedRows(relName, rel, relData)
        if #childRows == 0 then return {} end
        local parentKey = parentKeyOf(instance, relName, rel)
        local rows = {}
        for i, childRow in ipairs(childRows) do
            local child = Helpers.shallowCopy(childRow)
            child[rel.foreignKey] = parentKey
            rows[i] = child
        end
        local childModel = rel.model
        rows = childModel._beforeBulkCreate(rows)
        queueInserts(tx, childModel._tableName, childModel._prepareInsertRows(rows), childModel._query)
        return rows
    end

    --- Related rows need their id for the pivot, so they are created one by
    --- one (and recorded for rollback); the pivot rows are batched next to
    --- them, in their database, as attach() writes them.
    ---@param tx OrvexTransaction
    ---@param instance OrvexInstance
    ---@param relName string
    ---@param rel OrvexRelationDef
    ---@param relData table[]
    ---@param created OrvexCreatedRows
    local function queuePivotRows(tx, instance, relName, rel, relData, created)
        if #relData == 0 then return end
        local parentKey = parentKeyOf(instance, relName, rel)
        local related = rel.model
        local pivotRows = {}
        for i, relatedData in ipairs(relData) do
            local relatedKey = createRecorded(related, relatedData, created)[related._primaryKey]
            if relatedKey == nil then
                error(("the created '%s' row has no '%s' value to link it to '%s'")
                    :format(related._tableName, related._primaryKey, ctx.tableName), 0)
            end
            pivotRows[i] = {
                [rel.foreignKey] = parentKey,
                [rel.otherKey]   = relatedKey,
            }
        end
        queueInserts(tx, rel.pivot, pivotRows, Query.with(related._adapter.dialect))
    end

    --- Writes every nested row in one transaction, then invalidates the
    --- caches of the tables it touched, whatever the outcome: the adapter's
    --- non-atomic fallback may have committed part of the batch.
    ---@param instance OrvexInstance
    ---@param nestedData table<string, any>
    ---@param created OrvexCreatedRows
    ---@param adapter OrvexAdapter
    ---@return { model: OrvexModel, rows: table[] }[] childBatches the hasOne / hasMany rows written
    local function writeNested(instance, nestedData, created, adapter)
        local tx = Transaction.new(adapter)
        local touched, childBatches = {}, {}
        for relName, relData in pairs(nestedData) do
            local rel = relations[relName]
            if rel.type == Relations.BELONGS_TO_MANY then
                queuePivotRows(tx, instance, relName, rel, relData, created)
                touched[#touched + 1] = { cache = ctx.cache, table = rel.pivot }
            elseif rel.type ~= Relations.BELONGS_TO then
                local rows = queueChildRows(tx, instance, relName, rel, relData)
                childBatches[#childBatches + 1] = { model = rel.model, rows = rows }
                touched[#touched + 1] = { cache = rel.model._cache, table = rel.model._tableName }
            end
        end

        local ok, committed, partiallyCommitted, cause, err = pcall(tx.commit, tx)
        for _, entry in ipairs(touched) do
            entry.cache:invalidateTable(entry.table)
        end
        if not ok then error({ [COMMIT_RAISED] = true, cause = committed }, 0) end
        if not committed then
            local failure = err or ("transaction failed: " .. tostring(cause))
            if partiallyCommitted then error({ [PARTIAL_COMMIT] = true, cause = failure }, 0) end
            error(failure, 0)
        end
        return childBatches
    end

    --- Creates the row, then its nested hasOne / hasMany / belongsToMany
    --- rows. Nested rows are written with multi-row inserts in a single
    --- transaction; if it fails, the rows created so far are removed and
    --- the error is raised. Not fully atomic: the parent and the related
    --- belongsToMany rows are created before that transaction, so they are
    --- visible to other queries until it commits or they are removed.
    ---@param data table<string, any>
    ---@return OrvexInstance
    function M.createWith(data)
        ensure(type(data) == "table", "createWith() requires a data table")
        local mainData, nestedData = splitNestedData(data)
        Write.refuseManagedColumns(mainData, ctx.schema, "createWith")
        local adapter = validateNested(nestedData)

        local created = {}
        local parentOk, instance = pcall(createRecorded, M, mainData, created)
        if not parentOk then
            if #created == 0 then error(instance, 0) end
            raiseNestedFailure(ctx.tableName, instance, created)
        end

        local ok, result = pcall(writeNested, instance, nestedData, created, adapter)
        if not ok then raiseNestedFailure(ctx.tableName, result, created) end
        -- Fired once everything is committed: a failing hook must not
        -- trigger the compensation of rows that are already written.
        for _, batch in ipairs(result) do
            batch.model._afterBulkCreate(batch.rows)
        end
        return instance
    end
end

OrvexModelNested = Nested
return Nested
