-- tests/test_model_query.lua
-- Model queries: terminal methods, aggregates, operators, pagination, pluck / exists / chunk, whereRaw.
-- Run: sh scripts/lua-tests.sh tests/test_model_query.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

local dbLog, mockResults = Mock.log, Mock.results
local reset = Mock.reset

-- ─── Fixtures ──────────────────────────────────────────────────────

local ORM = require("core.orm")

local User = ORM.model("users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

local ScopedModel = ORM.model("scoped_users", {
    identifier = "string",
    money      = "number",
    job        = "string",
}, { primaryKey = "identifier" })

local TTUser = ORM.model("tt_users", {
    id       = "number",
    name     = "string",
    position = "json",
}, { primaryKey = "id" })

-- ─── Test: Builder Terminal Methods ────────────────────────────────

T.section("Builder Terminal Methods")

reset()
mockResults[1] = { { cnt = 42 } }
local cnt = User.count({ job = "police" })
T.eq(cnt, 42, "Model.count returns correct value")
T.match(dbLog[1].sql, "SELECT COUNT", "count generates COUNT SQL")

reset()
mockResults[1] = { { val = 15000 } }
local total = User.sum("money", { job = "police" })
T.eq(total, 15000, "Model.sum returns correct value")

reset()
mockResults[1] = { { val = 750 } }
local average = User.avg("money", { job = "police" })
T.eq(average, 750, "Model.avg returns correct value")

reset()
mockResults[1] = { { val = 100 } }
local minimum = User.min("money", { job = "police" })
T.eq(minimum, 100, "Model.min returns correct value")

reset()
mockResults[1] = { { val = 9999 } }
local maximum = User.max("money", { job = "police" })
T.eq(maximum, 9999, "Model.max returns correct value")

reset()
mockResults[1] = {
    { identifier = "license:a", money = 900, job = "police" },
    { identifier = "license:b", money = 800, job = "police" },
}
local results = User.query()
    :where({ job = "police" })
    :where("money", ">", 500)
    :orderBy("money", "DESC")
    :limit(2)
    :get()
T.eq(#results, 2, "query chain returns correct count")
T.match(dbLog[1].sql, "ORDER BY `money` DESC", "query chain has ORDER BY")

reset()
mockResults[1] = { { identifier = "license:a", money = 900, job = "police" } }
local first = User.query():where({ job = "police" }):first()
T.eq(first.identifier, "license:a", "query first returns single instance")
T.match(dbLog[1].sql, "LIMIT 1", "first adds LIMIT 1")

-- ─── Test: findAll with operators ────────────────────────────────

T.section("findAll with operators")

reset()
mockResults[1] = {
    { identifier = "license:rich1", money = 5000, job = "police" },
    { identifier = "license:rich2", money = 8000, job = "police" },
}
local richCops = User.findAll({ money = ORM.op(">", 1000), job = "police" })
T.eq(#richCops, 2, "findAll operators: returns results")
T.match(dbLog[1].sql, "`money` > %?", "findAll operators: has > operator in SQL")
T.match(dbLog[1].sql, "`job` = %?", "findAll operators: has equality in SQL")

-- ─── Test: Paginate ─────────────────────────────────────────────

T.section("Paginate")

reset()
-- Mock: count returns 25, data returns 10 items
mockResults[1] = { { cnt = 25 } }
mockResults[2] = {}
for i = 1, 10 do
    mockResults[2][i] = { identifier = "license:" .. i, money = i * 100, job = "test" }
end

local page = ScopedModel.query():where({ job = "test" }):paginate(2, 10)
T.eq(page.total, 25, "paginate: total is correct")
T.eq(page.page, 2, "paginate: page is correct")
T.eq(page.perPage, 10, "paginate: perPage is correct")
T.eq(page.lastPage, 3, "paginate: lastPage is ceil(25/10) = 3")
T.eq(#page.data, 10, "paginate: returns 10 items")

-- Paginate page 1 with default perPage
reset()
mockResults[1] = { { cnt = 5 } }
mockResults[2] = {}
for i = 1, 5 do
    mockResults[2][i] = { identifier = "license:" .. i, money = i * 100, job = "test" }
end
local page2 = ScopedModel.query():paginate(1)
T.eq(page2.perPage, 15, "paginate: default perPage is 15")
T.eq(page2.lastPage, 1, "paginate: lastPage for 5 items / 15 per page = 1")

-- pluck
reset()
mockResults[1] = {
    { job = "police" },
    { job = "medic" },
    { job = "fire" },
}
local jobs = User.query():pluck("job")
T.eq(#jobs, 3, "pluck: returns 3 values")
T.eq(jobs[1], "police", "pluck: value 1 correct")
T.eq(jobs[2], "medic", "pluck: value 2 correct")

-- exists (true)
reset()
mockResults[1] = { { ["1"] = 1 } }
local doesExist = User.query():where("job", "police"):exists()
T.eq(doesExist, true, "exists: returns true when found")

-- exists (false)
reset()
mockResults[1] = {}
local doesNotExist = User.query():where("job", "unicorn"):exists()
T.eq(doesNotExist, false, "exists: returns false when not found")

-- chunk
reset()
local chunkResults = {}
local chunkAdapter = require("database.adapter").new(require("database.driver").new())
local ChunkUser = ORM.model("chunk_users", {
    id = "number", name = "string",
}, { primaryKey = "id" })

-- Mock: first chunk has 2, second chunk has 1
local chunkCall = 0
mockResults[1] = { { id = 1, name = "a" }, { id = 2, name = "b" } }
mockResults[2] = { { id = 3, name = "c" } }
ChunkUser.query():chunk(2, function(rows, idx)
    chunkResults[idx] = #rows
end)
T.eq(chunkResults[1], 2, "chunk: first chunk has 2 items")
T.eq(chunkResults[2], 1, "chunk: second chunk has 1 item")

-- ─── Test: Builder aggregates return numbers ─────────────────────────

T.section("Builder aggregates return numbers")

do
    -- sum with string result
    reset()
    mockResults[1] = { { val = "500" } }
    local sumResult = User.query():sum("money")
    T.eq(type(sumResult), "number", "sum: returns number type")
    T.eq(sumResult, 500, "sum: value is 500")

    -- avg with string result
    reset()
    mockResults[1] = { { val = "250.5" } }
    local avgResult = User.query():avg("money")
    T.eq(type(avgResult), "number", "avg: returns number type")
    T.eq(avgResult, 250.5, "avg: value is 250.5")

    -- count with string result
    reset()
    mockResults[1] = { { cnt = "42" } }
    local countResult = User.query():count()
    T.eq(type(countResult), "number", "count: returns number type")
    T.eq(countResult, 42, "count: value is 42")

    -- sum with actual number (should still work)
    reset()
    mockResults[1] = { { val = 100 } }
    local sumNum = User.query():sum("money")
    T.eq(type(sumNum), "number", "sum numeric: returns number type")
    T.eq(sumNum, 100, "sum numeric: value is 100")

    -- sum with empty result
    reset()
    mockResults[1] = {}
    local sumEmpty = User.query():sum("money")
    T.eq(sumEmpty, 0, "sum empty: returns 0")
end

-- whereRaw
T.section("Builder:whereRaw")

reset()
mockResults[1] = {}
TTUser.query():whereRaw("JSON_EXTRACT(position, '$.x') > ?", { 5 }):get()
T.match(dbLog[1].sql, "JSON_EXTRACT", "whereRaw: clause injected")
T.eq(dbLog[1].params[1], 5, "whereRaw: params bound")

-- exists() with pre-set limit must not emit two LIMIT clauses
T.section("exists() with limit")

reset()
mockResults[1] = { { ["1"] = 1 } }
TTUser.query():limit(10):exists()
local _, limitCount = dbLog[1].sql:gsub("LIMIT", "")
T.eq(limitCount, 1, "exists: single LIMIT clause")

-- The order does not change whether a row exists, and an ORDER BY on a column out of the
-- DISTINCT list or on a select alias is refused by the database once the select becomes 1.
reset()
TTUser.query():distinct():orderBy("name"):exists()
T.eq(dbLog[1].sql, "SELECT DISTINCT 1 FROM `tt_users` LIMIT 1", "exists: drops the ORDER BY of a distinct query")
reset()
local ordered = TTUser.query():orderBy("name")
ordered:exists()
T.eq(dbLog[1].sql, "SELECT 1 FROM `tt_users` LIMIT 1", "exists: drops the ORDER BY")
ordered:get()
T.eq(dbLog[2].sql, "SELECT * FROM `tt_users` ORDER BY `name` ASC", "exists leaves the builder's order in place")

-- ─── Soft delete filter with joins ─────────────────────────────────

T.section("Soft delete filter names its table")

do
    local Owner = ORM.model("sd_owners", { id = "number", name = "string" }, { softDelete = true })
    reset()
    Owner.query():innerJoin("sd_cars", "sd_cars.owner_id", "sd_owners.id"):get()
    T.eq(dbLog[1].sql, "SELECT `sd_owners`.* FROM `sd_owners` INNER JOIN `sd_cars` ON `sd_cars`.`owner_id` = "
        .. "`sd_owners`.`id` WHERE `sd_owners`.`deleted_at` IS NULL",
        "query(): the deleted_at of a joined table is not ambiguous")
    reset()
    mockResults[1] = { { cnt = 0 } }
    Owner.query():leftJoin("sd_cars", "sd_cars.owner_id", "sd_owners.id"):count()
    T.match(dbLog[1].sql, "WHERE `sd_owners`%.`deleted_at` IS NULL$", "count(): the filter names its table")
    reset()
    Owner.onlyTrashed():leftJoin("sd_cars", "sd_cars.owner_id", "sd_owners.id"):get()
    T.match(dbLog[1].sql, "WHERE `sd_owners`%.`deleted_at` IS NOT NULL$", "onlyTrashed(): the filter names its table")
end

T.section("keyBy and pluckKeyed")

do
    reset()
    mockResults[1] = {
        { identifier = "license:a", money = 100, job = "police" },
        { identifier = "license:b", money = 200, job = "medic" },
    }
    local byId = User.query():where("job", "!=", "fire"):keyBy("identifier")
    T.match(dbLog[1].sql, "^SELECT %* FROM `users` WHERE", "keyBy: reads whole rows")
    T.eq(byId["license:a"].money, 100, "keyBy: row found under its key")
    T.eq(byId["license:b"].job, "medic", "keyBy: second row found under its key")
    T.eq(byId[1], nil, "keyBy: the result is not a list")
    T.check(type(byId["license:a"].update) == "function", "keyBy: model rows are instances")

    reset()
    mockResults[1] = {
        { identifier = "license:a", money = 100, job = "police" },
        { identifier = "license:b", money = 200, job = "police" },
    }
    local byJob = User.query():keyBy("job")
    T.eq(byJob.police.identifier, "license:b", "keyBy: the last row wins on a duplicate key")

    reset()
    mockResults[1] = { { identifier = "license:a", money = 100 } }
    T.raises(function() User.query():keyBy("job") end,
        "keyBy: a row without a key is refused", "[OrvexORM] keyBy('job'): row 1 has no value for 'job'")
    T.raises(function() User.query():keyBy("job; DROP") end,
        "keyBy: the column is checked", "Invalid SQL identifier")

    reset()
    mockResults[1] = { { id = 1, identifier = "license:a" } }
    local qualified = User.query():keyBy("users.identifier")
    T.eq(qualified["license:a"].id, 1, "keyBy: a qualified column reads the bare key")

    reset()
    mockResults[1] = {
        { identifier = "license:a", money = 100 },
        { identifier = "license:b", money = 200 },
        { identifier = "license:c" },
    }
    local moneyById = User.query():where("job", "police"):pluckKeyed("money", "identifier")
    T.eq(dbLog[1].sql, "SELECT `identifier`, `money` FROM `users` WHERE `job` = ?",
        "pluckKeyed: selects the key and the value only")
    T.eq(moneyById["license:a"], 100, "pluckKeyed: value under its key")
    T.eq(moneyById["license:b"], 200, "pluckKeyed: second value under its key")
    T.eq(moneyById["license:c"], nil, "pluckKeyed: a NULL value leaves the key absent")

    reset()
    mockResults[1] = { { identifier = "license:a" } }
    local self = User.query():pluckKeyed("identifier", "identifier")
    T.eq(dbLog[1].sql, "SELECT `identifier` FROM `users`", "pluckKeyed: one column selected once")
    T.eq(self["license:a"], "license:a", "pluckKeyed: same column as key and value")

    reset()
    mockResults[1] = { { identifier = "license:a", money = 1 }, { money = 2 } }
    T.raises(function() User.query():pluckKeyed("money", "identifier") end,
        "pluckKeyed: a row without a key is refused",
        "[OrvexORM] pluckKeyed('money', 'identifier'): row 2 has no value for 'identifier'")

    T.raises(function() User.query():pluckKeyed("jobs.id", "users.id") end,
        "pluckKeyed: two columns read back under one name are refused", "both come back as 'id'")
    T.raises(function() User.query():pluckKeyed("money", "1 OR 1") end,
        "pluckKeyed: the key column is checked", "Invalid SQL identifier")
    T.raises(function() User.query():pluckKeyed(nil, "identifier") end,
        "pluckKeyed: the value column is checked", "Invalid SQL identifier")

    reset()
    mockResults[1] = { { identifier = "license:a", money = 100, job = "police" } }
    local viaModel = User.keyBy("identifier", { job = "police" })
    T.match(dbLog[1].sql, "^SELECT %* FROM `users` WHERE `job` = %?$", "Model.keyBy: filters with its where")
    T.eq(viaModel["license:a"].money, 100, "Model.keyBy: keyed instances")

    reset()
    mockResults[1] = { { identifier = "license:a", money = 100 } }
    local pairsViaModel = User.pluckKeyed("money", "identifier", { job = "police" })
    T.match(dbLog[1].sql, "^SELECT `identifier`, `money` FROM `users` WHERE", "Model.pluckKeyed: filters with its where")
    T.eq(pairsViaModel["license:a"], 100, "Model.pluckKeyed: keyed values")

    reset()
    mockResults[1] = { { identifier = "license:a", money = 100 } }
    T.eq(User.pluckKeyed("money", "identifier")["license:a"], 100, "Model.pluckKeyed: where is optional")
end

T.finish()
