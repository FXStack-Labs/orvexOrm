-- tests/test_migration.lua
-- Run: sh scripts/lua-tests.sh tests/test_migration.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Migration = require("core.migration")

local passed, failed = 0, 0

local function check(condition, message)
    if condition then
        passed = passed + 1
        print("  ✓ " .. message)
    else
        failed = failed + 1
        print("  ✗ " .. message)
    end
end

local function contains(str, fragment)
    return type(str) == "string" and str:find(fragment, 1, true) ~= nil
end

local function indexOf(statements, fragment)
    for i, sql in ipairs(statements) do
        if contains(sql, fragment) then return i end
    end
    return nil
end

local function toSQL(build)
    local sb = Migration.SchemaBuilder.new()
    build(sb)
    return sb:toSQL()
end

-- Shared fake database: one in-memory `orvex_migrations` table that several
-- callers (resources) reach through their own adapter, like a real server.
---@param opts? { legacyRows?: { name: string, batch: number }[], failOn?: string, nilOn?: string }
local function sharedDatabase(opts)
    opts = opts or {}
    local db = {
        log = {},
        rows = {},
        nextId = 1,
        hasTable = opts.legacyRows ~= nil,
        hasResourceColumn = opts.legacyRows == nil,
        hasFinishedColumn = opts.legacyRows == nil,
    }
    for _, row in ipairs(opts.legacyRows or {}) do
        db.rows[#db.rows + 1] = { id = db.nextId, name = row.name, batch = row.batch }
        db.nextId = db.nextId + 1
    end

    local function copyRows()
        local out = {}
        for i, row in ipairs(db.rows) do
            out[i] = { id = row.id, name = row.name, batch = row.batch, resource = row.resource,
                finished = row.finished }
        end
        return out
    end

    local function findRow(name)
        for i, row in ipairs(db.rows) do
            if row.name == name then return i, row end
        end
    end

    local function execute(sql, params)
        if sql:find("information_schema", 1, true) then
            if contains(sql, "'finished'") then return db.hasFinishedColumn and { { COLUMN_NAME = "finished" } } or {} end
            return db.hasResourceColumn and { { COLUMN_NAME = "resource" } } or {}
        end
        if sql:match("^SELECT id, name, batch, resource, finished FROM orvex_migrations") then return copyRows() end
        return {}
    end

    local function scalar(sql, params)
        if opts.failOn and contains(sql, opts.failOn) then error("driver: syntax error near " .. opts.failOn) end
        if opts.nilOn and contains(sql, opts.nilOn) then return nil end
        if sql:match("^CREATE TABLE IF NOT EXISTS `orvex_migrations`") then
            if not db.hasTable then
                db.hasTable = true
                db.hasResourceColumn = contains(sql, "`resource`")
            end
            return 0
        end
        if sql:match("^ALTER TABLE `orvex_migrations` ADD COLUMN `resource`") then
            if db.hasResourceColumn then error("Duplicate column name 'resource'") end
            db.hasResourceColumn = true
            for _, row in ipairs(db.rows) do row.resource = "" end
            return 0
        end
        if sql:match("^ALTER TABLE `orvex_migrations` ADD COLUMN `finished`") then
            if db.hasFinishedColumn then error("Duplicate column name 'finished'") end
            db.hasFinishedColumn = true
            for _, row in ipairs(db.rows) do row.finished = 1 end
            return 0
        end
        if sql:match("^UPDATE orvex_migrations SET finished") then
            local _, row = findRow(params[1])
            if not row or row.resource ~= params[2] then return 0 end
            row.finished = 1
            return 1
        end
        if sql:match("^INSERT INTO orvex_migrations") then
            if findRow(params[1]) then error("Duplicate entry for key 'name'") end
            db.rows[#db.rows + 1] = { id = db.nextId, name = params[1], batch = params[2], resource = params[3],
                finished = 0 }
            db.nextId = db.nextId + 1
            return db.nextId - 1
        end
        if sql:match("^DELETE FROM orvex_migrations") then
            local index, row = findRow(params[1])
            if not index or row.resource ~= params[2] then return 0 end
            table.remove(db.rows, index)
            return 1
        end
        return 1
    end

    --- Adapter for one caller; every call is logged in the shared log.
    function db:adapter()
        return {
            execute = function(_, sql, params)
                db.log[#db.log + 1] = { sql = sql, params = params }
                return execute(sql, params)
            end,
            scalar = function(_, sql, params)
                db.log[#db.log + 1] = { sql = sql, params = params }
                return scalar(sql, params)
            end,
        }
    end

    function db:row(name)
        local _, row = findRow(name)
        return row
    end

    function db:recorded(name) return self:row(name) ~= nil end

    function db:indexOf(fragment)
        for i, entry in ipairs(self.log) do
            if contains(entry.sql, fragment) then return i end
        end
        return nil
    end

    function db:ran(fragment) return self:indexOf(fragment) ~= nil end

    function db:count(fragment)
        local n = 0
        for _, entry in ipairs(self.log) do
            if contains(entry.sql, fragment) then n = n + 1 end
        end
        return n
    end

    return db
end

-- Compatibility shim for the single-caller tests below.
local function fakeAdapter(opts)
    local db = sharedDatabase(opts)
    local adapter = db:adapter()
    adapter.db = db
    function adapter:recorded(name) return db:recorded(name) end
    function adapter:ran(fragment) return db:ran(fragment) end
    return adapter
end

--- Seeds already-applied migrations in a resource-aware table.
local function seed(db, rows)
    for _, row in ipairs(rows) do
        db.hasTable = true
        db.rows[#db.rows + 1] = { id = db.nextId, name = row.name, batch = row.batch, resource = row.resource or "" }
        db.nextId = db.nextId + 1
    end
end

--- A separate copy of the module, as every FiveM resource loads its own.
local function loadMigrationInstance()
    package.loaded["core.migration"] = nil
    local instance = require("core.migration")
    package.loaded["core.migration"] = Migration
    return instance
end

local function createTableMigration(name, tableName)
    return {
        name = name,
        up = function(schema) schema:create(tableName, function(t) t:id() end) end,
        down = function(schema) schema:drop(tableName) end,
    }
end

-- ─── #9: SchemaBuilder keeps call order ─────────────────────────────

print("\n== SchemaBuilder: statements in call order ==")

do
    local stmts = toSQL(function(sb)
        sb:dropIfExists("users")
        sb:create("users", function(t) t:id() end)
    end)
    check(#stmts == 2, "dropIfExists + create: 2 statements")
    check(contains(stmts[1], "DROP TABLE IF EXISTS `users`"), "dropIfExists runs first")
    check(contains(stmts[2], "CREATE TABLE IF NOT EXISTS `users`"), "create runs second")
end

do
    local stmts = toSQL(function(sb)
        sb:create("users", function(t) t:id() end)
        sb:raw("INSERT INTO users VALUES (1)")
        sb:drop("legacy")
    end)
    check(contains(stmts[1], "CREATE TABLE"), "create / raw / drop: create first")
    check(contains(stmts[2], "INSERT INTO users"), "create / raw / drop: raw second")
    check(contains(stmts[3], "DROP TABLE `legacy`"), "create / raw / drop: drop third")
end

print("\n== SchemaBuilder: table() appends instead of overwriting ==")

do
    local stmts = toSQL(function(sb)
        sb:table("users", function(t) t:string("a") end)
        sb:table("posts", function(t) t:string("b") end)
    end)
    local usersAt = indexOf(stmts, "ALTER TABLE `users` ADD COLUMN `a`")
    local postsAt = indexOf(stmts, "ALTER TABLE `posts` ADD COLUMN `b`")
    check(usersAt ~= nil, "first table() call kept")
    check(postsAt ~= nil, "second table() call kept")
    check(usersAt and postsAt and usersAt < postsAt, "table() calls keep call order")
end

do
    local stmts = toSQL(function(sb)
        sb:create("users", function(t) t:id() end)
        sb:table("users", function(t) t:string("email") end)
    end)
    check(#stmts == 2, "create + table in the same migration: 2 statements")
    check(contains(stmts[2], "ALTER TABLE `users` ADD COLUMN `email`"), "ADD COLUMN not skipped when create() is also used")
end

do
    local sb = Migration.SchemaBuilder.new()
    sb:drop("a")
    local first = sb:toSQL()
    first[#first + 1] = "tampered"
    check(#sb:toSQL() == 1, "toSQL returns a copy (caller mutations do not leak)")
end

print("\n== SchemaBuilder: index and foreign keys inside table() ==")

do
    local stmts = toSQL(function(sb)
        sb:table("users", function(t)
            t:integer("team_id")
            t:index("b")
            t:unique({ "email", "server" })
            t:foreignKey("team_id", "teams", "id", { onDelete = "set null" })
        end)
    end)
    check(indexOf(stmts, "ALTER TABLE `users` ADD INDEX `idx_b` (`b`)") ~= nil, "index() emits ADD INDEX")
    check(indexOf(stmts, "ALTER TABLE `users` ADD UNIQUE INDEX `uq_email_server` (`email`, `server`)") ~= nil, "unique() emits ADD UNIQUE INDEX")
    check(indexOf(stmts,
        "ALTER TABLE `users` ADD CONSTRAINT `fk_users_team_id` FOREIGN KEY (`team_id`) REFERENCES `teams` (`id`) ON DELETE SET NULL ON UPDATE CASCADE"
    ) ~= nil, "foreignKey() emits ADD CONSTRAINT")
    local addAt = indexOf(stmts, "ADD COLUMN `team_id`")
    local fkAt = indexOf(stmts, "ADD CONSTRAINT")
    check(addAt and fkAt and addAt < fkAt, "foreign key added after its column")
end

do
    local stmts = toSQL(function(sb)
        sb:table("logs", function(t) t:id() end)
    end)
    check(contains(stmts[1], "ADD COLUMN `id` INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY"),
        "id() inside table() is added as PRIMARY KEY")
end

-- ─── #13: sync() without a declared primary key ─────────────────────

print("\n== generateCreateSQL: missing primary key ==")

do
    local sql = (Migration.generateCreateSQL("things", { name = "string" }, "id"))[1]
    check(contains(sql, "`id` INT UNSIGNED NOT NULL AUTO_INCREMENT"), "missing PK column is injected as auto-increment")
    check(contains(sql, "PRIMARY KEY (`id`)"), "PRIMARY KEY still declared")
    check(sql:find("`id`", 1, true) < sql:find("`name`", 1, true), "injected PK is the first column")
end

do
    local sql = (Migration.generateCreateSQL("users", { identifier = "string", money = "number" }, "identifier"))[1]
    local _, occurrences = sql:gsub("`identifier`", "")
    check(occurrences == 2, "declared PK is not injected twice (column + PRIMARY KEY)")
    check(not contains(sql, "AUTO_INCREMENT"), "declared string PK is left untouched")
end

do
    local adapter = fakeAdapter()
    Migration.sync("things", { name = "string" }, "id", adapter)
    check(contains(adapter.db.log[1].sql, "`id` INT UNSIGNED NOT NULL AUTO_INCREMENT"), "sync() sends the injected PK")
end

-- ─── String literals escape backslashes ─────────────────────────────
-- MySQL treats `\` as an escape in string literals: doubling quotes alone
-- lets a value ending in a backslash close the literal.

print("\n== DDL string literals ==")

do
    local sql = (Migration.generateCreateSQL("things", {
        id = "number",
        label = { type = "string", default = [[x\' , evil INT -- ]] },
    }, "id"))[1]
    check(contains(sql, [[DEFAULT 'x\\'' , evil INT -- ']]), "default escapes backslash then quote")
end

do
    local sql = toSQL(function(sb)
        sb:create("things", function(t) t:enum("kind", { [[a\]], "b'c" }) end)
    end)[1]
    check(contains(sql, [[ENUM('a\\', 'b''c')]]), "enum values escape backslashes and quotes")
end

-- ─── #38: migrate() / rollback() surface failures ───────────────────

print("\n== migrate: success ==")

do
    local adapter = fakeAdapter()
    local count = Migration.migrate({
        createTableMigration("001_a", "a"),
        createTableMigration("002_b", "b"),
    }, adapter)
    check(count == 2, "returns the number of applied migrations")
    check(adapter:recorded("001_a") and adapter:recorded("002_b"), "records every applied migration")
end

do
    local adapter = fakeAdapter()
    seed(adapter.db, { { name = "001_a", batch = 1 } })
    local count = Migration.migrate({
        createTableMigration("001_a", "a"),
        createTableMigration("002_b", "b"),
    }, adapter)
    check(count == 1, "skips migrations already applied")
    check(adapter.db:count("INSERT INTO orvex_migrations") == 1, "does not re-record an applied migration")
end

print("\n== migrate: failing statement ==")

do
    local adapter = fakeAdapter({ failOn = "`b`" })
    local ok, err = pcall(Migration.migrate, {
        createTableMigration("001_a", "a"),
        createTableMigration("002_b", "b"),
        createTableMigration("003_c", "c"),
    }, adapter)
    check(not ok, "raises when a statement fails")
    check(contains(tostring(err), "002_b"), "error names the failed migration")
    check(contains(tostring(err), "syntax error"), "error carries the driver message")
    check(contains(tostring(err), "1 migration(s) applied"), "error reports how many migrations were applied")
    check(adapter:recorded("001_a"), "previous migration stays recorded")
    check(not adapter:recorded("002_b"), "failed migration is NOT recorded")
    check(not adapter:ran("`c`"), "stops at the first failure")
end

do
    local adapter = fakeAdapter({ nilOn = "`b`" })
    local ok, err = pcall(Migration.migrate, { createTableMigration("002_b", "b") }, adapter)
    check(not ok, "raises when the driver returns no result (silent error)")
    check(contains(tostring(err), "002_b"), "silent error names the migration")
    check(not adapter:recorded("002_b"), "silently failed migration is NOT recorded")
end

do
    local adapter = fakeAdapter()
    local ok, err = pcall(Migration.migrate, {
        { name = "001_bad", up = function() error("boom in up") end, down = function() end },
    }, adapter)
    check(not ok, "raises when up() itself errors")
    check(contains(tostring(err), "boom in up"), "up() error message is surfaced")
    check(not adapter:recorded("001_bad"), "migration whose up() errors is NOT recorded")
end

print("\n== rollback: failing statement ==")

do
    local adapter = fakeAdapter({ failOn = "DROP TABLE `a`" })
    seed(adapter.db, { { name = "001_a", batch = 1 }, { name = "002_b", batch = 1 } })
    local ok, err = pcall(Migration.rollback, {
        createTableMigration("001_a", "a"),
        createTableMigration("002_b", "b"),
    }, adapter)
    check(not ok, "rollback raises when down() fails")
    check(contains(tostring(err), "001_a"), "rollback error names the migration")
    check(adapter:ran("DELETE FROM orvex_migrations") and true, "successful rollback still un-recorded")
    local deletedA = false
    for _, entry in ipairs(adapter.db.log) do
        if entry.sql:match("^DELETE FROM orvex_migrations") and entry.params[1] == "001_a" then deletedA = true end
    end
    check(not deletedA, "failed rollback keeps the migration recorded")
end

do
    local adapter = fakeAdapter()
    seed(adapter.db, { { name = "001_a", batch = 1 }, { name = "002_b", batch = 1 } })
    local count = Migration.rollback({
        createTableMigration("001_a", "a"),
        createTableMigration("002_b", "b"),
    }, adapter)
    check(count == 2, "rollback returns the number of rolled back migrations")
end

-- ─── A nil in the list (a migration file not loaded) ────────────────
-- ipairs stops at the first nil: the migrations after it would be skipped without a word.

print("\n== migration list with a nil hole ==")

do
    local holed = { createTableMigration("001_a", "a"), nil, createTableMigration("003_c", "c") }
    local adapter = fakeAdapter()
    local ok, err = pcall(Migration.migrate, holed, adapter)
    check(not ok and contains(tostring(err), "nil hole"), "migrate refuses a list with a nil hole: " .. tostring(err))
    check(#adapter.db.log == 0, "migrate raises before any query when the list has a nil hole")

    ok, err = pcall(Migration.migrate, { nil, createTableMigration("002_b", "b") }, fakeAdapter())
    check(not ok and contains(tostring(err), "nil hole"), "migrate refuses a list whose first migration is nil")

    local db = sharedDatabase()
    seed(db, { { name = "001_a", batch = 1, resource = "res_a" }, { name = "003_c", batch = 1, resource = "res_a" } })
    ok, err = pcall(Migration.rollback, holed, db:adapter(), "res_a")
    check(not ok and contains(tostring(err), "nil hole"), "rollback refuses a list with a nil hole: " .. tostring(err))
    check(#db.log == 0, "rollback raises before any query when the list has a nil hole")
    check(db:recorded("001_a") and db:recorded("003_c"), "rollback of a list with a nil hole keeps every row")

    check(Migration.migrate({ createTableMigration("001_a", "a") }, fakeAdapter()) == 1,
        "a dense list still migrates")
end

-- ─── Rollback scope: one caller never undoes another's migrations ───

print("\n== two resources sharing orvex_migrations ==")

do
    local db = sharedDatabase()
    local shops, bank = loadMigrationInstance(), loadMigrationInstance()
    local shopsList = { createTableMigration("a_create_shops", "shops") }
    local bankList = { createTableMigration("b_create_bank", "bank") }

    shops.migrate(shopsList, db:adapter(), "res_shops")
    bank.migrate(bankList, db:adapter(), "res_bank")
    check(db:row("a_create_shops").resource == "res_shops", "migrate records the caller's resource")
    check(db:row("a_create_shops").batch ~= db:row("b_create_bank").batch, "two migrate() calls get distinct batches")

    local count = shops.rollback(shopsList, db:adapter(), "res_shops")
    check(count == 1, "rollback counts the caller's own migration")
    check(db:ran("DROP TABLE `shops`"), "rollback runs the caller's down, not the newest global batch")
    check(not db:ran("DROP TABLE `bank`"), "rollback never runs another resource's down")
    check(not db:recorded("a_create_shops"), "caller's tracking row is deleted")
    check(db:recorded("b_create_bank"), "other resource's tracking row is kept")

    check(bank.migrate(bankList, db:adapter(), "res_bank") == 0, "other resource does not re-run its up afterwards")
    check(bank.rollback(bankList, db:adapter(), "res_bank") == 1, "other resource can still roll back its own batch")
    check(not db:recorded("b_create_bank"), "other resource's rollback deletes its own row")
end

do
    local db = sharedDatabase()
    local mig = loadMigrationInstance()
    mig.migrate({ createTableMigration("001_a", "a") }, db:adapter(), "res_a")
    check(mig.rollback({ createTableMigration("009_z", "z") }, db:adapter(), "res_b") == 0,
        "rollback with nothing of the caller's recorded returns 0")
    check(db:recorded("001_a"), "rollback with nothing of the caller's recorded deletes nothing")
    check(not db:ran("DELETE FROM orvex_migrations"), "no DELETE is sent when nothing belongs to the caller")
end

do
    local db = sharedDatabase()
    local mig = loadMigrationInstance()
    mig.migrate({ createTableMigration("001_a", "a"), createTableMigration("002_b", "b") }, db:adapter(), "res_a")
    local count = mig.rollback({ createTableMigration("002_b", "b") }, db:adapter(), "res_a")
    check(count == 1, "rollback counts only migrations whose down ran")
    check(db:recorded("001_a"), "rollback keeps rows whose name is not in the caller's list")
    check(not db:ran("DROP TABLE `a`"), "a migration missing from the list is not rolled back")
end

print("\n== migration names already recorded by another resource ==")

do
    local db = sharedDatabase()
    local a, c = loadMigrationInstance(), loadMigrationInstance()
    a.migrate({ createTableMigration("create_users", "a_users") }, db:adapter(), "res_a")
    local ok, err = pcall(c.migrate, {
        createTableMigration("c_first", "c_first"),
        createTableMigration("create_users", "c_users"),
    }, db:adapter(), "res_c")
    check(not ok, "a name recorded by another resource is rejected, not silently skipped")
    check(contains(tostring(err), "create_users") and contains(tostring(err), "res_a"),
        "conflict error names the migration and the owning resource")
    check(not db:ran("`c_first`") and not db:ran("`c_users`"), "no migration runs when the list has a conflict")
    check(db:row("create_users").resource == "res_a", "the owner's tracking row is untouched")
end

print("\n== legacy orvex_migrations without a resource column ==")

do
    local db = sharedDatabase({ legacyRows = { { name = "001_a", batch = 1 } } })
    local mig = loadMigrationInstance()
    local list = { createTableMigration("001_a", "a"), createTableMigration("002_b", "b") }
    local count = mig.migrate(list, db:adapter(), "res_a")
    check(db:count("ADD COLUMN `resource`") == 1, "missing resource column is added")
    check(db:row("001_a").resource == "", "legacy rows keep an empty resource")
    check(count == 1 and not db:ran("CREATE TABLE IF NOT EXISTS `a`"), "legacy row still counts as applied")
    check(db:row("002_b").resource == "res_a", "new row records the resource")

    mig.migrate(list, db:adapter(), "res_a")
    check(db:count("ADD COLUMN `resource`") == 1, "resource column is added only once")

    check(mig.rollback(list, db:adapter(), "res_a") == 1 and db:recorded("001_a"), "rollback undoes the newest batch first")
    check(mig.rollback(list, db:adapter(), "res_a") == 1 and not db:recorded("001_a"),
        "legacy row is rolled back by a caller that lists it")
end

do
    local db = sharedDatabase({ legacyRows = { { name = "001_a", batch = 1 } } })
    local mig = loadMigrationInstance()
    check(mig.rollback({ createTableMigration("009_z", "z") }, db:adapter(), "res_x") == 0 and db:recorded("001_a"),
        "legacy row is not rolled back by a caller that does not list it")
end

do
    local db = sharedDatabase()
    Migration.migrate({ createTableMigration("001_a", "a") }, db:adapter(), "res_a")
    check(not db:ran("ADD COLUMN `resource`"), "a fresh tracking table already has the resource column")
end

print("\n== a migration started and never finished ==")

do
    local db = sharedDatabase({ legacyRows = { { name = "001_a", batch = 1 } } })
    local list = { createTableMigration("001_a", "a"), createTableMigration("002_b", "b") }
    check(Migration.migrate(list, db:adapter(), "res_a") == 1, "rows of an older version count as finished")
    check(db:count("ADD COLUMN `finished`") == 1, "the missing finished column is added")
    check(db:row("001_a").finished == 1, "the existing row is marked finished")
    check(db:row("002_b").finished == 1, "a migration is marked finished once its up ran")

    -- The server stopped during the up of 002_b.
    db:row("002_b").finished = 0
    local before = #db.log
    list[3] = createTableMigration("003_c", "c")
    local ok, err = pcall(Migration.migrate, list, db:adapter(), "res_a")
    check(not ok, "migrate raises on a migration that never finished")
    check(contains(tostring(err), "002_b") and contains(tostring(err), "never finished"),
        "the error names the migration: " .. tostring(err))
    check(contains(tostring(err), "SET finished = 1") and contains(tostring(err), "delete its row"),
        "the error tells how to go on")
    check(not db:ran("CREATE TABLE IF NOT EXISTS `c`"), "the following migrations are not run")
    check(#db.log > before, "the check reads the database")

    ok, err = pcall(Migration.rollback, list, db:adapter(), "res_a")
    check(not ok and contains(tostring(err), "never finished"), "rollback refuses it too: " .. tostring(err))
    check(not db:ran("DROP TABLE `b`"), "its down does not run")
    check(Migration.getApplied(db:adapter())["002_b"] == nil, "getApplied leaves it out")
    check(Migration.getApplied(db:adapter())["001_a"] == true, "getApplied keeps the finished ones")

    db:row("002_b").finished = false
    check(not pcall(Migration.migrate, list, db:adapter(), "res_a"), "a PostgreSQL boolean is read too")
    db:row("002_b").finished = true
    check(Migration.migrate(list, db:adapter(), "res_a") == 1, "marked by hand, the list goes on")
end

do
    local db = sharedDatabase({ failOn = "UPDATE orvex_migrations SET finished" })
    local ok, err = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, db:adapter(), "res_a")
    check(not ok and contains(tostring(err), "was applied but could not be marked as finished"),
        "a lost mark is reported as such: " .. tostring(err))
    check(db:count("UPDATE orvex_migrations SET finished") == 2, "the mark is tried twice")
    check(db:recorded("001_a"), "the row is kept: up is not run again")
end

print("\n== resource name defaults to GetCurrentResourceName() ==")

do
    local db = sharedDatabase()
    GetCurrentResourceName = function() return "res_current" end
    Migration.migrate({ createTableMigration("001_a", "a") }, db:adapter())
    GetCurrentResourceName = nil
    check(db:row("001_a").resource == "res_current", "migrate() without a resource uses the current resource")
    check(Migration.rollback({ createTableMigration("001_a", "a") }, db:adapter()) == 0,
        "outside FiveM the fallback resource does not own another resource's rows")
end

print("\n== tracking writes are checked ==")

do
    local db = sharedDatabase({ nilOn = "INSERT INTO orvex_migrations" })
    local ok, err = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, db:adapter(), "res_a")
    check(not ok, "migrate raises when the tracking INSERT returns no result")
    check(contains(tostring(err), "001_a") and contains(tostring(err), "record"),
        "unrecorded migration error names the migration")
end

do
    local db = sharedDatabase({ nilOn = "DELETE FROM orvex_migrations" })
    seed(db, { { name = "001_a", batch = 1, resource = "res_a" } })
    local ok, err = pcall(Migration.rollback, { createTableMigration("001_a", "a") }, db:adapter(), "res_a")
    check(not ok, "rollback raises when the tracking DELETE returns no result")
    check(contains(tostring(err), "001_a"), "undeleted tracking row error names the migration")
end

do
    local db = sharedDatabase({ nilOn = "CREATE TABLE IF NOT EXISTS `orvex_migrations`" })
    local ok = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, db:adapter(), "res_a")
    check(not ok, "migrate raises when the tracking table cannot be created")
end

-- ─── Writes that time out but may still complete on the server ──────
-- The driver raises QUERY_TIMEOUT while the server can still finish the query.

local function timedOut(sql)
    return require("database.driver").newError("QUERY_TIMEOUT", "query timed out after 100 ms: " .. sql)
end

--- Adapter whose scalar runs the query, then raises a timeout for `fragment`.
local function timingOutAdapter(db, fragment, runsAnyway)
    local adapter = db:adapter()
    local scalar = adapter.scalar
    adapter.scalar = function(self, sql, params)
        if not contains(sql, fragment) then return scalar(self, sql, params) end
        if runsAnyway then scalar(self, sql, params) end
        error(timedOut(sql), 0)
    end
    return adapter
end

print("\n== a reservation that times out but is written ==")

do
    local db = sharedDatabase()
    local upRuns = 0
    local mig = createTableMigration("001_a", "a")
    local up = mig.up
    mig.up = function(schema) upRuns = upRuns + 1; up(schema) end
    local adapter = timingOutAdapter(db, "INSERT INTO orvex_migrations", true)
    local ok, err = pcall(Migration.migrate, { mig, createTableMigration("002_b", "b") }, adapter, "res_a")
    check(not ok, "migrate raises instead of reporting a partial success")
    check(contains(tostring(err), "migration '001_a' is recorded but its run could not be confirmed"),
        "the error says the migration is recorded but unconfirmed: " .. tostring(err))
    check(contains(tostring(err), "delete its tracking row to retry"), "the error tells how to retry")
    check(upRuns == 0, "up does not run on an unconfirmed reservation")
    check(db:recorded("001_a"), "the tracking row is left for a manual check")
    check(not db:recorded("002_b"), "the following migrations are not run")
end

print("\n== a reservation that times out and is not written yet ==")

do
    local db = sharedDatabase()
    local adapter = timingOutAdapter(db, "INSERT INTO orvex_migrations", false)
    local ok, err = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, adapter, "res_a")
    check(not ok, "migrate raises when the reservation times out")
    check(contains(tostring(err), "001_a") and contains(tostring(err), "may still be written"),
        "the error warns that the row may still be written: " .. tostring(err))
    check(contains(tostring(err), "delete it before retrying"),
        "the error tells to delete a late row, whose up never ran: " .. tostring(err))
end

print("\n== a reservation without an answer from the driver ==")

do
    local db = sharedDatabase()
    local adapter = db:adapter()
    local scalar = adapter.scalar
    adapter.scalar = function(self, sql, params)
        if not contains(sql, "INSERT INTO orvex_migrations") then return scalar(self, sql, params) end
        error(require("database.driver").newError("DRIVER_UNRESPONSIVE", "no answer from the driver"), 0)
    end
    local ok, err = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, adapter, "res_a")
    check(not ok, "migrate raises when the reservation gets no answer")
    check(contains(tostring(err), "001_a") and contains(tostring(err), "may still be written"),
        "DRIVER_UNRESPONSIVE: the error warns that the row may still be written: " .. tostring(err))
    check(not db:ran("CREATE TABLE IF NOT EXISTS `a`"), "DRIVER_UNRESPONSIVE: up does not run")
end

print("\n== a reservation whose check read fails ==")

--- Adapter whose reservation INSERT fails with `insertError` (without writing the row),
--- then whose next read of orvex_migrations times out.
local function failingRereadAdapter(db, insertError)
    local adapter = db:adapter()
    local scalar, execute = adapter.scalar, adapter.execute
    local inserted = false
    adapter.scalar = function(self, sql, params)
        if not contains(sql, "INSERT INTO orvex_migrations") then return scalar(self, sql, params) end
        inserted = true
        error(insertError, 0)
    end
    adapter.execute = function(self, sql, params)
        if inserted and contains(sql, "FROM orvex_migrations") then error(timedOut(sql), 0) end
        return execute(self, sql, params)
    end
    return adapter
end

do
    local db = sharedDatabase()
    local adapter = failingRereadAdapter(db, timedOut("INSERT INTO orvex_migrations"))
    local ok, err = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, adapter, "res_a")
    check(not ok, "migrate raises when the reservation and its check read both time out")
    check(contains(tostring(err), "001_a") and contains(tostring(err), "may still be written"),
        "the timed-out reservation is reported, not the error of the check read: " .. tostring(err))
    check(not db:ran("CREATE TABLE IF NOT EXISTS `a`"), "up does not run when the check read fails")
end

do
    local db = sharedDatabase()
    local adapter = failingRereadAdapter(db, "Access denied for INSERT")
    local ok, err = pcall(Migration.migrate, { createTableMigration("001_a", "a") }, adapter, "res_a")
    check(not ok and contains(tostring(err), "Access denied for INSERT"),
        "a failed reservation keeps its own error when the check read fails too: " .. tostring(err))
    check(not contains(tostring(err), "may still be written"), "a plain reservation failure is no timeout")
end

print("\n== an up that times out ==")

do
    local db = sharedDatabase()
    local adapter = timingOutAdapter(db, "ALTER TABLE `players`", false)
    local alter = {
        name = "001_alter",
        up = function(schema) schema:table("players", function(t) t:string("nickname") end) end,
        down = function(schema) schema:table("players", function(t) t:dropColumn("nickname") end) end,
    }
    local ok, err = pcall(Migration.migrate, { alter }, adapter, "res_a")
    check(not ok, "migrate raises when up times out")
    check(contains(tostring(err), "001_alter") and contains(tostring(err), "timed out"),
        "the error names the migration and the timeout: " .. tostring(err))
    check(contains(tostring(err), "check"), "the error asks for a manual check")
    check(db:recorded("001_alter"), "the tracking row is kept, so the next start does not replay up")
    check(not db:ran("DELETE FROM orvex_migrations"), "the reservation is not released")
end

-- ─── columnToSQL DEFAULT values ─────────────────────────────────────

print("\n== columnToSQL DEFAULT ==")

do
    check(contains(Migration.columnToSQL("n", { type = "number", default = 5 }), "DEFAULT 5"), "integer default")
    check(contains(Migration.columnToSQL("n", { type = "number", default = 1.5 }), "DEFAULT 1.5"), "float default")
    check(contains(Migration.columnToSQL("b", { type = "boolean", default = false }), "DEFAULT 0"), "boolean default")
    local spliced = setmetatable({}, { __tostring = function() return "0, evil INT" end })
    local rejected = {
        { spliced, "table with __tostring" },
        { math.huge, "infinity" },
        { -math.huge, "negative infinity" },
        { 0 / 0, "NaN" },
        { print, "function" },
    }
    for _, case in ipairs(rejected) do
        local ok, err = pcall(Migration.columnToSQL, "n", { type = "number", default = case[1] })
        check(not ok and contains(tostring(err), "DEFAULT"), "rejects a " .. case[2] .. " default")
    end
end

-- ─── float field type ───────────────────────────────────────────────
-- "number" stays INT for existing schemas; decimals need their own type.

print("\n== float field type ==")

do
    check(contains(Migration.columnToSQL("price", "float"), "`price` DOUBLE"), "float field is a DOUBLE column")
    check(contains(Migration.columnToSQL("price", { type = "float", default = 1.5 }), "`price` DOUBLE"),
        "float column definition is a DOUBLE column")
    local sql = (Migration.generateCreateSQL("items", { id = "number", price = "float" }, "id"))[1]
    check(contains(sql, "`price` DOUBLE"), "sync() creates float fields as DOUBLE")
    check(contains(sql, "`id` INT"), "number fields stay INT")
end

-- ─── Concurrent migrate() / rollback() run each step once ──────────
-- One in-memory orvex_migrations table reached by several callers. Every
-- adapter call yields first, so callers running as coroutines interleave
-- the way two FiveM threads do on real queries.

do
    --- Error raised by `fn` as a string, or nil.
    local function errorOf(fn)
        local ok, err = pcall(fn)
        if ok then return nil end
        return tostring(err)
    end

    local function eq(actual, expected, message)
        check(actual == expected, ("%s (expected: %s, got: %s)"):format(message, tostring(expected), tostring(actual)))
    end


    ---@param opts? { hasResourceColumn?: boolean, columnAddedConcurrently?: boolean }
    local function concurrentDatabase(opts)
        opts = opts or {}
        local db = { log = {}, rows = {}, nextId = 1, hasTable = true, ran = {} }
        db.hasResourceColumn = opts.hasResourceColumn ~= false

        local function findRow(name)
            for i, row in ipairs(db.rows) do
                if row.name == name then return i, row end
            end
        end

        local function copyRows()
            local out = {}
            for i, row in ipairs(db.rows) do
                out[i] = { id = row.id, name = row.name, batch = row.batch, resource = row.resource,
                finished = row.finished }
            end
            return out
        end

        local function execute(sql)
            if contains(sql, "information_schema") then
                if contains(sql, "'finished'") then return { { COLUMN_NAME = "finished" } } end
                return db.hasResourceColumn and { { COLUMN_NAME = "resource" } } or {}
            end
            if sql:match("^SELECT id, name, batch, resource, finished FROM orvex_migrations") then return copyRows() end
            return {}
        end

        local function updateBatch(params)
            local newBatch, name, resource, oldBatch = params[1], params[2], params[3], params[4]
            local _, row = findRow(name)
            if not row or row.resource ~= resource or row.batch ~= oldBatch then return 0 end
            row.batch = newBatch
            return 1
        end

        local function scalar(sql, params)
            if sql:match("^CREATE TABLE IF NOT EXISTS `orvex_migrations`") then return 0 end
            if sql:match("^ALTER TABLE `orvex_migrations` ADD COLUMN `resource`") then
                if opts.columnAddedConcurrently then db.hasResourceColumn = true end
                if db.hasResourceColumn then error("Duplicate column name 'resource'") end
                db.hasResourceColumn = true
                return 0
            end
            if sql:match("^INSERT INTO orvex_migrations") then
                if findRow(params[1]) then error("Duplicate entry '" .. params[1] .. "' for key 'name'") end
                db.rows[#db.rows + 1] = { id = db.nextId, name = params[1], batch = params[2], resource = params[3],
                finished = 0 }
                db.nextId = db.nextId + 1
                return db.nextId - 1
            end
            if sql:match("^UPDATE orvex_migrations SET batch") then return updateBatch(params) end
            if sql:match("^UPDATE orvex_migrations SET finished") then
                local _, row = findRow(params[1])
                if row then row.finished = 1 end
                return row and 1 or 0
            end
            if sql:match("^DELETE FROM orvex_migrations") then
                local index, row = findRow(params[1])
                if not index or row.resource ~= params[2] then return 0 end
                table.remove(db.rows, index)
                return 1
            end
            db.ran[#db.ran + 1] = sql
            return 0
        end

        local function logged(fn)
            return function(_, sql, params)
                db.log[#db.log + 1] = { sql = sql, params = params }
                if coroutine.isyieldable() then coroutine.yield() end
                return fn(sql, params)
            end
        end

        function db:adapter()
            return { execute = logged(execute), scalar = logged(scalar) }
        end

        function db:row(name)
            local _, row = findRow(name)
            return row
        end

        function db:indexOf(fragment)
            for i, entry in ipairs(self.log) do
                if contains(entry.sql, fragment) then return i end
            end
        end

        return db
    end

    --- Runs every function as a coroutine, round-robin, until all are done.
    ---@return { ok: boolean, value: any }[]
    local function runConcurrently(...)
        local tasks = {}
        for i, fn in ipairs({ ... }) do tasks[i] = { co = coroutine.create(fn) } end
        local pending = #tasks
        while pending > 0 do
            pending = 0
            for _, task in ipairs(tasks) do
                if coroutine.status(task.co) ~= "dead" then
                    local ok, value = coroutine.resume(task.co)
                    if coroutine.status(task.co) == "dead" then
                        task.ok, task.value = ok, value
                    else
                        pending = pending + 1
                    end
                end
            end
        end
        return tasks
    end

    local function countingMigration(name, tableName, counter)
        counter[name] = { up = 0, down = 0 }
        return {
            name = name,
            up = function(schema)
                counter[name].up = counter[name].up + 1
                schema:create(tableName, function(t) t:id() end)
            end,
            down = function(schema)
                counter[name].down = counter[name].down + 1
                schema:drop(tableName)
            end,
        }
    end

    -- ─── migrate() reserves before running up ──────────────────────────

    print("\n== Concurrent migrate() runs each up once ==")

    do
        local db, counter = concurrentDatabase(), {}
        local list = {
            countingMigration("001_a", "a", counter),
            countingMigration("002_b", "b", counter),
        }
        local tasks = runConcurrently(
            function() return Migration.migrate(list, db:adapter(), "res") end,
            function() return Migration.migrate(list, db:adapter(), "res") end
        )
        local winner, loser = tasks[1], tasks[2]
        if not winner.ok then winner, loser = loser, winner end
        check(winner.ok, "the caller that reserves first succeeds: " .. tostring(winner.value))
        eq(winner.value, 2, "the winner applies both migrations")
        check(not loser.ok and contains(loser.value, "is recorded but its run could not be confirmed"),
            "the caller that loses the race raises instead of a silent success: " .. tostring(loser.value))
        eq(counter["001_a"].up, 1, "001_a up ran exactly once")
        eq(counter["002_b"].up, 1, "002_b up ran exactly once")
        check(db:row("001_a") and db:row("002_b"), "both migrations are recorded")
    end

    print("\n== A migrate() that starts while an up runs does not go on ==")

    do
        local db, counter = concurrentDatabase(), {}
        local late
        local first = countingMigration("001_a", "a", counter)
        local up = first.up
        local list = { first, countingMigration("002_b", "b", counter) }
        first.up = function(schema)
            late = late or table.pack(pcall(Migration.migrate, list, db:adapter(), "res"))
            up(schema)
        end
        eq(Migration.migrate(list, db:adapter(), "res"), 2, "the first caller applies both")
        check(late[1] == false and contains(late[2], "001_a") and contains(late[2], "never finished"),
            "the late caller raises: " .. tostring(late[2]))
        eq(counter["002_b"].up, 1, "002_b did not run before 001_a was finished")
    end

    print("\n== The tracking row is written before up ==")

    do
        local db, counter = concurrentDatabase(), {}
        Migration.migrate({ countingMigration("001_a", "a", counter) }, db:adapter(), "res")
        local insertAt, createAt = db:indexOf("INSERT INTO orvex_migrations"), db:indexOf("CREATE TABLE IF NOT EXISTS `a`")
        check(insertAt and createAt and insertAt < createAt, "INSERT reservation precedes the up statements")
    end

    print("\n== A failing up releases its reservation ==")

    do
        local db = concurrentDatabase()
        local failing = { name = "001_a", up = function() error("boom") end, down = function() end }
        local err = errorOf(function() Migration.migrate({ failing }, db:adapter(), "res") end)
        check(contains(err, "Migration of migration '001_a' failed") and contains(err, "boom"),
            "the up error is raised as before: " .. tostring(err))
        eq(db:row("001_a"), nil, "the reserved row is deleted")
    end

    print("\n== A reservation that fails for another reason raises ==")

    do
        local db = concurrentDatabase()
        local adapter = db:adapter()
        local scalar = adapter.scalar
        adapter.scalar = function(self, sql, params)
            if contains(sql, "INSERT INTO orvex_migrations") then return nil end
            return scalar(self, sql, params)
        end
        local counter = {}
        local err = errorOf(function() Migration.migrate({ countingMigration("001_a", "a", counter) }, adapter, "res") end)
        check(contains(err, "001_a") and contains(err, "record"), "the error names the unrecorded migration")
        eq(counter["001_a"].up, 0, "up does not run without a reservation")
    end

    print("\n== A name taken by another resource during the run still raises ==")

    do
        local db, counter = concurrentDatabase(), {}
        local tasks = runConcurrently(
            function() return Migration.migrate({ countingMigration("001_a", "a", counter) }, db:adapter(), "res_a") end,
            function() return Migration.migrate({ countingMigration("001_a", "a", counter) }, db:adapter(), "res_b") end
        )
        local failures = (tasks[1].ok and 0 or 1) + (tasks[2].ok and 0 or 1)
        eq(failures, 1, "exactly one resource is refused")
        local err = tasks[1].ok and tasks[2].value or tasks[1].value
        check(contains(err, "already recorded by resource"), "the refusal names the owning resource: " .. tostring(err))
        eq(counter["001_a"].up, 1, "up ran once")
    end

    print("\n== ensureTrackingTable tolerates a concurrent ADD COLUMN ==")

    do
        local db = concurrentDatabase({ hasResourceColumn = false, columnAddedConcurrently = true })
        local err = errorOf(function() Migration.ensureTrackingTable(db:adapter()) end)
        eq(err, nil, "a duplicate column added by another caller is not an error")
    end

    do
        local db = concurrentDatabase({ hasResourceColumn = false })
        local adapter = db:adapter()
        adapter.scalar = function(_, sql)
            if contains(sql, "ALTER TABLE") then error("Access denied") end
            return 0
        end
        local err = errorOf(function() Migration.ensureTrackingTable(adapter) end)
        check(contains(err, "cannot add the resource column"), "any other ALTER failure still raises")
    end

    do
        local db = concurrentDatabase({ hasResourceColumn = false })
        local adapter = db:adapter()
        local columnChecks = 0
        adapter.scalar = function(_, sql)
            if contains(sql, "ALTER TABLE") then error("Access denied") end
            return 0
        end
        adapter.execute = function(_, sql)
            if contains(sql, "information_schema") then
                columnChecks = columnChecks + 1
                if columnChecks > 1 then error("connection lost during the check", 0) end
            end
            return {}
        end
        local err = errorOf(function() Migration.ensureTrackingTable(adapter) end)
        check(contains(err, "cannot add the resource column") and contains(err, "Access denied"),
            "a check that fails after a failed ALTER raises the ALTER error: " .. tostring(err))
    end

    -- ─── rollback() claims a row before running down ───────────────────

    local function seeded(counter)
        local db = concurrentDatabase()
        local list = {
            countingMigration("001_a", "a", counter),
            countingMigration("002_b", "b", counter),
        }
        Migration.migrate(list, db:adapter(), "res")
        db.log = {}
        return db, list
    end

    print("\n== Concurrent rollback() runs each down once ==")

    do
        local counter = {}
        local db, list = seeded(counter)
        local tasks = runConcurrently(
            function() return Migration.rollback(list, db:adapter(), "res") end,
            function() return Migration.rollback(list, db:adapter(), "res") end
        )
        check(tasks[1].ok and tasks[2].ok, "neither concurrent caller raises: " .. tostring(tasks[1].value) .. " / " .. tostring(tasks[2].value))
        eq(counter["001_a"].down, 1, "001_a down ran exactly once")
        eq(counter["002_b"].down, 1, "002_b down ran exactly once")
        eq(#db.rows, 0, "both rows are deleted")
    end

    print("\n== Rollback claims, runs down, then deletes ==")

    do
        local counter = {}
        local db, list = seeded(counter)
        Migration.rollback(list, db:adapter(), "res")
        local claimAt = db:indexOf("UPDATE orvex_migrations SET batch")
        local dropAt = db:indexOf("DROP TABLE")
        local deleteAt = db:indexOf("DELETE FROM orvex_migrations")
        check(claimAt and dropAt and deleteAt and claimAt < dropAt and dropAt < deleteAt,
            "claim, down and DELETE happen in that order")
    end

    print("\n== A failing down restores the claimed row ==")

    do
        local counter = {}
        local db, list = seeded(counter)
        list[2] = { name = "002_b", up = list[2].up, down = function() error("down boom") end }
        local err = errorOf(function() Migration.rollback(list, db:adapter(), "res") end)
        check(contains(err, "Rollback of migration '002_b' failed"), "the down error is raised as before")
        check(not contains(err, "may still be running"), "a plain down failure does not say it may still run")
        eq(db:row("002_b") and db:row("002_b").batch, 1, "the row keeps its original batch")
        eq(db:row("001_a") and db:row("001_a").batch, 1, "the next migration is left untouched")
    end

    print("\n== A down that times out ==")

    do
        local counter = {}
        local db, list = seeded(counter)
        local adapter = db:adapter()
        local scalar = adapter.scalar
        adapter.scalar = function(self, sql, params)
            if contains(sql, "DROP TABLE `b`") then error(timedOut(sql), 0) end
            return scalar(self, sql, params)
        end
        local err = errorOf(function() Migration.rollback(list, adapter, "res") end)
        check(contains(err, "Rollback of migration '002_b' failed") and contains(err, "QUERY_TIMEOUT"),
            "the down timeout is raised with its code: " .. tostring(err))
        check(contains(err, "may still be running") and contains(err, "check the schema"),
            "the error says the down may still run and asks for a schema check: " .. tostring(err))
        eq(db:row("002_b") and db:row("002_b").batch, 1, "the row gets its batch back, as after any failed down")
    end
end

print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
