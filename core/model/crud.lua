-- core/model/crud.lua
-- Class-level reads and writes of a model: create, find, update, delete,
-- upsert, increment and their shortcuts.
--
-- Conventions: misuse (missing where clause, invalid data...) raises an
-- error located at the caller's line. A lookup that finds nothing returns
-- nil (find, first) or an empty list (findAll). update, delete,
-- forceDelete, restore, increment and decrement return the number of rows
-- the driver reports as affected (0: nothing changed); createMany and
-- upsert return true (an INSERT reports its insert id, not a row count).

local Query        = OrvexQuery or require("core.query")
local Statements   = OrvexQueryStatements or require("core.query.statements")
local Serializer   = OrvexSerializer or require("utils.serializer")
local Helpers      = OrvexHelpers or require("utils.helpers")
local Builder      = OrvexBuilder or require("core.builder")
local MigrationLib = OrvexMigration or require("core.migration")
local Hooks        = OrvexModelHooks or require("core.model.hooks")
local Write        = OrvexModelWrite or require("core.model.write")
local Transaction  = OrvexTransaction or require("core.transaction")
local Relations    = OrvexRelations or require("core.relations")

local ensure  = Helpers.ensure
local raise   = Helpers.raise
local nowUtc  = Helpers.nowUtc

---@class OrvexModelCrud
local Crud = {}

-- ─── Pure helpers ──────────────────────────────────────────────────

