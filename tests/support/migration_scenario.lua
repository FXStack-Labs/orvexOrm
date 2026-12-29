-- tests/support/migration_scenario.lua
-- The migrations of tests/golden/migration.json (plan 2.0 J8): two migrations that create
-- two tables, alter one (add, drop, rename of an int and of a JSON column, LOWER index on an
-- existing column, raw SQL per dialect), then roll back. Scenario.run() records every statement migrate() and rollback()
-- send through a stateful double of the database (tracking rows, columns of j8_players), for
-- MySQL, MariaDB 10.4 and PostgreSQL. driver/tests/integration/migration.test.ts replays them.

local Adapter = require("database.adapter")
local Migration = require("core.migration")

local Scenario = {}

Scenario.RESOURCE = "j8_resource"
Scenario.VARIANTS = { "mysql", "mariadb-10.4", "postgres" }

local SERVER_INFO = {
    mysql = nil,
    ["mariadb-10.4"] = { dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.34-MariaDB-1:10.4.34" },
    postgres = nil,
}
local DIALECT_OF = { mysql = "mysql", ["mariadb-10.4"] = "mysql", postgres = "postgres" }

Scenario.RAW_VIP = {
    mysql = "UPDATE `j8_players` SET `vip` = 0 WHERE `vip` IS NULL",
    postgres = 'UPDATE "j8_players" SET "vip" = FALSE WHERE "vip" IS NULL',
}

---@param t OrvexTableBuilder
function Scenario.players(t)
    t:id()
    t:string("identifier", 60)
    t:string("name")
    t:string("token", 64, { caseSensitive = true })
    t:integer("money")
    t:bigInteger("steam", { unsigned = true })
    t:boolean("vip")
    t:json("meta")
    t:double("ratio")
    t:enum("job", { "police", "ems" })
    t:binary("avatar")
    t:timestamps()
    t:softDeletes()
    t:unique("identifier")
    t:unique("token")
    t:index({ "job", "money" })
end

---@param t OrvexTableBuilder
function Scenario.posts(t)
    t:id()
    t:integer("player_id", { unsigned = true })
    t:string("title")
    t:text("body")
    t:timestamp("published_at")
    t:index("title")
    t:foreignKey("player_id", "j8_players", "id")
end

---@param t OrvexTableBuilder
function Scenario.alterPlayers(t)
    t:string("nickname", 40)
    t:dropColumn("ratio")
    t:renameColumn("money", "cash")
    t:renameColumn("meta", "profile")
    t:index("name")
end

Scenario.MIGRATIONS = {
    {
        name = "j8_001_players",
        up = function(schema)
            schema:create("j8_players", Scenario.players)
            schema:create("j8_posts", Scenario.posts)
        end,
        down = function(schema)
            schema:dropIfExists("j8_posts")
            schema:dropIfExists("j8_players")
        end,
    },
    {
        name = "j8_002_alter",
        up = function(schema)
            schema:table("j8_players", Scenario.alterPlayers)
            schema:raw(Scenario.RAW_VIP)
        end,
        down = function(schema)
            schema:table("j8_players", function(t)
                t:double("ratio")
                t:dropColumn("nickname")
                t:renameColumn("cash", "money")
                t:renameColumn("profile", "meta")
            end)
        end,
    },
}

-- ─── Database double ───

--- Columns of j8_players as information_schema reports them (renamed ones included).
local MYSQL_COLUMNS = {
    { column_name = "money", column_type = "int(11)", data_type = "int", is_nullable = "YES",
        column_default = "NULL", column_key = "", extra = "" },
    { column_name = "cash", column_type = "int(11)", data_type = "int", is_nullable = "YES",
        column_default = "NULL", column_key = "", extra = "" },
    -- MariaDB: JSON is a LONGTEXT with a json_valid() check (is_json).
    { column_name = "meta", column_type = "longtext", data_type = "longtext", is_nullable = "YES",
        column_default = "NULL", column_key = "", extra = "", character_set_name = "utf8mb4",
        collation_name = "utf8mb4_bin", is_json = 1 },
    { column_name = "profile", column_type = "longtext", data_type = "longtext", is_nullable = "YES",
        column_default = "NULL", column_key = "", extra = "", character_set_name = "utf8mb4",
        collation_name = "utf8mb4_bin", is_json = 1 },
}
local PG_COLUMNS = {
    { column_name = "id", data_type = "integer", is_nullable = "NO", is_identity = "YES", is_primary = true },
    { column_name = "name", data_type = "character varying", character_maximum_length = 255, is_nullable = "YES",
        is_identity = "NO", is_primary = false },
}

---@param params any[]|nil
---@return any[]
local function copyParams(params)
    local out = {}
    for i, value in ipairs(params or {}) do out[i] = value end
    return out
end

---@param variant string
local function newDatabase(variant)
    local db = { entries = {}, rows = {}, nextId = 1 }
    local driver = {}

    local function answer(sql, params)
        if sql:find("'resource'", 1, true) then return { { column_name = "resource" } } end
        if sql:find("'finished'", 1, true) then return { { column_name = "finished" } } end
        if sql:match("^SELECT id, name, batch, resource, finished FROM orvex_migrations") then return db.rows end
        if sql:find("information_schema.COLUMNS", 1, true) and sql:find("TABLE_NAME = ?", 1, true) then return MYSQL_COLUMNS end
        if sql:find("information_schema.columns c", 1, true) then return PG_COLUMNS end
        if sql:match("^INSERT INTO orvex_migrations") then
            db.rows[#db.rows + 1] = { id = db.nextId, name = params[1], batch = params[2], resource = params[3] }
            db.nextId = db.nextId + 1
            return { rows = {}, affectedRows = 1 }
        end
        if sql:match("^UPDATE orvex_migrations SET batch") then
            for _, row in ipairs(db.rows) do
                if row.name == params[2] and row.batch == params[4] then row.batch = params[1] end
            end
            return { rows = {}, affectedRows = 1 }
        end
        if sql:match("^DELETE FROM orvex_migrations") then
            for i, row in ipairs(db.rows) do
                if row.name == params[1] then table.remove(db.rows, i) break end
            end
        end
        return { rows = {}, affectedRows = 1 }
    end

    function driver.run(_, sql, params)
        db.entries[#db.entries + 1] = { sql = sql, params = copyParams(params) }
        local result = answer(sql, params)
        if result.rows == nil then return { rows = result, affectedRows = 0 } end
        return result
    end
    function driver.execute(self, sql, params) return self:run(sql, params).rows end
    function driver.scalar() error("scalar() is not used with a full-result driver", 0) end
    function driver.transaction(_, queries)
        local batch = {}
        for i, q in ipairs(queries) do batch[i] = { sql = q.query, params = copyParams(q.values) } end
        db.entries[#db.entries + 1] = { batch = batch }
        return true, false
    end
    if SERVER_INFO[variant] then driver.info = function() return SERVER_INFO[variant] end end

    db.adapter = Adapter.new(driver, { dialect = DIALECT_OF[variant] })
    return db
end

--- Every statement of migrate() then rollback(), per variant.
---@return { migrate: table<string, table[]>, rollback: table<string, table[]> }
function Scenario.run()
    local out = { migrate = {}, rollback = {} }
    for _, variant in ipairs(Scenario.VARIANTS) do
        local db = newDatabase(variant)
        Migration.migrate(Scenario.MIGRATIONS, db.adapter, Scenario.RESOURCE)
        out.migrate[variant] = db.entries
        db.entries = {}
        Migration.rollback(Scenario.MIGRATIONS, db.adapter, Scenario.RESOURCE)
        out.rollback[variant] = db.entries
    end
    return out
end

return Scenario
