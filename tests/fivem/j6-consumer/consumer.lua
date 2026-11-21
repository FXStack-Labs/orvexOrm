-- tests/fivem/j6-consumer/consumer.lua
-- J6 check: `orvexj6` in the server console takes the dialect of the running server
-- (ORM.ready + Adapter:useServer) and runs its SQL for real: CREATE TABLE with its
-- indexes, upsert with RETURNING on PostgreSQL, LOWER / ILIKE searches, paging with
-- NULLS order, a cast placeholder, normalized introspection, ALTER TABLE (deferred
-- CHANGE COLUMN on MariaDB < 10.5.2) and the tracking table. Printing is the purpose.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local TABLE = "orvex_j6_items"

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
local driver = adapter.driver

---@param sql string|fun(adapter: OrvexAdapter): string
local function run(sql, params, opts)
    if type(sql) == "function" then sql = sql(adapter) end
    return driver:run(sql, params or {}, opts)
end

local SPECS = {
    { name = "id", type = "increments" },
    { name = "email", type = "string", length = 120, unique = true },
    { name = "kind", type = "enum", enumValues = { "a", "b'c" } },
    { name = "vip", type = "boolean", default = false },
    { name = "score", type = "integer", unsigned = true },
    { name = "data", type = "json" },
    { name = "made", type = "timestamp", default = { expression = "CURRENT_TIMESTAMP" } },
}

local function createTest(d)
    run(d:dropTable(TABLE, true))
    local statements = d:createTable(TABLE, SPECS, { { columns = { "score" } } })
    for _, sql in ipairs(statements) do run(sql) end
    return true, ("%d instruction(s)"):format(#statements)
end

local function upsertTest(d)
    local keys = { "email", "kind", "score", "vip" }
    local sql = d:upsert(TABLE, keys, "(?, ?, ?, ?)", { "score" }, { "email" }, { email = "string" }) .. d:returningClause("id")
    local first = run(sql, { "Alice@Example.com", "b'c", 1, d:normalizeParam(1, "boolean") })
    local id = d:readInsertId(first, "id")
    -- Same address in another case: the unique key (LOWER on PostgreSQL) updates the row.
    run(sql, { "ALICE@example.com", "b'c", 5, false })
    run(sql, { "bob@example.com", "a", 2, false })
    local count = run("SELECT COUNT(*) AS n FROM " .. d:quoteId(TABLE)).rows[1].n
    local score = run(("SELECT %s FROM %s WHERE %s"):format(d:quoteId("score"), d:quoteId(TABLE),
        d:stringEquals(d:quoteId("email"), "=")), { "alice@example.com" }).rows[1].score
    return id ~= nil and tonumber(count) == 2 and score == 5,
        ("insertId=%s, %s lignes, score=%s"):format(tostring(id), tostring(count), tostring(score))
end

local function searchTest(d)
    local email = d:quoteId("email")
    local eq = run(("SELECT %s FROM %s WHERE %s"):format(d:quoteId("id"), d:quoteId(TABLE), d:stringEquals(email, "=")),
        { "ALICE@example.COM" })
    local list = run(("SELECT %s FROM %s WHERE %s"):format(email, d:quoteId(TABLE), d:stringEquals(email, "IN", 2)),
        { "BOB@EXAMPLE.COM", "nobody" })
    local like = run(("SELECT %s FROM %s WHERE %s"):format(email, d:quoteId(TABLE), d:likeClause(email)), { "%EXAMPLE%" })
    local passed = #eq.rows == 1 and #list.rows == 1 and #like.rows == 2
    return passed, ("= %d, IN %d, LIKE %d"):format(#eq.rows, #list.rows, #like.rows)
end

local function pagingTest(d)
    local sql = ("SELECT %s FROM %s ORDER BY %s ASC%s%s"):format(d:quoteId("email"), d:quoteId(TABLE),
        d:quoteId("data"), d:orderNulls("ASC"), d:limitOffset(1, 1))
    local rows = run(sql).rows
    local cast = run("SELECT " .. d:castParam("integer") .. " AS v", { 41 }).rows[1].v
    return #rows == 1 and cast == 41, ("1 ligne, cast=%s (%s)"):format(tostring(cast), math.type(cast))
end

local function introspectTest(d)
    local sql, params, read = d:columnsQuery(TABLE)
    local byName = {}
    for _, column in ipairs(read(run(sql, params).rows)) do byName[column.name] = column end
    local id, vip, kind, email = byName.id, byName.vip, byName.kind, byName.email
    local kindOk = d.name == "postgres" or (kind and table.concat(kind.enumValues or {}, "|") == "a|b'c")
    local passed = id and id.primary and id.autoIncrement and vip and vip.type == "boolean"
        and email and email.type == "string" and kindOk
    return passed, ("id %s/%s, vip %s, email %s, kind %s"):format(tostring(id and id.primary), tostring(id and id.autoIncrement),
        tostring(vip and vip.type), tostring(email and email.rawType), tostring(kind and kind.rawType))
end

local function alterTest(d)
    local statements = d:alterTable(TABLE, {
        addColumns = { { name = "nick", type = "string", length = 30, nullable = false, default = "x" } },
        renames = { { from = "nick", to = "nickname" } },
        indexes = { { columns = { "nickname" } } },
        columnTypes = { nickname = "string" },
    })
    local deferred = 0
    for _, sql in ipairs(statements) do
        if type(sql) == "function" then deferred = deferred + 1 end
        run(sql)
    end
    local exists = run(d:columnExistsQuery(TABLE, "nickname"))
    return #exists.rows == 1, ("%d instruction(s), %d différée(s)"):format(#statements, deferred)
end

local function trackingTest(d)
    run(d.tracking.createTableSQL)
    local rows = run(d.tracking.resourceColumnExistsSQL).rows
    run(d.tracking.readRecordsSQL)
    return #rows == 1, "colonne resource présente"
end

local function runAll()
    results = {}
    local info = OrvexORM.ready(60000)
    adapter:useServer(info)
    local d = adapter.dialect
    print(("[%s] dialecte %s, moteur %s %s"):format(SELF, d.name, tostring(d.flavor), tostring(d.serverVersion)))
    check("CREATE TABLE et index", function() return createTest(d) end)
    check("upsert et identifiant généré", function() return upsertTest(d) end)
    check("égalité et LIKE insensibles à la casse", function() return searchTest(d) end)
    check("pagination, NULLS, cast", function() return pagingTest(d) end)
    check("introspection normalisée", function() return introspectTest(d) end)
    check("ALTER TABLE et renommage", function() return alterTest(d) end)
    check("table de suivi des migrations", function() return trackingTest(d) end)
    pcall(run, d:dropTable(TABLE, true))
    local failed = 0
    for _, passed in ipairs(results) do if not passed then failed = failed + 1 end end
    print(("[%s] critère J6 : %s (%d/%d)"):format(SELF, failed == 0 and "OK" or "ÉCHEC", #results - failed, #results))
end

RegisterCommand("orvexj6", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(function()
        local ok, err = pcall(runAll)
        if not ok then print(("[%s] ÉCHEC : %s"):format(SELF, tostring(err))) end
    end)
end, true)