--- Entries of `findOpts.select`: an array, or a comma-separated string
--- like the builder's `select()` takes.
---@param selectOpt string|string[]
---@return string[]
local function selectEntries(selectOpt)
    if type(selectOpt) == "table" then
        -- ipairs would stop at the hole and silently drop the later columns.
        ensure(not Helpers.hasArrayHole(selectOpt), "findOpts.select: the array has a nil hole")
        return selectOpt
    end
    ensure(type(selectOpt) == "string", "findOpts.select must be an array or a comma-separated string")
    local entries = {}
    for entry in selectOpt:gmatch("[^,]+") do
        entries[#entries + 1] = Helpers.trim(entry)
    end
    return entries
end

--- Columns find() must read besides `findOpts.select`: the primary key,
--- then the source key of each included relation, without which eager
--- loading would find no key and load nothing (an unknown name is left to
--- the eager loading, which raises).
---@param pk string
---@param include? string[]
---@param relations table<string, OrvexRelationDef>
---@return string[]
local function requiredColumns(pk, include, relations)
    local required = { pk }
    for _, name in ipairs(include or {}) do
        local rel = relations[name]
        if rel then required[#required + 1] = Relations.sourceKey(rel, pk) end
    end
    return required
end

--- Builds the quoted column list of `findOpts.select`. Entries must be
--- plain identifiers: they often come from callers forwarding client input.
---@param selectOpt? string|string[]
---@param required string[] columns added when the select lacks them
---@param d OrvexDialect
---@return string
local function buildColumns(selectOpt, required, d)
    if not selectOpt then return "*" end
    local cols, seen = {}, {}
    local function add(column)
        if seen[column] then return end
        seen[column] = true
        cols[#cols + 1] = d:quoteId(column)
    end
    for _, c in ipairs(selectEntries(selectOpt)) do
        Helpers.assertSafeIdentifier(c)
        add(c)
    end
    for _, column in ipairs(required) do add(column) end
    return table.concat(cols, ", ")
end

local BAD_INCLUDE = "findOpts.include must be an array of relation names, like { \"cars\", \"profile\" }"

--- Checks `findOpts` before any query: `nil` and `false` mean no options (the
--- `cond and {...}` idiom). An include given as a string, as a keyed table or
--- with a nil hole would load nothing, or only the relations before the hole.
---@param findOpts any
---@param method string
---@return table findOpts `{}` when omitted
local function checkedFindOpts(findOpts, method)
    if not findOpts then return {} end
    if type(findOpts) ~= "table" then
        raise(("%s(): findOpts must be a table, got %s"):format(method, type(findOpts)))
    end
    local include = findOpts.include
    if include then
        ensure(type(include) == "table" and Helpers.isDenseArray(include), BAD_INCLUDE)
    end
    return findOpts
end

--- Table values (ORM.op markers) need the query builder, which also
--- refuses plain tables: they are never read as `{ operator, value }`.
---@param where table<string, any>
---@return boolean
local function hasOperatorValues(where)
    for _, v in pairs(where) do
        if type(v) == "table" then return true end
    end
    return false
end

--- findOrCreate / updateOrCreate insert the where as data when nothing
--- matches, so it must hold plain equality values.
---@param where any
---@param method string
local function requireEqualities(where, method)
    if type(where) ~= "table" or next(where) == nil then raise(method .. "() requires a non-empty where table") end
    for k, v in pairs(where) do
        ensure(not Helpers.isOp(v),
            ("%s(): where '%s' must be a plain value, not ORM.op (the where is also the created row)")
                :format(method, tostring(k)))
    end
end

--- Class-level writes refuse an empty where: it would hit every row.
---@param where any
---@param method string
local function requireWhere(where, method)
    if type(where) ~= "table" or next(where) == nil then raise(method .. "() requires a where clause") end
end

--- `nil` and `false` are accepted: merged() skips them.
---@param value any
---@param method string
---@param label string
local function ensureOptionalTable(value, method, label)
    if not value or type(value) == "table" then return end
    raise(("%s(): %s must be a table, got %s"):format(method, label, type(value)))
end

---@param base table<string, any>
---@param extra? table<string, any>
---@return table<string, any> a copy of `base` with `extra` merged in
local function merged(base, extra)
    local out = Helpers.shallowCopy(base)
    if extra then
        for k, v in pairs(extra) do out[k] = v end
    end
    return out
end

--- Bytes of a where value shown in an error message.
local MAX_SHOWN_VALUE = 80

--- A value often comes from a player: control characters and the caret of a FiveM colour
--- code are not copied into a message printed on the console.
---@param value any
---@return string
local function printable(value)
    local text = tostring(value)
    if #text > MAX_SHOWN_VALUE then text = text:sub(1, MAX_SHOWN_VALUE) .. "..." end
    return (text:gsub("[%c^]", "?"))
end

---@param where table<string, any>
---@return string `k=v, ...` in key order
local function describeWhere(where)
    local parts = {}
    for _, k in ipairs(Helpers.sortedKeys(where)) do
        parts[#parts + 1] = k .. "=" .. printable(where[k])
    end
    return table.concat(parts, ", ")
end

-- ─── Writes ────────────────────────────────────────────────────────

---@param M OrvexModel
---@param ctx OrvexInstanceContext
---@param execWrite fun(q: OrvexQueryResult): integer
local function installCreate(M, ctx, execWrite)
    local tableName, schema, hooks = ctx.tableName, ctx.schema, ctx.hooks

    --- Validates and stamps a row about to be inserted. Works on a copy: the
    --- caller's table is often a reused template and must stay untouched.
    ---@param data table<string, any>
    ---@return table row validated copy, with timestamps
    ---@return table encoded row ready to bind
    local function prepareInsert(data)
        local row = Helpers.shallowCopy(data)
        Write.validate(row, schema.allFields)
        if ctx.timestamps then
            local stamp = nowUtc()
            row.created_at = row.created_at or stamp
            row.updated_at = row.updated_at or stamp
        end
        return row, Serializer.encodeRow(row, schema.encodeSet)
    end
    --- Validated, stamped and encoded copies of `rows`, ready for insertMany.
    ---@param rows table[]
    ---@return table[]
    function M._prepareInsertRows(rows)
        local encodedRows = {}
        for i, data in ipairs(rows) do
            local _, encoded = prepareInsert(data)
            encodedRows[i] = encoded
        end
        return encodedRows
    end

    --- create(), telling `onInserted` the key of the row as soon as it is written: createWith
    --- removes it even when an afterCreate hook fails.
    ---@param data table<string, any>
    ---@param onInserted? fun(key: any)
    ---@return OrvexInstance
    function M._create(data, onInserted)
        Write.refuseManagedColumns(data, schema, "create")
        data = Helpers.shallowCopy(data)
        Hooks.fire(hooks, "beforeCreate", data)

        local row, encoded = prepareInsert(data)
        -- The generated id: MySQL reports it (0, read as none, without AUTO_INCREMENT),
        -- PostgreSQL returns the primary key column (RETURNING).
        local q = ctx.query.insert(tableName, encoded, { returning = ctx.primaryKey })
        local insertId = Write.insert(ctx.adapter, ctx.cache, tableName, q, ctx.primaryKey)
        if row[ctx.primaryKey] == nil then
            row[ctx.primaryKey] = insertId
        end
        if onInserted then onInserted(row[ctx.primaryKey]) end

        local instance = M._wrapRow(Write.withoutNulls(row))
        Hooks.fire(hooks, "afterCreate", instance)
        return instance
    end

    ---@param data table<string, any>
    ---@return OrvexInstance
    function M.create(data)
        return M._create(data)
    end

    --- Copies of `rows` passed through the beforeCreate hooks, which may
    --- modify them. Shared by createMany and the rows createWith batches.
    ---@param rows table[]
    ---@return table[]
    function M._beforeBulkCreate(rows)
        local copies = {}
        for i, data in ipairs(rows) do
            copies[i] = Helpers.shallowCopy(data)
            Hooks.fire(hooks, "beforeCreate", copies[i])
        end
        return copies
    end

    ---@param rows table[] the rows returned by `_beforeBulkCreate`
    function M._afterBulkCreate(rows)
        Hooks.fire(hooks, "afterBulkCreate", rows)
    end

    --- Rows with different key sets, or too many rows for one statement,
    --- need one INSERT each (see `Query.insertBatches`); they run in one
    --- transaction, which invalidates the model's cache once it commits.
    ---@param groups table[][] encoded rows, one slice per INSERT
    local function insertGroups(groups)
        if #groups == 1 then
            execWrite(ctx.query.insertMany(tableName, groups[1]))
            return
        end
        local tx = Transaction.new(ctx.adapter, ctx.cache)
        Write.queueInsertGroups(tx, tableName, groups, ctx.query)
        local committed, _, cause, err = tx:commit()
        if committed then return end
        if err ~= nil then error(err, 0) end
        Helpers.raise(("createMany('%s'): the transaction failed: %s"):format(tableName, tostring(cause)))
    end

    --- Inserts every row in one multi-row INSERT (one per key set, in a
    --- transaction, when rows have different columns). Fires beforeCreate
    --- on a copy of each row, then afterBulkCreate once (no instance is built).
    ---@param rows table[]
    ---@return boolean
    function M.createMany(rows)
        ensure(type(rows) == "table" and #rows > 0, "createMany requires at least one row")
        -- ipairs would stop at the hole and silently drop every later row.
        ensure(not Helpers.hasArrayHole(rows), "createMany: the rows array has a nil hole")
        for _, row in ipairs(rows) do
            Write.refuseManagedColumns(row, schema, "createMany")
        end
        local copies = M._beforeBulkCreate(rows)
        insertGroups(Query.insertBatches(M._prepareInsertRows(copies)))
        M._afterBulkCreate(copies)
        return true
    end

    --- Inserts `data`, or updates the row it conflicts with (ADR 0008). The conflict
    --- target is the primary key unless `opts.conflict` names other columns (a unique
    --- key); its columns are never updated. MySQL reacts to any unique key whatever the
    --- target; PostgreSQL requires the target's columns in `data`.
    ---@param data table<string, any>
    ---@param opts? { conflict?: string[] }
    ---@return boolean
    function M.upsert(data, opts)
        ensure(opts == nil or type(opts) == "table", "upsert(data, opts): opts must be a table")
        local conflict = opts and opts.conflict
        Statements.checkConflict(conflict, ("upsert('%s')"):format(tableName))
        Write.refuseManagedColumns(data, schema, "upsert")
        data = Helpers.shallowCopy(data)
        Hooks.fire(hooks, "beforeUpsert", data)
        -- Upserting a trashed row brings it back, as a fresh insert would.
        if ctx.softDelete then data.deleted_at = Helpers.NULL end
        local row, encoded = prepareInsert(data)

        local updateFields
        if ctx.timestamps then
            -- On duplicate rows, keep the original created_at
            updateFields = {}
            for k in pairs(row) do
                if k ~= "created_at" then updateFields[k] = true end
            end
            if next(updateFields) == nil then updateFields = nil end
        end

        execWrite(ctx.query.upsert(tableName, encoded, updateFields, conflict))
        Hooks.fire(hooks, "afterUpsert", row)
        return true
    end
end

---@param M OrvexModel
---@param ctx OrvexInstanceContext
---@param execWrite fun(q: OrvexQueryResult): integer
local function installUpdateDelete(M, ctx, execWrite)
    local tableName, schema, hooks = ctx.tableName, ctx.schema, ctx.hooks

    --- Class writes on a soft delete model leave trashed rows alone. An
    --- explicit `deleted_at` condition targets them on purpose, as in find.
    ---@param where table<string, any>
    ---@return string[]|nil nullColumns
    local function liveRowsOnly(where)
        if ctx.softDelete and where.deleted_at == nil then return { "deleted_at" } end
        return nil
    end

    --- Argument order: data first, as in `Instance:update(data)`.
    --- `updateWhere(where, data)` is the where-first alias; both are kept
    --- for backward compatibility.
    ---@param data table<string, any>
    ---@param where table<string, any>
    ---@return integer affected rows the driver reports as matched (0: no row matched)
    function M.update(data, where)
        requireWhere(where, "update")
        Write.checkWhereTypes(where, schema.allFields, tableName, "update")
        Write.refuseManagedColumns(data, schema, "update")

        data = Helpers.shallowCopy(data)
        Hooks.fire(hooks, "beforeBulkUpdate", data, where)
        Write.validate(data, schema.allFields)

        if ctx.timestamps then
            data.updated_at = data.updated_at or nowUtc()
        end

        local encoded = Serializer.encodeRow(data, schema.encodeSet)
        local affected = execWrite(ctx.query.update(tableName, encoded, where, liveRowsOnly(where)))
        Hooks.fire(hooks, "afterBulkUpdate", data, where, affected)
        return affected
    end

    ---@param where table<string, any>
    ---@param q OrvexQueryResult
    ---@return integer affected
    local function bulkDelete(where, q)
        Hooks.fire(hooks, "beforeBulkDelete", where)
        local affected = execWrite(q)
        Hooks.fire(hooks, "afterBulkDelete", where, affected)
        return affected
    end

    --- Soft-deletes (sets deleted_at) when the model uses soft delete.
    ---@param where table<string, any>
    ---@return integer affected
    function M.delete(where)
        requireWhere(where, "delete")
        Write.checkWhereTypes(where, schema.allFields, tableName, "delete")
        if ctx.softDelete then
            local data = Write.touchStamp(ctx.timestamps) or {}
            data.deleted_at = nowUtc()
            return bulkDelete(where, ctx.query.update(tableName, data, where, liveRowsOnly(where)))
        end
        return bulkDelete(where, ctx.query.delete(tableName, where))
    end

    ---@param where table<string, any>
    ---@return integer affected
    function M.forceDelete(where)
        requireWhere(where, "forceDelete")
        Write.checkWhereTypes(where, schema.allFields, tableName, "forceDelete")
        return bulkDelete(where, ctx.query.delete(tableName, where))
    end

    ---@param where table<string, any>
    ---@return integer affected
    function M.restore(where)
        ensure(ctx.softDelete, "restore() requires soft delete to be enabled")
        requireWhere(where, "restore")
        Write.checkWhereTypes(where, schema.allFields, tableName, "restore")
        return execWrite(ctx.query.restore(tableName, where, Write.touchStamp(ctx.timestamps)))
    end

    ---@param method "increment"|"decrement"
    ---@return integer affected
    local function classAdjust(column, amount, where, method)
        requireWhere(where, method)
        Write.checkWhereTypes(where, schema.allFields, tableName, method)
        return execWrite(ctx.query[method](tableName, column, amount, where, liveRowsOnly(where),
            Write.touchStamp(ctx.timestamps)))
    end

    --- The amount is required here, unlike `Instance:increment(column, amount?)`
    --- where it defaults to 1.
    ---@param column string
    ---@param amount number
    ---@param where table<string, any>
    ---@return integer affected
    function M.increment(column, amount, where)
        return classAdjust(column, amount, where, "increment")
    end

    ---@param column string
    ---@param amount number
    ---@param where table<string, any>
    ---@return integer affected
    function M.decrement(column, amount, where)
        return classAdjust(column, amount, where, "decrement")
    end

    --- Where-first alias of `update(data, where)`; note the swapped order.
    ---@param where table<string, any>
    ---@param data table<string, any>
    ---@return integer affected
    function M.updateWhere(where, data)
        return M.update(data, where)
    end

    ---@param where table<string, any>
    ---@return integer affected
    function M.deleteWhere(where)
        return M.delete(where)
    end
end

-- ─── Reads ─────────────────────────────────────────────────────────

---@param M OrvexModel
---@param ctx OrvexInstanceContext
local function installFind(M, ctx)
    local tableName, primaryKey, cache = ctx.tableName, ctx.primaryKey, ctx.cache
    local fields = ctx.schema.allFields

    ---@param findOpts { select?: string[], include?: string[] }
    ---@return string
    local function columnsFor(findOpts)
        return buildColumns(findOpts.select, requiredColumns(primaryKey, findOpts.include, ctx.relations),
            ctx.query.dialect)
    end

    --- Operator values and soft delete filtering need the query builder;
    --- plain equality lookups take the prebuilt, cached fast path.
    ---@param where table<string, any>
    ---@return boolean
    local function needsBuilder(where)
        return ctx.softDelete or hasOperatorValues(where)
    end

    ---@param where table<string, any>
    ---@param columns string
    ---@return OrvexBuilder
    local function builderFor(where, columns)
        local b = M._queryFor(where)
        if columns ~= "*" then b:select(columns) end
        if next(where) then b:where(where) end
        return b
    end

    ---@param where table<string, any>
    ---@param columns string
    ---@param limit? integer
    ---@return table[] rows
    ---@return boolean shared true when the rows live in the cache
    local function selectRows(where, columns, limit)
        local q = ctx.query.select(tableName, where, columns, limit)
        return Builder.fetchRows(cache, ctx.adapter, q.sql, q.params)
    end

    ---@param rows table[]
    ---@param shared boolean
    ---@return OrvexInstance[]
    local function wrapRows(rows, shared)
        return Builder.wrapRows(rows, shared, M._wrapRow)
    end

    --- Lookups refuse an explicit empty where (a nil value removes its
    --- key: `{ discord = nil }` would match every row) and values whose
    --- type differs from their column's declared type.
    ---@param where? table<string, any>
    ---@param method string
    ---@return table<string, any> where the where to run, `{}` when omitted
    local function checkedWhere(where, method)
        Helpers.refuseEmptyWhere(where, method)
        Write.checkWhereTypes(where, fields, tableName, method)
        return where or {}
    end

    ---@param where table<string, any>
    ---@param findOpts { select?: string[], include?: string[] }
    ---@return OrvexInstance|nil
    local function findFirst(where, findOpts)
        local columns = columnsFor(findOpts)

        local instance
        if needsBuilder(where) then
            instance = builderFor(where, columns):first()
        else
            instance = wrapRows(selectRows(where, columns, 1))[1]
        end

        -- Also without a row: an unknown relation name raises on every call,
        -- not only once the table has a matching row.
        if findOpts.include then
            M._eagerLoadMany(instance and { instance } or {}, findOpts.include)
        end
        return instance
    end

    ---@param where table<string, any>
    ---@param findOpts { select?: string[], include?: string[] }
    ---@return OrvexInstance[]
    local function findRows(where, findOpts)
        local columns = columnsFor(findOpts)

        local results
        if needsBuilder(where) then
            results = builderFor(where, columns):get()
        else
            results = wrapRows(selectRows(where, columns))
        end

        if findOpts.include then
            M._eagerLoadMany(results, findOpts.include)
        end
        return results
    end

    ---@param where? table<string, any> omitted: the first row
    ---@param findOpts? { select?: string[], include?: string[] }
    ---@return OrvexInstance|nil
    function M.find(where, findOpts)
        findOpts = checkedFindOpts(findOpts, "find")
        return findFirst(checkedWhere(where, "find"), findOpts)
    end

    --- `findOpts.select` takes an array of column names, whereas the query
    --- builder's `:select()` takes a comma-separated string.
    ---@param where? table<string, any> omitted: every row
    ---@param findOpts? { select?: string[], include?: string[] }
    ---@return OrvexInstance[]
    function M.findAll(where, findOpts)
        findOpts = checkedFindOpts(findOpts, "findAll")
        return findRows(checkedWhere(where, "findAll"), findOpts)
    end

    ---@param findOpts? { select?: string[], include?: string[] }
    ---@return OrvexInstance[]
    function M.all(findOpts)
        return findRows({}, checkedFindOpts(findOpts, "all"))
    end

    ---@param where table<string, any>
    ---@param findOpts? { select?: string[], include?: string[] }
    ---@return OrvexInstance
    function M.findOrFail(where, findOpts)
        findOpts = checkedFindOpts(findOpts, "findOrFail")
        where = checkedWhere(where, "findOrFail")
        local result = findFirst(where, findOpts)
        if not result then
            raise(("Record not found in '%s' where %s"):format(tableName, describeWhere(where)))
        end
        return result
    end

    ---@param where table<string, any>
    ---@param defaults? table<string, any>
    ---@return OrvexInstance instance
    ---@return boolean created
    function M.findOrCreate(where, defaults)
        requireEqualities(where, "findOrCreate")
        ensureOptionalTable(defaults, "findOrCreate", "defaults")
        local existing = findFirst(checkedWhere(where, "findOrCreate"), {})
        if existing then
            return existing, false
        end
        return M.create(merged(where, defaults)), true
    end

    ---@param where table<string, any>
    ---@param data table<string, any>
    ---@return OrvexInstance instance
    ---@return boolean created
    function M.updateOrCreate(where, data)
        requireEqualities(where, "updateOrCreate")
        ensureOptionalTable(data, "updateOrCreate", "data")
        where = checkedWhere(where, "updateOrCreate")
        local existing = findFirst(where, {})
        if existing and existing:update(data) == 0 then
            -- The row read (often from the cache) is gone: look again in the database.
            cache:invalidateTable(tableName)
            existing = findFirst(where, {})
            if existing then existing:update(data) end
        end
        if existing then return existing, false end
        return M.create(merged(where, data)), true
    end
end

--- Installs the CRUD methods on a model class.
---@param M OrvexModel
---@param ctx OrvexInstanceContext
function Crud.install(M, ctx)
    ---@param q OrvexQueryResult
    ---@return integer affected
    local function execWrite(q)
        return Write.run(ctx.adapter, ctx.cache, ctx.tableName, q)
    end

    installCreate(M, ctx, execWrite)
    installFind(M, ctx)
    installUpdateDelete(M, ctx, execWrite)

    function M.flushCache()
        ctx.cache:invalidateTable(ctx.tableName)
    end

    --- Automatically adds created_at/updated_at when timestamps=true
    --- and deleted_at when softDelete=true.
    function M.sync()
        MigrationLib.sync(ctx.tableName, ctx.schema.allFields, ctx.primaryKey, ctx.adapter)
    end
end

OrvexModelCrud = Crud
return Crud
