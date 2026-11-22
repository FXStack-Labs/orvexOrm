-- core/model/instance.lua
-- Instances: one row of a model.
--
-- Layout: an instance table holds only the row's columns (plus eager-loaded
-- relations and `_count_*` values). Each model has ONE metatable shared by
-- all its instances; its __index is the model context (`_tableName`,
-- `_schema`, `_adapter`...) chained to the instance methods. The per-row
-- private state (the key that identifies the row) lives in a weak table,
-- outside the instance: see core/model/instance_columns.lua, which also keeps
-- the columns named like a method and builds the shared metatable.

local Query      = OrvexQuery or require("core.query")
local Serializer = OrvexSerializer or require("utils.serializer")
local Helpers    = OrvexHelpers or require("utils.helpers")
local Relations  = OrvexRelations or require("core.relations")
local Hooks      = OrvexModelHooks or require("core.model.hooks")
local Write      = OrvexModelWrite or require("core.model.write")
local Columns    = OrvexModelInstanceColumns or require("core.model.instance_columns")

local ensure = Helpers.ensure
local raise  = Helpers.raise
local states = Columns.states

---@class OrvexModelInstanceLib
local InstanceLib = {}

---@class OrvexInstance
---@field [string] any
---@field _tableName string
---@field _schema OrvexSchema
---@field _adapter OrvexAdapter
---@field _cache OrvexCache
---@field _primaryKey string
---@field _relations table<string, OrvexRelationDef>
---@field _hooks table
---@field _softDelete boolean
---@field _timestamps boolean
---@field _query OrvexBoundQuery statements of the adapter's dialect, typed by the model's fields
---@field getAttribute fun(self: OrvexInstance, name: string): any reads a column, including one named like an instance method
---@field toTable fun(self: OrvexInstance): table<string, any> plain copy of the columns, safe to json.encode or send to a client
local Instance = {}

InstanceLib.isInstance = Columns.isInstance

-- ─── Writes ────────────────────────────────────────────────────────

---@param self OrvexInstance
---@param q OrvexQueryResult
---@return integer affected
local function exec(self, q)
    return Write.run(self._adapter, self._cache, self._tableName, q)
end

---@param self OrvexInstance
---@return table<string, any>
local function whereOf(self)
    return states[self].where
end

--- The key a write or reload targets. Without it the statement would have
--- no WHERE (or match another row), so the call is refused; its value is
--- checked as a scalar by core/query.lua.
---@param self OrvexInstance
---@param method string
---@return table<string, any>
local function identityOf(self, method)
    local where = whereOf(self)
    local primaryKey = self._primaryKey
    ensure(where[primaryKey] ~= nil,
        ("%s(): the instance has no '%s' value to identify its row (select the primary key)")
            :format(method, primaryKey))
    return where
end

--- Keeps the row identity in sync when an update changes its key, so the
--- next write still targets the same row.
---@param self OrvexInstance
---@param data table<string, any>
local function syncWhere(self, data)
    local where = whereOf(self)
    for k in pairs(where) do
        if data[k] ~= nil then where[k] = data[k] end
    end
end

--- Copies `row` onto the instance; an ORM.NULL value clears the column.
---@param self OrvexInstance
---@param row table<string, any>
local function assignColumns(self, row)
    for k, v in pairs(row) do
        if Helpers.isNull(v) then v = nil end
        self[k] = v
    end
end

---@param data table<string, any>
---@return integer affected rows the driver reports changed (0: none)
function Instance:update(data)
    Write.refuseManagedColumns(data, self._schema, "update")
    data = Helpers.shallowCopy(data)
    Hooks.fire(self._hooks, "beforeUpdate", self, data)

    Write.validate(data, self._schema.allFields)

    if self._timestamps then
        data.updated_at = data.updated_at or Helpers.nowUtc()
    end

    local encoded = Serializer.encodeRow(data, self._schema.encodeSet)

    local affected = exec(self, self._query.update(self._tableName, encoded, identityOf(self, "update")))

    assignColumns(self, data)
    syncWhere(self, data)

    Hooks.fire(self._hooks, "afterUpdate", self)

    return affected
end

---@return integer affected
function Instance:delete()
    Hooks.fire(self._hooks, "beforeDelete", self)

    local where = identityOf(self, "delete")
    local affected
    if self._softDelete then
        -- An already trashed row keeps its original deletion date.
        local data = Write.touchStamp(self._timestamps) or {}
        data.deleted_at = Helpers.nowUtc()
        affected = exec(self, self._query.update(self._tableName, data, where, { "deleted_at" }))
        if affected > 0 then assignColumns(self, data) end
    else
        affected = exec(self, self._query.delete(self._tableName, where))
    end

    Hooks.fire(self._hooks, "afterDelete", self)

    return affected
