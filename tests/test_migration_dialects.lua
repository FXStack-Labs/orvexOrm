-- tests/test_migration_dialects.lua
-- Migrations, schema builder and Model.sync on each dialect (plan 2.0 J8): the DDL comes
-- from adapter.dialect, the tracking table and its writes follow the dialect, PostgreSQL
-- runs a step in one atomic batch (transactional DDL), a MariaDB < 10.5.2 server is asked
-- for its version before a rename, and a string column indexed on PostgreSQL gets a
-- LOWER() index even when an earlier migration declared it.
-- Run: sh scripts/lua-tests.sh tests/test_migration_dialects.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Dialect = require("database.dialect")
local Adapter = require("database.adapter")
local Migration = require("core.migration")
local SchemaBuilder = Migration.SchemaBuilder
local TableBuilder = Migration.TableBuilder

local PG = Dialect.get("postgres")
local MySQL = Dialect.get("mysql")

-- ─── Doubles ───

--- Driver double with a full result (like OrvexDriver:run): `answer(sql, params)` returns
--- rows (a list), a result table ({ rows, affectedRows, insertId }) or nil (1 row written).
---@param answer? fun(sql: string, params: any[]): table|nil
---@param info? table what info() reports (OrvexDriver), nil for a driver without it
local function fakeDriver(answer, info)
    local driver = { log = {}, batches = {}, infoCalls = 0 }
    function driver:run(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        local result = answer and answer(sql, params)
        if type(result) == "table" and (result.rows or result.affectedRows) then return result end
        if type(result) == "table" then return { rows = result, affectedRows = 0 } end
        return { rows = {}, affectedRows = 1 }
    end
    function driver:execute(sql, params) return self:run(sql, params).rows end
    function driver:scalar() error("scalar() must not be used with a full-result driver", 0) end
    function driver:transaction(queries)
        self.batches[#self.batches + 1] = queries
        if self.failBatch then return false, false, self.failBatch end
        return true, false
    end
    if info then
        function driver:info()
            self.infoCalls = self.infoCalls + 1
            return info
        end
    end
    return driver
end

---@param list { sql: string }[]
---@param fragment string
---@return integer|nil
local function indexOf(list, fragment)
    for i, entry in ipairs(list) do
        if entry.sql:find(fragment, 1, true) then return i end
    end
    return nil
end

--- Answers of an empty database whose tracking table already has its resource column.
---@param extra? fun(sql: string, params: any[]): table|nil
local function emptyDatabase(extra)
    return function(sql, params)
        local answer = extra and extra(sql, params)
        if answer ~= nil then return answer end
        if sql:find("column_name = 'resource'", 1, true) or sql:find("COLUMN_NAME = 'resource'", 1, true) then
            return { { column_name = "resource" } }
        end
        if sql:find("FROM orvex_migrations", 1, true) and sql:match("^SELECT") then return {} end
        return nil
    end
end

local function itemsMigration()
    return {
        name = "001_items",
        up = function(schema)
            schema:create("items", function(t)
                t:id()
                t:string("name")
                t:unique("name")
            end)
        end,
        down = function(schema) schema:drop("items") end,
    }
end

-- ─── TableBuilder: column descriptions ───

T.section("TableBuilder declares column descriptions")

local tb = TableBuilder.new()
tb:id()
tb:string("token", 64, { caseSensitive = true })
tb:binary("avatar")
tb:boolean("vip")
tb:timestamp("seen_at")
T.eq(tb._columns[1].type, "increments", "id() is an increments column")
T.eq(tb._columns[2].caseSensitive, true, "string(name, length, { caseSensitive = true })")
T.eq(tb._columns[2].length, 64, "the string length is kept")
T.eq(tb._columns[3].type, "binary", "binary() declares a BLOB / bytea column")
T.eq(tb._columns[4].default, false, "boolean() defaults to false")
T.eq(tb._columns[5].default.expression, "CURRENT_TIMESTAMP", "timestamp() defaults to CURRENT_TIMESTAMP")
T.raises(function() TableBuilder.new():string("n", 10, { caseSensitive = "yes" }) end,
    "caseSensitive must be a boolean", "caseSensitive")

tb:unique("token", nil, { caseSensitive = true })
tb:index("vip")
T.eq(tb._indexes[1].name, nil, "an index without a name lets the dialect name it")
T.eq(tb._indexes[1].caseSensitive, true, "unique(..., { caseSensitive = true }) is kept")

-- ─── SchemaBuilder on each dialect ───

T.section("SchemaBuilder writes the DDL of its dialect")

local function players(t)
    t:id()
    t:string("identifier", 60)
    t:string("token", 64, { caseSensitive = true })
    t:unique("identifier")
    t:unique("token")
end

local mysqlCreate = SchemaBuilder.new(MySQL)
mysqlCreate:create("players", players)
T.sql(mysqlCreate:toSQL(), { MySQL:createTable("players", {
    { name = "id", type = "increments" },
    { name = "identifier", type = "string", length = 60 },
    { name = "token", type = "string", length = 64, caseSensitive = true },
}, { { columns = { "identifier" }, unique = true }, { columns = { "token" }, unique = true } })[1] },
    "mysql: create() is MySQL:createTable of the declared columns")

local pgCreate = SchemaBuilder.new(PG)
pgCreate:create("players", players)
local pgStatements = pgCreate:toSQL()
T.eq(#pgStatements, 3, "postgres: CREATE TABLE then one CREATE INDEX per index")
T.match(pgStatements[1], 'CREATE TABLE IF NOT EXISTS "players"', "postgres: quoted table")
T.eq(pgStatements[2], 'CREATE UNIQUE INDEX IF NOT EXISTS "players_identifier_key" ON "players" (LOWER("identifier"))',
    "postgres: a unique string column is indexed on LOWER()")
T.eq(pgStatements[3], 'CREATE UNIQUE INDEX IF NOT EXISTS "players_token_key" ON "players" ("token")',
    "postgres: a caseSensitive column keeps a plain unique index")

local defaultBuilder = SchemaBuilder.new()
defaultBuilder:drop("x")
T.eq(defaultBuilder:toSQL()[1], "DROP TABLE `x`", "SchemaBuilder.new() without a dialect writes MySQL")

local pgDrop = SchemaBuilder.new(PG)
pgDrop:drop("x")
pgDrop:dropIfExists("y")
T.sql(pgDrop:toSQL(), { 'DROP TABLE "x"', 'DROP TABLE IF EXISTS "y"' }, "postgres: drop and dropIfExists")

local caseIndex = SchemaBuilder.new(PG)
caseIndex:create("keys", function(t)
    t:id()
    t:string("code", 32)
    t:unique("code", nil, { caseSensitive = true })
end)
T.eq(caseIndex:toSQL()[2], 'CREATE UNIQUE INDEX IF NOT EXISTS "keys_code_key" ON "keys" ("code")',
    "postgres: an index declared caseSensitive does not use LOWER()")

T.raises(function()
    SchemaBuilder.new(PG):create("two", function(t)
        t:id()
        t:primaryString("code")
    end)
end, "only one primary column per create()", "only one primary column")

-- ─── schema:raw per dialect ───

T.section("schema:raw takes SQL per dialect")

local raw = SchemaBuilder.new(PG)
raw:raw("SELECT 1")
raw:raw({ mysql = "SELECT 2", postgres = "SELECT 3" })
T.sql(raw:toSQL(), { "SELECT 1", "SELECT 3" }, "a string runs as is, a table gives the dialect's SQL")
T.raises(function() SchemaBuilder.new(PG):raw({ mysql = "SELECT 2" }) end,
    "a table without the dialect's SQL is refused", "postgres")
local maria = SchemaBuilder.new(Dialect.forServer({ dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.32" }))
maria:raw({ mysql = "SELECT 2", mariadb = "SELECT 4" })
T.eq(maria:toSQL()[1], "SELECT 4", "the server variant's SQL wins over the dialect's")
T.raises(function() SchemaBuilder.new(PG):raw(42) end, "raw() takes a string or a table", "raw")

-- ─── Column types of existing tables (PostgreSQL LOWER indexes) ───

T.section("an index on an existing string column uses LOWER() on PostgreSQL")

local asked = {}
local typed = SchemaBuilder.new(PG, {
    columnInfo = function(tableName)
        asked[#asked + 1] = tableName
        return {
            { name = "id", type = "integer", primary = true },
            { name = "name", type = "string", primary = false },
            { name = "money", type = "integer", primary = false },
        }
    end,
})
typed:table("players", function(t)
    t:index("name")
    t:index("money")
end)
T.sql(typed:toSQL(), {
    'CREATE INDEX IF NOT EXISTS "players_name_idx" ON "players" (LOWER("name"))',
    'CREATE INDEX IF NOT EXISTS "players_money_idx" ON "players" ("money")',
}, "postgres: the existing column types decide LOWER()")
T.eq(asked[1], "players", "the table is read once")
T.eq(#asked, 1, "one read per table() call")

local renamed = SchemaBuilder.new(PG, {
    columnInfo = function() return { { name = "nick", type = "string" } } end,
})
renamed:table("players", function(t)
    t:renameColumn("nick", "nickname")
    t:index("nickname")
end)
T.eq(renamed:toSQL()[2], 'CREATE INDEX IF NOT EXISTS "players_nickname_idx" ON "players" (LOWER("nickname"))',
    "a column renamed in the same call keeps its type")

local noRead = 0
local onMySQL = SchemaBuilder.new(MySQL, { columnInfo = function() noRead = noRead + 1 return {} end })
onMySQL:table("players", function(t) t:index("name") end)
T.eq(noRead, 0, "mysql: no read, its indexes ignore case through the collation")

local addedOnly = 0
local pgAdded = SchemaBuilder.new(PG, { columnInfo = function() addedOnly = addedOnly + 1 return {} end })
pgAdded:table("players", function(t)
    t:string("email")
    t:index("email")
end)
T.eq(addedOnly, 0, "postgres: no read when the indexed columns are added by the same call")
T.eq(pgAdded:toSQL()[2], 'CREATE INDEX IF NOT EXISTS "players_email_idx" ON "players" (LOWER("email"))',
    "postgres: an added string column is indexed on LOWER()")

-- ─── Tracking table per dialect ───

T.section("tracking table and writes follow the dialect")

local pgDriver = fakeDriver(emptyDatabase(function(sql)
    if sql:match("^INSERT INTO orvex_migrations") then return { rows = {}, affectedRows = 1, insertId = nil } end
end))
local pgAdapter = Adapter.new(pgDriver, { dialect = "postgres" })
T.eq(Migration.migrate({ itemsMigration() }, pgAdapter, "res_a"), 1, "postgres: the migration runs")
T.eq(pgDriver.log[1].sql, PG.tracking.createTableSQL, "postgres: the tracking table is created with its own DDL")
T.check(indexOf(pgDriver.log, "INSERT INTO orvex_migrations") ~= nil,
    "postgres: the reservation INSERT without an insert id is not taken for a failure")

-- ─── PostgreSQL: a step runs in one atomic batch ───

T.section("postgres: a migration step is atomic")

T.eq(#pgDriver.batches, 1, "the up statements went in one batch")
T.eq(pgDriver.batches[1][1].query:match("^CREATE TABLE IF NOT EXISTS \"items\"") ~= nil, true,
    "the batch starts with the CREATE TABLE")
T.eq(pgDriver.batches[1][2].query, 'CREATE UNIQUE INDEX IF NOT EXISTS "items_name_key" ON "items" (LOWER("name"))',
    "the LOWER index is in the same batch")
T.eq(indexOf(pgDriver.log, 'CREATE TABLE IF NOT EXISTS "items"'), nil, "no DDL statement ran outside the batch")

local failing = fakeDriver(emptyDatabase())
failing.failBatch = "query 2 failed: SYNTAX_ERROR: syntax error"
local failingAdapter = Adapter.new(failing, { dialect = "postgres" })
T.raises(function() Migration.migrate({ itemsMigration() }, failingAdapter, "res_a") end,
    "a failed batch raises with its cause", "SYNTAX_ERROR")
T.check(indexOf(failing.log, "DELETE FROM orvex_migrations") ~= nil, "the reservation is released: nothing was applied")

local mysqlDriver = fakeDriver(emptyDatabase())
Migration.migrate({ itemsMigration() }, Adapter.new(mysqlDriver, { dialect = "mysql" }), "res_a")
T.eq(#mysqlDriver.batches, 0, "mysql: DDL commits implicitly, statements run one by one")
T.check(indexOf(mysqlDriver.log, "CREATE TABLE IF NOT EXISTS `items`") ~= nil, "mysql: the CREATE TABLE ran")

-- ─── Server variant asked before a rename ───

T.section("the runner asks the server variant before the DDL")

local renameMigration = {
    name = "002_rename",
    up = function(schema) schema:table("players", function(t) t:renameColumn("money", "cash") end) end,
    down = function(schema) schema:table("players", function(t) t:renameColumn("cash", "money") end) end,
}
local mariaRows = function(sql)
    if sql:find("information_schema.COLUMNS", 1, true) and sql:find("TABLE_NAME = ?", 1, true) then
        return { { column_name = "money", column_type = "int(11)", data_type = "int", is_nullable = "YES",
            column_default = "NULL", column_key = "", extra = "" } }
    end
end
local mariaDriver = fakeDriver(emptyDatabase(mariaRows),
    { dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.32-MariaDB" })
local mariaAdapter = Adapter.new(mariaDriver, { dialect = "mysql" })
Migration.migrate({ renameMigration }, mariaAdapter, "res_a")
T.eq(mariaDriver.infoCalls, 1, "info() is read once, lazily")
T.eq(mariaAdapter.dialect.flavor, "mariadb", "the adapter now knows the variant")
T.check(indexOf(mariaDriver.log, "ALTER TABLE `players` CHANGE COLUMN `money` `cash` int(11) NULL DEFAULT NULL") ~= nil,
    "MariaDB 10.4: the rename reads the column and uses CHANGE COLUMN")
T.eq(indexOf(mariaDriver.log, "RENAME COLUMN"), nil, "MariaDB 10.4: no RENAME COLUMN")

local cached = fakeDriver(emptyDatabase(), { dialect = "mysql", flavor = "mysql", serverVersion = "8.4.3" })
cached.serverInfo = { dialect = "mysql", flavor = "mysql", serverVersion = "8.4.3" }
Migration.migrate({ renameMigration }, Adapter.new(cached, { dialect = "mysql" }), "res_a")
T.eq(cached.infoCalls, 0, "the info cached by ORM.ready() is used without a call")
T.check(indexOf(cached.log, "ALTER TABLE `players` RENAME COLUMN `money` TO `cash`") ~= nil, "MySQL 8.4: RENAME COLUMN")

local plainAdapter = { execute = function() return {} end, scalar = function() return 1 end }
T.eq(Migration.migrate({}, plainAdapter, "res_a"), 0, "an adapter without a dialect nor useServer still migrates (mysql)")

-- ─── PostgreSQL index on a column of an earlier migration ───

T.section("postgres: the runner reads the table for a LOWER index")

local indexMigration = {
    name = "003_index",
    up = function(schema) schema:table("players", function(t) t:index("name") end) end,
    down = function() end,
}
local pgIndexDriver = fakeDriver(emptyDatabase(function(sql)
    if sql:find("information_schema.columns c", 1, true) then
        return { { column_name = "name", data_type = "character varying", character_maximum_length = 255,
            is_nullable = "YES", is_identity = "NO", is_primary = false } }
    end
end))
Migration.migrate({ indexMigration }, Adapter.new(pgIndexDriver, { dialect = "postgres" }), "res_a")
T.eq(pgIndexDriver.batches[1][1].query, 'CREATE INDEX IF NOT EXISTS "players_name_idx" ON "players" (LOWER("name"))',
    "the existing string column is indexed on LOWER()")

-- ─── Model.sync per dialect ───

T.section("Model.sync writes the DDL of the model's adapter")

local syncDriver = fakeDriver()
local syncAdapter = Adapter.new(syncDriver, { dialect = "postgres" })
Migration.sync("sync_users", { identifier = "string", code = { type = "string", length = 20, unique = true },
    token = "exact_string", vip = "boolean" }, "id", syncAdapter)
T.eq(#syncDriver.log, 3, "postgres: CREATE TABLE then the LOWER unique index")
T.match(syncDriver.log[1].sql, "pg_get_indexdef", "postgres: the owner of the index name is read first")
T.match(syncDriver.log[2].sql, '"id" INTEGER GENERATED BY DEFAULT AS IDENTITY', "postgres: identity primary key")
T.match(syncDriver.log[2].sql, '"vip" BOOLEAN NULL DEFAULT NULL', "postgres: boolean column")
T.eq(syncDriver.log[3].sql, 'CREATE UNIQUE INDEX IF NOT EXISTS "sync_users_code_key" ON "sync_users" (LOWER("code"))',
    "postgres: a unique string field is indexed on LOWER()")

local generated = Migration.generateCreateSQL("t", { meta = "json", note = "auto" }, "id")
T.eq(type(generated), "table", "generateCreateSQL returns a list of statements")
T.match(generated[1], "`meta` JSON NULL,", "J8 decision: a nullable JSON column has no DEFAULT NULL (like TableBuilder:json)")
T.match(generated[1], "`note` TEXT NULL,", "J8 decision: a nullable TEXT column has no DEFAULT NULL")

T.finish()
