-- tests/test_migration_golden.lua
-- Golden DDL of the core (plan 2.0 J8): tests/golden/ddl.json holds what SchemaBuilder and
-- Model.sync write per dialect, tests/golden/migration.json every statement a full
-- migrate() then rollback() sends, tracking table included, for MySQL, MariaDB 10.4 (no
-- RENAME COLUMN) and PostgreSQL. driver/tests/integration/migration.test.ts replays
-- migration.json on the six servers: a golden compared with itself proves nothing.
-- Run: sh scripts/lua-tests.sh tests/test_migration_golden.lua
-- Rewrite the goldens after an intended change (then review the diff):
--   ORVEX_GOLDEN_WRITE=1 lua tests/test_migration_golden.lua && python3 -m json.tool ...

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Golden = require("tests.support.golden")
local Json = require("tests.support.json")
local Scenario = require("tests.support.migration_scenario")
local Migration = require("core.migration")

local SchemaBuilder = Migration.SchemaBuilder
local WRITE = os.getenv("ORVEX_GOLDEN_WRITE") == "1"

-- ─── tests/golden/ddl.json ───

---@param d OrvexDialect
---@param build fun(schema: OrvexSchemaBuilder)
---@param opts? table SchemaBuilder options
---@return string[] sql, any[] params
local function built(d, build, opts)
    local schema = SchemaBuilder.new(d, opts)
    build(schema)
    return schema:toSQL(), {}
end

local KNOWN_COLUMNS = {
    columnInfo = function()
        return { { name = "id", type = "integer", primary = true }, { name = "name", type = "string" },
            { name = "money", type = "integer" } }
    end,
}

local SYNC_FIELDS = {
    identifier = "string", money = "number", ratio = "float", vip = "boolean", meta = "json", notes = "auto",
    born = "date", seen = "datetime", stamp = "timestamp", token = "exact_string",
    code = { type = "string", length = 20, unique = true, nullable = false },
    level = { type = "number", unsigned = true, default = 1 },
}

local DDL = {
    ["create.players"] = function(d) return built(d, function(s) s:create("j8_players", Scenario.players) end) end,
    ["create.posts"] = function(d) return built(d, function(s) s:create("j8_posts", Scenario.posts) end) end,
    ["create.primaryString"] = function(d)
        return built(d, function(s)
            s:create("j8_keys", function(t)
                t:primaryString("license")
                t:string("label", 30)
                t:index("label")
            end)
        end)
    end,
    ["table.alter"] = function(d) return built(d, function(s) s:table("j8_players", Scenario.alterPlayers) end, KNOWN_COLUMNS) end,
    ["table.alterUntyped"] = function(d)
        return built(d, function(s) s:table("j8_players", function(t) t:index("name") end) end)
    end,
    drop = function(d) return built(d, function(s) s:drop("j8_players") end) end,
    dropIfExists = function(d) return built(d, function(s) s:dropIfExists("j8_players") end) end,
    raw = function(d) return built(d, function(s) s:raw(Scenario.RAW_VIP) end) end,
    ["sync.model"] = function(d) return Migration.generateCreateSQL("j8_sync", SYNC_FIELDS, "id", d), {} end,
    ["sync.numberPrimary"] = function(d)
        return Migration.generateCreateSQL("j8_sync", { id = "number", name = "string" }, "id", d), {}
    end,
    ["sync.stringPrimary"] = function(d)
        return Migration.generateCreateSQL("j8_sync", { license = "string", name = "string" }, "license", d), {}
    end,
}

-- ─── tests/golden/migration.json ───

---@param path string
---@return table
local function readJson(path)
    local file = io.open(path, "rb")
    if not file then return {} end
    local text = file:read("a")
    file:close()
    return Json.decode(text)
end

---@param path string
---@param value table
local function writeJson(path, value)
    local file = assert(io.open(path, "wb"))
    file:write(Json.encode(value), "\n")
    file:close()
end

local produced = Scenario.run()

if WRITE then
    local ddl = {}
    for name, producer in pairs(DDL) do
        ddl[name] = {}
        for _, dialectName in ipairs({ "mysql", "postgres" }) do
            ddl[name][dialectName] = (producer(require("database.dialect").get(dialectName)))
        end
    end
    writeJson("tests/golden/ddl.json", ddl)
    writeJson("tests/golden/migration.json", produced)
    print("goldens written: tests/golden/ddl.json, tests/golden/migration.json")
end

T.section("golden SQL (tests/golden/ddl.json)")
Golden.check(T, "ddl", DDL)

T.section("golden migration run (tests/golden/migration.json)")

local golden = readJson("tests/golden/migration.json")
for _, phase in ipairs({ "migrate", "rollback" }) do
    for _, variant in ipairs(Scenario.VARIANTS) do
        local want = Json.encode((golden[phase] or {})[variant] or {})
        local got = Json.encode(produced[phase][variant])
        T.check(want == got, ("%s on %s matches the golden%s"):format(phase, variant,
            want == got and "" or ("\n      expected: " .. want .. "\n      got:      " .. got)))
    end
end

T.check(Json.encode(produced.migrate["mariadb-10.4"]):find("CHANGE COLUMN `money` `cash`", 1, true) ~= nil,
    "MariaDB 10.4 renames through CHANGE COLUMN")
T.check(Json.encode(produced.migrate.mysql):find("RENAME COLUMN `money` TO `cash`", 1, true) ~= nil,
    "MySQL renames through RENAME COLUMN")
local batches = 0
for _, entry in ipairs(produced.migrate.postgres) do batches = batches + (entry.batch and 1 or 0) end
T.eq(batches, #Scenario.MIGRATIONS, "PostgreSQL runs the first migration in one batch")

T.finish()
