-- tests/test_dialect_guards.lua
-- database/dialects/*.lua: what the dialect DDL refuses or normalizes before it
-- reaches the server (foreign key actions, unsigned, caseSensitive, identifier lengths, raw types and
-- expression defaults of CHANGE COLUMN), the MariaDB < 10.5.2 column rebuild, the
-- MySQL default reader per engine, and castParam for every model field type.
-- Run: sh scripts/lua-tests.sh tests/test_dialect_guards.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Dialects = require("tests.support.dialects")
local Dialect = require("database.dialect")

local MySQL = Dialect.get("mysql")
local PG = Dialect.get("postgres")

-- ─── Foreign key actions ───

T.section("foreign key actions")

local function fk(fields)
    local out = { column = "user_id", refTable = "users", refColumn = "id" }
    for key, value in pairs(fields) do out[key] = value end
    return out
end

Dialects.each(function(d)
    local sql = d:alterTable("t", { foreignKeys = { fk({}) } })[1]
    T.match(sql, "ON DELETE CASCADE ON UPDATE CASCADE$", d.name .. ": omitted actions default to CASCADE")
    sql = d:alterTable("t", { foreignKeys = { fk({ onDelete = "set null", onUpdate = "no action" }) } })[1]
    T.match(sql, "ON DELETE SET NULL ON UPDATE NO ACTION$", d.name .. ": actions are upper-cased")
    T.raises(function() d:alterTable("t", { foreignKeys = { fk({ onDelete = "CASCADE, DROP COLUMN x" }) } }) end,
        d.name .. ": an unknown ON DELETE action is refused", "ON DELETE")
    T.raises(function() d:createTable("t", { { name = "user_id", type = "integer" } }, nil, { fk({ onUpdate = "nil" }) }) end,
        d.name .. ": an unknown ON UPDATE action is refused in createTable", "ON UPDATE")
    T.raises(function() d:alterTable("t", { foreignKeys = { fk({ onDelete = 1 }) } }) end,
        d.name .. ": a non-string action is refused", "ON DELETE")
end)

-- ─── Foreign key indexes ───

T.section("foreign key indexes")

-- InnoDB indexes a foreign key column by itself; PostgreSQL does not, so an ON DELETE
-- CASCADE or a hasMany lookup would scan the child table: the dialect adds the index.
local FK_INDEX = 'CREATE INDEX IF NOT EXISTS "t_user_id_fk_idx" ON "t" ("user_id")'
local function hasStatement(statements, wanted)
    for _, statement in ipairs(statements) do
        if statement == wanted then return true end
    end
    return false
end
local USER_ID = { name = "user_id", type = "integer" }

T.check(hasStatement(PG:createTable("t", { USER_ID }, nil, { fk({}) }), FK_INDEX),
    "postgres: createTable indexes a foreign key column")
T.check(hasStatement(PG:alterTable("t", { foreignKeys = { fk({}) } }), FK_INDEX),
    "postgres: alterTable indexes a foreign key column")
T.eq(#PG:createTable("t", { USER_ID }, nil, { fk({}), fk({ refTable = "other" }) }), 2,
    "postgres: two foreign keys on one column get one index")
T.eq(#PG:createTable("t", { USER_ID }, { { columns = { "user_id", "x" } } }, { fk({}) }), 2,
    "postgres: an index led by the column covers the foreign key")
T.eq(#PG:createTable("t", { { name = "user_id", type = "integer", unique = true } }, nil, { fk({}) }), 1,
    "postgres: a UNIQUE column covers the foreign key")
T.eq(#PG:createTable("t", { { name = "user_id", type = "integer", primary = true } }, nil, { fk({}) }), 1,
    "postgres: a primary key led by the column covers the foreign key")
T.check(hasStatement(PG:createTable("t", { USER_ID }, { { columns = { "x", "user_id" } } }, { fk({}) }), FK_INDEX),
    "postgres: an index where the column is not first does not cover the foreign key")
T.check(hasStatement(PG:createTable("t", { { name = "user_id", type = "string" } }, { { columns = { "user_id" } } }, { fk({}) }),
    FK_INDEX), "postgres: a LOWER() index does not cover a `string` foreign key, which compares with =")
T.eq(#PG:alterTable("t", { indexes = { { columns = { "user_id" } } }, foreignKeys = { fk({}) } }), 2,
    "postgres: an index added by the same alterTable covers the foreign key")
T.eq(#MySQL:createTable("t", { USER_ID }, nil, { fk({}) }), 1, "mysql: InnoDB indexes the foreign key itself")
T.eq(#MySQL:alterTable("t", { foreignKeys = { fk({}) } }), 1, "mysql: no extra index statement in alterTable")

-- ─── unsigned ───

T.section("unsigned")

Dialects.each(function(d)
    for _, columnType in ipairs({ "string", "text", "boolean", "json", "date", "enum", "float", "double" }) do
        T.raises(function()
            d:columnDefinition({ name = "x", type = columnType, unsigned = true, enumValues = { "a" } })
        end, ("%s: unsigned is refused on %s"):format(d.name, columnType), "unsigned")
    end
    T.check(d:columnDefinition({ name = "x", type = "bigInteger", unsigned = true }) ~= nil,
        d.name .. ": unsigned is accepted on bigInteger")
end)
T.eq(PG:columnDefinition({ name = "n", type = "integer", unsigned = true }),
    '"n" INTEGER NULL DEFAULT NULL CHECK ("n" >= 0)', "postgres: unsigned integer becomes a CHECK")

-- ─── caseSensitive ───

T.section("caseSensitive")

Dialects.each(function(d)
    for _, columnType in ipairs({ "text", "integer", "enum", "json" }) do
        T.raises(function()
            d:columnDefinition({ name = "x", type = columnType, caseSensitive = true, enumValues = { "a" } })
        end, ("%s: caseSensitive is refused on %s"):format(d.name, columnType), "caseSensitive")
    end
end)

-- A caseSensitive index on a `string` column that also gets its LOWER() index must not share
-- that index's generated name: IF NOT EXISTS would skip it without a word.
local function indexNames(statements)
    local names = {}
    for _, sql in ipairs(statements) do
        local name = sql:match('^CREATE [%w ]-INDEX IF NOT EXISTS "([^"]+)"')
        if name then names[#names + 1] = name end
    end
    return names
end
local CODE = { name = "code", type = "string", unique = true }
local caseNames = indexNames(PG:createTable("t", { CODE }, { { columns = { "code" }, unique = true, caseSensitive = true } }))
T.eq(#caseNames, 2, "postgres: a LOWER() unique and a caseSensitive index on one column are both created")
T.check(caseNames[1] ~= caseNames[2], "postgres: the caseSensitive index has its own name")
caseNames = indexNames(PG:createTable("t", { { name = "code", type = "string" } },
    { { columns = { "code" } }, { columns = { "code" }, caseSensitive = true } }))
T.check(#caseNames == 2 and caseNames[1] ~= caseNames[2], "postgres: the same holds for two plain (non-unique) indexes")
T.eq(caseNames[1], "t_code_idx", "postgres: the first index keeps the usual name")
caseNames = indexNames(PG:alterTable("t", { columnTypes = { code = "string" },
    indexes = { { columns = { "code" } }, { columns = { "code" }, caseSensitive = true } } }))
T.check(#caseNames == 2 and caseNames[1] ~= caseNames[2], "postgres: alterTable separates them too")
T.eq(indexNames(PG:createTable("t", { { name = "code", type = "string", caseSensitive = true } },
    { { columns = { "code" }, unique = true } }))[1], "t_code_key",
    "postgres: a caseSensitive column keeps the usual index name")

-- ─── Lists with a nil hole ───

T.section("lists with a nil hole")

Dialects.each(function(d)
    local holedValues = {}
    holedValues[1], holedValues[3] = "police", "ems"
    T.raises(function() d:columnDefinition({ name = "job", type = "enum", enumValues = holedValues }) end,
        d.name .. ": an enum whose values have a nil hole is refused", "nil hole")
    local holedColumns = {}
    holedColumns[1], holedColumns[3] = "a", "c"
    T.raises(function() d:alterTable("t", { indexes = { { name = "uq_t_ac", columns = holedColumns, unique = true } } }) end,
        d.name .. ": a named index whose columns have a nil hole is refused", "nil hole")
    T.raises(function() d:createTable("t", { { name = "a", type = "integer" } }, { { columns = holedColumns } }) end,
        d.name .. ": a generated index name over a nil hole is refused", "nil hole")
end)

-- ─── Identifier lengths ───

T.section("identifier lengths")

local LONG_TABLE = ("a"):rep(40)
T.eq(PG:quoteId(("x"):rep(63)), '"' .. ("x"):rep(63) .. '"', "postgres: a 63-byte identifier is accepted")
T.raises(function() PG:quoteId(("x"):rep(64)) end, "postgres: a 64-byte identifier is refused", "63")
T.raises(function() PG:quoteId("public." .. ("x"):rep(64)) end, "postgres: each part of a qualified name is checked", "63")

local statements = PG:createTable(LONG_TABLE, {
    { name = "id", type = "increments" },
    { name = "email_address_primary", type = "string", unique = true },
    { name = "x", type = "integer" },
}, { { columns = { "email_address_primary", "x" }, unique = true } })
local names = {}
for i = 2, #statements do
    local name = statements[i]:match('INDEX IF NOT EXISTS "([^"]+)"')
    T.check(name ~= nil and #name <= 63, ("postgres: generated index name %d fits 63 bytes (%s)"):format(i - 1, tostring(name)))
    names[#names + 1] = name
end
T.check(#names == 2 and names[1] ~= names[2], "postgres: two long generated index names stay distinct")
T.eq(PG:createTable("users", { { name = "e", type = "string", unique = true } })[2],
    'CREATE UNIQUE INDEX IF NOT EXISTS "users_e_key" ON "users" (LOWER("e"))', "postgres: a short generated name is unchanged")
local again = PG:createTable(LONG_TABLE, {
    { name = "id", type = "increments" },
    { name = "email_address_primary", type = "string", unique = true },
    { name = "x", type = "integer" },
}, { { columns = { "email_address_primary", "x" }, unique = true } })
T.eq(table.concat(again, "\n"), table.concat(statements, "\n"), "postgres: shortened names are deterministic")

Dialects.each(function(d)
    local max = d.limits.maxIdentifierLength
    T.raises(function() d:alterTable("t", { indexes = { { name = ("i"):rep(max + 1), columns = { "a" } } } }) end,
        d.name .. ": an explicit index name over the limit is refused", tostring(max))
    local fkSql = d:alterTable(LONG_TABLE .. "_more", { foreignKeys = { fk({ column = ("c"):rep(30) }) } })[1]
    local fkName = fkSql:match("CONSTRAINT [`\"]([^`\"]+)[`\"]")
    T.check(fkName ~= nil and #fkName <= max, ("%s: a long generated foreign key name fits (%s)"):format(d.name, tostring(fkName)))
    local idxSql = d:alterTable("t", { indexes = { { columns = { ("c"):rep(40), ("d"):rep(40) } } } })[1]
    local idxName = idxSql:match("INDEX [%a ]*[`\"]([^`\"]+)[`\"]")
    T.check(idxName ~= nil and #idxName <= max, ("%s: a long generated index name fits (%s)"):format(d.name, tostring(idxName)))
end)
T.eq(MySQL:alterTable("t", { indexes = { { columns = { "a", "b" } } } })[1], "ALTER TABLE `t` ADD INDEX `idx_a_b` (`a`, `b`)",
    "mysql: a short generated index name is unchanged")

-- ─── Raw column types (CHANGE COLUMN) ───

T.section("raw column types")

local function info(fields)
    return setmetatable(fields, { __index = { nullable = true, autoIncrement = false, primary = false } })
end
local function change(fields) return MySQL:changeColumn("t", "a", "b", info(fields)) end

for _, rawType in ipairs({
    "int(11)", "int(10) unsigned", "int(10) unsigned zerofill", "bigint(20) unsigned", "varchar(60)", "decimal(10,2)",
    "decimal(10, 2) unsigned", "enum('a','b''c','d\\\\e')", "set('x','y')", "timestamp(3)", "double", "longtext", "char(36)",
    "binary(16)", "tinyint(1)", "geometry", "uuid", "ENUM('a, DROP COLUMN x')",
}) do
    T.match(change({ rawType = rawType }), "CHANGE COLUMN `a` `b` " .. rawType:gsub("%p", "%%%0"), "accepted: " .. rawType)
end
for _, rawType in ipairs({
    "int, DROP COLUMN secret", "int -- x", "int # x", "int /* x */", "enum('a\\')", "enum('a'", "int(11", "int)",
    "int(11) unsigned, ADD COLUMN y INT", "varchar(60) CHARACTER SET x", "int(a)", "int(1,2,3)", "enum('a') x",
    "decimal(10,2) DEFAULT 1", "int; DROP TABLE x", "", "(11)", "enum('a',)", "enum('a' 'b')",
}) do
    T.raises(function() change({ rawType = rawType }) end, "refused: " .. rawType, "column type")
