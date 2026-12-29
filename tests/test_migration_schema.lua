-- tests/test_migration_schema.lua
-- Schema builder, column mapping, Model.sync() and ORM.migrate().
-- Run: sh scripts/lua-tests.sh tests/test_migration_schema.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults = Mock.log, Mock.results
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

-- ─── Test: Migrations ─────────────────────────────────────────────

T.section("Migrations")

local MigrationLib = require("core.migration")

-- Test type mapping: model field type -> column description type (the dialect writes the SQL)
T.eq(MigrationLib.FIELD_COLUMN_TYPES["string"], "string", "field type string -> string column")
T.eq(MigrationLib.FIELD_COLUMN_TYPES["exact_string"], "string", "field type exact_string -> string column")
T.match(MigrationLib.columnToSQL("token", "exact_string", false),
    "`token` VARCHAR%(255%) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin",
    "columnToSQL: exact_string is a binary-collated VARCHAR(255) (compared with its case)")
T.match(MigrationLib.columnToSQL("token", { type = "exact_string", length = 64 }, false),
    "`token` VARCHAR%(64%) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin", "columnToSQL: exact_string with a length")
T.match(MigrationLib.columnToSQL("n", "number", false), "`n` INT ", "columnToSQL: number -> INT")
T.match(MigrationLib.columnToSQL("b", "boolean", false), "`b` TINYINT%(1%) ", "columnToSQL: boolean -> TINYINT(1)")
T.match(MigrationLib.columnToSQL("j", "json", false), "`j` JSON ", "columnToSQL: json -> JSON")
T.match(MigrationLib.columnToSQL("a", "auto", false), "`a` TEXT ", "columnToSQL: auto -> TEXT")

-- Test columnToSQL
local colSQL = MigrationLib.columnToSQL("name", "string", false)
T.match(colSQL, "`name` VARCHAR%(255%)", "columnToSQL: string column")
T.match(colSQL, "NULL", "columnToSQL: nullable by default")

local pkSQL = MigrationLib.columnToSQL("id", "number", true)
T.match(pkSQL, "`id` INT", "columnToSQL: number PK")
T.match(pkSQL, "NOT NULL", "columnToSQL: PK is NOT NULL")
T.match(pkSQL, "AUTO_INCREMENT", "columnToSQL: number PK has AUTO_INCREMENT")

-- Test extended column definition
local extSQL = MigrationLib.columnToSQL("identifier", { type = "string", length = 60 }, true)
T.match(extSQL, "VARCHAR%(60%)", "columnToSQL: extended with custom length")
T.match(extSQL, "NOT NULL", "columnToSQL: extended PK is NOT NULL")