end

---@return integer affected
function Instance:forceDelete()
    Hooks.fire(self._hooks, "beforeDelete", self)
    local affected = exec(self, self._query.delete(self._tableName, identityOf(self, "forceDelete")))
    Hooks.fire(self._hooks, "afterDelete", self)
    return affected
end

---@return integer affected
function Instance:restore()
    ensure(self._softDelete, "restore() requires soft delete to be enabled")
    local stamp = Write.touchStamp(self._timestamps)
    local affected = exec(self, self._query.restore(self._tableName, identityOf(self, "restore"), stamp))
    -- A live row is not touched by the restore: the instance keeps its stamp.
    if affected == 0 then return affected end
    self.deleted_at = nil
    if stamp then assignColumns(self, stamp) end
    return affected
end

---@param self OrvexInstance
---@param column string
---@param amount number
---@param op string
---@return integer affected
local function adjustColumn(self, column, amount, op)
    local method = Query.adjustMethod(op)
    local stamp = Write.touchStamp(self._timestamps)
    local q = self._query[method](self._tableName, column, amount, identityOf(self, method), nil, stamp)
    local affected = exec(self, q)
    if stamp then assignColumns(self, stamp) end
    local current = self:getAttribute(column)
    if current then
        self[column] = current + (op == "+" and amount or -amount)
    end
    return affected
end

--- Unlike the class form `Model.increment(column, amount, where)`, the
--- amount is optional here and defaults to 1.
---@param column string
---@param amount? number
---@return integer affected
function Instance:increment(column, amount)
    return adjustColumn(self, column, amount or 1, "+")
end

---@param column string
---@param amount? number
---@return integer affected
function Instance:decrement(column, amount)
    return adjustColumn(self, column, amount or 1, "-")
end

-- ─── Relations ─────────────────────────────────────────────────────

---@param name string
---@return OrvexInstance|OrvexInstance[]|nil
function Instance:get(name)
    local rel = self._relations[name]
    ensure(rel, ("Unknown relation '%s'"):format(name))

    if rel.type == Relations.HAS_ONE then
        return Relations.fetchHasOne(self, rel)
    elseif rel.type == Relations.HAS_MANY then
        return Relations.fetchHasMany(self, rel)
    elseif rel.type == Relations.BELONGS_TO then
        return Relations.fetchBelongsTo(self, rel)
    elseif rel.type == Relations.BELONGS_TO_MANY then
        return Relations.fetchBelongsToMany(self, rel)
    else
        raise(("Unsupported relation type '%s'"):format(rel.type))
    end
end

---@param self OrvexInstance
---@param name string
---@param method string
---@return OrvexRelationDef
local function pivotRelation(self, name, method)
    local rel = self._relations[name]
    ensure(rel, ("Unknown relation '%s'"):format(name))
    ensure(rel.type == Relations.BELONGS_TO_MANY, method .. "() only works on belongsToMany relations")
    return rel
end

---@param name string
---@param relatedInstance OrvexInstance|table
---@return boolean
function Instance:attach(name, relatedInstance)
    local rel = pivotRelation(self, name, "attach")
    local result = Relations.attach(self, rel, relatedInstance)
    self._cache:invalidateTable(rel.pivot)
    return result
end

---@param name string
---@param relatedInstance OrvexInstance|table
---@return boolean
function Instance:detach(name, relatedInstance)
    local rel = pivotRelation(self, name, "detach")
    local result = Relations.detach(self, rel, relatedInstance)
    self._cache:invalidateTable(rel.pivot)
    return result
end

-- ─── Reload ───────────────────────────────────────────────────────

--- Reloads this instance's columns from the database.
---@return boolean found
function Instance:refresh()
    local q = self._query.select(self._tableName, identityOf(self, "refresh"), "*")
    local rows = self._adapter:execute(q.sql, q.params)
    local row = rows and rows[1]
    if not row then return false end

    Columns.decodeRow(row, self._schema)
    assignColumns(self, row)
    return true
end

-- ─── Classes ───────────────────────────────────────────────────────

Columns.install(Instance)

InstanceLib.decodeRow = Columns.decodeRow
InstanceLib.newClass  = Columns.newClass
InstanceLib.wrap      = Columns.wrap
InstanceLib.methods   = Instance

OrvexModelInstance = InstanceLib
return InstanceLib
