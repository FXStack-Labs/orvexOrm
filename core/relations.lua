-- core/relations.lua

local Query   = OrvexQuery or require("core.query")
local Builder = OrvexBuilder or require("core.builder")
local Helpers = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")
local Logger  = OrvexLogger or require("utils.logger")

---@alias OrvexRelationType "hasOne"|"hasMany"|"belongsTo"|"belongsToMany"

---@class OrvexRelationDef
---@field type OrvexRelationType
---@field model OrvexModel
---@field foreignKey string
---@field localKey? string
---@field ownerKey? string
---@field pivot? string
---@field otherKey? string

---@class OrvexRelations
local Relations = {}

Relations.HAS_ONE          = "hasOne"
Relations.HAS_MANY         = "hasMany"
Relations.BELONGS_TO       = "belongsTo"
Relations.BELONGS_TO_MANY  = "belongsToMany"

-- ─── Related rows lookup ───────────────────────────────────────────

--- Alias of the related table in a correlated subquery whose outer query
--- reads the same table (self-referencing relation): without it, the inner
--- table name would shadow the outer one and the subquery would no longer
--- depend on the parent row.
Relations.SUBQUERY_ALIAS = "orvex_rel"

--- Parent column a relation reads: the foreign key for belongsTo, the
--- local key (the parent's primary key by default) otherwise.
---@param rel OrvexRelationDef
---@param primaryKey string the parent model's primary key
---@return string
function Relations.sourceKey(rel, primaryKey)
    if rel.type == Relations.BELONGS_TO then return rel.foreignKey end
    return rel.localKey or primaryKey
end

--- Column of the lookup table that holds the parent's key: the related
--- table (or its `alias`) for hasOne/hasMany/belongsTo, the pivot for
--- belongsToMany.
---@param rel OrvexRelationDef
---@param alias? string name the related table goes by in the query
---@return string qualified `table.column`
function Relations.lookupColumn(rel, alias)
    if rel.type == Relations.BELONGS_TO_MANY then
        return rel.pivot .. "." .. rel.foreignKey
    end
    local relatedName = alias or rel.model._tableName
    if rel.type == Relations.BELONGS_TO then
        return relatedName .. "." .. rel.ownerKey
    end
    return relatedName .. "." .. rel.foreignKey
end

--- Raw-row builder over the related table: joined through the pivot for
--- belongsToMany, and without the related model's trashed rows. Shared by
--- relation loading, whereHas and countByRelation so they always agree.
---@param rel OrvexRelationDef
---@param alias? string FROM alias of the related table (see SUBQUERY_ALIAS)
---@return OrvexBuilder
function Relations.relatedQuery(rel, alias)
    local related = rel.model
    -- The related model's fields type the conditions (LOWER() on a string column on
    -- PostgreSQL, values checked against their column) as they do in Model.query().
    local b = Builder.new(related._tableName, related._adapter, nil, nil, related._primaryKey, related._schema.allFields)
    if alias then b:_as(alias) end
    local relatedName = alias or related._tableName

    if rel.type == Relations.BELONGS_TO_MANY then
        b:select(relatedName .. ".*")
        b:innerJoin(rel.pivot, rel.pivot .. "." .. rel.otherKey, relatedName .. "." .. related._primaryKey)
    end
    if related._softDelete then
        b:constrain(function(q) q:whereNull(relatedName .. ".deleted_at") end)
    end
    return b
end

-- ─── Fetchers ──────────────────────────────────────────────────────
-- A nil key matches nothing: querying with it would drop the condition
-- and return unrelated rows, so the fetchers short-circuit instead. Any
-- other key must be a scalar: a table (an ORM.op marker or data a consumer
-- copied onto the instance) would change the lookup's condition.

---@param key any
---@param rel OrvexRelationDef
---@param column string
local function ensureKey(key, rel, column)
    BoundValues.ensureBindable(key, ("%s relation key '%s'"):format(rel.type, column))
end

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@return OrvexInstance|nil
function Relations.fetchHasOne(instance, rel)
    local key = instance[rel.localKey]
    if key == nil then return nil end
    ensureKey(key, rel, rel.localKey)
    return rel.model.find({ [rel.foreignKey] = key })
end

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@return OrvexInstance[]
function Relations.fetchHasMany(instance, rel)
    local key = instance[rel.localKey]
    if key == nil then return {} end
    ensureKey(key, rel, rel.localKey)
    return rel.model.findAll({ [rel.foreignKey] = key })
end

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@return OrvexInstance|nil
function Relations.fetchBelongsTo(instance, rel)
    local key = instance[rel.foreignKey]
    if key == nil then return nil end
    ensureKey(key, rel, rel.foreignKey)
    return rel.model.find({ [rel.ownerKey] = key })
end

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@return OrvexInstance[]
function Relations.fetchBelongsToMany(instance, rel)
    local key = instance[rel.localKey]
    if key == nil then return {} end
    ensureKey(key, rel, rel.localKey)

    local rows = Relations.relatedQuery(rel):where(Relations.lookupColumn(rel), key):get()
    local results = {}
    for i, row in ipairs(rows) do
        results[i] = rel.model._wrapRow(row)
    end
    return results
end

-- ─── Pivot helpers ─────────────────────────────────────────────────
-- Both keys are required: a nil one would drop its condition, and detach
-- would then delete the links of every parent (or every related row).

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@param relatedInstance OrvexInstance|table
---@param method string
---@return table<string, any> pivot row identifying the link
local function pivotKeys(instance, rel, relatedInstance, method)
    local parentKey = instance[rel.localKey]
    local relatedKey = type(relatedInstance) == "table" and relatedInstance[rel.model._primaryKey] or nil
    Helpers.ensure(parentKey ~= nil,
        ("%s(): the parent has no '%s' value"):format(method, tostring(rel.localKey)))
    Helpers.ensure(relatedKey ~= nil,
        ("%s(): the related row has no '%s' value"):format(method, rel.model._primaryKey))
    BoundValues.ensureBindable(parentKey, ("%s(): parent key '%s'"):format(method, tostring(rel.localKey)))
    BoundValues.ensureBindable(relatedKey, ("%s(): related key '%s'"):format(method, rel.model._primaryKey))
    return {
        [rel.foreignKey] = parentKey,
        [rel.otherKey]   = relatedKey,
    }
end

--- A nil result means the driver swallowed the error (oxmysql exports,
--- mysql-async): the pivot write failed.
---@param rel OrvexRelationDef
---@param q OrvexQueryResult
---@param method string
local function runPivotWrite(rel, q, method)
    Logger.query(q.sql, q.params)
    local result = rel.model._adapter:scalar(q.sql, q.params)
    if result == nil then
        error(("[OrvexORM] %s() on '%s' failed: the driver returned no result"):format(method, rel.pivot), 0)
    end
end

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@param relatedInstance OrvexInstance|table
---@return boolean
function Relations.attach(instance, rel, relatedInstance)
    local query = Query.with(rel.model._adapter.dialect)
    runPivotWrite(rel, query.insert(rel.pivot, pivotKeys(instance, rel, relatedInstance, "attach")), "attach")
    return true
end

---@param instance OrvexInstance
---@param rel OrvexRelationDef
---@param relatedInstance OrvexInstance|table
---@return boolean
function Relations.detach(instance, rel, relatedInstance)
    local query = Query.with(rel.model._adapter.dialect)
    runPivotWrite(rel, query.delete(rel.pivot, pivotKeys(instance, rel, relatedInstance, "detach")), "detach")
    return true
end

OrvexRelations = Relations
return Relations
