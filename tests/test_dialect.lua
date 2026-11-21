-- tests/test_dialect.lua
-- database/dialect.lua and database/dialects/*.lua: golden SQL per dialect
-- (tests/golden/dialect.json), registry, Dialect.validate, server variants, DDL,
-- introspection, tracking, parameters and insert ids.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_dialect.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Dialects = require("tests.support.dialects")
local Dialect = require("database.dialect")
local Helpers = require("utils.helpers")

local MySQL = Dialect.get("mysql")
local PG = Dialect.get("postgres")

-- ─── Golden SQL ───

local ORDERS = {
    { name = "id", type = "increments" },
    { name = "email", type = "string", unique = true },
    { name = "user_id", type = "integer", unsigned = true },
    { name = "kind", type = "enum", enumValues = { "a", "b" } },
    { name = "vip", type = "boolean", default = false },
}
local ORDER_INDEXES = {
    { columns = { "user_id" } },
    { columns = { "email", "kind" }, unique = true },
    { name = "vip_flag", columns = { "vip" } },
}
local ORDER_FOREIGN_KEYS = {
    { column = "user_id", refTable = "users", refColumn = "id", onDelete = "CASCADE", onUpdate = "CASCADE" },
}
local ALTER_USERS = {
    addColumns = {
        { name = "phone", type = "string", length = 20, unique = true },
        { name = "uid", type = "increments" },
    },
    dropColumns = { "legacy" },
    renames = { { from = "nick", to = "nickname" } },
    indexes = { { columns = { "phone" } }, { columns = { "team_id" }, unique = true } },
    foreignKeys = { { column = "team_id", refTable = "teams", refColumn = "id", onDelete = "SET NULL", onUpdate = "CASCADE" } },
}

local COLUMNS = {
    increments = { name = "id", type = "increments" },
    autoIncrement = { name = "id", type = "integer", nullable = false, autoIncrement = true },
    bigIncrements = { name = "id", type = "bigIncrements" },
    string = { name = "email", type = "string" },
    stringNotNull = { name = "code", type = "string", length = 100, nullable = false, default = "x" },
    stringUnique = { name = "email", type = "string", unique = true },
    primaryString = { name = "identifier", type = "string", length = 60, primary = true },
    integerUnsigned = { name = "score", type = "integer", unsigned = true },
    integerUnique = { name = "n", type = "integer", unique = true },
    integerDefault = { name = "batch", type = "integer", nullable = false, default = 1 },
    bigInteger = { name = "steam", type = "bigInteger" },
    boolean = { name = "vip", type = "boolean", default = false },
    booleanNumericDefault = { name = "on", type = "boolean", nullable = false, default = 1 },
    text = { name = "bio", type = "text" },
    textDefault = { name = "bio", type = "text", default = "none" },
    json = { name = "position", type = "json" },
    jsonDefault = { name = "x", type = "json", nullable = false, default = "{}" },
    float = { name = "f", type = "float" },
    double = { name = "price", type = "double" },
    date = { name = "d", type = "date" },
    datetime = { name = "deleted_at", type = "datetime" },
    timestampNow = { name = "created_at", type = "timestamp", default = { expression = "CURRENT_TIMESTAMP" } },
    enum = { name = "kind", type = "enum", enumValues = { "a", "b'c" } },
    binary = { name = "blob", type = "binary" },
}

---@type table<string, fun(d: OrvexDialect): string|string[]>
local CASES = {
    ["quoteId.simple"] = function(d) return d:quoteId("users") end,
    ["quoteId.qualified"] = function(d) return d:quoteId("db.users") end,
    ["quoteId.star"] = function(d) return d:quoteId("t.*") end,
    ["quoteId.escape"] = function(d) return d:quoteId('we`ird"name') end,
    ["quoteColumnList"] = function(d) return d:quoteColumnList("id, t.name, COUNT(*) AS n, 'a,b'") end,
    ["quoteLiteral"] = function(d) return d:quoteLiteral([[it's \ok]]) end,
    ["limitOffset.limit"] = function(d) return d:limitOffset(10) end,
    ["limitOffset.offset"] = function(d) return d:limitOffset(nil, 20) end,
    ["limitOffset.both"] = function(d) return d:limitOffset(10, 20) end,
    ["limitOffset.none"] = function(d) return d:limitOffset() end,
    ["orderNulls.asc"] = function(d) return d:orderNulls("ASC") end,
    ["orderNulls.desc"] = function(d) return d:orderNulls("desc") end,
    ["returningClause"] = function(d) return d:returningClause("id") end,
    ["emptyInsertValues"] = function(d) return d:emptyInsertValues() end,
    ["upsert.update"] = function(d) return d:upsert("users", { "id", "name" }, "(?, ?)", { "name" }, { "id" }) end,
    ["upsert.nothing"] = function(d) return d:upsert("users", { "id", "name" }, "(?, ?)", {}, { "id" }) end,
    ["upsert.multi"] = function(d) return d:upsert("t", { "a", "b" }, "(?, ?), (?, ?)", { "a", "b" }, { "a", "b" }) end,
    ["upsert.lowerConflict"] = function(d)
        return d:upsert("users", { "email", "score" }, "(?, ?)", { "score" }, { "email" }, { email = "string" })
    end,
    ["likeClause"] = function(d) return d:likeClause(d:quoteId("name")) end,
    ["likeClause.negated"] = function(d) return d:likeClause(d:quoteId("name"), true) end,
    ["textContains"] = function(d) return d:textContains(d:quoteId("name")) end,
    ["stringEquals.eq"] = function(d) return d:stringEquals(d:quoteId("name"), "=") end,
    ["stringEquals.ne"] = function(d) return d:stringEquals(d:quoteId("name"), "!=") end,
    ["stringEquals.in"] = function(d) return d:stringEquals(d:quoteId("name"), "IN", 3) end,
    ["stringEquals.notIn"] = function(d) return d:stringEquals(d:quoteId("name"), "not in", 2) end,
    ["booleanLiteral.true"] = function(d) return d:booleanLiteral(true) end,
    ["booleanLiteral.false"] = function(d) return d:booleanLiteral(false) end,
    ["castParam.integer"] = function(d) return d:castParam("integer") end,
    ["castParam.string"] = function(d) return d:castParam("string") end,
    ["castParam.json"] = function(d) return d:castParam("json") end,
    ["castParam.datetime"] = function(d) return d:castParam("datetime") end,
    ["castParam.unknown"] = function(d) return d:castParam("auto") end,
    ["createTable"] = function(d) return d:createTable("orders", ORDERS, ORDER_INDEXES, ORDER_FOREIGN_KEYS) end,
    ["createTable.primaryString"] = function(d)
        return d:createTable("players", {
            { name = "identifier", type = "string", length = 60, primary = true },
            { name = "money", type = "integer" },
        })
    end,
    ["alterTable"] = function(d) return d:alterTable("users", ALTER_USERS) end,
    ["dropTable"] = function(d) return d:dropTable("t") end,
    ["dropTable.ifExists"] = function(d) return d:dropTable("t", true) end,
    ["introspect.listTables"] = function(d) return (d:listTablesQuery()) end,
    ["introspect.columns"] = function(d) return (d:columnsQuery("users")) end,
    ["introspect.columnExists"] = function(d) return (d:columnExistsQuery("users", "email")) end,
}
for name, spec in pairs(COLUMNS) do
    CASES["column." .. name] = function(d) return d:columnDefinition(spec) end
end
for _, key in ipairs({ "createTableSQL", "resourceColumnExistsSQL", "addResourceColumnSQL", "recordSQL",
    "unrecordSQL", "setBatchSQL", "readRecordsSQL" }) do
    CASES["tracking." .. key] = function(d) return d.tracking[key] end
end

T.section("golden SQL (tests/golden/dialect.json)")

local golden = Dialects.golden("dialect")
local names = {}
for name in pairs(golden) do names[#names + 1] = name end
table.sort(names)
for _, name in ipairs(names) do
    local produce = CASES[name]
    if not produce then
        T.check(false, name .. ": golden case without a producer")
    else
        Dialects.each(function(d)
            local ok, sql = pcall(produce, d)
            T.sql(ok and sql or ("<error> " .. tostring(sql)), golden[name], ("%s: %s"):format(d.name, name), d.name)
        end)
    end
end
for name in pairs(CASES) do
    if golden[name] == nil then T.check(false, name .. ": producer without a golden case") end
end

-- ─── Registry and validation ───

T.section("registry")

T.eq(Dialect.get("mariadb"), MySQL, "mariadb is the mysql dialect")
T.eq(Dialect.get("PostgreSQL"), PG, "postgresql is the postgres dialect, case-insensitive")
T.raises(function() Dialect.get("oracle") end, "an unknown dialect is refused", "unknown dialect 'oracle'")
T.eq(Dialect.default(), MySQL, "the default dialect is mysql")
T.eq(table.concat(Dialect.names(), ","), "mysql,postgres", "registered dialects")
T.eq(Dialect.fromConnectionString("postgres://u:p@db/x"), PG, "postgres:// picks postgres")
T.eq(Dialect.fromConnectionString("postgresql://db/x"), PG, "postgresql:// picks postgres")
T.eq(Dialect.fromConnectionString("mariadb://db/x"), MySQL, "mariadb:// picks mysql")
T.eq(Dialect.fromConnectionString("host=db;user=u;database=x"), MySQL, "the oxmysql key=value form is mysql")
T.eq(Dialect.fromConnectionString(""), MySQL, "an empty string falls back to mysql")
T.eq(Dialect.resolve(nil), MySQL, "resolve(nil) is the default")
T.eq(Dialect.resolve("postgres"), PG, "resolve accepts a name")
T.eq(Dialect.resolve(PG), PG, "resolve accepts a dialect")
T.eq(Dialect.forDriver({}), MySQL, "a driver without dialectName (1.x AutoDriver) is mysql")
T.eq(Dialect.forDriver({ dialectName = function() return "postgres" end }), PG, "driver:dialectName() picks the dialect")

T.section("Dialect.validate")

T.eq(Dialect.validate(MySQL), MySQL, "the mysql dialect is complete")
T.eq(Dialect.validate(PG), PG, "the postgres dialect is complete")
local incomplete = { name = "broken", capabilities = {}, tracking = {}, limits = {}, lexerRules = MySQL.lexerRules }
T.raises(function() Dialect.validate(incomplete) end, "a dialect without its methods is refused", "quoteId")
T.raises(function() Dialect.validate(incomplete) end, "the error names the missing capabilities", "capabilities.returning")
T.raises(function() Dialect.validate(incomplete) end, "the error names the missing tracking SQL", "tracking.createTableSQL")
T.raises(function() Dialect.validate("mysql") end, "a non-table is refused", "dialect must be a table")
T.raises(function() Dialect.register(incomplete) end, "register validates first", "broken")

T.section("capabilities and limits")

T.eq(MySQL.capabilities.returning, false, "mysql: no RETURNING")
T.eq(MySQL.capabilities.updateDeleteLimit, true, "mysql: UPDATE ... LIMIT")
T.eq(MySQL.capabilities.statementErrorAbortsTransaction, false, "mysql: an error does not abort the transaction")
T.eq(PG.capabilities.returning, true, "postgres: RETURNING")
T.eq(PG.capabilities.transactionalDDL, true, "postgres: transactional DDL")
T.eq(PG.capabilities.upsertConflictTarget, true, "postgres: ON CONFLICT target")
T.eq(PG.capabilities.updateDeleteLimit, false, "postgres: no UPDATE ... LIMIT")
T.eq(MySQL.limits.maxParams, 65535, "placeholder limit")
T.eq(PG.limits.maxIdentifierLength, 63, "postgres identifiers: 63 bytes")
T.eq(MySQL.limits.maxIdentifierLength, 64, "mysql identifiers: 64 characters")

-- ─── Server variants ───

T.section("server variants")

local maria104 = Dialect.forServer({ dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.32-MariaDB" })
local maria105 = Dialect.forServer({ dialect = "mysql", flavor = "mariadb", serverVersion = "10.5.2-MariaDB-log" })
local mysql84 = Dialect.forServer({ dialect = "mysql", flavor = "mysql", serverVersion = "8.4.3" })
T.eq(maria104.name, "mysql", "a MariaDB server uses the mysql dialect")
T.eq(maria104.flavor, "mariadb", "the variant is kept")
T.eq(maria104:quoteId("t"), "`t`", "a variant inherits the dialect methods")
T.eq(Dialect.validate(maria104), maria104, "a variant is complete")
T.eq(MySQL.flavor, nil, "the base dialect is not changed by a variant")
T.raises(function() Dialect.forServer({ dialect = "sqlite" }) end, "an unknown server dialect is refused", "sqlite")
T.raises(function() Dialect.forServer(nil) end, "server info is required", "server info")

local renameOnly = { renames = { { from = "nick", to = "nickname" } } }
T.sql(maria105:alterTable("users", renameOnly), { "ALTER TABLE `users` RENAME COLUMN `nick` TO `nickname`" },
    "MariaDB 10.5.2: native RENAME COLUMN")
T.sql(mysql84:alterTable("users", renameOnly), { "ALTER TABLE `users` RENAME COLUMN `nick` TO `nickname`" },
    "MySQL 8.4: native RENAME COLUMN")

local deferred = maria104:alterTable("users", renameOnly)
T.eq(type(deferred[1]), "function", "MariaDB 10.4: RENAME COLUMN is a deferred statement")
local executed = {}
local fakeAdapter = {
    execute = function(_, sql, params)
        executed[#executed + 1] = { sql = sql, params = params }
        return {
            { column_name = "id", column_type = "int(10) unsigned", data_type = "int", is_nullable = "NO",
              column_default = nil, column_key = "PRI", extra = "auto_increment" },
            { column_name = "nick", column_type = "varchar(60)", data_type = "varchar", is_nullable = "NO",
              column_default = "'x'", column_key = "", extra = "" },
        }
    end,
}
T.eq(deferred[1](fakeAdapter), "ALTER TABLE `users` CHANGE COLUMN `nick` `nickname` varchar(60) NOT NULL DEFAULT 'x'",
    "the deferred statement reads the column and builds CHANGE COLUMN")
T.eq(executed[1].params[1], "users", "the table name is bound, never interpolated")
T.raises(function() maria104:alterTable("users", { renames = { { from = "ghost", to = "g" } } })[1](fakeAdapter) end,
    "renaming a missing column is refused", "ghost")

local function info(fields)
    return setmetatable(fields, { __index = { nullable = true, autoIncrement = false, primary = false } })
end
T.eq(MySQL:changeColumn("t", "a", "b", info({ rawType = "int(11)", default = nil })),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` int(11) NULL DEFAULT NULL", "nullable without default: DEFAULT NULL")
T.eq(MySQL:changeColumn("t", "a", "b", info({ rawType = "timestamp", nullable = false, default = "current_timestamp()",
    defaultIsExpression = true, onUpdateCurrentTimestamp = true })),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` timestamp NOT NULL DEFAULT current_timestamp() ON UPDATE CURRENT_TIMESTAMP",
    "an expression default and ON UPDATE are kept")
T.eq(MySQL:changeColumn("t", "a", "b", info({ rawType = "int(10) unsigned", nullable = false, autoIncrement = true })),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` int(10) unsigned NOT NULL AUTO_INCREMENT", "AUTO_INCREMENT is kept")
T.raises(function() MySQL:changeColumn("t", "a", "b", info({ rawType = "int; DROP TABLE x" })) end,
    "a raw type that is not a column type is refused", "column type")

-- ─── Introspection ───

T.section("introspection")

local function byName(columns)
    local out = {}
    for _, column in ipairs(columns) do out[column.name] = column end
    return out
end

local _, myParams, readMy = MySQL:columnsQuery("users")
T.eq(myParams[1], "users", "mysql: the table name is a bound parameter")
local my = byName(readMy({
    { column_name = "id", column_type = "int(10) unsigned", data_type = "int", is_nullable = "NO", column_key = "PRI", extra = "auto_increment" },
    { column_name = "vip", column_type = "tinyint(1)", data_type = "tinyint", is_nullable = "YES", column_default = "0", column_key = "", extra = "" },
    { column_name = "kind", column_type = "enum('a','b''c')", data_type = "enum", is_nullable = "YES", column_key = "", extra = "" },
    { column_name = "made", column_type = "timestamp", data_type = "timestamp", is_nullable = "NO",
      column_default = "CURRENT_TIMESTAMP", column_key = "", extra = "DEFAULT_GENERATED on update CURRENT_TIMESTAMP" },
    { column_name = "steam", column_type = "bigint(20)", data_type = "bigint", is_nullable = "YES", column_default = "NULL", column_key = "MUL", extra = "" },
    { column_name = "label", column_type = "varchar(40)", data_type = "varchar", is_nullable = "YES", column_default = "'it''s'", column_key = "", extra = "" },
}))
T.eq(my.id.type, "integer", "int -> integer")
T.eq(my.id.primary and my.id.autoIncrement and not my.id.nullable, true, "primary, auto increment, not null")
T.eq(my.vip.type, "boolean", "tinyint(1) -> boolean")
T.eq(my.vip.default, "0", "a literal default is kept as text")
T.eq(my.vip.defaultIsExpression, false, "0 is not an expression")
T.eq(table.concat(my.kind.enumValues, "|"), "a|b'c", "ENUM values read by the lexer")
T.eq(my.made.type, "timestamp", "timestamp")
T.eq(my.made.defaultIsExpression, true, "MySQL 8 DEFAULT_GENERATED marks an expression")
T.eq(my.made.onUpdateCurrentTimestamp, true, "ON UPDATE CURRENT_TIMESTAMP is read from EXTRA")
T.eq(my.steam.type, "bigInteger", "bigint -> bigInteger")
T.eq(my.steam.default, nil, "MariaDB's 'NULL' default is no default")
T.eq(my.label.default, "it's", "MariaDB's quoted literal default is unquoted")
T.eq(my.label.rawType, "varchar(40)", "rawType is COLUMN_TYPE")

local _, pgParams, readPg = PG:columnsQuery("users")
T.eq(pgParams[1], "users", "postgres: the table name is a bound parameter")
local pg = byName(readPg({
    { column_name = "id", data_type = "integer", is_nullable = "NO", is_identity = "YES", is_primary = true },
    { column_name = "legacy_id", data_type = "bigint", is_nullable = "NO", column_default = "nextval('t_legacy_id_seq'::regclass)", is_identity = "NO", is_primary = false },
    { column_name = "email", data_type = "character varying", character_maximum_length = 255, is_nullable = "YES",
      column_default = "'none'::character varying", is_identity = "NO", is_primary = false },
    { column_name = "vip", data_type = "boolean", is_nullable = "YES", column_default = "false", is_identity = "NO", is_primary = false },
    { column_name = "made", data_type = "timestamp with time zone", is_nullable = "YES", column_default = "CURRENT_TIMESTAMP", is_identity = "NO", is_primary = false },
    { column_name = "seen", data_type = "timestamp without time zone", is_nullable = "YES", is_identity = "NO", is_primary = false },
    { column_name = "data", data_type = "jsonb", is_nullable = "YES", is_identity = "NO", is_primary = false },
}))
T.eq(pg.id.primary and pg.id.autoIncrement, true, "identity primary key")
T.eq(pg.legacy_id.autoIncrement, true, "a nextval() default is an auto increment")
T.eq(pg.legacy_id.default, nil, "the sequence default is not reported as a default")
T.eq(pg.email.type, "string", "character varying -> string")
T.eq(pg.email.rawType, "character varying(255)", "rawType carries the length")
T.eq(pg.email.default, "none", "a cast literal default is unquoted")
T.eq(pg.vip.type, "boolean", "boolean")
T.eq(pg.vip.defaultIsExpression, true, "false is kept as SQL text")
T.eq(pg.made.type, "timestamp", "timestamptz -> timestamp")
T.eq(pg.seen.type, "datetime", "timestamp without time zone -> datetime")
T.eq(pg.data.type, "json", "jsonb -> json")

local _, _, readTables = PG:listTablesQuery()
T.eq(table.concat(readTables({ { table_name = "a" }, { table_name = "b" } }), ","), "a,b", "listTables reads the names")
local _, existsParams = MySQL:columnExistsQuery("users", "email")
T.eq(table.concat(existsParams, ","), "users,email", "columnExists binds the table and the column")

-- ─── Parameters, insert ids, guards ───

T.section("parameters and insert ids")

Dialects.each(function(d)
    T.eq(d:normalizeBoolParam(1), true, d.name .. ": 1 -> true")
    T.eq(d:normalizeBoolParam(0), false, d.name .. ": 0 -> false")
    T.eq(d:normalizeBoolParam("x"), "x", d.name .. ": another value is unchanged")
    T.eq(d:readInsertId({ rows = {}, insertId = 0 }), nil, d.name .. ": insertId 0 is no id")
end)
T.eq(PG:normalizeParam(1, "boolean"), true, "postgres: 1 bound to a boolean column becomes true")
T.eq(PG:normalizeParam(true, "integer"), 1, "postgres: true bound to an integer column becomes 1")
T.eq(PG:normalizeParam(false, "number"), 0, "postgres: false bound to a number column becomes 0")
T.eq(PG:normalizeParam("a", "string"), "a", "postgres: a string is unchanged")
T.eq(MySQL:normalizeParam(true, "integer"), true, "mysql: the driver binds booleans itself")
T.eq(MySQL:readInsertId({ rows = {}, insertId = 42 }, "id"), 42, "mysql: insertId of the result")
T.eq(PG:readInsertId({ rows = { { id = 7 } } }, "id"), 7, "postgres: the RETURNING row")
T.eq(PG:readInsertId({ rows = {}, insertId = 9 }, "id"), 9, "postgres: insertId set by the driver (insertIdColumn)")
T.eq(PG:readInsertId({ rows = {} }, "id"), nil, "postgres: no row, no id")
T.eq(PG:returningClause(nil), "", "no primary key: no RETURNING")

T.section("guards")

Dialects.each(function(d)
    T.raises(function() d:limitOffset(-1) end, d.name .. ": a negative limit is refused", "non-negative integer")
    T.raises(function() d:limitOffset(1.5) end, d.name .. ": a float limit is refused", "non-negative integer")
    T.raises(function() d:limitOffset(nil, "1; DROP") end, d.name .. ": a string offset is refused", "non-negative integer")
    T.raises(function() d:orderNulls("SIDEWAYS") end, d.name .. ": an unknown direction is refused", "ASC or DESC")
    T.raises(function() d:stringEquals("c", "LIKE") end, d.name .. ": stringEquals takes =, !=, IN, NOT IN", "LIKE")
    T.raises(function() d:upsert("t", {}, "()", {}, { "id" }) end, d.name .. ": upsert needs columns", "at least one column")
    T.raises(function() d:columnDefinition({ name = "x", type = "geometry" }) end, d.name .. ": an unknown column type is refused", "geometry")
    T.raises(function() d:columnDefinition({ name = "x y", type = "string" }) end, d.name .. ": the column name is checked", "x y")
    T.raises(function() d:columnDefinition({ name = "x", type = "string", length = 0 }) end, d.name .. ": a VARCHAR length is checked", "length")
    T.raises(function() d:columnDefinition({ name = "x", type = "integer", default = {} }) end, d.name .. ": a table default is refused", "DEFAULT")
    T.raises(function() d:columnDefinition({ name = "x", type = "enum", enumValues = {} }) end, d.name .. ": an empty enum is refused", "enum")
end)
T.raises(function() PG:upsert("t", { "a" }, "(?)", { "a" }, {}) end, "postgres: upsert without a conflict target is refused",
    "conflict target")
T.eq(MySQL:upsert("t", { "a" }, "(?)", {}, nil), "INSERT INTO `t` (`a`) VALUES (?) ON DUPLICATE KEY UPDATE `a` = `a`",
    "mysql: no conflict target and nothing to update: first column = itself")

T.section("statements per dialect")

T.eq(MySQL:sqlVerb("# c\nSELECT 1"), "SELECT", "mysql: # comment skipped")
T.eq(PG:sqlVerb("# c\nSELECT 1"), nil, "postgres: # is not a comment")
T.eq(table.concat(PG:writtenTables('UPDATE "users" SET "a" = 1'), ","), "users", "postgres: quoted table written")
T.eq(MySQL:writtenTables('UPDATE "users" SET a = 1'), nil, "mysql: a double-quoted name is a string")
T.eq(PG:isReadStatement("SELECT 1"), true, "postgres: SELECT is a read")
T.eq(MySQL:quoteId("a.b"), Helpers.quoteId("a.b"), "the mysql dialect quotes like Helpers.quoteId")
T.eq(MySQL:quoteLiteral("x'y"), Helpers.quoteLiteral("x'y"), "the mysql dialect quotes literals like Helpers")
T.raises(function() PG:quoteId("") end, "an empty identifier is refused", "identifier")

T.finish()
