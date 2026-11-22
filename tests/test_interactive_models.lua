-- tests/test_interactive_models.lua
-- Models bound to an interactive transaction (tx:model, plan J10, ADR 0006): they keep the
-- hooks, scopes and relations the source model has when it is bound, whether given in the
-- options or added after ORM.model; related models of an include are bound to the same
-- transaction. Also lockForUpdate refused with aggregates and outer joins.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_interactive_models.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Mock = require("tests.support.fivem_mock")
require("tests.support.driver_mock")

local ORM = require("core.orm")

local Account = ORM.model("accounts", { id = "number", owner = "string", balance = "number" }, {
    hooks = { afterCreate = function() end },
})
local Entry = ORM.model("entries", { id = "number", account_id = "number", amount = "number" })
local Audit = ORM.model("audits", { id = "number", account_id = "number" }, {
    relations = function(m) m.belongsTo("account", Account, { foreignKey = "account_id" }) end,
})

-- Declared after ORM.model, as the guides show.
local created = {}
Account.beforeCreate(function(data)
    data.owner = data.owner:lower()
    created[#created + 1] = data.owner
end)
Account.scope("rich", function(q) q:where("balance", ORM.op(">", 1000)) end)
Account.hasMany("entries", Entry, { foreignKey = "account_id" })
Entry.belongsTo("account", Account, { foreignKey = "account_id" })

local function sessionOf(i) return Mock.log[i] and Mock.log[i].session end

-- ─── Hooks ────────────────────────────────────────────────────────

T.section("tx:model keeps the hooks")

Mock.reset()
local ok = ORM.interactive(function(tx)
    tx:model(Account).create({ owner = "ALICE", balance = 10 })
end)
T.eq(ok, true, "create commits")
T.eq(created[1], "alice", "a hook added after ORM.model fires on the bound model")
T.eq(Mock.log[1].params[1] == "alice" or Mock.log[1].params[2] == "alice", true,
    "and the data it changed is written")
T.eq(sessionOf(1), "session-1", "in the session")

Mock.reset()
ORM.interactive(function(tx)
    local Bound = tx:model(Account)
    Bound.hook("beforeCreate", function() error("bound only", 0) end)
end)
local before = #created
Account.create({ owner = "BOB", balance = 0 })
T.eq(#created, before + 1, "a hook added on the bound model does not leak into the source model")

-- ─── Scopes ───────────────────────────────────────────────────────

T.section("tx:model keeps the scopes")

Mock.reset()
ORM.interactive(function(tx)
    local Bound = tx:model(Account)
    T.eq(type(Bound.rich), "function", "a scope added after ORM.model exists on the bound model")
    Bound.rich():get()
    Bound.scoped("rich"):get()
end)
T.match(Mock.log[1].sql, "balance", "the scope filters the bound query")
T.eq(Mock.log[1].params[1], 1000, "with its parameter")
T.eq(sessionOf(1), "session-1", "in the session")
T.eq(sessionOf(2), "session-1", "scoped() too")

-- ─── Relations ────────────────────────────────────────────────────

T.section("tx:model keeps the relations")

Mock.reset()
Mock.results[1] = { { id = 1, owner = "a", balance = 5 } }
Mock.results[2] = { { id = 7, account_id = 1, amount = 3 } }
local loaded
ORM.interactive(function(tx)
    loaded = tx:model(Account).findAll({ id = 1 }, { include = { "entries" } })
end)
T.eq(#loaded, 1, "hasMany: the parent is read")
T.eq(loaded[1].entries and #loaded[1].entries, 1, "hasMany + include loads the related rows")
T.eq(sessionOf(2), "session-1", "the include reads inside the transaction")

Mock.reset()
Mock.results[1] = { { id = 7, account_id = 1, amount = 3 } }
Mock.results[2] = { { id = 1, owner = "a", balance = 5 } }
ORM.interactive(function(tx)
    loaded = tx:model(Entry).findAll({ id = 7 }, { include = { "account" } })
end)
T.eq(loaded[1].account and loaded[1].account.id, 1, "belongsTo + include loads the owner")
T.eq(sessionOf(2), "session-1", "inside the transaction")

Mock.reset()
Mock.results[1] = { { id = 3, account_id = 1 } }
Mock.results[2] = { { id = 1, owner = "a", balance = 5 } }
ORM.interactive(function(tx)
    loaded = tx:model(Audit).findAll({ id = 3 }, { include = { "account" } })
end)
T.eq(loaded[1].account and loaded[1].account.id, 1,
    "relations given in opts.relations, never applied, work on the bound model")
T.eq(sessionOf(2), "session-1", "inside the transaction")

Mock.reset()
ORM.interactive(function(tx)
    tx:model(Account)
    T.eq(Account._registries.relations.entries.model, Entry, "binding leaves the source's relations as they are")
end)
Mock.results[1] = { { id = 1, owner = "a", balance = 5 } }
Mock.results[2] = {}
Account.findAll({ id = 1 }, { include = { "entries" } })
T.eq(sessionOf(2), nil, "the source model's include still reads outside any transaction")

-- ─── lockForUpdate limits ─────────────────────────────────────────

T.section("lockForUpdate limits")

Mock.reset()
ORM.interactive(function(tx)
    local q = tx:model(Account).query():where("id", 1):lockForUpdate()
    for _, method in ipairs({ "count", "sum", "avg", "min", "max" }) do
        T.raises(function()
            if method == "count" then q:count() else q[method](q, "balance") end
        end, method .. "() of a locked query is refused", "get/first")
    end
end)
T.eq(#Mock.log, 0, "nothing ran")

for _, join in ipairs({ "leftJoin", "rightJoin" }) do
    Mock.reset()
    ORM.interactive(function(tx)
        local q = tx:model(Account).query():lockForUpdate()
        q[join](q, "entries", "entries.account_id", "accounts.id")
        T.raises(function() q:get() end, join .. " with lockForUpdate is refused on every dialect", "outer join")
    end)
end

Mock.reset()
ORM.interactive(function(tx)
    local q = tx:model(Account).query():lockForUpdate()
    q:innerJoin("entries", "entries.account_id", "accounts.id"):get()
end)
T.match(Mock.log[1].sql, "INNER JOIN .* FOR UPDATE$", "an inner join still locks")

T.finish()
