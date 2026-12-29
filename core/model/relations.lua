-- core/model/relations.lua
-- Relations of a model class: definitions, batched eager loading,
-- whereHas and countByRelation. Fetching one instance's relation lives in
-- core/relations.lua.

local Relations = OrvexRelations or require("core.relations")
local Builder   = OrvexBuilder or require("core.builder")
local Helpers   = OrvexHelpers or require("utils.helpers")
local Profiler  = OrvexProfiler or require("utils.profiler")

local ensure = Helpers.ensure

---@class OrvexModelRelations
local ModelRelations = {}

---@class OrvexHasOneOpts
---@field foreignKey string
---@field localKey? string

---@class OrvexHasManyOpts
---@field foreignKey string
---@field localKey? string

---@class OrvexBelongsToOpts
---@field foreignKey string
---@field ownerKey? string

---@class OrvexBelongsToManyOpts
---@field pivot string
---@field foreignKey string
---@field otherKey string
---@field localKey? string

local PIVOT_KEY_ALIAS = "__pivot_fk"

-- ─── Pure helpers ──────────────────────────────────────────────────

--- Key a parent and its related rows are matched on. The same id can come
--- back as 1, 1.0 or "1" (INT on one side and VARCHAR on the other, or a
--- driver returning BIGINT/DECIMAL as strings) where MySQL would compare
--- them equal: numbers are folded onto their canonical string.
---@param value any
---@return any
local function matchKey(value)
    if type(value) ~= "number" then return value end
    return tostring(math.tointeger(value) or value)
end

