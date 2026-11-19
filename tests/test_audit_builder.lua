-- tests/test_audit_builder.lua
-- Audit batch "builder, raw SQL, helpers":
--   SQL-2 raw params must be bindable, without nil holes;
--   SQL-7 having() binds every vararg and combines successive calls;
--   SQL-4 pluck() always quotes its column;
--   SQL-6 Helpers.escapeLike / ORM.escapeLike;
--   SQL-5 identifier caches are bounded;
--   R2   sum/avg/min/max over grouped, HAVING or DISTINCT queries;
--   R3   min/max only convert canonical decimal strings;
--   R6   after()/before() cursors survive an orWhere;
--   W2   cached rows are deep-copied before wrapping;
--   DRV-3 commit() reports partial commits and their cause;
--   DRV-4 sqlVerb skips comments, CALL is a read, WITH follows its statement.

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local ORM         = require("core.orm")
local Builder     = require("core.builder")
local Helpers     = require("utils.helpers")
local Adapter     = require("database.adapter")
local Transaction = require("core.transaction")
local Logger      = require("utils.logger")

-- ─── Fixtures ──────────────────────────────────────────────────────

--- Adapter double: records statements and answers with `rowsFor(sql)`.
---@param rowsFor? fun(sql: string, params: any[]): any
local function recordingAdapter(rowsFor)
    local adapter = { log = {} }
    function adapter:execute(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        return rowsFor and rowsFor(sql, params) or {}
    end
    function adapter:scalar(sql, params)
        self.log[#self.log + 1] = { sql = sql, params = params }
        return 1
    end
    return adapter
end

local function users(adapter)
    return Builder.new("users", adapter or recordingAdapter(), nil, nil, "id")
end

local CLIENT_TABLE = { token = 1 }

-- ─── SQL-2: raw params are bindable ────────────────────────────────

T.section("SQL-2 raw params")

T.raises(function() users():whereRaw("token = ?", { CLIENT_TABLE }) end,
    "whereRaw refuses a table param", "string, number or boolean")
T.raises(function() users():whereRaw("a = ? AND b = ?", { 1, nil, 3 }) end,
    "whereRaw refuses a nil hole", "nil hole")
T.raises(function() users():whereInSub("id", "SELECT id FROM bans WHERE x = ?", { CLIENT_TABLE }) end,
    "whereInSub refuses a table param", "string, number or boolean")
T.raises(function() users():whereNotInSub("id", "SELECT id FROM bans WHERE x = ?", { CLIENT_TABLE }) end,
    "whereNotInSub refuses a table param", "string, number or boolean")
T.raises(function() users():whereExists("SELECT 1 FROM bans WHERE x = ?", { CLIENT_TABLE }) end,
    "whereExists refuses a table param", "string, number or boolean")
T.raises(function() users():having("COUNT(*) > ?", CLIENT_TABLE) end,
    "having refuses a table param", "string, number or boolean")
T.raises(function() ORM.raw("SELECT * FROM users WHERE token = ?", { CLIENT_TABLE }) end,
    "ORM.raw refuses a table param", "string, number or boolean")
T.raises(function() ORM.rawExec("DELETE FROM users WHERE token = ?", { CLIENT_TABLE }) end,
    "ORM.rawExec refuses a table param", "string, number or boolean")
T.raises(function() ORM.raw("SELECT * FROM users WHERE a = ? AND b = ?", { 1, nil, 3 }) end,
    "ORM.raw refuses a nil hole", "nil hole")
T.raises(function() Transaction.new(recordingAdapter()):addRaw("UPDATE t SET a = ?", { CLIENT_TABLE }) end,
    "tx:addRaw refuses a table param", "string, number or boolean")

local okSql, okParams = users():whereRaw("money > ? AND job = ?", { 5, "police" }):toSQL()
T.match(okSql, "%(money > %? AND job = %?%)", "whereRaw still accepts scalar params")
T.eq(#okParams, 2, "whereRaw binds both scalar params")
T.eq(Helpers.isOp(nil), false, "sanity: helpers loaded")

-- ─── SQL-7: having ─────────────────────────────────────────────────

T.section("SQL-7 having")

T.raises(function() users():having("COUNT(*) > ? AND MAX(money) < ?", nil, 5) end,
    "having refuses a nil vararg instead of dropping the params", "nil")

local havingSql, havingParams = users():select("job, COUNT(*) AS n"):groupBy("job")
    :having("COUNT(*) > ?", 2):having("MAX(money) < ?", 500):toSQL()
T.match(havingSql, "HAVING %(COUNT%(%*%) > %?%) AND %(MAX%(money%) < %?%)",
    "a second having is AND-ed with the first")
T.eq(havingParams[1], 2, "first having param kept first")
T.eq(havingParams[2], 500, "second having param appended")

T.raises(function() users():having(nil) end, "having refuses a non-string clause", "[OrvexORM] having()")

local soloSql = users():groupBy("job"):having("COUNT(*) > ?", 2):toSQL()
T.match(soloSql, "HAVING COUNT%(%*%) > %?$", "a single having stays unwrapped")

-- ─── SQL-4: pluck quotes ───────────────────────────────────────────

T.section("SQL-4 pluck")

local pluckAdapter = recordingAdapter()
users(pluckAdapter):pluck("CURRENT_USER")
T.match(pluckAdapter.log[1].sql, "^SELECT `CURRENT_USER` FROM", "pluck quotes a keyword-like column")
users(pluckAdapter):pluck("123")
T.match(pluckAdapter.log[2].sql, "^SELECT `123` FROM", "pluck quotes a numeric column name")
users(pluckAdapter):pluck("users.id")
T.match(pluckAdapter.log[3].sql, "^SELECT `users`%.`id` FROM", "pluck still quotes a qualified column")

-- ─── SQL-6: escapeLike ─────────────────────────────────────────────

T.section("SQL-6 escapeLike")

T.eq(Helpers.escapeLike("50%_off\\"), "50\\%\\_off\\\\", "escapeLike escapes %, _ and backslash")
T.eq(Helpers.escapeLike("plain"), "plain", "escapeLike keeps ordinary text")
T.eq(ORM.escapeLike, Helpers.escapeLike, "ORM.escapeLike is exposed")
T.raises(function() Helpers.escapeLike(CLIENT_TABLE) end, "escapeLike refuses a non-string", "[OrvexORM]")

-- ─── SQL-5: bounded identifier caches ──────────────────────────────

T.section("SQL-5 identifier caches")

local IDENTIFIERS = 60000
collectgarbage("collect")
local before = collectgarbage("count")
for i = 1, IDENTIFIERS do
    local name = "client_key_" .. i
    Helpers.assertSafeIdentifier(name)
    Helpers.quoteId(name)
end
collectgarbage("collect")
local grownKb = collectgarbage("count") - before
T.check(grownKb < 1024, ("identifier caches stay bounded (grew %.0f KB)"):format(grownKb))
T.check(type(Helpers.IDENTIFIER_CACHE_LIMIT) == "number", "Helpers.IDENTIFIER_CACHE_LIMIT is exposed")
T.eq(Helpers.quoteId("money"), "`money`", "quoteId still works after a cache reset")

-- ─── R2: aggregates over reshaped queries ──────────────────────────

T.section("R2 aggregates")

local groupedAdapter = recordingAdapter(function() return { { val = "100" } } end)
local total = users(groupedAdapter):select("parent_id, SUM(money) AS total"):groupBy("parent_id"):sum("total")
T.eq(total, 100, "grouped sum returns the outer aggregate")
T.match(groupedAdapter.log[1].sql,
    "^SELECT SUM%(`t`%.`total`%) AS val FROM %(SELECT `parent_id`, SUM%(money%) AS total FROM `users` GROUP BY `parent_id`%) AS t$",
    "grouped sum wraps the query in a derived table")

local distinctAdapter = recordingAdapter()
users(distinctAdapter):distinct():max("users.money")
T.match(distinctAdapter.log[1].sql,
    "^SELECT MAX%(`t`%.`money`%) AS val FROM %(SELECT DISTINCT `users`%.%* FROM `users`%) AS t$",
    "distinct max qualifies the bare column with the derived alias")

local havingAdapter = recordingAdapter()
users(havingAdapter):select("job, COUNT(*) AS n"):having("n > ?", 2):avg("n")
T.match(havingAdapter.log[1].sql, "^SELECT AVG%(`t`%.`n`%) AS val FROM %(SELECT `job`, COUNT%(%*%) AS n FROM `users` HAVING n > %?%) AS t$",
    "having avg wraps the query in a derived table")
T.eq(havingAdapter.log[1].params[1], 2, "having avg keeps the having params")

local plainAdapter = recordingAdapter()
users(plainAdapter):where("job", "police"):sum("money")
T.match(plainAdapter.log[1].sql, "^SELECT SUM%(`money`%) AS val FROM `users` WHERE `job` = %?$",
    "a plain sum keeps the direct form")

-- ─── R3: min/max conversion ────────────────────────────────────────

T.section("R3 min/max")

local function minOf(value)
    return users(recordingAdapter(function() return { { val = value } } end)):min("x")
end

T.eq(minOf("0612345678"), "0612345678", "min keeps a leading-zero string")
T.eq(minOf("0x1F"), "0x1F", "min keeps a hexadecimal string")
T.eq(minOf(" 12 "), " 12 ", "min keeps a padded string")
T.eq(minOf("1e5"), "1e5", "min keeps an exponent string")
T.eq(minOf("42"), 42, "min converts a canonical integer string")
T.eq(minOf("-3.25"), -3.25, "min converts a canonical decimal string")
T.eq(minOf("0.5"), 0.5, "min converts 0.x")
T.eq(minOf("0"), 0, "min converts 0")
T.eq(minOf(7), 7, "min keeps a number")
T.eq(users(recordingAdapter(function() return { { val = "0x10" } } end)):max("x"), "0x10", "max keeps a hexadecimal string")
T.eq(users(recordingAdapter(function() return { { val = "12.50" } } end)):sum("x"), 12.5, "sum still converts with tonumber")

-- ─── R6: cursors survive orWhere ───────────────────────────────────

T.section("R6 cursors")

local afterSql = users():where("name", "a"):orWhere("name", "b"):after("id", 100):toSQL()
T.match(afterSql, "WHERE `id` > %? AND %(`name` = %? OR `name` = %?%)", "after() is a constraint in front of an OR")
local beforeSql = users():before("id", 100):where("name", "a"):orWhere("name", "b"):toSQL()
T.match(beforeSql, "WHERE `id` < %? AND %(`name` = %? OR `name` = %?%)", "before() first then OR stays constrained")

-- ─── W2: deep copy of shared rows ──────────────────────────────────

T.section("W2 wrapRows")

local cachedRows = { { id = 1, meta = { level = 1, tags = { "a" } } } }
local wrapped = Builder.wrapRows(cachedRows, true, function(row) return row end)
wrapped[1].meta.level = 99
wrapped[1].meta.tags[1] = "z"
T.eq(cachedRows[1].meta.level, 1, "editing a nested table of a wrapped row leaves the cache intact")
T.eq(cachedRows[1].meta.tags[1], "a", "nested arrays are copied too")
local ownRows = { { meta = { level = 1 } } }
T.eq(Builder.wrapRows(ownRows, false, function(row) return row end)[1], ownRows[1], "unshared rows are not copied")

local source = { a = { b = { 1 } } }
source.self = source
local copy = Helpers.deepCopy(source)
T.check(copy ~= source and copy.a ~= source.a and copy.a.b ~= source.a.b, "deepCopy copies nested tables")
T.eq(copy.self, copy, "deepCopy keeps cycles")

-- ─── DRV-3: partial commits ────────────────────────────────────────

T.section("DRV-3 commit results")

local function failingSecondDriver()
    local calls = 0
    return {
        execute = function() return {} end,
        scalar = function()
            calls = calls + 1
            if calls == 2 then error("boom", 0) end
            return 1
        end,
    }
end

local events = {}
Logger.setSink(function(_, event) events[#events + 1] = event end)

local partialAdapter = Adapter.new(failingSecondDriver(), { allowNonAtomicTransactions = true })
local success, partial, cause = ORM.transaction(function(tx)
    tx:addRaw("UPDATE a SET v = ?", { 1 })
    tx:addRaw("UPDATE b SET v = ?", { 2 })
end, partialAdapter)
T.eq(success, false, "partial commit: success is false")
T.eq(partial, true, "partial commit: partiallyCommitted is true")
T.match(cause, "query 2 failed: boom", "partial commit: cause is returned")

local logged = false
for _, event in ipairs(events) do
    if tostring(event.message):find("transaction", 1, true) and tostring(event.cause or ""):find("boom", 1, true) then
        logged = true
    end
end
T.check(logged, "partial commit: the cause is logged")
Logger.setSink(nil)

local okTx = Transaction.new(partialAdapter)
T.eq(okTx:commit(), true, "empty commit still returns true")

-- ─── DRV-4: statement verbs ────────────────────────────────────────

T.section("DRV-4 sqlVerb / isReadStatement")

T.eq(Helpers.sqlVerb("/* bans */ SELECT * FROM bans"), "SELECT", "sqlVerb skips a block comment")
T.eq(Helpers.sqlVerb("-- note\nSELECT 1"), "SELECT", "sqlVerb skips a -- comment")
T.eq(Helpers.sqlVerb("# note\n  (SELECT 1)"), "SELECT", "sqlVerb skips a # comment")
T.eq(Helpers.sqlVerb("/* a */ -- b\n/* c */ DELETE FROM t"), "DELETE", "sqlVerb skips several comments")
T.eq(Helpers.sqlVerb("/*! UPDATE t SET a = 1 */ SELECT 1"), nil, "sqlVerb does not skip an executable comment")
T.eq(Helpers.sqlVerb("/* unterminated SELECT"), nil, "sqlVerb: nil for an unterminated comment")
T.eq(Helpers.sqlVerb("WITH x AS (SELECT 1) UPDATE t SET a = 1"), "WITH", "sqlVerb still reports WITH")

T.eq(Helpers.isReadStatement("/* bans */ SELECT * FROM bans"), true, "a commented SELECT is a read")
T.eq(Helpers.isReadStatement("CALL get_users()"), true, "CALL is a read")
T.eq(Helpers.isReadStatement("WITH x AS (SELECT id FROM t) SELECT * FROM x"), true, "WITH ... SELECT is a read")
T.eq(Helpers.isReadStatement("WITH x AS (SELECT id FROM t) UPDATE t JOIN x USING (id) SET a = 1"), false,
    "WITH ... UPDATE is a write")
T.eq(Helpers.isReadStatement("WITH RECURSIVE `update` (n) AS (SELECT 1) DELETE FROM t WHERE id IN (SELECT n FROM `update`)"),
    false, "WITH ... DELETE is a write, quoted names ignored")
T.eq(Helpers.isReadStatement("WITH x AS (SELECT 'it\\'s') SELECT * FROM x"), true,
    "WITH whose statement verb cannot be told stays a read, as before")
T.eq(Helpers.isReadStatement("UPDATE t SET a = 1"), false, "UPDATE is a write")
T.eq(Helpers.isReadVerb("CALL"), false, "isReadVerb keeps CALL out (cache invalidation flushes for procedures)")

T.finish()
