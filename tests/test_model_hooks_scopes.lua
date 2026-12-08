-- tests/test_model_hooks_scopes.lua
-- Model hooks and scopes, declared by method or inline, and findOrCreate / updateOrCreate.
-- Run: sh scripts/lua-tests.sh tests/test_model_hooks_scopes.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local mockResults = Mock.results
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

-- ─── Test: Hooks ──────────────────────────────────────────────────

T.section("Hooks")

reset()
local hookLog = {}
local HookUser = ORM.model("hook_users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })

HookUser.beforeCreate(function(data)
    hookLog[#hookLog + 1] = "beforeCreate"
end)
HookUser.afterCreate(function(instance)
    hookLog[#hookLog + 1] = "afterCreate:" .. instance.identifier
end)

local hu = HookUser.create({ identifier = "license:hook1", money = 100 })
T.eq(hookLog[1], "beforeCreate", "hooks: beforeCreate fired")
T.eq(hookLog[2], "afterCreate:license:hook1", "hooks: afterCreate fired with instance")

-- Test update hooks
HookUser.beforeUpdate(function(instance, data)
    hookLog[#hookLog + 1] = "beforeUpdate"
end)
HookUser.afterUpdate(function(instance)
    hookLog[#hookLog + 1] = "afterUpdate"
end)

reset()
hu:update({ money = 200 })
T.eq(hookLog[3], "beforeUpdate", "hooks: beforeUpdate fired")
T.eq(hookLog[4], "afterUpdate", "hooks: afterUpdate fired")

-- Test delete hooks
HookUser.beforeDelete(function(instance)
    hookLog[#hookLog + 1] = "beforeDelete"
end)
HookUser.afterDelete(function(instance)
    hookLog[#hookLog + 1] = "afterDelete"
end)

reset()
hu:delete()
T.eq(hookLog[5], "beforeDelete", "hooks: beforeDelete fired")
T.eq(hookLog[6], "afterDelete", "hooks: afterDelete fired")

-- ─── Test: Scopes ──────────────────────────────────────────────────

T.section("Scopes")

local ScopeUser = ORM.model("scope_users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

ScopeUser.scope("rich", function(b)
    b:where("money", ">", 10000)
end)

ScopeUser.scope("cops", function(b)
    b:where({ job = "police" })
end)

local scopeSQL = ScopeUser.scoped("rich"):toSQL()
T.match(scopeSQL, "`money` > %?", "scopes: rich scope applies WHERE")

local scopeSQL2 = ScopeUser.scoped("cops"):toSQL()
T.match(scopeSQL2, "`job` = %?", "scopes: cops scope applies WHERE")

-- ─── Test: findOrCreate / updateOrCreate ──────────────────────────

T.section("findOrCreate / updateOrCreate")

reset()
-- findOrCreate: not found → creates
mockResults[1] = {} -- find returns empty
local foc, created = ScopeUser.findOrCreate(
    { identifier = "license:new" },
    { money = 500, job = "unemployed" }
)
T.eq(created, true, "findOrCreate: returns created=true when new")
T.eq(foc.identifier, "license:new", "findOrCreate: instance has correct id")

-- findOrCreate: found → returns existing
reset()
mockResults[1] = { { identifier = "license:existing", money = 999, job = "police" } }
local foc2, created2 = ScopeUser.findOrCreate(
    { identifier = "license:existing" },
    { money = 0, job = "none" }
)
T.eq(created2, false, "findOrCreate: returns created=false when found")
T.eq(foc2.money, 999, "findOrCreate: returns existing data")

-- updateOrCreate: not found → creates
reset()
mockResults[1] = {} -- find returns empty
local uoc, uCreated = ScopeUser.updateOrCreate(
    { identifier = "license:uoc" },
    { money = 300, job = "medic" }
)
T.eq(uCreated, true, "updateOrCreate: returns created=true when new")
T.eq(uoc.job, "medic", "updateOrCreate: has correct data")

-- updateOrCreate: found → updates
reset()
mockResults[1] = { { identifier = "license:uoc2", money = 100, job = "unemployed" } }
local uoc2, uCreated2 = ScopeUser.updateOrCreate(
    { identifier = "license:uoc2" },
    { money = 5000, job = "ceo" }
)
T.eq(uCreated2, false, "updateOrCreate: returns created=false when found")
T.eq(uoc2.money, 5000, "updateOrCreate: updated data locally")

-- ─── Test: Scopes as direct methods ─────────────────────────────

T.section("Scopes as direct methods")

local ScopedModel = ORM.model("scoped_users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

ScopedModel.scope("rich", function(b)
    b:where("money", ">", 10000)
end)

ScopedModel.scope("cops", function(b)
    b:where({ job = "police" })
end)

-- Direct method call
local richSQL = ScopedModel.rich():toSQL()
T.match(richSQL, "`money` > %?", "scope method: rich() works directly")

local copsSQL = ScopedModel.cops():toSQL()
T.match(copsSQL, "`job` = %?", "scope method: cops() works directly")

-- Chain scoped builder
local chainSQL = ScopedModel.rich():where({ job = "police" }):toSQL()
T.match(chainSQL, "`money` > %?", "scope method: chainable with where")
T.match(chainSQL, "`job` = %?", "scope method: has chained where")

-- ─── Test: Inline hooks ─────────────────────────────────────────

T.section("Inline hooks")

reset()
local inlineHookLog = {}
local InlineHookUser = ORM.model("inline_hook_users", {
    identifier = "string",
    money      = "number",
}, {
    primaryKey = "identifier",
    hooks = {
        beforeCreate = function(data)
            inlineHookLog[#inlineHookLog + 1] = "inline_beforeCreate"
        end,
        afterCreate = function(instance)
            inlineHookLog[#inlineHookLog + 1] = "inline_afterCreate"
        end,
    },
})

InlineHookUser.create({ identifier = "license:inline1", money = 100 })
T.eq(inlineHookLog[1], "inline_beforeCreate", "inline hooks: beforeCreate fired")
T.eq(inlineHookLog[2], "inline_afterCreate", "inline hooks: afterCreate fired")

-- ─── Test: Inline scopes ────────────────────────────────────────

T.section("Inline scopes")

local InlineScopeUser = ORM.model("inline_scope_users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, {
    primaryKey = "identifier",
    scopes = {
        wealthy = function(b) b:where("money", ">", 50000) end,
        active = function(b) b:where({ job = ORM.op("!=", "unemployed") }) end,
    },
})

local wealthySQL = InlineScopeUser.wealthy():toSQL()
T.match(wealthySQL, "`money` > %?", "inline scopes: wealthy() works")

local activeSQL = InlineScopeUser.active():toSQL()
T.match(activeSQL, "`job` != %?", "inline scopes: active() works")

-- Also accessible via scoped()
local scopedSQL = InlineScopeUser.scoped("wealthy"):toSQL()
T.match(scopedSQL, "`money` > %?", "inline scopes: scoped() also works")

-- ─── Test: Hook and scope arguments ───────────────────────────────

T.section("Hook and scope registrations are checked")

do
    local Checked = ORM.model("checked_users", { id = "number", name = "string" })
    local callable = setmetatable({}, { __call = function() end })

    T.raises(function() Checked.hook("beforeCreat", function() end) end, "hook: an unknown event is refused",
        "unknown event")
    T.raises(function() Checked.hook("beforeCreat", function() end) end, "hook: the error lists the valid events",
        "beforeCreate")
    T.raises(function()
        ORM.model("checked_inline", { id = "number" }, { hooks = { afterCreat = function() end } })
    end, "opts.hooks: an unknown event is refused", "unknown event")
    T.raises(function() Checked.beforeCreate(nil) end, "hook: a nil fn is refused", "fn must be a function")
    T.raises(function() Checked.hook("afterCreate", "x") end, "hook: a string fn is refused", "fn must be a function")
    T.raises(function() Checked.afterCreate({}) end, "hook: a plain table fn is refused", "fn must be a function")
    T.raises(function()
        ORM.model("checked_inline2", { id = "number" }, { hooks = { afterCreate = 42 } })
    end, "opts.hooks: a number fn is refused", "fn must be a function")
    T.check(pcall(Checked.beforeCreate, callable), "hook: a callable table (FiveM function reference) is accepted")
    reset()
    Checked.create({ name = "a" })
    T.eq(#Mock.log, 1, "a model whose bad registrations were refused still writes")

    T.raises(function() Checked.scope(nil, function() end) end, "scope: a nil name is refused", "name must be a string")
    T.raises(function() Checked.scope("rich", nil) end, "scope: a nil fn is refused", "fn must be a function")
    T.raises(function() Checked.scope("rich", 42) end, "scope: a number fn is refused", "fn must be a function")
    T.raises(function()
        ORM.model("checked_inline3", { id = "number" }, { scopes = { rich = 42 } })
    end, "opts.scopes: a number fn is refused", "fn must be a function")
    T.check(pcall(Checked.scope, "callable", callable), "scope: a callable table is accepted")
end

T.section("A scope cannot take the name of a built-in method")

do
    local Named = ORM.model("named_users", { id = "number", money = "number" })
    local builtinCount, builtinQuery = Named.count, Named.query
    for _, name in ipairs({ "count", "query", "find", "hook", "beforeCreate", "scope", "scoped", "_tableName" }) do
        T.raises(function() Named.scope(name, function(b) b:where("money", ">", 1) end) end,
            ("scope('%s') is refused"):format(name), "built-in")
    end
    T.eq(Named.count, builtinCount, "the refused scope left count() in place")
    T.eq(Named.query, builtinQuery, "the refused scope left query() in place")
    reset()
    Named.query():get()
    T.eq(#Mock.log, 1, "query() still runs (no stack overflow)")

    T.raises(function()
        ORM.model("named_inline", { id = "number" }, { scopes = { count = function() end } })
    end, "opts.scopes: a scope named count is refused", "built-in")
    T.raises(function()
        ORM.model("named_inline2", { id = "number" }, { scopes = { hook = function() end } })
    end, "opts.scopes: a scope named hook is refused", "built-in")

    -- Redefining a scope stays allowed.
    Named.scope("rich", function(b) b:where("money", ">", 10) end)
    Named.scope("rich", function(b) b:where("money", ">", 20) end)
    reset()
    Named.rich():get()
    T.eq(Mock.log[1].params[1], 20, "a redefined scope replaces the previous one")
    local Inline = ORM.model("named_inline3", { id = "number", money = "number" },
        { scopes = { rich = function(b) b:where("money", ">", 5) end } })
    Inline.scope("rich", function(b) b:where("money", ">", 6) end)
    reset()
    Inline.rich():get()
    T.eq(Mock.log[1].params[1], 6, "an inline scope can be redefined with scope()")
    T.check(Inline.count ~= nil and Inline.scoped("rich") ~= nil, "inline scopes still sit beside the built-ins")
end

T.finish()