---@param instances OrvexInstance[]
---@param key string
---@return any[] keys distinct (by matchKey), in first-seen order
local function collectKeys(instances, key)
    local keys, seen = {}, {}
    for _, inst in ipairs(instances) do
        local kv = inst[key]
        local id = matchKey(kv)
        if kv ~= nil and not seen[id] then
            seen[id] = true
            keys[#keys + 1] = kv
        end
    end
    return keys
end

--- Calls `fn` with consecutive slices of `keys`, each within the IN list
--- ceiling (Builder.MAX_IN_VALUES), so any number of parents can load.
---@param keys any[]
---@param fn fun(batch: any[])
local function forEachKeyBatch(keys, fn)
    local size = Builder.MAX_IN_VALUES
    ensure(math.type(size) == "integer" and size > 0,
        ("Builder.MAX_IN_VALUES must be a positive integer, got %s"):format(tostring(size)))
    for first = 1, #keys, size do
        fn(table.move(keys, first, math.min(first + size - 1, #keys), 1, {}))
    end
end

---@param rel OrvexRelationDef
---@return boolean
local function isToMany(rel)
    return rel.type == Relations.HAS_MANY or rel.type == Relations.BELONGS_TO_MANY
end

---@param byKey table
---@param key any
---@param value any
local function appendTo(byKey, key, value)
    local bucket = byKey[key]
    if not bucket then bucket = {}; byKey[key] = bucket end
    bucket[#bucket + 1] = value
end

--- Strips the pivot key of each row, wraps the row and files it under that key.
---@param rel OrvexRelationDef
---@param rows table[]
---@param byKey table indexed by matchKey, filled in place
local function groupPivotRows(rel, rows, byKey)
    for _, row in ipairs(rows) do
        local fk = row[PIVOT_KEY_ALIAS]
        row[PIVOT_KEY_ALIAS] = nil
        appendTo(byKey, matchKey(fk), rel.model._wrapRow(row))
    end
end

--- belongsToMany: one JOIN query per key batch. The pivot key is selected
--- to group the rows, then stripped before wrapping them.
---@param rel OrvexRelationDef
---@param keys any[]
---@return table byKey indexed by matchKey
local function loadThroughPivot(rel, keys)
    local lookupColumn = Relations.lookupColumn(rel)
    local selectExpr = ("%s.*, %s AS %s"):format(
        rel.model._tableName, rel.model._query.dialect:quoteId(lookupColumn), PIVOT_KEY_ALIAS
    )
    local byKey = {}
    forEachKeyBatch(keys, function(batch)
        local sql, params = Relations.relatedQuery(rel):whereIn(lookupColumn, batch):_buildSQL(selectExpr)
        local rows = rel.model._adapter:execute(sql, params) or {}
        Profiler.run(Profiler.HYDRATE, groupPivotRows, rel, rows, byKey)
    end)
    return byKey
end

-- ─── Installation ──────────────────────────────────────────────────

--- Relation definitions: `hasOne`, `hasMany`, `belongsTo`, `belongsToMany`
--- and `applyRelations` for the deferred `opts.relations` callback.
---@param M OrvexModel
---@param ctx OrvexInstanceContext
---@param deferred? fun(model: OrvexModel) `opts.relations`
function ModelRelations.installDefinitions(M, ctx, deferred)
    local relations, primaryKey = ctx.relations, ctx.primaryKey

    --- A write on `parent` may change `child` through a foreign key action (the
    --- migrations default to CASCADE): both models' caches learn it.
    ---@param parent OrvexModel
    ---@param child OrvexModel|string
    local function cascades(parent, child)
        local childTable = type(child) == "string" and child or child._tableName
        for _, cache in ipairs({ parent._cache, type(child) == "table" and child._cache or nil }) do
            if cache and cache.addDependent then cache:addDependent(parent._tableName, childTable) end
        end
    end

    --- Checks a definition where it is written: a nil related model (often a model
    --- declared further down, see opts.relations) or a missing foreign key would
    --- otherwise surface later as a raw Lua error, when the relation is used.
    ---@param relType OrvexRelationType
    ---@param name any
    ---@param relatedModel any
    ---@param ropts any
    ---@return table ropts the options, `{}` when omitted
    local function checkedOptions(relType, name, relatedModel, ropts)
        ensure(type(name) == "string", ("%s(name, ...): name must be a string, got %s"):format(relType, type(name)))
        ensure(type(relatedModel) == "table" and type(relatedModel._tableName) == "string",
            ("%s('%s'): relatedModel must be a model of ORM.model (declare the relation in opts.relations "
                .. "when the related model is defined later)"):format(relType, name))
        ropts = ropts or {}
        ensure(type(ropts) == "table", ("%s('%s'): opts must be a table, got %s"):format(relType, name, type(ropts)))
        return ropts
    end

    ---@param relType OrvexRelationType
    ---@param name string
    ---@param ropts table
    local function requireForeignKey(relType, name, ropts)
        ensure(type(ropts.foreignKey) == "string", ("%s('%s') requires opts.foreignKey"):format(relType, name))
    end

    ---@param name string
    ---@param relType OrvexRelationType
    ---@param relatedModel OrvexModel
    ---@param ropts? OrvexHasOneOpts|OrvexHasManyOpts
    local function defineLocal(name, relType, relatedModel, ropts)
        ropts = checkedOptions(relType, name, relatedModel, ropts)
        requireForeignKey(relType, name, ropts)
        cascades(M, relatedModel)
        relations[name] = {
            type       = relType,
            model      = relatedModel,
            foreignKey = ropts.foreignKey,
            localKey   = ropts.localKey or primaryKey,
        }
    end

    function M.hasOne(name, relatedModel, ropts)
        defineLocal(name, Relations.HAS_ONE, relatedModel, ropts)
    end

    function M.hasMany(name, relatedModel, ropts)
        defineLocal(name, Relations.HAS_MANY, relatedModel, ropts)
    end

    function M.belongsTo(name, relatedModel, ropts)
        ropts = checkedOptions(Relations.BELONGS_TO, name, relatedModel, ropts)
        requireForeignKey(Relations.BELONGS_TO, name, ropts)
        cascades(relatedModel, M)
        relations[name] = {
            type       = Relations.BELONGS_TO,
            model      = relatedModel,
            foreignKey = ropts.foreignKey,
            ownerKey   = ropts.ownerKey or relatedModel._primaryKey,
        }
    end

    function M.belongsToMany(name, relatedModel, ropts)
        ropts = checkedOptions(Relations.BELONGS_TO_MANY, name, relatedModel, ropts)
        for _, option in ipairs({ "pivot", "foreignKey", "otherKey" }) do
            ensure(type(ropts[option]) == "string",
                ("belongsToMany('%s') requires opts.%s"):format(tostring(name), option))
            Helpers.assertSafeIdentifier(ropts[option])
        end
        cascades(M, ropts.pivot)
        cascades(relatedModel, ropts.pivot)
        relations[name] = {
            type       = Relations.BELONGS_TO_MANY,
            model      = relatedModel,
            pivot      = ropts.pivot,
            foreignKey = ropts.foreignKey,
            otherKey   = ropts.otherKey,
            localKey   = ropts.localKey or primaryKey,
        }
    end

    -- Deferred: registered via opts.relations callback after all models are created.
    if deferred then
        ensure(Helpers.isCallable(deferred),
            ("opts.relations must be a function(model), got %s"):format(type(deferred)))
        M._pendingRelations = deferred
    end

    function M.applyRelations()
        if M._pendingRelations then
            M._pendingRelations(M)
            M._pendingRelations = nil
        end
    end
end

--- Eager loading, whereHas and countByRelation.
---@param M OrvexModel
---@param ctx OrvexInstanceContext
function ModelRelations.installQueries(M, ctx)
    local relations, primaryKey, tableName = ctx.relations, ctx.primaryKey, ctx.tableName

    --- Resolves which parent column a relation reads (`sourceKey`) and which
    --- column of the lookup table holds it (`lookupKey`, unqualified; the
    --- qualified form is `Relations.lookupColumn`).
    ---@param rel OrvexRelationDef
    ---@return { sourceKey: string, lookupKey: string }
    local function relationShape(rel)
        local lookupKey = rel.type == Relations.BELONGS_TO and rel.ownerKey or rel.foreignKey
        return { sourceKey = Relations.sourceKey(rel, primaryKey), lookupKey = lookupKey }
    end

    ---@param name string
    ---@return OrvexRelationDef
    local function requireRelation(name)
        local rel = relations[name]
        ensure(rel, ("Unknown relation '%s'"):format(name))
        return rel
    end

    --- hasOne / hasMany / belongsTo: one whereIn query per key batch, rows
    --- indexed by the lookup key (a list per key for hasMany, the first row
    --- otherwise).
    ---@param rel OrvexRelationDef
    ---@param keys any[]
    ---@return table byKey indexed by matchKey
    local function loadDirect(rel, keys)
        local lookupKey = relationShape(rel).lookupKey
        local toMany = isToMany(rel)
        local byKey = {}
        forEachKeyBatch(keys, function(batch)
            for _, r in ipairs(rel.model.query():whereIn(lookupKey, batch):get()) do
                local fk = matchKey(r[lookupKey])
                if toMany then
                    appendTo(byKey, fk, r)
                elseif byKey[fk] == nil then
                    byKey[fk] = r
                end
            end
        end)
        return byKey
    end

    ---@param instances OrvexInstance[]
    ---@param name string
    ---@param rel OrvexRelationDef
    local function eagerLoadRelation(instances, name, rel)
        local sourceKey = relationShape(rel).sourceKey
        local keys = collectKeys(instances, sourceKey)
        local byKey = {}
        if #keys > 0 then
            local load = rel.type == Relations.BELONGS_TO_MANY and loadThroughPivot or loadDirect
            byKey = load(rel, keys)
        end

        local toMany = isToMany(rel)
        for _, inst in ipairs(instances) do
            local kv = inst[sourceKey]
            local loaded = kv ~= nil and byKey[matchKey(kv)] or nil
            if toMany then loaded = loaded or {} end
            inst[name] = loaded
        end
    end

    --- Batched eager loading: one query per relation instead of one per
    --- instance (avoids N+1).
    ---@param instances OrvexInstance[]
    ---@param relationNames string[]
    function M._eagerLoadMany(instances, relationNames)
        for _, name in ipairs(relationNames) do
            eagerLoadRelation(instances, name, requireRelation(name))
        end
    end

    --- Same path as findAll: one eager-loading implementation.
    ---@param instance OrvexInstance
    ---@param relationNames string[]
    function M._eagerLoad(instance, relationNames)
        M._eagerLoadMany({ instance }, relationNames)
    end

    ---@param relationName string
    ---@param callback? fun(builder: OrvexBuilder)
    ---@return OrvexBuilder
    function M.whereHas(relationName, callback)
        local rel = requireRelation(relationName)
        if callback and not Helpers.isCallable(callback) then
            Helpers.raise(("whereHas('%s', callback): callback must be a function, got %s")
                :format(tostring(relationName), type(callback)))
        end

        -- A relation to the parent's own table aliases the related table,
        -- or its name would shadow the outer one and break the correlation.
        local alias = rel.model._tableName == tableName and Relations.SUBQUERY_ALIAS or nil

        -- The correlation is a constraint so that an orWhere in the callback
        -- stays tied to the parent row: `corr AND (cb1 OR cb2)`.
        local inner = Relations.relatedQuery(rel, alias)
        inner:constrain(function(q)
            q:whereColumn(Relations.lookupColumn(rel, alias), tableName .. "." .. relationShape(rel).sourceKey)
        end)
        if callback then callback(inner) end
        local subSQL, subParams = inner:_buildSQL("1")

        local b = M.query()
        b:whereExists(subSQL, subParams)
        return b
    end

    --- Related row counts per key, one GROUP BY query per key batch.
    ---@param rel OrvexRelationDef
    ---@param keys any[]
    ---@return table<any, integer> indexed by matchKey
    local function countRelated(rel, keys)
        local lookupColumn = Relations.lookupColumn(rel)
        local byKey = {}
        forEachKeyBatch(keys, function(batch)
            local sql, params = Relations.relatedQuery(rel)
                :whereIn(lookupColumn, batch)
                :groupBy(lookupColumn)
                :_buildSQL(rel.model._query.dialect:quoteId(lookupColumn) .. " AS fk, COUNT(*) AS cnt")
            for _, row in ipairs(rel.model._adapter:execute(sql, params) or {}) do
                if row.fk ~= nil then
                    byKey[matchKey(row.fk)] = tonumber(row.cnt) or 0
                end
            end
        end)
        return byKey
    end

    --- Uses a single GROUP BY query for all instances instead of one
    --- COUNT query per instance (avoids N+1).
    ---@param relationName string
    ---@param where? table<string, any>
    ---@return { instance: OrvexInstance, count: integer }[]
    function M.countByRelation(relationName, where)
        local rel = requireRelation(relationName)
        ensure(rel.type ~= Relations.BELONGS_TO, "countByRelation not supported for belongsTo")

        Helpers.refuseEmptyWhere(where, "countByRelation")
        local b = M.query()
        if where then b:where(where) end
        local results = b:get()

        local counts = {}
        if #results == 0 then return counts end

        local sourceKey = relationShape(rel).sourceKey
        local keys = collectKeys(results, sourceKey)
        local byKey = #keys > 0 and countRelated(rel, keys) or {}

        for _, inst in ipairs(results) do
            local kv = inst[sourceKey]
            local cnt = (kv ~= nil and byKey[matchKey(kv)]) or 0
            inst["_count_" .. relationName] = cnt
            counts[#counts + 1] = { instance = inst, count = cnt }
        end

        return counts
    end
end

OrvexModelRelations = ModelRelations
return ModelRelations
