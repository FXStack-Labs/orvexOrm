-- tests/fivem/j7-consumer/consumer.lua
-- J7 check: `orvexj7` in the server console runs the ORM itself (models, builder,
-- relations, transactions, cache) on the dialect of the running server: ids read back
-- (RETURNING on PostgreSQL), case-insensitive equality and LIKE, MySQL's NULL order,
-- upsert on the primary key and on a unique key, ORM.binary round trip, cache
-- invalidation by raw SQL, exact_string columns, LIKE on a number, forged binary markers
-- refused. Tables are created with the J6 dialect DDL. Printing is the purpose.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local PLAYERS, POSTS = "orvex_j7_players", "orvex_j7_posts"
local ORM = OrvexORM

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

local function createTables(d)
    for _, name in ipairs({ POSTS, PLAYERS }) do adapter:run(d:dropTable(name, true), {}) end
    local players = d:createTable(PLAYERS, {
        { name = "id", type = "increments" },
        { name = "identifier", type = "string", length = 60, unique = true },
        { name = "name", type = "string", length = 60 },
        { name = "vip", type = "boolean", default = false },
        { name = "score", type = "integer" },
        { name = "avatar", type = "binary" },
        { name = "token", type = "string", length = 64, unique = true, caseSensitive = true },
    })
    local posts = d:createTable(POSTS, {
        { name = "id", type = "increments" },
        { name = "player_id", type = "integer" },
        { name = "title", type = "string" },
    })
    for _, sql in ipairs(players) do adapter:run(sql, {}) end
    for _, sql in ipairs(posts) do adapter:run(sql, {}) end
end

local Players, Posts

local function defineModels()
    Players = ORM.model(PLAYERS, { id = "number", identifier = "string", name = "string", vip = "boolean",
        score = "number", avatar = "string", token = "exact_string" }, { adapter = adapter })
    Posts = ORM.model(POSTS, { id = "number", player_id = "number", title = "string" }, { adapter = adapter })
    Players.hasMany("posts", Posts, { foreignKey = "player_id" })
end

local function runChecks(d)
    local bob
    check("create lit l'id généré", function()
        bob = Players.create({ identifier = "license:abc", name = "Bob", vip = true, score = 10 })
        Players.create({ identifier = "license:def", name = "Ann" })
        return type(bob.id) == "number" and bob.id > 0, "id " .. tostring(bob.id)
    end)
    check("égalité insensible à la casse", function()
        local found = Players.find({ identifier = "LICENSE:ABC" })
        return found ~= nil and found.id == bob.id and found.vip == true
    end)
    check("LIKE insensible à la casse", function()
        return #Players.query():where("name", "LIKE", "%OB%"):get() == 1
    end)
    check("ordre des NULL comme MySQL", function()
        local asc = Players.query():orderBy("score"):get()
        local desc = Players.query():orderByDesc("score"):get()
        return asc[1].score == nil and desc[#desc].score == nil and desc[1].score == 10
    end)
    check("update par colonne texte", function()
        return Players.update({ score = 11 }, { identifier = "License:Abc" }) == 1
    end)
    check("upsert sur la clé primaire", function()
        Players.upsert({ id = bob.id, identifier = "license:abc", name = "Robert" })
        return Players.count() == 2 and Players.find({ id = bob.id }).name == "Robert"
    end)
    check("upsert sur une clé unique", function()
        Players.upsert({ identifier = "LICENSE:DEF", name = "Annie" }, { conflict = { "identifier" } })
        return Players.count() == 2 and Players.find({ identifier = "license:def" }).name == "Annie"
    end)
    check("pagination", function()
        local page = Players.query():orderBy("name"):paginate(2, 1)
        return page.total == 2 and #page.data == 1 and page.data[1].name == "Robert"
    end)
    check("relations", function()
        Posts.create({ player_id = bob.id, title = "Hello" })
        local withPosts = Players.find({ id = bob.id }, { include = { "posts" } })
        return Players.whereHas("posts"):count() == 1 and #withPosts:get("posts") == 1
    end)
    check("transaction et tx:upsert", function()
        local ok = ORM.transaction(function(tx)
            tx:update(PLAYERS, { score = 99 }, { id = bob.id })
            tx:upsert(POSTS, { id = 500, player_id = bob.id, title = "Tx" }, { conflict = { "id" } })
        end, adapter)
        return ok and Players.find({ id = bob.id }).score == 99 and Posts.count() == 2
    end)
    check("cache invalidé par du SQL brut", function()
        ORM.setAdapter(adapter)
        ORM.enableCache()
        Players.find({ id = bob.id })
        ORM.rawExec(("UPDATE %s SET %s = ? WHERE %s = ?"):format(d:quoteId(PLAYERS), d:quoteId("name"), d:quoteId("id")),
            { "Bobby", bob.id })
        local name = Players.find({ id = bob.id }).name
        ORM.disableCache()
        return name == "Bobby"
    end)
    check("ORM.binary aller-retour", function()
        local bytes = "\0\255\1\128"
        local pic = Players.create({ identifier = "license:pic", name = "Pic", avatar = ORM.binary(bytes) })
        return Players.find({ id = pic.id }).avatar == bytes
    end)
    check("exact_string garde la casse", function()
        local tok = Players.create({ identifier = "license:tok", name = "Tok", token = "AbC" })
        local exact = Players.find({ token = "AbC" })
        local other = Players.find({ token = "abc" })
        local likeExact = Players.query():whereLike("token", "Ab%"):count()
        local likeOther = Players.query():whereLike("token", "ab%"):count()
        Players.delete({ id = tok.id })
        return exact ~= nil and other == nil and likeExact == 1 and likeOther == 0,
            ("exact=%s other=%s like=%d/%d"):format(tostring(exact ~= nil), tostring(other ~= nil), likeExact, likeOther)
    end)
    check("LIKE sur une colonne numérique", function()
        local n = Players.query():where("score", "LIKE", "%9%"):count()
        return n == 1, ("%d ligne(s)"):format(n)
    end)
    check("marqueur binaire contrefait refusé", function()
        local ok, err = pcall(Players.create, { identifier = "license:forged", name = { __orvex_b64 = "AA==" } })
        return not ok and tostring(err):find("expected string, got table", 1, true) ~= nil, tostring(err)
    end)
    check("delete", function()
        return Players.delete({ identifier = "LICENSE:PIC" }) == 1 and Players.count() == 2
    end)
end

local function runAll()
    results = {}
    local info = ORM.ready(60000)
    adapter:useServer(info)
    local d = adapter.dialect
    print(("[%s] dialecte %s, moteur %s %s"):format(SELF, d.name, tostring(d.flavor), tostring(d.serverVersion)))
    createTables(d)
    defineModels()
    runChecks(d)
    for _, name in ipairs({ POSTS, PLAYERS }) do pcall(adapter.run, adapter, d:dropTable(name, true), {}) end
    local failed = 0
    for _, passed in ipairs(results) do if not passed then failed = failed + 1 end end
    print(("[%s] critère J7 : %s (%d/%d)"):format(SELF, failed == 0 and "OK" or "ÉCHEC", #results - failed, #results))
end

RegisterCommand("orvexj7", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(function()
        local ok, err = pcall(runAll)
        if not ok then print(("[%s] ÉCHEC : %s"):format(SELF, tostring(err))) end
    end)
end, true)