-- Test generateCreateSQL
local createSQL = (MigrationLib.generateCreateSQL("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, "identifier"))[1]
T.match(createSQL, "CREATE TABLE IF NOT EXISTS `users`", "generateCreateSQL: has CREATE TABLE")
T.match(createSQL, "PRIMARY KEY %(`identifier`%)", "generateCreateSQL: has PRIMARY KEY")
T.match(createSQL, "`money` INT", "generateCreateSQL: number column")
T.match(createSQL, "`job` VARCHAR%(255%)", "generateCreateSQL: string column")

-- Test SchemaBuilder - create table
local sb = MigrationLib.SchemaBuilder.new()
sb:create("players", function(t)
    t:id()
    t:string("name", 100)
    t:integer("money")
    t:boolean("vip")
    t:json("position")
    t:timestamp("created_at")
end)
local stmts = sb:toSQL()
T.eq(#stmts, 1, "SchemaBuilder create: 1 statement")
T.match(stmts[1], "CREATE TABLE IF NOT EXISTS `players`", "SchemaBuilder create: CREATE TABLE")
T.match(stmts[1], "`id` INT UNSIGNED NOT NULL AUTO_INCREMENT", "SchemaBuilder create: id column")
T.match(stmts[1], "`name` VARCHAR%(100%)", "SchemaBuilder create: string with length")
T.match(stmts[1], "PRIMARY KEY %(`id`%)", "SchemaBuilder create: PRIMARY KEY")

-- Test SchemaBuilder - drop table
local sb2 = MigrationLib.SchemaBuilder.new()
sb2:drop("old_table")
local stmts2 = sb2:toSQL()
T.eq(#stmts2, 1, "SchemaBuilder drop: 1 statement")
T.match(stmts2[1], "DROP TABLE `old_table`", "SchemaBuilder drop: DROP TABLE")

-- Test SchemaBuilder - dropIfExists
local sb3 = MigrationLib.SchemaBuilder.new()
sb3:dropIfExists("maybe_table")
local stmts3 = sb3:toSQL()
T.match(stmts3[1], "DROP TABLE IF EXISTS `maybe_table`", "SchemaBuilder dropIfExists")

-- Test SchemaBuilder - alter table
local sb4 = MigrationLib.SchemaBuilder.new()
sb4:table("users", function(t)
    t:string("email", 255)
    t:dropColumn("old_col")
    t:renameColumn("name", "full_name")
end)
local stmts4 = sb4:toSQL()
T.eq(#stmts4, 3, "SchemaBuilder alter: 3 statements (add + drop + rename)")
T.match(stmts4[1], "ALTER TABLE `users` ADD COLUMN", "SchemaBuilder alter: ADD COLUMN")
T.match(stmts4[2], "DROP COLUMN `old_col`", "SchemaBuilder alter: DROP COLUMN")
T.match(stmts4[3], "RENAME COLUMN `name` TO `full_name`", "SchemaBuilder alter: RENAME COLUMN")

-- Test Model.sync()
reset()
local SyncUser = ORM.model("sync_users", {
    identifier = "string",
    money      = "number",
}, { primaryKey = "identifier" })
SyncUser.sync()
T.eq(#dbLog, 1, "Model.sync: executes 1 SQL query")
T.match(dbLog[1].sql, "CREATE TABLE IF NOT EXISTS `sync_users`", "Model.sync: runs CREATE TABLE")

-- Test ORM.migrate() and ORM.rollback()
reset()
mockResults[1] = {} -- ensureTrackingTable (CREATE TABLE)
mockResults[2] = { { COLUMN_NAME = "resource" } } -- resource column already there
mockResults[3] = {} -- tracking rows → none applied

ORM.migrations({
    {
        name = "001_create_items",
        up = function(schema)
            schema:create("items", function(t)
                t:id()
                t:string("name")
                t:integer("quantity")
            end)
        end,
        down = function(schema)
            schema:drop("items")
        end,
    },
})

local migCount = ORM.migrate()
-- Should have run: ensureTrackingTable, getApplied, getCurrentBatch, CREATE TABLE, INSERT migration record
T.eq(migCount, 1, "ORM.migrate: ran 1 migration")
-- Find the CREATE TABLE statement in logs
local foundCreate = false
for _, entry in ipairs(dbLog) do
    if entry.sql:match("CREATE TABLE IF NOT EXISTS `items`") then
        foundCreate = true
        break
    end
end
T.eq(foundCreate, true, "ORM.migrate: executed CREATE TABLE for items")

-- Find the INSERT into tracking table
local foundInsert = false
for _, entry in ipairs(dbLog) do
    if entry.sql:match("INSERT INTO orvex_migrations") then
        foundInsert = true
        break
    end
end
T.eq(foundInsert, true, "ORM.migrate: recorded migration in tracking table")

-- Test TableBuilder column types
local tb = MigrationLib.TableBuilder.new()
tb:float("price")
tb:double("coordinates")
tb:text("description")
tb:bigInteger("big_num")
tb:datetime("event_date")
tb:primaryString("code", 30)

T.eq(#tb._columns, 6, "TableBuilder: all 6 columns created")
T.eq(tb._columns[1].type, "float", "TableBuilder: float column")
T.eq(tb._columns[2].type, "double", "TableBuilder: double column")
T.eq(tb._columns[3].type, "text", "TableBuilder: text column")
T.eq(tb._columns[4].type, "bigInteger", "TableBuilder: bigInteger column")
T.eq(tb._columns[5].type, "datetime", "TableBuilder: datetime column")
T.eq(tb._columns[6].length, 30, "TableBuilder: primaryString with length")
T.eq(tb._columns[6].primary, true, "TableBuilder: primaryString is primary")

-- Test TableBuilder new column types
local tb2 = MigrationLib.TableBuilder.new()
tb2:enum("status", {"active", "banned", "suspended"})
tb2:softDeletes()
tb2:timestamps()
tb2:unique("email")
tb2:index({"job", "money"})
tb2:foreignKey("owner_id", "users", "identifier", { onDelete = "SET NULL" })

T.eq(tb2._columns[1].type, "enum", "TableBuilder: enum column")
T.eq(tb2._columns[1].enumValues[1], "active", "TableBuilder: enum values")
T.eq(tb2._columns[2].name, "deleted_at", "TableBuilder: softDeletes")
T.eq(tb2._columns[3].name, "created_at", "TableBuilder: timestamps created_at")
T.eq(tb2._columns[4].name, "updated_at", "TableBuilder: timestamps updated_at")
T.eq(#tb2._indexes, 2, "TableBuilder: 2 indexes")
T.eq(tb2._indexes[1].unique, true, "TableBuilder: unique index")
T.eq(tb2._indexes[2].unique, false, "TableBuilder: non-unique index")
T.eq(#tb2._foreignKeys, 1, "TableBuilder: 1 foreign key")
T.eq(tb2._foreignKeys[1].refTable, "users", "TableBuilder: FK references users")

-- Test SchemaBuilder with indexes and foreign keys
local sb5 = MigrationLib.SchemaBuilder.new()
sb5:create("orders", function(t)
    t:id()
    t:string("user_id", 60)
    t:integer("total")
    t:unique("user_id")
    t:index("total")
    t:foreignKey("user_id", "users", "identifier")
end)
local stmts5 = sb5:toSQL()
T.match(stmts5[1], "UNIQUE KEY", "SchemaBuilder: UNIQUE KEY in CREATE TABLE")
T.match(stmts5[1], "FOREIGN KEY", "SchemaBuilder: FOREIGN KEY in CREATE TABLE")
T.match(stmts5[1], "REFERENCES `users`", "SchemaBuilder: FK REFERENCES")

-- ─── Test: SchemaBuilder multiple create() ──────────────────────────

T.section("SchemaBuilder multiple create()")

do
    local sb = MigrationLib.SchemaBuilder.new()
    sb:create("table_alpha", function(t)
        t:id()
        t:string("name")
    end)
    sb:create("table_beta", function(t)
        t:id()
        t:integer("score")
    end)
    local stmts = sb:toSQL()
    T.eq(#stmts, 2, "multi-create: generates 2 statements")
    T.match(stmts[1], "table_alpha", "multi-create: first statement is table_alpha")
    T.match(stmts[2], "table_beta", "multi-create: second statement is table_beta")
    T.match(stmts[1], "CREATE TABLE", "multi-create: first is CREATE TABLE")
    T.match(stmts[2], "CREATE TABLE", "multi-create: second is CREATE TABLE")
    T.match(stmts[1], "`name`", "multi-create: first has name column")
    T.match(stmts[2], "`score`", "multi-create: second has score column")
end

-- ─── Test: sync() with timestamps ────────────────────────────────────

T.section("sync() with timestamps")

do
    reset()
    local TsModel = ORM.model("ts_users", {
        id   = "number",
        name = "string",
    }, { timestamps = true })

    TsModel.sync()
    local syncSQL = dbLog[1].sql
    T.match(syncSQL, "CREATE TABLE", "sync timestamps: generates CREATE TABLE")
    T.match(syncSQL, "created_at", "sync timestamps: includes created_at")
    T.match(syncSQL, "updated_at", "sync timestamps: includes updated_at")
    T.match(syncSQL, "ts_users", "sync timestamps: correct table name")
end

-- ─── Test: sync() with softDelete ────────────────────────────────────

T.section("sync() with softDelete")

do
    reset()
    local SdModel = ORM.model("sd_users", {
        id   = "number",
        name = "string",
    }, { softDelete = true })

    SdModel.sync()
    local syncSQL = dbLog[1].sql
    T.match(syncSQL, "CREATE TABLE", "sync softDelete: generates CREATE TABLE")
    T.match(syncSQL, "deleted_at", "sync softDelete: includes deleted_at")
    T.match(syncSQL, "sd_users", "sync softDelete: correct table name")
end

-- ─── Test: sync() with both timestamps and softDelete ────────────────

T.section("sync() with timestamps + softDelete")

do
    reset()
    local BothModel = ORM.model("both_users", {
        id   = "number",
        name = "string",
    }, { timestamps = true, softDelete = true })

    BothModel.sync()
    local syncSQL = dbLog[1].sql
    T.match(syncSQL, "created_at", "sync both: includes created_at")
    T.match(syncSQL, "updated_at", "sync both: includes updated_at")
    T.match(syncSQL, "deleted_at", "sync both: includes deleted_at")
end

T.section("Migration identifier security")

local invalidTableOk = pcall(function()
    ORM.schema():create("users`; DROP TABLE users; --", function(t) t:id() end)
end)
T.eq(invalidTableOk, false, "migration rejects unsafe table names")

local invalidColumnOk = pcall(function()
    ORM.schema():create("safe_table", function(t) t:string("name`; DROP TABLE users; --") end)
end)
T.eq(invalidColumnOk, false, "migration rejects unsafe column names")

local invalidIndexOk = pcall(function()
    ORM.schema():create("safe_table", function(t)
        t:string("name")
        t:index("name", "idx`; DROP TABLE users; --")
    end)
end)
T.eq(invalidIndexOk, false, "migration rejects unsafe index names")

local invalidLengthOk = pcall(function()
    ORM.schema():create("safe_table", function(t) t:string("name", -1) end)
end)
T.eq(invalidLengthOk, false, "migration rejects invalid VARCHAR lengths")

-- ─── ORM.migrations takes a list ─────────────────────────────────────

T.section("ORM.migrations refuses what is not a list of migrations")

do
    local function migration(name)
        return { name = name, up = function() end, down = function() end }
    end
    T.raises(function() ORM.migrations({ migration("res_hole_1"), nil, migration("res_hole_3") }) end,
        "a list with a nil hole is refused", "nil hole")
    T.raises(function() ORM.migrations(migration("res_single")) end,
        "a single migration passed instead of a list is refused", "array of migrations")
    T.raises(function() ORM.migrations(nil) end, "nil is refused", "array of migrations")
    T.check(pcall(ORM.migrations, {}), "an empty list is still accepted")

    -- Nothing of the refused lists was registered: only 001_create_items, already applied.
    reset()
    mockResults[1] = {}
    mockResults[2] = { { COLUMN_NAME = "resource" } }
    mockResults[3] = { { COLUMN_NAME = "finished" } }
    mockResults[4] = { { id = 1, name = "001_create_items", batch = 1, resource = "" } }
    T.eq(ORM.migrate(), 0, "a refused list registers none of its migrations")
end

-- ─── Lists with a nil hole in a table definition ─────────────────────

T.section("TableBuilder refuses lists with a nil hole")

T.raises(function()
    ORM.schema():create("holes", function(t) t:enum("job", { "police", nil, "ems" }) end)
end, "enum values with a nil hole are refused", "nil hole")
T.raises(function()
    ORM.schema():create("holes", function(t)
        t:string("a")
        t:string("b")
        t:unique({ "a", nil, "b" }, "uq_holes_ab")
    end)
end, "named unique columns with a nil hole are refused", "nil hole")
T.raises(function()
    ORM.schema():table("holes", function(t) t:index({ "a", nil, "b" }) end)
end, "index columns with a nil hole are refused with an [OrvexORM] error", "nil hole")
do
    local stmts = ORM.schema()
    stmts:create("dense", function(t)
        t:id()
        t:enum("job", { "police", "ems" })
        t:string("a")
        t:unique("a")
        t:index({ "a", "job" })
    end)
    local sql = stmts:toSQL()[1]
    T.match(sql, "ENUM%('police', 'ems'%)", "dense enum values are kept")
    T.match(sql, "UNIQUE KEY `uq_a` %(`a`%)", "a single column passed as a string still makes an index")
end

-- ─── Option tables and callbacks of the schema builder ───────────────

T.section("Schema builder options and callbacks are checked")

T.raises(function() ORM.schema():create("opts", function(t) t:string("a", 255, 42) end) end,
    "t:string refuses opts that are not a table", "[OrvexORM]")
T.raises(function() ORM.schema():create("opts", function(t) t:integer("a", 42) end) end,
    "t:integer refuses opts that are not a table", "[OrvexORM]")
T.raises(function() ORM.schema():create("opts", function(t) t:bigInteger("a", true) end) end,
    "t:bigInteger refuses opts = true", "[OrvexORM]")
T.raises(function() ORM.schema():create("opts", function(t) t:index("a", nil, 42) end) end,
    "t:index refuses opts that are not a table", "[OrvexORM]")
T.raises(function() ORM.schema():create("opts", function(t) t:foreignKey("a", "users", "id", 42) end) end,
    "t:foreignKey refuses opts that are not a table", "[OrvexORM]")
T.raises(function()
    ORM.schema():create("opts", function(t) t:foreignKey("a", "users", "id", { onDelete = 5 }) end)
end, "t:foreignKey refuses an onDelete that is not a string", "[OrvexORM]")
T.raises(function()
    ORM.schema():create("opts", function(t) t:foreignKey("a", "users", "id", { onUpdate = true }) end)
end, "t:foreignKey refuses an onUpdate that is not a string", "[OrvexORM]")
do
    local sb = ORM.schema()
    sb:create("opts", function(t)
        t:integer("a", false)
        t:bigInteger("b", nil)
        t:foreignKey("a", "users", "id", false)
        t:foreignKey("b", "users", "id", { onDelete = false })
    end)
    local sql = sb:toSQL()[1]
    T.match(sql, "ON DELETE CASCADE ON UPDATE CASCADE", "opts = false and onDelete = false keep the CASCADE defaults")
end

T.raises(function() ORM.schema():create("cb", nil) end, "schema:create without a callback is refused",
    "must be a function")
T.raises(function() ORM.schema():table("cb", 42) end, "schema:table with a number callback is refused",
    "must be a function")
do
    local sb = ORM.schema()
    sb:create("cb", setmetatable({}, { __call = function(_, t) t:id() end }))
    T.match(sb:toSQL()[1], "CREATE TABLE IF NOT EXISTS `cb`", "schema:create takes a callable table")
end

T.finish()
