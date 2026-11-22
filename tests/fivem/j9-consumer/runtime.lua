-- tests/fivem/j9-consumer/runtime.lua
-- J4 runtime criteria replayed through the full ORM and its default adapter (J9 review):
--   `orvexj9 load`  10 threads x 1000 model reads, pool back at rest (run `orvexlag start|stop`
--                   of orvex-j4-consumer around it for the event-loop lag);
--   `orvexj9 hang`  a 30 s sleep through ORM.raw: type `stop orvexorm` meanwhile, the thread
--                   must get DRIVER_UNRESPONSIVE at once;
--   `orvexj9 conns` the server connections of this database user (after 20 `restart orvexorm`);
--   `set orvex_j9_boot 1` ORM.ready() then migrate and rollback when the resource starts (the
--                   database may come up later: boot wait).
-- Printing is the purpose of this test resource.

-- luacheck: globals OrvexJ9Runtime

local SELF = GetCurrentResourceName()
local ORM = OrvexORM
local THREADS, READS_PER_THREAD = 10, 1000
local LOAD_TABLE = "orvex_j9_load"
local SLEEP_SECONDS = 30

local SQL = {
    mysql = {
        sleep = ("SELECT SLEEP(%d) AS s"):format(SLEEP_SECONDS),
        conns = "SELECT COUNT(*) AS n FROM information_schema.PROCESSLIST "
            .. "WHERE USER = SUBSTRING_INDEX(CURRENT_USER(), '@', 1)",
    },
    postgres = {
        sleep = ("SELECT pg_sleep(%d) AS s"):format(SLEEP_SECONDS),
        conns = "SELECT COUNT(*) AS n FROM pg_stat_activity WHERE usename = current_user",
    },
}

local function say(text) print(("[%s] %s"):format(SELF, text)) end

local function sql(name) return SQL[ORM.dialect()][name] end

local function codeOf(fn)
    local ok, err = pcall(fn)
    if ok then return "no error" end
    return OrvexDriver.errorCode(err) or tostring(err)
end

local Load = ORM.model(LOAD_TABLE, { id = "number", label = "string", n = "number" })

local function prepareLoadTable()
    ORM.ready(30000)
    pcall(ORM.rawExec, "DROP TABLE IF EXISTS " .. LOAD_TABLE, {})
    local schema = ORM.schema()
    schema:create(LOAD_TABLE, function(t)
        t:id()
        t:string("label", 20)
        t:integer("n")
    end)
    for _, statement in ipairs(schema:toSQL()) do ORM.rawExec(statement, {}) end
    local ids = {}
    for i = 1, THREADS do ids[i] = Load.create({ label = "row" .. i, n = i }).id end
    return ids
end

local function runLoad()
    local ok, ids = pcall(prepareLoadTable)
    if not ok then return say("ÉCHEC préparation : " .. tostring(ids)) end
    local finished, failures = 0, 0
    local startedAt = GetGameTimer()
    for thread = 1, THREADS do
        CreateThread(function()
            for _ = 1, READS_PER_THREAD do
                local read, row = pcall(Load.find, { id = ids[thread] })
                if not read or row == nil or row.n ~= thread then failures = failures + 1 end
            end
            finished = finished + 1
        end)
    end
    while finished < THREADS do Wait(10) end
    local elapsed = GetGameTimer() - startedAt
    local pool = OrvexDriver.new():stats().pool
    local atRest = pool.busy == 0 and pool.waiting == 0 and pool.opening == 0 and pool.open <= pool.size
    ORM.rawExec("DROP TABLE " .. LOAD_TABLE, {})
    say(("%s %d threads x %d lectures de modèle : %d ms, %d échecs, pool open=%d busy=%d waiting=%d")
        :format(failures == 0 and atRest and "OK   " or "ÉCHEC", THREADS, READS_PER_THREAD, elapsed, failures,
            pool.open, pool.busy, pool.waiting))
end

local function runHang()
    say(("ORM.raw dort %d s : tapez `stop orvexorm`"):format(SLEEP_SECONDS))
    local startedAt = GetGameTimer()
    local code = codeOf(function() ORM.raw(sql("sleep"), {}) end)
    say(("hang : après %d ms : %s"):format(GetGameTimer() - startedAt, code))
end

local function runConns()
    local ok, rows = pcall(ORM.raw, sql("conns"), {})
    if not ok then return say("conns : " .. tostring(rows)) end
    say(("conns : %s connexion(s) de cet utilisateur sur la base"):format(tostring(rows[1] and rows[1].n)))
end

local function runBoot()
    local startedAt = GetGameTimer()
    local ok, err = pcall(function()
        ORM.ready()
        local readyAt = GetGameTimer() - startedAt
        pcall(ORM.rawExec, "DROP TABLE IF EXISTS orvex_j9_players", {})
        pcall(ORM.rawExec, "DELETE FROM orvex_migrations WHERE resource = ?", { SELF })
        local applied = ORM.migrate()
        local undone = ORM.rollback()
        say(("boot : base prête après %d ms, %d migration(s) appliquée(s), %d annulée(s)"):format(readyAt, applied, undone))
    end)
    if not ok then say(("boot : ÉCHEC après %d ms : %s"):format(GetGameTimer() - startedAt, tostring(err))) end
end

OrvexJ9Runtime = { load = runLoad, hang = runHang, conns = runConns, boot = runBoot }

if GetConvar("orvex_j9_boot", "0") == "1" then CreateThread(runBoot) end