end

T.section("expression defaults")

T.eq(change({ rawType = "timestamp", nullable = false, default = "current_timestamp()", defaultIsExpression = true }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` timestamp NOT NULL DEFAULT current_timestamp()", "current_timestamp() kept bare")
T.eq(change({ rawType = "timestamp(3)", default = "CURRENT_TIMESTAMP(3)", defaultIsExpression = true }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` timestamp(3) NULL DEFAULT CURRENT_TIMESTAMP(3)", "CURRENT_TIMESTAMP(3) kept bare")
T.eq(change({ rawType = "char(36)", default = "uuid()", defaultIsExpression = true }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` char(36) NULL DEFAULT (uuid())", "another expression is wrapped in parentheses")
for _, default in ipairs({
    "x(1), DROP COLUMN s", "1 -- x", "1 # x", "f(1) /* x */", "f(1)) , DROP COLUMN s, ADD (y", "'a", "f(1); DROP TABLE x",
    "(1", "1)",
}) do
    T.raises(function() change({ rawType = "int", default = default, defaultIsExpression = true }) end,
        "refused expression default: " .. default, "DEFAULT")
end
T.eq(change({ rawType = "varchar(80)", default = "f(1), DROP COLUMN x", defaultIsExpression = false }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` varchar(80) NULL DEFAULT 'f(1), DROP COLUMN x'", "a literal default is quoted")

-- ─── MariaDB < 10.5.2: full column rebuild ───

T.section("CHANGE COLUMN keeps the whole definition")

T.eq(change({ rawType = "varchar(60)", nullable = false, charset = "utf8mb4", collation = "utf8mb4_bin", comment = "it's a token" }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` varchar(60) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL COMMENT 'it''s a token'",
    "character set, collation and comment are kept")
T.eq(change({ rawType = "timestamp(3)", nullable = false, default = "current_timestamp(3)", defaultIsExpression = true,
    onUpdateCurrentTimestamp = true, onUpdateExpression = "current_timestamp(3)" }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` timestamp(3) NOT NULL DEFAULT current_timestamp(3) ON UPDATE current_timestamp(3)",
    "the ON UPDATE precision is kept")
T.eq(change({ rawType = "int(11)", invisible = true }),
    "ALTER TABLE `t` CHANGE COLUMN `a` `b` int(11) NULL DEFAULT NULL INVISIBLE", "an invisible column stays invisible")
T.raises(function() change({ rawType = "int(11)", generationExpression = "`x` + 1" }) end,
    "a generated column is not rebuilt", "generated")
T.raises(function() change({ rawType = "varchar(60)", collation = "utf8mb4_bin; DROP TABLE x" }) end,
    "a collation that is not a name is refused", "collation")
T.raises(function() change({ rawType = "varchar(60)", charset = "utf8mb4 COLLATE x" }) end,
    "a character set that is not a name is refused", "character set")
T.raises(function() change({ rawType = "timestamp", onUpdateCurrentTimestamp = true, onUpdateExpression = "x(), DROP COLUMN y" }) end,
    "an ON UPDATE that is not CURRENT_TIMESTAMP is refused", "ON UPDATE")

local maria104 = Dialect.forServer({ dialect = "mysql", flavor = "mariadb", serverVersion = "10.4.32-MariaDB" })
local mysql84 = Dialect.forServer({ dialect = "mysql", flavor = "mysql", serverVersion = "8.4.3" })

local sql = maria104:columnsQuery("users")
for _, column in ipairs({ "CHARACTER_SET_NAME", "COLLATION_NAME", "COLUMN_COMMENT", "GENERATION_EXPRESSION" }) do
    T.match(sql, column, "columnsQuery reads " .. column)
end

local function readOne(d, row)
    local _, _, read = d:columnsQuery("users")
    local base = { column_name = "c", column_type = "varchar(60)", data_type = "varchar", is_nullable = "YES",
        column_key = "", extra = "" }
    for key, value in pairs(row) do base[key] = value end
    return read({ base })[1]
end

local token = readOne(maria104, { character_set_name = "utf8mb4", collation_name = "utf8mb4_bin",
    column_comment = "license", generation_expression = nil })
T.eq(token.charset, "utf8mb4", "the character set is read")
T.eq(token.collation, "utf8mb4_bin", "the collation is read")
T.eq(token.comment, "license", "the comment is read")
T.eq(token.generationExpression, nil, "a plain column has no generation expression")
T.eq(readOne(maria104, { column_comment = "" }).comment, nil, "an empty comment is no comment")
T.eq(readOne(mysql84, { generation_expression = "" }).generationExpression, nil, "MySQL's empty expression is none")
T.eq(readOne(maria104, { generation_expression = "`a` + 1", extra = "VIRTUAL GENERATED" }).generationExpression, "`a` + 1",
    "a generated column is read")
local precise = readOne(maria104, { column_type = "timestamp(3)", data_type = "timestamp", is_nullable = "NO",
    column_default = "current_timestamp(3)", extra = "on update current_timestamp(3)" })
T.eq(precise.onUpdateExpression, "current_timestamp(3)", "the ON UPDATE expression is read with its precision")
T.eq(precise.onUpdateCurrentTimestamp, true, "ON UPDATE CURRENT_TIMESTAMP is flagged")
T.eq(readOne(maria104, { extra = "INVISIBLE" }).invisible, true, "MariaDB INVISIBLE is read")

T.section("MySQL defaults per engine")

local hostile = "f(1), DROP COLUMN x, ADD COLUMN y INT DEFAULT (1)"
local fromMySQL = readOne(mysql84, { column_default = hostile })
T.eq(fromMySQL.default, hostile, "MySQL 8: an unquoted default is kept as text")
T.eq(fromMySQL.defaultIsExpression, false, "MySQL 8: without DEFAULT_GENERATED it is a literal, never SQL")
T.eq(readOne(mysql84, { column_default = "uuid()", extra = "DEFAULT_GENERATED" }).defaultIsExpression, true,
    "MySQL 8: DEFAULT_GENERATED marks an expression")
T.eq(readOne(mysql84, { column_default = "NULL" }).default, "NULL", "MySQL 8: the text NULL is a literal default")
T.eq(readOne(maria104, { column_default = "current_timestamp()" }).defaultIsExpression, true,
    "MariaDB: an unquoted default is an expression (literals are quoted)")
T.eq(readOne(maria104, { column_default = "'x'" }).default, "x", "MariaDB: a quoted literal is unquoted")
T.eq(readOne(maria104, { column_default = "NULL" }).default, nil, "MariaDB: NULL is no default")
T.eq(readOne(MySQL, { column_default = hostile }).defaultIsExpression, false,
    "unknown engine: an unquoted default that is not CURRENT_TIMESTAMP is a literal")
T.eq(readOne(MySQL, { column_default = "current_timestamp()" }).defaultIsExpression, true,
    "unknown engine: current_timestamp() is an expression")

-- ─── Introspection readers ───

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
T.eq(pg.data.generationExpression, nil, "a plain column has no generation expression")

local pgColumnsSql = PG:columnsQuery("users")
T.match(pgColumnsSql, "is_generated", "postgres: columnsQuery reads is_generated")
T.match(pgColumnsSql, "^SELECT c%.table_schema, ", "postgres: columnsQuery reads the schema it introspected")
local pgGenerated = readPg({
    { column_name = "doubled", data_type = "integer", is_nullable = "YES", is_identity = "NO", is_primary = false,
      is_generated = "ALWAYS", generation_expression = "(money * 2)" },
    { column_name = "plain", data_type = "integer", is_nullable = "YES", is_identity = "NO", is_primary = false,
      is_generated = "NEVER" },
})
T.eq(pgGenerated[1].generationExpression, "(money * 2)", "postgres: a GENERATED ALWAYS AS column keeps its expression")
T.eq(pgGenerated[2].generationExpression, nil, "postgres: is_generated NEVER is a plain column")

local _, _, readTables = PG:listTablesQuery()
T.eq(table.concat(readTables({ { table_name = "a" }, { table_name = "b" } }), ","), "a,b", "listTables reads the names")
local _, existsParams = MySQL:columnExistsQuery("users", "email")
T.eq(table.concat(existsParams, ","), "users,email", "columnExists binds the table and the column")

-- ─── castParam for every model field type ───

T.section("castParam per field type")

local CASTS = {
    string = "TEXT", number = "INTEGER", float = "DOUBLE PRECISION", boolean = "BOOLEAN", json = "JSONB",
    date = "DATE", datetime = "TIMESTAMP", timestamp = "TIMESTAMPTZ",
}
for fieldType, sqlType in pairs(CASTS) do
    T.eq(PG:castParam(fieldType), ("CAST(? AS %s)"):format(sqlType), "postgres: castParam(" .. fieldType .. ")")
    T.eq(MySQL:castParam(fieldType), "?", "mysql: castParam(" .. fieldType .. ")")
end
T.eq(PG:castParam("auto"), "?", "postgres: auto (TEXT holding any Lua value) is not cast")
T.eq(PG:castParam("double"), "CAST(? AS DOUBLE PRECISION)", "postgres: the column type double too")

T.finish()
