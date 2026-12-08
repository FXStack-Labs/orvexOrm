-- tests/fivem/audit-consumer/consumer.lua
-- `orvexaudit` in the server console (8 checks): THREAD_REQUIRED raised before the driver
-- outside a thread, a commit() inside the ORM.transaction callback sent once, a failing DDL
-- after a write in a batch and in a session (COMMIT_UNKNOWN on MySQL / MariaDB, everything
-- rolled back on PostgreSQL), scope() refusing a built-in name, increment() refusing a local
-- value that is not a number, createMany refusing a nil hole, pool at rest.
-- Printing is the purpose of this test resource.

local ORM = OrvexORM
local CONSOLE_SOURCE = 0
local function line(name, ok, detail) print(("[audit] %s %s : %s"):format(ok and "OK   " or "ECHEC", name, tostring(detail))) end

-- Main chunk: is it a thread here, and what does a database call answer?
local okTop, errTop = pcall(function() return ORM.raw("SELECT 1 AS one", {}) end)
print(("[audit] INFO  chunk principal : yieldable=%s, appel base ok=%s %s"):format(
    tostring(coroutine.isyieldable()), tostring(okTop), okTop and "" or tostring(errTop):sub(1, 90)))

RegisterCommand("orvexaudit", function(source)
    if source ~= CONSOLE_SOURCE then return end
    ORM.ready(30000)
    local mysql = ORM.dialect() == "mysql"
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS audit_t", {})
    ORM.rawExec("CREATE TABLE audit_t (id INT PRIMARY KEY, n INT NULL, label VARCHAR(20) NULL)", {})

    -- 1. THREAD_REQUIRED outside a thread, and nothing reaches the database.
    local okOut, errOut
    local before = ORM.raw("SELECT COUNT(*) AS c FROM audit_t", {})[1].c
    -- a C boundary (table.sort comparator) makes the running code non yieldable
    table.sort({ 2, 1 }, function(a, b)
        if okOut == nil then okOut, errOut = pcall(ORM.rawExec, "INSERT INTO audit_t (id) VALUES (?)", { 99 }) end
        return a < b
    end)
    Wait(500)
    local after = ORM.raw("SELECT COUNT(*) AS c FROM audit_t", {})[1].c
    line("THREAD_REQUIRED hors thread, rien n'est parti", okOut == false and tostring(errOut):find("THREAD_REQUIRED", 1, true) ~= nil
        and tonumber(after) == tonumber(before), ("%s | lignes avant=%s après=%s"):format(tostring(errOut):sub(1, 60), before, after))

    -- 2. tx:commit() inside the callback: the batch is sent once.
    local okTx, s1 = pcall(ORM.transaction, function(tx)
        tx:addRaw("INSERT INTO audit_t (id, n) VALUES (?, ?)", { 1, 10 })
        tx:commit()
    end)
    local rows = ORM.raw("SELECT COUNT(*) AS c FROM audit_t WHERE id = 1", {})[1].c
    line("commit() dans le rappel : un seul envoi", okTx and tonumber(rows) == 1, ("ok=%s retour=%s lignes=%s"):format(tostring(okTx), tostring(s1), rows))

    -- 3. Failing DDL after a write in a batch.
    local okDdl, r1, r2, r3 = pcall(ORM.transaction, function(tx)
        tx:addRaw("INSERT INTO audit_t (id, n) VALUES (?, ?)", { 2, 20 })
        tx:addRaw("CREATE TABLE audit_t (id INT PRIMARY KEY)", {})
    end)
    local kept = tonumber(ORM.raw("SELECT COUNT(*) AS c FROM audit_t WHERE id = 2", {})[1].c)
    local text = okDdl and tostring(r3) or tostring(r1)
    if mysql then
        line("DDL en échec dans un lot (MySQL/MariaDB) : COMMIT_UNKNOWN, écriture gardée",
            text:find("COMMIT_UNKNOWN", 1, true) ~= nil and kept == 1, ("ok=%s %s | ligne gardée=%s"):format(tostring(okDdl), text:sub(1, 110), kept))
    else
        line("DDL en échec dans un lot (PostgreSQL) : tout est annulé",
            kept == 0 and not text:find("COMMIT_UNKNOWN", 1, true), ("ok=%s r1=%s r2=%s | ligne gardée=%s"):format(tostring(okDdl), tostring(r1), tostring(r2), kept))
    end

    -- 4. Same in an interactive transaction.
    local okP, okI, errI = pcall(ORM.interactive, function(tx)
        tx:query("INSERT INTO audit_t (id, n) VALUES (?, ?)", { 3, 30 })
        tx:query("CREATE TABLE audit_t (id INT PRIMARY KEY)", {})
    end)
    if not okP then errI = okI; okI = false end
    local kept3 = tonumber(ORM.raw("SELECT COUNT(*) AS c FROM audit_t WHERE id = 3", {})[1].c)
    if mysql then
        line("DDL en échec en session (MySQL/MariaDB) : COMMIT_UNKNOWN, écriture gardée",
            okI == false and tostring(errI):find("COMMIT_UNKNOWN", 1, true) ~= nil and kept3 == 1, ("%s | ligne gardée=%s"):format(tostring(errI):sub(1, 110), kept3))
    else
        line("DDL en échec en session (PostgreSQL) : tout est annulé", okI == false and kept3 == 0, ("%s | ligne gardée=%s"):format(tostring(errI):sub(1, 110), kept3))
    end

    -- 5. Model guards.
    local M = ORM.model("audit_t", { id = "number", n = "number", label = "string" }, { timestamps = false })
    local okScope, errScope = pcall(M.scope, "query", function(q) return q end)
    line("scope(\"query\") refusé", okScope == false and tostring(errScope):find("[OrvexORM]", 1, true) ~= nil, tostring(errScope):sub(1, 110))
    local row = M.find({ id = 1 })
    row.n = "abc"
    local okInc, errInc = pcall(function() return row:increment("n", 1) end)
    local stored = tonumber(ORM.raw("SELECT n FROM audit_t WHERE id = 1", {})[1].n)
    line("increment sur valeur locale non numérique : refus avant l'UPDATE", okInc == false and stored == 10, ("%s | n en base=%s"):format(tostring(errInc):sub(1, 90), stored))
    local okHole, errHole = pcall(M.createMany, { { id = 50, n = 1 }, nil, { id = 51, n = 2 } })
    line("createMany avec un trou : refus", okHole == false, tostring(errHole):sub(1, 110))

    ORM.rawExec("DROP TABLE audit_t", {})
    local stats = OrvexDriver.new():stats()
    line("pool au repos, aucune session", stats.pool.busy == 0 and stats.pool.waiting == 0, ("busy=%s waiting=%s"):format(stats.pool.busy, stats.pool.waiting))
    print("[audit] fin")
end, true)
