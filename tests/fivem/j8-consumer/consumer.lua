-- tests/fivem/j8-consumer/consumer.lua
-- J8 check: `orvexj8` in the server console runs migrations, Model.sync and
-- ORM.introspect on the dialect of the running server, through the bundled driver.
-- The migration runner asks the server variant itself (MariaDB 10.4: CHANGE COLUMN),
-- the tracking table follows the dialect, PostgreSQL runs a step atomically, string
-- columns are unique without case (LOWER() index on PostgreSQL), and the introspected
-- fields match the migrated table. Printing is the purpose.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local PLAYERS, POSTS, SYNCED, BROKEN = "j8_players", "j8_posts", "j8_synced", "j8_broken"
local ORM = OrvexORM
local Migration = OrvexMigration

local results = {}

local function report(name, passed, detail)
    results[#results + 1] = passed
    print(("[%s] %s %s%s"):format(SELF, passed and "OK   " or "ÉCHEC", name, detail and (" : " .. detail) or ""))
end

local function check(name, fn)
    local ok, passed, detail = pcall(fn)
    if ok then report(name, passed ~= false, detail and tostring(detail) or nil)
    else report(name, false, tostring(passed)) end
end

local adapter = OrvexAdapter.new(OrvexDriver.new())

local MIGRATIONS = {
    {
        name = "j8_001_players",
        up = function(schema)
            schema:create(PLAYERS, function(t)
                t:id()
                t:string("identifier", 60)
                t:string("name")
                t:string("token", 64, { caseSensitive = true })
                t:integer("money")
                t:boolean("vip")
                t:json("meta")
                t:enum("job", { "police", "ems" })
                t:timestamps()
                t:unique("identifier")
                t:unique("token")
            end)
            schema:create(POSTS, function(t)
                t:id()
                t:integer("player_id", { unsigned = true })
                t:string("title")
                t:foreignKey("player_id", PLAYERS, "id")
            end)
        end,
        down = function(schema)
            schema:dropIfExists(POSTS)
            schema:dropIfExists(PLAYERS)
        end,
    },
    {
        name = "j8_002_alter",
        up = function(schema)
            schema:table(PLAYERS, function(t)
                t:string("nickname", 40)
                t:dropColumn("meta")
                t:renameColumn("money", "cash")
                t:index("name")
            end)
        end,
        down = function(schema)
            schema:table(PLAYERS, function(t)
                t:json("meta")
                t:dropColumn("nickname")
                t:renameColumn("cash", "money")
            end)
        end,
    },
}

local BROKEN_MIGRATION = {
    name = "j8_003_broken",
    up = function(schema)
        schema:create(BROKEN, function(t) t:id() end)
        schema:raw("THIS IS NOT SQL")
    end,
    down = function(schema) schema:dropIfExists(BROKEN) end,
}

local function tableExists(name)
    return pcall(ORM.introspect, name, adapter)
end

local function cleanup(d)
    for _, name in ipairs({ POSTS, PLAYERS, SYNCED, BROKEN }) do pcall(adapter.run, adapter, d:dropTable(name, true), {}) end
    pcall(adapter.run, adapter, "DELETE FROM orvex_migrations WHERE resource = ?", { SELF })
end

local function migrationChecks()
    check("migrate applique deux migrations", function()
        local count = Migration.migrate(MIGRATIONS, adapter, SELF)
        return count == 2, ("%d migration(s), variante %s %s"):format(count, tostring(adapter.dialect.flavor),
            tostring(adapter.dialect.serverVersion))
    end)
    check("introspection du résultat", function()
        local fields, pk, details = ORM.introspect(PLAYERS, adapter)
        local wantToken = adapter.dialect.name == "mysql" and "exact_string" or "string"
        local ok = pk == "id" and fields.cash == "number" and fields.money == nil and fields.meta == nil
            and fields.nickname == "string" and fields.vip == "boolean" and fields.token == wantToken
            and fields.created_at == "datetime" and not details.compositeKey
        return ok, ("cash=%s token=%s pk=%s unique sensible=%s"):format(tostring(fields.cash), tostring(fields.token),
            tostring(pk), table.concat(details.caseSensitiveUnique, ","))
    end)
    check("unicité sans casse et jeton sensible à la casse", function()
        local Players = ORM.fromTable(PLAYERS, { adapter = adapter })
        Players.create({ identifier = "License:A", name = "Bob", token = "AbC" })
        local dupOk = pcall(Players.create, { identifier = "license:a", name = "Bis", token = "zz" })
        local tokenOk = pcall(Players.create, { identifier = "license:b", name = "Ann", token = "abc" })
        local found = Players.find({ identifier = "LICENSE:A" })
        return not dupOk and tokenOk and found ~= nil and found.name == "Bob",
            ("doublon=%s jeton=%s trouvé=%s"):format(tostring(dupOk), tostring(tokenOk), tostring(found ~= nil))
    end)
    check("une migration en échec", function()
        local ok = pcall(Migration.migrate, { BROKEN_MIGRATION }, adapter, SELF)
        local exists = tableExists(BROKEN)
        local atomic = adapter.dialect.capabilities.transactionalDDL
        -- PostgreSQL: nothing of the step stays; MySQL / MariaDB: the CREATE TABLE committed.
        return not ok and exists == not atomic,
            exists and "table créée avant l'erreur (DDL non transactionnel)" or "rien appliqué (étape atomique)"
    end)
    check("rollback défait les deux migrations", function()
        pcall(adapter.run, adapter, "DELETE FROM orvex_migrations WHERE name = ?", { BROKEN_MIGRATION.name })
        local count = Migration.rollback(MIGRATIONS, adapter, SELF)
        return count == 2 and not tableExists(PLAYERS) and not tableExists(POSTS), ("%d annulée(s)"):format(count)
    end)
end

local function syncChecks()
    local fields = { code = "string", label = "string", meta = "json", token = "exact_string", vip = "boolean" }
    check("Model.sync deux fois, puis une colonne unique déclarée", function()
        local Synced = ORM.model(SYNCED, fields, { adapter = adapter, timestamps = true })
        Synced.sync()
        Synced.sync()
        -- A unique column needs a column definition (Migration.sync): CREATE TABLE IF NOT EXISTS
        -- keeps the table, so start again from an empty one.
        adapter:run(adapter.dialect:dropTable(SYNCED, true), {})
        Migration.sync(SYNCED, { code = { type = "string", length = 20, unique = true }, label = "string",
            meta = "json", token = "exact_string", vip = "boolean", created_at = "datetime", updated_at = "datetime" },
            "id", adapter)
        Synced.create({ code = "AB-1", label = "x", meta = { a = 1 }, vip = true })
        local dupOk = pcall(Synced.create, { code = "ab-1", label = "y" })
        local row = Synced.find({ code = "ab-1" })
        return not dupOk and row ~= nil and row.meta.a == 1 and row.vip == true,
            ("doublon=%s trouvé=%s"):format(tostring(dupOk), tostring(row ~= nil))
    end)
    check("fromTable relit la table synchronisée", function()
        local fields2, pk = ORM.introspect(SYNCED, adapter)
        return pk == "id" and fields2.meta == "json" and fields2.vip == "boolean" and fields2.code == "string",
            ("meta=%s vip=%s code=%s"):format(tostring(fields2.meta), tostring(fields2.vip), tostring(fields2.code))
    end)
end

local function runAll()
    results = {}
    ORM.ready(60000)
    local d = adapter.dialect
    print(("[%s] dialecte %s (variante lue par le lanceur de migrations)"):format(SELF, d.name))
    cleanup(d)
    migrationChecks()
    syncChecks()
    cleanup(adapter.dialect)
    local failed = 0
    for _, passed in ipairs(results) do if not passed then failed = failed + 1 end end
    print(("[%s] critère J8 : %s (%d/%d)"):format(SELF, failed == 0 and "OK" or "ÉCHEC", #results - failed, #results))
end

RegisterCommand("orvexj8", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(function()
        local ok, err = pcall(runAll)
        if not ok then print(("[%s] ÉCHEC : %s"):format(SELF, tostring(err))) end
    end)
end, true)
