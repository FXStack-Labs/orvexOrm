-- core/model/querying.lua
-- Query entry points of a model class: builders (with the soft delete
-- filter), scopes, aggregates and the small read shortcuts built on them.

local Builder = OrvexBuilder or require("core.builder")
local Helpers = OrvexHelpers or require("utils.helpers")

local ensure = Helpers.ensure

---@class OrvexModelQuerying
local Querying = {}

--- `M.scope(name, fn)`, `M.scoped(name)` and the scopes given in the options.
--- Installed before the other methods, as before: a scope named like a
--- built-in method is replaced by that method.
---@param M OrvexModel
---@param initial? table<string, fun(builder: OrvexBuilder)> `opts.scopes`
---@return table<string, fun(builder: OrvexBuilder)> scopes the model's scope registry
function Querying.installScopes(M, initial)
    local scopes = {} ---@type table<string, function>

    ---@param name string
    ---@param fn fun(builder: OrvexBuilder)
    function M.scope(name, fn)
        scopes[name] = fn
        M[name] = function()
            local b = M.query()
            fn(b)
            return b
        end
    end

    ---@param name string
    ---@return OrvexBuilder
    function M.scoped(name)
        local fn = scopes[name]
        ensure(fn, ("Unknown scope '%s'"):format(name))
        local b = M.query()
        fn(b)
        return b
    end

    if initial then
        for name, fn in pairs(initial) do
            M.scope(name, fn)
        end
    end
    return scopes
end

--- Builder filtered by `where`. An omitted where means no filter; an
--- explicit empty table is refused (see `Helpers.refuseEmptyWhere`).
---@param M OrvexModel
---@param where? table<string, any>
---@param method string
---@return OrvexBuilder
local function filtered(M, where, method)
    Helpers.refuseEmptyWhere(where, method)
    local b = M._queryFor(where)
    if where then b:where(where) end
    return b
end

---@param M OrvexModel
---@param ctx OrvexInstanceContext
function Querying.install(M, ctx)
    local tableName, adapter, cache, primaryKey = ctx.tableName, ctx.adapter, ctx.cache, ctx.primaryKey

    ---@return OrvexBuilder
    local function newBuilder()
        return Builder.new(tableName, adapter, M._wrapRow, cache, primaryKey, ctx.schema.allFields)
    end

    ---@return OrvexBuilder
    function M.query()
        local b = newBuilder()
        if ctx.softDelete then
            b:constrain(function(q) q:whereNull("deleted_at") end)
        end
        return b
    end

    ---@return OrvexBuilder
    function M.withTrashed()
        return newBuilder()
    end

    --- Base builder for a where table: an explicit `deleted_at` condition
    --- means the caller is looking at trashed rows on purpose, so the soft
    --- delete filter is not added. Shared by find/findAll and the shortcuts.
    ---@param where? table<string, any>
    ---@return OrvexBuilder
    function M._queryFor(where)
        if where and where.deleted_at ~= nil then return M.withTrashed() end
        return M.query()
    end

    ---@return OrvexBuilder
    function M.onlyTrashed()
        local b = newBuilder()
        b:constrain(function(q) q:whereNotNull("deleted_at") end)
        return b
    end

    -- Argument order: count(where?) takes the clause first, while
    -- sum / avg / min / max(column, where?) take the column first.
    function M.count(where)
        return filtered(M, where, "count"):count()
    end
    for _, agg in ipairs({ "sum", "avg", "min", "max" }) do
        M[agg] = function(column, where)
            local b = filtered(M, where, agg)
            return b[agg](b, column)
        end
    end

    ---@param where? table<string, any>
    ---@return OrvexInstance|nil
    function M.first(where)
        return filtered(M, where, "first"):first()
    end

    ---@param where table<string, any>
    ---@return boolean
    function M.exists(where)
        return filtered(M, where, "exists"):exists()
    end

    ---@param column string
    ---@param where? table<string, any>
    ---@return any[]
    function M.pluck(column, where)
        return filtered(M, where, "pluck"):pluck(column)
    end
end

OrvexModelQuerying = Querying
return Querying
