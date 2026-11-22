-- tests/test_introspect.lua
-- ORM.introspect and ORM.fromTable on each dialect (plan 2.0 J8): information_schema with
-- the table name bound (no DESCRIBE built by concatenation), the normalized columns
-- (OrvexColumnInfo) mapped to model field types, a composite primary key reported, and on
-- PostgreSQL the string columns under a plain unique index (case-sensitive, ADR 0007).
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/test_introspect.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

require("tests.support.fivem_mock")
local T = require("tests.support.harness")
local Dialect = require("database.dialect")
local Adapter = require("database.adapter")
local Logger = require("utils.logger")
local ORM = require("core.orm")

local MySQL = Dialect.get("mysql")
local PG = Dialect.get("postgres")

--- Driver double: `tables[name]` are the rows answered for the columns query of that table,
--- `unique[name]` the rows of the PostgreSQL unique-columns query.
local function fakeDriver(tables, unique)
    local driver = { log = {} }
    function driver:execute(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        local name = params and params[1]
        if sql:find("indisunique", 1, true) then return (unique or {})[name] or {} end
        if sql:find("information_schema", 1, true) then return tables[name] or {} end
        return { { citizenid = "ABC", money = 5 } }
    end
    function driver:scalar() return 1 end
    return driver
end

-- ─── MySQL / MariaDB ───

T.section("mysql: information_schema with the table name bound")

local function mysqlColumn(name, columnType, extra)
    local row = { column_name = name, column_type = columnType, data_type = columnType:match("^%a+"),
        is_nullable = "YES", column_key = "", extra = "" }
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

local mysqlDriver = fakeDriver({
    orm_players = {
        mysqlColumn("citizenid", "varchar(50)", { column_key = "PRI", is_nullable = "NO" }),
        mysqlColumn("money", "int(11)"),
        mysqlColumn("is_admin", "tinyint(1)"),
        mysqlColumn("is_vip", "tinyint(1) unsigned"),
        mysqlColumn("position", "json"),
        mysqlColumn("price", "decimal(10,2)"),
        mysqlColumn("ratio", "double"),
        mysqlColumn("token", "varchar(64)", { collation_name = "utf8mb4_bin", character_set_name = "utf8mb4" }),
        mysqlColumn("bio", "text", { collation_name = "utf8mb4_general_ci" }),
        mysqlColumn("big", "bigint(20) unsigned"),
        mysqlColumn("seen", "datetime"),
        mysqlColumn("job", "enum('a','b')"),
        mysqlColumn("opens", "time"),
    },
    orm_pairs = {
        mysqlColumn("a", "int(11)", { column_key = "PRI" }),
        mysqlColumn("b", "int(11)", { column_key = "PRI" }),
    },
})
local mysqlAdapter = Adapter.new(mysqlDriver, { dialect = "mysql" })

local fields, pk, details = ORM.introspect("orm_players", mysqlAdapter)
local columnsSql = MySQL:columnsQuery("orm_players")
T.eq(mysqlDriver.log[1].sql, columnsSql, "the dialect's columns query is sent")
T.eq(mysqlDriver.log[1].params[1], "orm_players", "the table name is a bound parameter")
T.eq(pk, "citizenid", "the primary key column")
T.eq(fields.citizenid, "string", "varchar -> string")
T.eq(fields.money, "number", "int -> number")
T.eq(fields.is_admin, "boolean", "tinyint(1) -> boolean")
T.eq(fields.is_vip, "boolean", "tinyint(1) unsigned -> boolean (like 1.x)")
T.eq(fields.position, "json", "json -> json")
T.eq(fields.price, "float", "decimal -> float")
T.eq(fields.ratio, "float", "double -> float")
T.eq(fields.token, "exact_string", "a binary collation (utf8mb4_bin) -> exact_string")
T.eq(fields.bio, "string", "text -> string")
T.eq(fields.big, "number", "bigint -> number")
T.eq(fields.seen, "datetime", "datetime -> datetime")
T.eq(fields.job, "string", "enum -> string")
T.eq(fields.opens, "string", "an unmapped type (time) -> string")
T.eq(details.columns[1].name, "citizenid", "details.columns: the normalized columns, in order")
T.eq(details.columns[3].type, "boolean", "details.columns carry the logical type")
T.eq(#details.primaryKey, 1, "details.primaryKey lists the key columns")

T.raises(function() ORM.introspect("orm_missing", mysqlAdapter) end, "a missing table raises", "orm_missing")
T.raises(function() ORM.introspect("bad name; DROP", mysqlAdapter) end, "an unsafe table name is refused")

T.section("composite primary key")

local _, firstKey, pairDetails = ORM.introspect("orm_pairs", mysqlAdapter)
T.eq(firstKey, "a", "the first key column is returned as primary key")
T.eq(#pairDetails.primaryKey, 2, "details.primaryKey reports both columns")
T.eq(pairDetails.compositeKey, true, "details.compositeKey is set")
T.raises(function() ORM.fromTable("orm_pairs", { adapter = mysqlAdapter }) end,
    "fromTable refuses a composite key without opts.primaryKey", "composite primary key")
local Pairs = ORM.fromTable("orm_pairs", { adapter = mysqlAdapter, primaryKey = "b" })
T.eq(Pairs._primaryKey, "b", "fromTable accepts the composite table with an explicit key")

T.section("fromTable on mysql")

mysqlDriver.log = {}
local Player = ORM.fromTable("orm_players", { adapter = mysqlAdapter })
T.eq(Player._primaryKey, "citizenid", "fromTable uses the introspected key")
T.eq(mysqlDriver.log[1].params[1], "orm_players", "fromTable introspects through opts.adapter")

T.section("mariadb: a JSON column is a LONGTEXT with a json_valid() check")

local mariaDriver = fakeDriver({
    orm_docs = {
        mysqlColumn("id", "int(11)", { column_key = "PRI" }),
        mysqlColumn("meta", "longtext", { is_json = 1 }),
        mysqlColumn("body", "longtext", { is_json = 0 }),
    },
})
function mariaDriver:info() return { dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.34-MariaDB" } end
local mariaAdapter = Adapter.new(mariaDriver, { dialect = "mysql" })
local docFields = ORM.introspect("orm_docs", mariaAdapter)
T.eq(mariaAdapter.dialect.flavor, "mariadb", "introspect asks the server variant first")
T.match(mariaDriver.log[1].sql, "CHECK_CONSTRAINTS", "mariadb: the columns query reads the json_valid() checks")
T.eq(docFields.meta, "json", "mariadb: LONGTEXT with json_valid() -> json")
T.eq(docFields.body, "string", "mariadb: a plain LONGTEXT stays a string")
T.eq(MySQL:columnsQuery("x"):find("CHECK_CONSTRAINTS", 1, true), nil,
    "mysql without a variant: no CHECK_CONSTRAINTS (MySQL 8 JSON is a real type)")

-- ─── PostgreSQL ───

T.section("postgres: information_schema and plain unique indexes")

local function pgColumn(name, dataType, extra)
    local row = { column_name = name, data_type = dataType, is_nullable = "YES", is_identity = "NO", is_primary = false }
    for key, value in pairs(extra or {}) do row[key] = value end
    return row
end

local warnings = {}
Logger.setSink(function(_, event)
    if event.level == "warn" then warnings[#warnings + 1] = event end
end)

local pgDriver = fakeDriver({
    pg_players = {
        pgColumn("id", "integer", { is_identity = "YES", is_primary = true, is_nullable = "NO" }),
        pgColumn("identifier", "character varying", { character_maximum_length = 60 }),
        pgColumn("email", "character varying", { character_maximum_length = 255 }),
        pgColumn("vip", "boolean"),
        pgColumn("meta", "jsonb"),
        pgColumn("seen", "timestamp with time zone"),
        pgColumn("born", "timestamp without time zone"),
        pgColumn("score", "bigint"),
        pgColumn("ratio", "double precision"),
        pgColumn("avatar", "bytea"),
        pgColumn("uid", "uuid"),
    },
}, { pg_players = { { column_name = "email" } } })
local pgAdapter = Adapter.new(pgDriver, { dialect = "postgres" })

local pgFields, pgKey, pgDetails = ORM.introspect("pg_players", pgAdapter)
T.eq(pgDriver.log[1].sql, (PG:columnsQuery("pg_players")), "postgres: the dialect's columns query")
T.eq(pgDriver.log[1].params[1], "pg_players", "postgres: the table name is bound")
T.eq(pgKey, "id", "postgres: identity primary key")
T.eq(pgFields.id, "number", "integer -> number")
T.eq(pgFields.identifier, "string", "character varying -> string")
T.eq(pgFields.vip, "boolean", "boolean -> boolean")
T.eq(pgFields.meta, "json", "jsonb -> json")
T.eq(pgFields.seen, "timestamp", "timestamptz -> timestamp")
T.eq(pgFields.born, "datetime", "timestamp -> datetime")
T.eq(pgFields.score, "number", "bigint -> number")
T.eq(pgFields.ratio, "float", "double precision -> float")
T.eq(pgFields.avatar, "string", "bytea -> string")
T.eq(pgFields.uid, "string", "uuid -> string")
T.eq(pgDriver.log[2].params[1], "pg_players", "postgres: the unique-index query binds the table name too")
T.eq(pgDetails.caseSensitiveUnique[1], "email", "postgres: a string column under a plain unique index is reported")
T.eq(pgFields.email, "exact_string",
    "postgres: its plain unique index compares with case, so it is read as exact_string (like utf8mb4_bin on MySQL)")
T.eq(#warnings, 0, "postgres: no warning, the field type now matches the index")

T.eq(#mysqlDriver.log, 1, "mysql: no unique-index query (its collation ignores case)")
T.eq(#details.caseSensitiveUnique, 0, "mysql: caseSensitiveUnique stays empty (the collation already tells)")

T.section("round trip: a caseSensitive column reads back as exact_string on both dialects")

local pgToken = fakeDriver({
    pg_tokens = {
        pgColumn("id", "integer", { is_identity = "YES", is_primary = true, is_nullable = "NO" }),
        pgColumn("token", "character varying", { character_maximum_length = 64 }),
    },
}, { pg_tokens = { { column_name = "token" } } })
local pgTokenFields = ORM.introspect("pg_tokens", Adapter.new(pgToken, { dialect = "postgres" }))
local mysqlToken = fakeDriver({
    my_tokens = {
        mysqlColumn("id", "int(11)", { column_key = "PRI" }),
        mysqlColumn("token", "varchar(64)", { collation_name = "utf8mb4_bin", column_key = "UNI" }),
    },
})
local mysqlTokenFields = ORM.introspect("my_tokens", Adapter.new(mysqlToken, { dialect = "mysql" }))
T.eq(pgTokenFields.token, mysqlTokenFields.token, "postgres and mysql agree on the token field type")
local Tokens = ORM.fromTable("pg_tokens", { adapter = Adapter.new(pgToken, { dialect = "postgres" }) })
T.eq(Tokens._schema.allFields.token, "exact_string",
    "fromTable: the model compares the token with case, like its index")
Logger.setSink(nil)

T.section("dialect API")

local sql, params = PG:plainUniqueColumnsQuery("pg_players")
T.eq(params[1], "pg_players", "plainUniqueColumnsQuery binds the table name")
T.eq(sql:find("pg_players", 1, true), nil, "the table name is never spliced into the SQL")
T.eq(PG.capabilities.loweredStringIndexes, true, "postgres indexes string columns on LOWER()")
T.eq(MySQL.capabilities.loweredStringIndexes, false, "mysql relies on its collation")

T.finish()
