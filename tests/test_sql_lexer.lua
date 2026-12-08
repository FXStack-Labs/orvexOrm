-- tests/test_sql_lexer.lua
-- utils/sql_lexer.lua: spans, statement verbs, top-level splitting, column lists,
-- written tables and string lists, under the MySQL and PostgreSQL rules, plus a
-- fixed-seed fuzz (no error, spans cover the input, same answers as the 1.x scanner).
-- Run: sh scripts/lua-tests.sh tests/test_sql_lexer.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Lexer = require("utils.sql_lexer")
local WrittenTables = require("utils.sql_written_tables")

local MY = Lexer.RULES.mysql
local PG = Lexer.RULES.postgres

---@param list string[]|nil
---@return string
local function show(list)
    if list == nil then return "nil" end
    return "{" .. table.concat(list, "|") .. "}"
end

---@param quote string
---@return fun(name: string): string
local function quoter(quote)
    return function(name)
        local parts = {}
        for part in (name .. "."):gmatch("(.-)%.") do parts[#parts + 1] = part == "*" and part or (quote .. part .. quote) end
        return table.concat(parts, ".")
    end
end
local backtick, dquote = quoter("`"), quoter('"')

-- ─── Spans ───

T.section("spans")

local function kinds(sql, rules)
    local out = {}
    for _, span in ipairs(Lexer.spans(sql, rules)) do
        out[#out + 1] = span.kind .. ":" .. sql:sub(span.from, span.to)
    end
    return table.concat(out, " ")
end

T.eq(kinds("SELECT 'a' FROM `t`", MY), "code:SELECT  string:'a' code: FROM  identifier:`t`", "MySQL: string and backtick identifier")
T.eq(kinds([[SELECT 'it\'s' x]], MY), [[code:SELECT  string:'it\'s' code: x]], "MySQL: \\' stays inside the string")
T.eq(kinds([[SELECT 'it\'s' x]], PG), [[code:SELECT  string:'it\' code:s string:' x]], "PostgreSQL: a backslash does not escape in a standard string")
T.eq(kinds([[SELECT E'it\'s' x]], PG), [[code:SELECT  string:E'it\'s' code: x]], "PostgreSQL: E'...' honours backslash escapes")
T.eq(kinds([[SELECT e'a\\' x]], PG), [[code:SELECT  string:e'a\\' code: x]], "PostgreSQL: lower-case e'...' too")
T.eq(kinds("SELECT 'a''b'", PG), "code:SELECT  string:'a''b'", "a doubled quote stays inside the string")
T.eq(kinds('SELECT "a" FROM t', MY), 'code:SELECT  string:"a" code: FROM t', 'MySQL: "..." is a string')
T.eq(kinds('SELECT "a""b" FROM t', PG), 'code:SELECT  identifier:"a""b" code: FROM t', 'PostgreSQL: "..." is an identifier, "" doubled')
T.eq(kinds("SELECT $$a'b$$, $fn$ x $$ y $fn$", PG), "code:SELECT  string:$$a'b$$ code:,  string:$fn$ x $$ y $fn$",
    "PostgreSQL: dollar quotes, tagged and untagged")
T.eq(kinds("SELECT $1, a$b$ FROM t", PG), "code:SELECT $1, a$b$ FROM t", "PostgreSQL: $1 and a$b$ are not dollar quotes")
T.eq(kinds("SELECT $$a", PG), "code:SELECT  string:$$a", "an unterminated dollar quote runs to the end")
T.eq(kinds("SELECT 1 # c\nFROM t", MY), "code:SELECT 1  comment:# c\n code:FROM t", "MySQL: # comment")
T.eq(kinds("SELECT 1 # c", PG), "code:SELECT 1 # c", "PostgreSQL: # is an operator")
T.eq(kinds("SELECT 1 --c\n", MY), "code:SELECT 1 --c\n", "MySQL: -- needs a space after it")
T.eq(kinds("SELECT 1 --c\n", PG), "code:SELECT 1  comment:--c\n", "PostgreSQL: -- alone starts a comment")
T.eq(kinds("SELECT 1 -- c\rx", PG), "code:SELECT 1  comment:-- c\r code:x", "PostgreSQL: a comment ends at \\r")
T.eq(kinds("a /* x /* y */ z */ b", PG), "code:a  comment:/* x /* y */ z */ code: b", "PostgreSQL: block comments nest")
T.eq(kinds("a /* x /* y */ z */ b", MY), "code:a  comment:/* x /* y */ code: z */ b", "MySQL: block comments do not nest")
T.eq(kinds("a /*! 'x' */ b", MY), "code:a /*!  string:'x' code: */ b", "MySQL: /*! */ is code")
T.eq(kinds("a /*M!1 x */ b", MY), "code:a /*M!1 x */ b", "MariaDB: /*M! */ is code")
T.eq(kinds("a /* open", MY), "code:a  comment:/* open", "an unterminated block comment runs to the end")
T.eq(kinds("a /* x /* y */ b", PG), "code:a  comment:/* x /* y */ b", "PostgreSQL: an unclosed outer comment runs to the end")
T.eq(Lexer.spans("a /* open", MY)[2].unterminated, true, "an unterminated comment is flagged")
T.eq(Lexer.spans("'open", MY)[1].unterminated, true, "an unterminated string is flagged")
T.eq(Lexer.spans([['a\']], MY)[1].unterminated, true, "MySQL: a string ending on an escaped quote is unterminated")
T.eq(Lexer.spans("'a' /* b */", MY)[1].unterminated, nil, "a closed string is not flagged")
T.eq(kinds("'open", MY), "string:'open", "an unterminated string runs to the end")
T.eq(kinds("", MY), "", "empty input: no span")

-- ─── Statement verbs ───

T.section("sqlVerb / isReadStatement")

T.eq(Lexer.sqlVerb("  (select 1)", MY), "SELECT", "leading spaces and parentheses are skipped")
T.eq(Lexer.sqlVerb("/* a */ -- b\n# c\nDELETE FROM t", MY), "DELETE", "MySQL comments are skipped")
T.eq(Lexer.sqlVerb("--x\nUPDATE t SET a = 1", PG), "UPDATE", "PostgreSQL: -- without a space is skipped")
T.eq(Lexer.sqlVerb("--x\nUPDATE t SET a = 1", MY), nil, "MySQL: --x is not a comment")
T.eq(Lexer.sqlVerb("/* a /* b */ c */ SELECT 1", PG), "SELECT", "PostgreSQL: a nested comment is skipped whole")
T.eq(Lexer.sqlVerb("/*! UPDATE t */ SELECT 1", MY), nil, "an executable comment is not skipped")
T.eq(Lexer.sqlVerb("/* open SELECT", MY), nil, "an unterminated comment gives no verb")
T.eq(Lexer.sqlVerb("# x\nSELECT 1", PG), nil, "PostgreSQL: # is not a comment")
T.eq(Lexer.isReadStatement("CALL p()", MY), true, "CALL is a read")
T.eq(Lexer.isReadStatement("WITH x AS (SELECT 'update') SELECT * FROM x", PG), true, "WITH ... SELECT is a read")
T.eq(Lexer.isReadStatement("WITH x AS (SELECT 1) DELETE FROM t", PG), false, "WITH ... DELETE is a write")
T.eq(Lexer.isReadStatement('WITH "update" AS (SELECT 1) SELECT * FROM "update"', PG), true,
    "PostgreSQL: a quoted identifier named update is skipped")
T.eq(Lexer.isReadStatement("INSERT INTO t VALUES (1)", MY), false, "INSERT is a write")

-- ─── Top-level split and column lists ───

T.section("splitTopLevel / quoteColumnList")

T.eq(table.concat(Lexer.splitTopLevel([[a, 'it\'s, b', c]], MY), "|"), [[a| 'it\'s, b'| c]],
    "MySQL: \\' does not end the string (1.x split it in two)")
T.eq(table.concat(Lexer.splitTopLevel("f(a, b), c", MY), "|"), "f(a, b)| c", "commas inside parentheses are kept")
T.eq(table.concat(Lexer.splitTopLevel([[E'x\', y', z]], PG), "|"), [[E'x\', y'| z]], "PostgreSQL: E-string escapes")
T.eq(table.concat(Lexer.splitTopLevel('"a,b", c', PG), "|"), '"a,b"| c', "PostgreSQL: comma in a quoted identifier")
T.eq(table.concat(Lexer.splitTopLevel("$$a,b$$, c", PG), "|"), "$$a,b$$| c", "PostgreSQL: comma in a dollar quote")
T.eq(Lexer.quoteColumnList("id, users.name, t.*, *, COUNT(*) AS n", MY, backtick),
    "`id`, `users`.`name`, `t`.*, *, COUNT(*) AS n", "plain columns quoted, expressions kept (MySQL)")
T.eq(Lexer.quoteColumnList("id, users.name, NULL", PG, dquote), '"id", "users"."name", NULL',
    "plain columns quoted, keywords kept (PostgreSQL)")
T.eq(Lexer.quoteColumnList([[id, 'it\'s, x' AS label]], MY, backtick), [[`id`, 'it\'s, x' AS label]],
    "MySQL: a literal with \\' stays one entry")

-- ─── Written tables ───

T.section("writtenTables")

local cases = {
    { MY, "SELECT * FROM users", "{}" },
    { MY, "INSERT INTO `users` (a) VALUES (?)", "{users}" },
    { MY, "INSERT INTO users (a) VALUES ('x;y')", "{users}", "a ; inside a string is not a second statement" },
    { MY, "UPDATE users SET a = 1; DROP TABLE x", "nil" },
    { MY, "UPDATE users SET a = 1 -- ;\n", "{users}", "a ; inside a comment is not a second statement" },
    { MY, "UPDATE users SET a = 1;;  ", "{users}", "trailing semicolons are ignored" },
    { MY, "REPLACE INTO `db`.`users` (a) VALUES (?)", "{users}" },
    { MY, "DELETE u FROM users u JOIN posts p ON 1", "nil" },
    { MY, "WITH t AS (SELECT 'update') SELECT 1", "{}", "a write word inside a string is not a write" },
    { MY, "WITH t AS (SELECT 1) UPDATE users SET a = 1", "nil" },
    { MY, "ALTER TABLE users ADD c INT", "nil" },
    { MY, 'INSERT INTO "users" (a) VALUES (?)', "nil", 'MySQL: "users" is a string, not a table' },
    { PG, 'INSERT INTO "users" ("a") VALUES (?) RETURNING "id"', "{users}" },
    { PG, 'INSERT INTO "public"."users" ("a") VALUES (?)', "{users}" },
    { PG, 'UPDATE "users" SET "a" = ? WHERE "id" = ?', "{users}" },
    { PG, "UPDATE ONLY users SET a = 1", "{users}" },
    { PG, 'DELETE FROM ONLY "logs" WHERE id = ?', "{logs}" },
    { PG, "DELETE FROM logs USING users WHERE logs.uid = users.id", "nil" },
    { PG, "TRUNCATE ONLY t", "{t}" },
    { PG, "TRUNCATE TABLE ONLY t", "{t}" },
    { PG, "INSERT INTO t AS x (a) VALUES (1) ON CONFLICT (a) DO NOTHING", "{t}" },
    { PG, "MERGE INTO t USING s ON t.id = s.id WHEN MATCHED THEN DELETE", "nil" },
    { PG, "UPDATE t SET a = $$;$$", "{t}", "a ; inside a dollar quote is not a second statement" },
    { MY, [[UPDATE a SET x = '\'; DELETE FROM b; -- ']], "nil",
        "a backslash in a string and a ; : NO_BACKSLASH_ESCAPES could end the string earlier" },
    { MY, [[UPDATE a SET x = 'C:\\dir']], "{a}", "a backslash without a ; is one statement" },
    { PG, [[UPDATE a SET x = E'\''; DELETE FROM b]], "nil", "PostgreSQL: a second statement is still seen" },
    { PG, "TRUNCATE users, bans", "nil", "S9: TRUNCATE of several tables flushes" },
    { PG, "TRUNCATE TABLE users, bans RESTART IDENTITY", "nil", "S9: TRUNCATE TABLE list flushes" },
    { PG, "TRUNCATE users CASCADE", "nil", "S9: TRUNCATE CASCADE flushes" },
    { PG, "TRUNCATE users RESTART IDENTITY", "{users}", "TRUNCATE RESTART IDENTITY of one table" },
    { MY, "TRUNCATE TABLE users", "{users}" },
    { PG, "EXPLAIN ANALYZE DELETE FROM bans", "nil", "S9: EXPLAIN ANALYZE of a write runs it" },
    { PG, "EXPLAIN (ANALYZE) UPDATE bans SET a = 1", "nil", "S9: EXPLAIN (ANALYZE) of a write runs it" },
    { MY, "EXPLAIN ANALYZE DELETE FROM bans", "nil", "S9: MySQL EXPLAIN ANALYZE of a write" },
    { PG, "EXPLAIN SELECT * FROM users", "{}", "EXPLAIN of a read stays a read" },
    { MY, "DELETE FROM a --\1 'x\n, b USING a JOIN b ON a.id = b.id -- '", "nil",
        "MySQL: -- before a control character is a comment, so the second table is seen" },
}
for _, case in ipairs(cases) do
    local rules, sql, expected, label = case[1], case[2], case[3], case[4]
    T.eq(show(WrittenTables.writtenTables(sql, rules)), expected, ("%s: %s"):format(rules.name, label or sql))
end
T.eq(WrittenTables.bareTableName('"Public"."Users"'), "Users", "bareTableName strips double quotes and the schema")
T.eq(WrittenTables.bareTableName("`db`.`users`"), "users", "bareTableName strips backticks and the schema")

-- ─── String lists (ENUM values) ───

T.section("stringList")

T.eq(table.concat(Lexer.stringList([[enum('a','b''c','d\\e',' x, y')]], MY), "|"), [[a|b'c|d\e| x, y]],
    "MySQL: ENUM values with doubled quotes and backslashes")
T.eq(table.concat(Lexer.stringList("CHECK (kind IN ('a', 'it''s'))", PG), "|"), "a|it's", "PostgreSQL: values of a CHECK IN")
T.eq(#Lexer.stringList("int(11)", MY), 0, "no string: empty list")

-- ─── Helpers and Query delegate (MySQL rules) ───

T.section("Helpers / Query / the MySQL dialect delegate to the lexer")

local Helpers = require("utils.helpers")
local Query = require("core.query")
local MySQLDialect = require("database.dialect").get("mysql")
T.eq(MySQLDialect:quoteColumnList([[id, 'it\'s, x' AS label]]), [[`id`, 'it\'s, x' AS label]],
    "the MySQL quoteColumnList keeps a literal with \\' whole (1.x split it)")
T.eq(Helpers.sqlVerb("# c\nSELECT 1"), "SELECT", "Helpers.sqlVerb uses the MySQL rules")
T.eq(Helpers.isReadStatement("WITH a AS (SELECT 1) SELECT 2"), true, "Helpers.isReadStatement uses the lexer")
T.eq(show(Query.writtenTables("UPDATE `users` SET a = 'x;y'")), "{users}", "Query.writtenTables ignores a ; in a string")

-- ─── Linear time on hostile input ───

T.section("linear time")

-- n / 2n ratio instead of a CPU budget (A-13): a slow runner changes the times, not the ratio.
local Scaling = require("tests.support.scaling")

--- Hostile shapes of size n: unclosed comments, nested comments, a long run of blanks.
local HOSTILE = {
    { label = "unclosed comments", build = function(n) return "SELECT " .. ("/*"):rep(n) end },
    { label = "nested comments", build = function(n) return "SELECT " .. ("/*"):rep(n) .. ("*/"):rep(n) .. " x" end },
    { label = "a long blank run", build = function(n) return "UPDATE t SET a = 1" .. (" "):rep(4 * n) .. "x" end },
}
local HOSTILE_SIZE = 12500

for _, rules in ipairs({ MY, PG }) do
    for _, shape in ipairs(HOSTILE) do
        local ok, detail = Scaling.check(shape.build, function(sql)
            Lexer.spans(sql, rules)
            WrittenTables.writtenTables(sql, rules)
            Lexer.sqlVerb(sql, rules)
        end, HOSTILE_SIZE)
        T.check(ok, ("%s: %s grows linearly: %s"):format(rules.name, shape.label, detail))
    end
end

-- ─── Fuzz (fixed seed) ───

T.section("fuzz")

--- 1.x scanner of utils/helpers.lua (quotes toggled, no escape, no comment), kept as
--- the reference for inputs without backslashes and comments.
local function legacySplit(list)
    local entries, start, depth, quote = {}, 1, 0, nil
    for i = 1, #list do
        local c = list:sub(i, i)
        if quote then
            if c == quote then quote = nil end
        elseif c == "'" or c == '"' or c == "`" then
            quote = c
        elseif c == "(" then
            depth = depth + 1
        elseif c == ")" then
            depth = depth - 1
        elseif depth == 0 and c == "," then
            entries[#entries + 1] = list:sub(start, i - 1)
            start = i + 1
        end
    end
    entries[#entries + 1] = list:sub(start)
    return table.concat(entries, "|")
end

local FRAGMENTS = {
    "a", "b1", " ", ",", "(", ")", "'", "''", '"', "`", "x'y'", "`c`", '"d"', "SELECT", "\n",
    "\\", "--", "-- ", "#", "/*", "*/", "/*!", "$$", "$t$", "E'", "?", ";", "u.v",
}
local SAFE = { ["\\"] = false, ["--"] = false, ["-- "] = false, ["#"] = false, ["/*"] = false,
    ["*/"] = false, ["/*!"] = false, ["$$"] = false, ["$t$"] = false, ["E'"] = false }

math.randomseed(20261121)
local ok, crashes, mismatches = 0, 0, 0
for _ = 1, 3000 do
    local parts, safe = {}, true
    for _ = 1, math.random(0, 14) do
        local fragment = FRAGMENTS[math.random(#FRAGMENTS)]
        if SAFE[fragment] == false then safe = false end
        parts[#parts + 1] = fragment
    end
    local sql = table.concat(parts)
    for _, rules in ipairs({ MY, PG }) do
        local fine, err = pcall(function()
            local cursor = 1
            for _, span in ipairs(Lexer.spans(sql, rules)) do
                assert(span.from == cursor and span.to >= span.from, "spans must be contiguous")
                cursor = span.to + 1
            end
            assert(cursor == #sql + 1, "spans must cover the input")
            Lexer.sqlVerb(sql, rules)
            Lexer.isReadStatement(sql, rules)
            WrittenTables.writtenTables(sql, rules)
            Lexer.quoteColumnList(sql, rules, backtick)
            assert(table.concat(Lexer.splitTopLevel(sql, rules), ",") == sql, "split must keep every character")
        end)
        if not fine then
            crashes = crashes + 1
            if crashes <= 3 then print("    fuzz failure on " .. string.format("%q", sql) .. ": " .. tostring(err)) end
        end
    end
    if safe and table.concat(Lexer.splitTopLevel(sql, MY), "|") ~= legacySplit(sql) then
        mismatches = mismatches + 1
        if mismatches <= 3 then print("    1.x mismatch on " .. string.format("%q", sql)) end
    end
    ok = ok + 1
end
T.eq(crashes, 0, ("%d random inputs, both rule sets: no error, spans cover the input"):format(ok))
T.eq(mismatches, 0, "MySQL split identical to the 1.x scanner without backslashes or comments")

T.finish()
