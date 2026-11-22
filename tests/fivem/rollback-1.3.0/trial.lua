-- tests/fivem/rollback-1.3.0/trial.lua
-- Trial of the 2.0 -> 1.3.0 rollback (ARGUS A-21). Uses only the APIs that 1.3.0 and 2.0 share,
-- so the same resource runs on both. Recipe and results: tests/fivem/RESULTS-2.0.0-rc.1.md, 4.6.
--   2.0   : rbt_setup (two migration batches, two rows), then quit.
--   1.3.0 : rbt_migrate, rbt_check, rbt_write13, rbt_rollback, rbt_check, rbt_migrate, rbt_check.

local SELF = GetCurrentResourceName()
local ORM = OrvexORM
local READY_TIMEOUT_MS = 30000

local function log(fmt, ...) print(("[rbt] " .. fmt):format(...)) end

local ITEMS = {
    name = "rbt_001_items",
    up = function(schema)
        schema:create("rbt_items", function(t)
            t:id(); t:string("label", 60); t:integer("qty"); t:boolean("active"); t:timestamps()
        end)
    end,
    down = function(schema) schema:dropIfExists("rbt_items") end,
}
local TAGS = {
    name = "rbt_002_tags",
    up = function(schema) schema:create("rbt_tags", function(t) t:id(); t:string("tag", 30) end) end,
    down = function(schema) schema:dropIfExists("rbt_tags") end,
}

local Items = ORM.model("rbt_items", { id = "number", label = "string", qty = "number", active = "boolean" },
    { timestamps = true })

-- ORM.ready only exists in 2.0.
local function waitReady() if ORM.ready then ORM.ready(READY_TIMEOUT_MS) end end

local function step(name, fn)
    local ok, err = pcall(fn)
    if ok then return end
    log("%s ERROR %s", name, tostring(type(err) == "table" and (err.code or err.message) or err))
end

local function report()
    log("version %s", tostring(ORM.version))
    step("migrations", function()
        local rows = ORM.raw("SELECT name, batch FROM orvex_migrations WHERE resource = ? ORDER BY id", { SELF }) or {}
        for _, row in ipairs(rows) do log("migration %s batch=%s", row.name, tostring(row.batch)) end
        local unsettled = ORM.raw("SELECT COUNT(*) AS n FROM orvex_migrations WHERE batch <= 0", {})
        log("migrations=%d batch<=0=%s", #rows, tostring(unsettled[1] and unsettled[1].n))
    end)
    step("items", function()
        for _, item in ipairs(Items.query():orderBy("id"):get()) do
            log("item id=%s label=%s qty=%s active=%s (%s) created_at=%s", tostring(item.id), tostring(item.label),
                tostring(item.qty), tostring(item.active), type(item.active), tostring(item.created_at))
        end
    end)
    step("tags", function()
        local rows = ORM.raw("SELECT COUNT(*) AS n FROM rbt_tags", {})
        log("tags count=%s", tostring(rows[1] and rows[1].n))
    end)
end

-- Registered in two calls so that 2.0 records two batches; 1.3.0 then rolls back the second one.
ORM.migrations({ ITEMS })
local tagsRegistered = false
local function registerTags()
    if tagsRegistered then return end
    ORM.migrations({ TAGS })
    tagsRegistered = true
end

local function consoleCommand(name, fn)
    RegisterCommand(name, function(source)
        if source ~= 0 then return end
        CreateThread(fn)
    end, true)
end

consoleCommand("rbt_setup", function()
    waitReady()
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS rbt_tags", {})
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS rbt_items", {})
    pcall(ORM.rawExec, "DELETE FROM orvex_migrations WHERE resource = ?", { SELF })
    step("migrate items", function() log("migrate batch A applied=%s", tostring(ORM.migrate())) end)
    step("insert", function()
        Items.create({ label = "épée", qty = 3, active = true })
        Items.create({ label = "bouclier", qty = 0, active = false })
    end)
    registerTags()
    step("migrate tags", function() log("migrate batch B applied=%s", tostring(ORM.migrate())) end)
    step("tag", function() ORM.rawExec("INSERT INTO rbt_tags (tag) VALUES (?)", { "rare" }) end)
    report()
end)

consoleCommand("rbt_check", function() waitReady(); registerTags(); report() end)

consoleCommand("rbt_migrate", function()
    registerTags()
    step("migrate", function() log("migrate applied=%s", tostring(ORM.migrate())) end)
end)

consoleCommand("rbt_rollback", function()
    registerTags()
    step("rollback", function() log("rollback undone=%s", tostring(ORM.rollback())) end)
end)

consoleCommand("rbt_write13", function()
    step("write", function()
        Items.create({ label = "arc", qty = 1, active = true })
        Items.update({ qty = 4 }, { label = "épée" })
    end)
end)
