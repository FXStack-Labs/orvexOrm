-- core/model/instance_columns.lua
-- Columns of an instance: the private per-row state, the columns named like an
-- instance method, serialization (toTable) and the metatable shared by the
-- instances of one model. core/model/instance.lua defines the methods and
-- installs them here with `Columns.install`.
--
-- Columns named like an instance method (update, get, delete, refresh...)
-- are kept in the private state instead of on the instance, so
-- `inst:update()` always reaches the method. Read them with
-- `inst:getAttribute(name)`; toTable() includes them.

local Serializer = OrvexSerializer or require("utils.serializer")
local Helpers    = OrvexHelpers or require("utils.helpers")

---@class OrvexModelInstanceColumns
local Columns = {}

---@class OrvexInstanceState
---@field where table<string, any> identifies the row in UPDATE / DELETE statements
---@field methodColumns? table<string, any> columns whose name is an instance method

--- Private state of every live instance, keyed by instance.
---@type table<OrvexInstance, OrvexInstanceState>
local states = setmetatable({}, { __mode = "k" })
Columns.states = states

--- Instance methods, set by Columns.install.
---@type table<string, function>
local methods = {}

--- Method names, as a set: a row's columns are checked against them.
---@type table<string, true>
local METHOD_NAMES = {}

local NOT_INSTALLED = "[OrvexORM] instance_columns: install() must run before newClass/wrap"

--- Without the method names, method-named columns would silently shadow the methods.
local function ensureInstalled()
    Helpers.ensure(next(METHOD_NAMES) ~= nil, NOT_INSTALLED)
end

---@param key any
---@return boolean
local function isMethodName(key)
    return methods[key] ~= nil
end

---@param value any
---@return boolean
function Columns.isInstance(value)
    return type(value) == "table" and states[value] ~= nil
end

--- __newindex: method-named columns go to the private state, so assigning
--- them never replaces the method; any other new key is a plain field.
---@param self OrvexInstance
---@param key any
---@param value any
local function assignField(self, key, value)
    if not isMethodName(key) then
        rawset(self, key, value)
        return
    end
    local state = states[self]
    state.methodColumns = state.methodColumns or {}
    state.methodColumns[key] = value
end

-- ─── Methods ───────────────────────────────────────────────────────

--- Reads a column, including one named like an instance method, which
--- `inst[name]` would resolve to the method.
---@param self OrvexInstance
---@param name string
---@return any
local function getAttribute(self, name)
    if isMethodName(name) then
        local methodColumns = states[self].methodColumns
        return methodColumns and methodColumns[name]
    end
    return rawget(self, name)
end

---@param value any
---@return boolean
local function isInstanceList(value)
    return type(value) == "table" and getmetatable(value) == nil and Columns.isInstance(value[1])
end

---@param value any
---@return any
local function plainValue(value)
    if Columns.isInstance(value) then
        return value:toTable()
    elseif isInstanceList(value) then
        local list = {}
        for i, item in ipairs(value) do
            list[i] = item:toTable()
        end
        return list
    end
    return value
end

--- Returns a plain table copy of the columns, without metatable.
--- Safe to json.encode or send through TriggerClientEvent.
--- Eager-loaded relations are converted recursively.
---@param self OrvexInstance
---@return table<string, any>
local function toTable(self)
    local out = {}
    for k, v in pairs(self) do
        out[k] = plainValue(v)
    end
    local methodColumns = states[self].methodColumns
    if methodColumns then
        for k, v in pairs(methodColumns) do
            out[k] = plainValue(v)
        end
    end
    return out
end

--- Adds getAttribute and toTable to the instance methods, then records every
--- method name. Call it once, after all the methods are defined.
---@param instanceMethods table<string, function>
function Columns.install(instanceMethods)
    instanceMethods.getAttribute = getAttribute
    instanceMethods.toTable = toTable
    methods = instanceMethods
    for _, name in ipairs(Helpers.sortedKeys(instanceMethods)) do METHOD_NAMES[name] = true end
end

-- ─── Rows ──────────────────────────────────────────────────────────

--- Decodes the json / auto and date columns of a raw row in place (pre-computed
--- list, skips string / number / boolean columns).
---@param row table<string, any>
---@param schema OrvexSchema
function Columns.decodeRow(row, schema)
    local decodeFields = schema.decodeFields
    if not decodeFields then return end
    for i = 1, #decodeFields do
        local df = decodeFields[i]
        local val = row[df.name]
        if val ~= nil then
            row[df.name] = Serializer.decode(val, df.type, df.name)
        end
    end
end

--- Moves the columns named like a method out of a raw row (no metatable yet). Walks its few
--- columns, not the dozens of methods (J12 benchmark); clearing a field during next() is allowed.
---@param row table<string, any>
---@return table<string, any>|nil
local function takeMethodColumns(row)
    local taken
    for name, value in next, row do
        if METHOD_NAMES[name] then
            taken = taken or {}
            taken[name] = value
            row[name] = nil
        end
    end
    return taken
end

-- ─── Classes ───────────────────────────────────────────────────────

---@class OrvexInstanceContext
---@field tableName string
---@field schema OrvexSchema
---@field adapter OrvexAdapter
---@field cache OrvexCache
---@field primaryKey string
---@field relations table<string, OrvexRelationDef>
---@field hooks table<string, function[]>
---@field softDelete boolean
---@field timestamps boolean
---@field query OrvexBoundQuery statements of the adapter's dialect, typed by the model's fields

--- Builds the metatable shared by every instance of one model.
---@param ctx OrvexInstanceContext
---@return table class
function Columns.newClass(ctx)
    ensureInstalled()
    local context = setmetatable({
        _tableName  = ctx.tableName,
        _schema     = ctx.schema,
        _adapter    = ctx.adapter,
        _cache      = ctx.cache,
        _primaryKey = ctx.primaryKey,
        _relations  = ctx.relations,
        _hooks      = ctx.hooks,
        _softDelete = ctx.softDelete,
        _timestamps = ctx.timestamps,
        _query      = ctx.query,
    }, { __index = methods })
    return { __index = context, __newindex = assignField }
end

--- Turns a raw row into an instance of `class`, in place: decodes its
--- json / auto columns and records the key that identifies it.
---@param row table<string, any>
---@param class table from `Columns.newClass`
---@return OrvexInstance
function Columns.wrap(row, class)
    ensureInstalled()
    local context = class.__index
    Columns.decodeRow(row, context._schema)
    local primaryKey = context._primaryKey
    states[row] = {
        where         = { [primaryKey] = rawget(row, primaryKey) },
        methodColumns = takeMethodColumns(row),
    }
    return setmetatable(row, class)
end

OrvexModelInstanceColumns = Columns
return Columns
