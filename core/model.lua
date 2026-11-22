-- core/model.lua
-- Model factory. Each call to Model.new() returns a typed model class.
--
-- The class is assembled from focused modules:
--   core/model/hooks.lua      lifecycle hooks (event table and dispatch)
--   core/model/write.lua      shared write helpers (affected rows, validation)
--   core/model/instance.lua   instances: one shared metatable per model
--   core/model/instance_columns.lua   private row state, method-named columns, toTable
--   core/model/querying.lua   builders, scopes, aggregates, read shortcuts
--   core/model/crud.lua       create / find / update / delete / upsert...
--   core/model/relations.lua  relation definitions, eager loading, whereHas
--   core/model/nested.lua     createWith (nested writes)
--
-- Conventions (errors, write results) are described in crud.lua, the
-- hooks each method fires in hooks.lua.

local SchemaLib      = OrvexSchema or require("core.schema")
local Query          = OrvexQuery or require("core.query")
local CacheLib       = OrvexCache or require("utils.cache")
local Hooks          = OrvexModelHooks or require("core.model.hooks")
local InstanceLib    = OrvexModelInstance or require("core.model.instance")
local Querying       = OrvexModelQuerying or require("core.model.querying")
local Crud           = OrvexModelCrud or require("core.model.crud")
local ModelRelations = OrvexModelRelations or require("core.model.relations")
local Nested         = OrvexModelNested or require("core.model.nested")

---@class OrvexModelFactory
local Model = {}

---@type string[]
Model.HOOK_EVENTS = Hooks.EVENTS

---@class OrvexModelOpts
---@field primaryKey? string
---@field adapter? OrvexAdapter
---@field cache? OrvexCache
---@field softDelete? boolean
---@field timestamps? boolean
---@field allowManagedColumns? boolean let callers set created_at / updated_at themselves (imports)
---@field hooks? OrvexHookMap one function per event (see lib/types/orvexorm.d.lua)
---@field scopes? table<string, fun(builder: OrvexBuilder)>
---@field relations? fun(model: OrvexModel)
---@field invalidates? string[] other tables a write on this model may change (FK cascade, trigger)

---@class OrvexModel
---@field _tableName string
---@field _schema OrvexSchema
---@field _adapter OrvexAdapter
---@field _primaryKey string
---@field _cache OrvexCache
---@field _softDelete boolean
---@field _query OrvexBoundQuery statements of the adapter's dialect, typed by the fields
---@field _wrapRow fun(row: table): OrvexInstance
---@field _prepareInsertRows fun(rows: table[]): table[]
---@field _eagerLoad fun(instance: OrvexInstance, relationNames: string[])
---@field _eagerLoadMany fun(instances: OrvexInstance[], relationNames: string[])
---@field _pendingRelations? fun(model: OrvexModel)
---@field _definition { tableName: string, fields: table, opts: OrvexModelOpts } what Model.bind rebuilds from
---@field _registries OrvexModelRegistries live hooks, scopes and relations, copied by Model.bind

---@class OrvexModelRegistries
---@field hooks table<string, function[]>
---@field scopes table<string, fun(builder: OrvexBuilder)>
---@field relations table<string, OrvexRelationDef>

---@param tableName string
---@param fields table<string, OrvexFieldType>
---@param adapter OrvexAdapter
---@param opts? OrvexModelOpts
---@param cache? OrvexCache
---@param inherited? OrvexModelRegistries copies of another model's registries (Model.bind)
---@return OrvexInstanceContext
local function newContext(tableName, fields, adapter, opts, cache, inherited)
    local softDelete = opts.softDelete or false
    local timestamps = opts.timestamps or false
    local schema = SchemaLib.new(fields, {
        timestamps = timestamps,
        softDelete = softDelete,
        allowManagedColumns = opts.allowManagedColumns,
    })
    local primaryKey = opts.primaryKey or "id"
    return {
        tableName  = tableName,
        schema     = schema,
        adapter    = adapter,
        cache      = cache or CacheLib.new({ enabled = false }),
        primaryKey = primaryKey,
        relations  = inherited and inherited.relations or {},
        hooks      = inherited and inherited.hooks or {},
        softDelete = softDelete,
        timestamps = timestamps,
        -- The adapter's dialect (plan 2.0 J7), read at each use: useServer() may replace
        -- it with the server variant after this model is declared.
        query      = Query.following(function() return type(adapter) == "table" and adapter.dialect or nil end,
            { types = schema.allFields, primaryKey = primaryKey }),
    }
