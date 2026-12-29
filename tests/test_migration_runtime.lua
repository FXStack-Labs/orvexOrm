-- tests/test_migration_runtime.lua
-- The migration runner against a real driver's behaviour (plan 2.0 J8 review):
--   * the server variant is read once the driver has opened a connection (a cold pool
--     reports flavor = nil), and a half-filled variant is never installed;
--   * on PostgreSQL, an index on a column declared earlier in the same step uses LOWER();
--   * COMMIT_UNKNOWN / DRIVER_UNRESPONSIVE keep the reservation, an indexed batch failure
--     releases it (the Driver:transaction contract);
--   * a CREATE ... IF NOT EXISTS that loses a concurrent race is retried once;
--   * `transaction = false` runs a PostgreSQL step statement by statement;
--   * renaming a MariaDB JSON column keeps its json_valid() check.
-- Run: sh scripts/lua-tests.sh tests/test_migration_runtime.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Dialect = require("database.dialect")
local Adapter = require("database.adapter")
local Driver = require("database.driver")
local Migration = require("core.migration")
local Introspect = require("core.introspect")
local Step = require("core.migration.step")
local SchemaBuilder = Migration.SchemaBuilder

local PG = Dialect.get("postgres")
local MySQL = Dialect.get("mysql")
local MARIADB_104 = { dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.32-MariaDB" }

-- ─── Doubles ───

--- Full-result driver double (like OrvexDriver:run). `answer(sql, params)` returns rows, a
--- result table, nil (1 row written), or raises.
---@param answer? fun(sql: string, params: any[]): table|nil
local function fakeDriver(answer)
    local driver = { log = {}, batches = {} }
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
        return true, false
    end
    return driver
end

--- Like OrvexDriver:info() on a pool whose warm-up connection is not open yet: flavor and
--- serverVersion stay nil until a query (or a ping) went through.
---@param driver table
---@param server table
---@param withPing boolean
local function coldInfo(driver, server, withPing)
    driver.infoCalls = 0
    local run = driver.run
    function driver:run(sql, params)
        self.connected = true
        return run(self, sql, params)
    end
    function driver:info()
        self.infoCalls = self.infoCalls + 1
        if not self.connected then return { dialect = server.dialect, flavor = nil, serverVersion = nil } end
        return server
    end
    if withPing then
        function driver:ping()
            self.connected = true
            return { latencyMs = 1 }
        end
    end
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
        if sql:lower():find("column_name = 'finished'", 1, true) then return { { column_name = "finished" } } end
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

local renameMigration = {
    name = "002_rename",
    up = function(schema) schema:table("players", function(t) t:renameColumn("money", "cash") end) end,
    down = function(schema) schema:table("players", function(t) t:renameColumn("cash", "money") end) end,
}

local function mariaMoneyColumn(sql)
    if sql:find("information_schema.COLUMNS", 1, true) and sql:find("TABLE_NAME = ?", 1, true) then
        return { { column_name = "money", column_type = "int(11)", data_type = "int", is_nullable = "YES",
            column_default = "NULL", column_key = "", extra = "" } }
    end
end

-- ─── Server variant on a cold pool ───

T.section("the variant is read once the driver has a connection")

local cold = fakeDriver(emptyDatabase(mariaMoneyColumn))
coldInfo(cold, MARIADB_104, false)
local coldAdapter = Adapter.new(cold, { dialect = "mysql" })
Migration.migrate({ renameMigration }, coldAdapter, "res_a")
T.eq(coldAdapter.dialect.flavor, "mariadb", "a cold pool: the variant is read after the tracking table query")
T.check(indexOf(cold.log, "ALTER TABLE `players` CHANGE COLUMN `money` `cash`") ~= nil,
    "MariaDB 10.4 on a cold pool: the rename uses CHANGE COLUMN")
T.eq(indexOf(cold.log, "RENAME COLUMN"), nil, "MariaDB 10.4 on a cold pool: no RENAME COLUMN")

local blind = fakeDriver(emptyDatabase())
function blind:info() return { dialect = "mysql", flavor = nil, serverVersion = nil } end
local blindAdapter = Adapter.new(blind, { dialect = "mysql" })
Step.ensureServerVariant(blindAdapter)
T.check(rawequal(blindAdapter.dialect, MySQL), "info() without a flavor: no half-filled variant is installed")

local coldIntrospect = fakeDriver(function(sql)
    if sql:find("information_schema.COLUMNS", 1, true) then
        return { { column_name = "id", column_type = "int(11)", data_type = "int", is_nullable = "NO",
            column_key = "PRI", extra = "" },
            { column_name = "meta", column_type = "longtext", data_type = "longtext", is_nullable = "YES",
                column_key = "", extra = "", is_json = 1 } }
    end
end)
coldInfo(coldIntrospect, MARIADB_104, true)
local introspectAdapter = Adapter.new(coldIntrospect, { dialect = "mysql" })
local docFields = Introspect.run("docs", introspectAdapter)
T.eq(introspectAdapter.dialect.flavor, "mariadb", "introspect on a cold pool pings, then reads the variant")
T.match(coldIntrospect.log[1].sql, "CHECK_CONSTRAINTS", "introspect on a cold MariaDB pool reads the json_valid() checks")
T.eq(docFields.meta, "json", "introspect on a cold MariaDB pool: the JSON column is json")

-- ─── PostgreSQL: columns declared earlier in the same step ───

T.section("postgres: an index on a column of an earlier call of the step uses LOWER()")

local reads = 0
local function noTable()
    reads = reads + 1
    return {}
end

local createThenTable = SchemaBuilder.new(PG, { columnInfo = noTable })
createThenTable:create("users", function(t)
    t:id()
    t:string("email")
    t:string("code", 16, { caseSensitive = true })
end)
createThenTable:table("users", function(t)
    t:unique("email")
    t:unique("code")
    t:index("id")
end)
local statements = createThenTable:toSQL()
T.eq(statements[2], 'CREATE UNIQUE INDEX IF NOT EXISTS "users_email_key" ON "users" (LOWER("email"))',
    "create() then table(): the unique string column is indexed on LOWER()")
T.eq(statements[3], 'CREATE UNIQUE INDEX IF NOT EXISTS "users_code_key" ON "users" ("code")',
    "create() then table(): a caseSensitive column keeps a plain index")
T.eq(statements[4], 'CREATE INDEX IF NOT EXISTS "users_id_idx" ON "users" ("id")',
    "create() then table(): the primary key is never lowered")
T.eq(reads, 0, "a table created in the same step is not read from the database")

reads = 0
local tableThenTable = SchemaBuilder.new(PG, {
    columnInfo = function()
        reads = reads + 1
        return { { name = "id", type = "integer", primary = true }, { name = "nick", type = "string" } }
    end,
})
tableThenTable:table("players", function(t) t:string("email") end)
tableThenTable:table("players", function(t)
    t:index("email")
    t:renameColumn("nick", "nickname")
end)
tableThenTable:table("players", function(t) t:unique("nickname") end)
local altered = tableThenTable:toSQL()
T.eq(altered[3], 'CREATE INDEX IF NOT EXISTS "players_email_idx" ON "players" (LOWER("email"))',
    "table() then table(): a column added by the earlier call is indexed on LOWER()")
T.eq(altered[4], 'CREATE UNIQUE INDEX IF NOT EXISTS "players_nickname_key" ON "players" (LOWER("nickname"))',
    "a column renamed by an earlier call keeps its type")

local dropped = SchemaBuilder.new(PG, {
    columnInfo = function() return { { name = "label", type = "string" } } end,
})
dropped:table("tags", function(t) t:dropColumn("label") end)
dropped:table("tags", function(t) t:integer("label") end)
dropped:table("tags", function(t) t:index("label") end)
T.eq(dropped:toSQL()[3], 'CREATE INDEX IF NOT EXISTS "tags_label_idx" ON "tags" ("label")',
    "a column dropped then added again takes its new type")

local renamedKey = SchemaBuilder.new(PG, {
    columnInfo = function()
        return { { name = "code", type = "string", primary = true }, { name = "label", type = "string" } }
    end,
})
renamedKey:table("codes", function(t)
    t:renameColumn("code", "ref")
    t:index({ "ref", "label" })
end)
local renamedKeySQL = renamedKey:toSQL()
T.eq(renamedKeySQL[#renamedKeySQL], 'CREATE INDEX IF NOT EXISTS "codes_ref_label_idx" ON "codes" ("ref", LOWER("label"))',
    "a primary key renamed in the same call is never lowered")

local createdKey = SchemaBuilder.new(PG, { columnInfo = noTable })
createdKey:create("tokens", function(t)
    t:primaryString("code")
    t:string("label")
end)
createdKey:table("tokens", function(t)
    t:renameColumn("code", "ref")
    t:index("ref")
end)
local createdKeySQL = createdKey:toSQL()
T.eq(createdKeySQL[#createdKeySQL], 'CREATE INDEX IF NOT EXISTS "tokens_ref_idx" ON "tokens" ("ref")',
    "a primary key created earlier in the step, then renamed and indexed, is never lowered")

-- ─── Outcome unknown keeps the reservation ───

T.section("an unknown outcome keeps the reservation")

--- PostgreSQL driver whose batch export fails: Driver:transaction turns an indexed error
--- into (false, cause) and raises any other one as is.
---@param batchError table
local function pgBatchDriver(batchError)
    local driver = fakeDriver(emptyDatabase())
    driver.transaction = Driver.transaction
    function driver.batch() error(batchError, 0) end
    return driver
end

local commitLost = pgBatchDriver(Driver.newError("COMMIT_UNKNOWN", "the COMMIT answer was lost"))
local commitErr = T.errorOf(function()
    Migration.migrate({ itemsMigration() }, Adapter.new(commitLost, { dialect = "postgres" }), "res_a")
end)
T.match(commitErr, "may still be running", "postgres COMMIT_UNKNOWN: the migration may have been applied")
T.match(commitErr, "COMMIT_UNKNOWN", "postgres COMMIT_UNKNOWN: the cause is kept")
T.eq(indexOf(commitLost.log, "DELETE FROM orvex_migrations"), nil, "postgres COMMIT_UNKNOWN: the reservation is kept")

local unresponsive = fakeDriver(emptyDatabase(function(sql)
    if sql:find("CREATE TABLE IF NOT EXISTS `items`", 1, true) then
        error(Driver.newError("DRIVER_UNRESPONSIVE", "no answer from the driver"), 0)
    end
end))
local unresponsiveErr = T.errorOf(function()
    Migration.migrate({ itemsMigration() }, Adapter.new(unresponsive, { dialect = "mysql" }), "res_a")
end)
T.match(unresponsiveErr, "may still be running", "mysql DRIVER_UNRESPONSIVE: the statement may still run")
T.eq(indexOf(unresponsive.log, "DELETE FROM orvex_migrations"), nil, "mysql DRIVER_UNRESPONSIVE: the reservation is kept")

local indexed = pgBatchDriver(Driver.newError("SYNTAX_ERROR", "syntax error", { index = 2 }))
local indexedErr = T.errorOf(function()
    Migration.migrate({ itemsMigration() }, Adapter.new(indexed, { dialect = "postgres" }), "res_a")
end)
T.match(indexedErr, "nothing was applied", "postgres indexed failure: the batch was rolled back")
T.check(indexOf(indexed.log, "DELETE FROM orvex_migrations") ~= nil, "postgres indexed failure: the reservation is released")

--- Answers of a database where `001_items` is recorded in batch 1 for `resource`.
---@param resource string
local function itemsRecorded(resource)
    return emptyDatabase(function(sql)
        if sql:find("FROM orvex_migrations", 1, true) and sql:match("^SELECT") then
            return { { id = 1, name = "001_items", batch = 1, resource = resource } }
        end
    end)
end

---@param log { sql: string }[]
---@param sql string
---@return integer
local function countOf(log, sql)
    local n = 0
    for _, entry in ipairs(log) do
        if entry.sql == sql then n = n + 1 end
    end
    return n
end

local downLost = fakeDriver(itemsRecorded("res_a"))
downLost.transaction = Driver.transaction
function downLost.batch() error(Driver.newError("COMMIT_UNKNOWN", "the COMMIT answer was lost"), 0) end
local downErr = T.errorOf(function()
    Migration.rollback({ itemsMigration() }, Adapter.new(downLost, { dialect = "postgres" }), "res_a")
end)
T.match(downErr, "may still be running", "postgres COMMIT_UNKNOWN on a down: the down may have been applied")
T.match(downErr, "check the schema", "postgres COMMIT_UNKNOWN on a down: the error asks for a schema check")
T.match(downErr, "COMMIT_UNKNOWN", "postgres COMMIT_UNKNOWN on a down: the cause is kept")
T.eq(countOf(downLost.log, PG.tracking.setBatchSQL), 2, "postgres COMMIT_UNKNOWN on a down: claimed, then its batch restored")
T.eq(indexOf(downLost.log, "DELETE FROM orvex_migrations"), nil, "postgres COMMIT_UNKNOWN on a down: the row is kept")

-- ─── ORM.rollback ───

T.section("ORM.rollback rolls back the registered migrations")

local ORM = require("core.orm")
ORM.migrations({ itemsMigration() })
local rolled = fakeDriver(itemsRecorded(""))
T.eq(ORM.rollback(Adapter.new(rolled, { dialect = "mysql" })), 1, "ORM.rollback returns the number of migrations rolled back")
T.check(indexOf(rolled.log, "DROP TABLE `items`") ~= nil, "ORM.rollback runs the down of the registered migration")
T.check(indexOf(rolled.log, "DELETE FROM orvex_migrations") ~= nil, "ORM.rollback deletes the tracking row")

-- ─── Concurrent CREATE ... IF NOT EXISTS ───

T.section("a CREATE ... IF NOT EXISTS that loses a race is retried once")

local createAttempts = 0
local racing = fakeDriver(emptyDatabase(function(sql)
    if sql == PG.tracking.createTableSQL then
        createAttempts = createAttempts + 1
        if createAttempts == 1 then
            error(Driver.newError("UNIQUE_VIOLATION", 'duplicate key value violates unique constraint "pg_type_typname_nsp_index"'), 0)
        end
    end
end))
T.eq(Migration.migrate({ itemsMigration() }, Adapter.new(racing, { dialect = "postgres" }), "res_a"), 1,
    "postgres: the tracking table created by a concurrent caller does not stop migrate()")
T.eq(createAttempts, 2, "the CREATE TABLE IF NOT EXISTS is sent again once")

local denied = fakeDriver(function(sql)
    if sql == PG.tracking.createTableSQL then error(Driver.newError("ACCESS_DENIED", "permission denied"), 0) end
end)
T.raises(function() Migration.migrate({ itemsMigration() }, Adapter.new(denied, { dialect = "postgres" }), "res_a") end,
    "a CREATE that keeps failing still raises", "cannot create the orvex_migrations table")

local timedOut = 0
local slow = fakeDriver(function(sql)
    if sql == PG.tracking.createTableSQL then
        timedOut = timedOut + 1
        error(Driver.newError("QUERY_TIMEOUT", "timed out"), 0)
    end
end)
pcall(Migration.migrate, { itemsMigration() }, Adapter.new(slow, { dialect = "postgres" }), "res_a")
T.eq(timedOut, 1, "a timed-out CREATE is not retried (it may still be running)")

local indexAttempts = 0
local syncRace = fakeDriver(function(sql)
    if sql:find("CREATE UNIQUE INDEX IF NOT EXISTS", 1, true) then
        indexAttempts = indexAttempts + 1
        if indexAttempts == 1 then error(Driver.newError("UNIQUE_VIOLATION", "pg_class_relname_nsp_index"), 0) end
    end
end)
Migration.sync("sync_race", { code = { type = "string", length = 20, unique = true } }, "id",
    Adapter.new(syncRace, { dialect = "postgres" }))
T.eq(indexAttempts, 2, "Model.sync: a concurrent CREATE UNIQUE INDEX IF NOT EXISTS is retried once")

-- ─── transaction = false ───

T.section("postgres: a migration with transaction = false runs statement by statement")

local outside = fakeDriver(emptyDatabase())
local concurrently = {
    name = "003_concurrently",
    transaction = false,
    up = function(schema)
        schema:raw({ postgres = 'CREATE INDEX CONCURRENTLY IF NOT EXISTS "big_name_idx" ON "big" (LOWER("name"))' })
    end,
    down = function(schema) schema:raw({ postgres = 'DROP INDEX CONCURRENTLY IF EXISTS "big_name_idx"' }) end,
}
Migration.migrate({ concurrently }, Adapter.new(outside, { dialect = "postgres" }), "res_a")
T.eq(#outside.batches, 0, "no batch: the statements run outside a transaction")
T.check(indexOf(outside.log, "CREATE INDEX CONCURRENTLY") ~= nil, "the statement ran on its own")
T.raises(function()
    Migration.migrate({ { name = "x", transaction = "no", up = function() end, down = function() end } },
        Adapter.new(fakeDriver(emptyDatabase()), { dialect = "postgres" }), "res_a")
end, "transaction must be a boolean", "transaction")

-- ─── MariaDB: renaming a JSON column ───

T.section("mariadb < 10.5.2: renaming a JSON column keeps its json_valid() check")

local maria = Dialect.forServer(MARIADB_104)
local jsonInfo = { name = "j", rawType = "longtext", type = "json", nullable = true,
    charset = "utf8mb4", collation = "utf8mb4_bin" }
T.eq(maria:changeColumn("zz", "j", "k", jsonInfo),
    "ALTER TABLE `zz` CHANGE COLUMN `j` `k` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NULL DEFAULT NULL "
        .. "CHECK (json_valid(`k`))",
    "mariadb: the check is written again on the new name")
local textInfo = { name = "t", rawType = "longtext", type = "text", nullable = true }
T.eq(maria:changeColumn("zz", "t", "u", textInfo):find("CHECK", 1, true), nil, "mariadb: a plain LONGTEXT gets no check")
T.eq(MySQL:changeColumn("zz", "j", "k", { name = "j", rawType = "json", type = "json", nullable = true })
    :find("CHECK", 1, true), nil, "mysql: a real JSON column needs no check")

T.finish()