end

---@param tableName string
---@param fields table<string, OrvexFieldType>
---@param adapter OrvexAdapter
---@param opts? OrvexModelOpts
---@param cache? OrvexCache
---@param inherited? OrvexModelRegistries internal: the registries Model.bind copied
---@return OrvexModel
function Model.new(tableName, fields, adapter, opts, cache, inherited)
    opts = opts or {}
    local ctx = newContext(tableName, fields, adapter, opts, cache, inherited)

    -- The public methods are installed below (declared in lib/types/orvexorm.d.lua).
    ---@diagnostic disable: missing-fields
    ---@type OrvexModel
    local M = {
        _tableName  = ctx.tableName,
        _schema     = ctx.schema,
        _adapter    = ctx.adapter,
        _primaryKey = ctx.primaryKey,
        _cache      = ctx.cache,
        _softDelete = ctx.softDelete,
        _query      = ctx.query,
        _definition = { tableName = tableName, fields = fields, opts = opts },
    }
    ---@diagnostic enable: missing-fields

    local class = InstanceLib.newClass(ctx)
    function M._wrapRow(row)
        return InstanceLib.wrap(row, class)
    end

    -- Order matters for user-named scopes: they are installed first, so a
    -- scope named like a built-in method is replaced by that method.
    -- A bound model gets the source's registries as they are now: opts.hooks, opts.scopes and
    -- opts.relations are already in them.
    Hooks.install(M, ctx.hooks, not inherited and opts.hooks or nil)
    local scopes = Querying.installScopes(M, inherited and inherited.scopes or opts.scopes)
    ModelRelations.installDefinitions(M, ctx, not inherited and opts.relations or nil)
    M._registries = { hooks = ctx.hooks, scopes = scopes, relations = ctx.relations }
    Crud.install(M, ctx)
    ModelRelations.installQueries(M, ctx)
    Nested.install(M, ctx)
    Querying.install(M, ctx)

    return M
end

---@param t table
---@return table
local function shallowCopy(t)
    local copy = {}
    for k, v in pairs(t) do copy[k] = v end
    return copy
end

--- Copies of the source's registries: what is registered on the bound model stays there.
---@param registries OrvexModelRegistries
---@return OrvexModelRegistries
local function copyRegistries(registries)
    local hooks, relations = {}, {}
    for event, list in pairs(registries.hooks) do hooks[event] = shallowCopy(list) end
    for name, rel in pairs(registries.relations) do relations[name] = shallowCopy(rel) end
    return { hooks = hooks, scopes = shallowCopy(registries.scopes), relations = relations }
end

--- The same model on another adapter and cache: an interactive transaction binds a model
--- to its session this way (tx:model). The bound model gets the hooks, scopes and relations
--- the source has now, including those added after ORM.model; a pending `opts.relations`
--- callback is applied to the source first. Hooks or scopes added on the bound model stay
--- on it. Related models keep their own adapter until Model.bindRelations replaces them.
---@param M OrvexModel
---@param adapter OrvexAdapter
---@param cache OrvexCache|table
---@return OrvexModel
function Model.bind(M, adapter, cache)
    if M._pendingRelations then M.applyRelations() end
    local definition = M._definition
    return Model.new(definition.tableName, definition.fields, adapter, definition.opts, cache,
        copyRegistries(M._registries))
end

--- Points every relation of a bound model at `bindRelated(relatedModel)` (an include then
--- reads where the bound model does). Separate from Model.bind so a caller can register the
--- bound model first: relations between models form cycles.
---@param bound OrvexModel
---@param bindRelated fun(model: OrvexModel): OrvexModel
function Model.bindRelations(bound, bindRelated)
    local relations = bound._registries.relations
    for name, rel in pairs(relations) do
        local copy = shallowCopy(rel)
        copy.model = bindRelated(rel.model)
        relations[name] = copy
    end
end

OrvexModelFactory = Model
return Model
