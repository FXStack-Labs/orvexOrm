-- tests/fivem/spike-probe/probe.lua
-- Spike S1 probe (docs/plan-2.0.md, J0). Console commands:
--   orvexspike          runs the whole matrix and prints markdown tables, ready to paste
--   orvexspike pending  starts delayed(10000): run `restart orvex-spike` while it waits
-- Printing is the purpose of this resource: its output is the S1 report.
-- luacheck: read globals SpikeReport SpikeCases

local Report = SpikeReport
local Cases = SpikeCases

local BRIDGE = "orvex-spike"
local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local LATENCY_CALLS = 1000
local BIG_ROWS = 50000
local PENDING_MS = 10000
local BYTES_PER_MB = 1024
local LATENCY_PAYLOAD = { id = 1, identifier = "license:abc", money = 100, active = true }

-- ─── Clock ─────────────────────────────────────────────────────────

local osLib = os
local nanotime = osLib.nanotime -- luacheck: ignore 143 (CfxLua extension; plain Lua falls back to os.clock)

local CLOCK_SOURCE = nanotime and "os.nanotime" or "os.clock (temps CPU, moins fiable)"

---@return number milliseconds
local function nowMs()
    if nanotime then return nanotime() / 1e6 end
    return os.clock() * 1000
end

-- ─── Bridge calls ──────────────────────────────────────────────────

--- Calls an export of `resource`, read again at each call (FiveM drops it on restart).
---@param resource string
---@param fnName string
---@return boolean ok
---@return any valueOrError
local function callExport(resource, fnName, ...)
    local args = table.pack(...)
    return pcall(function()
        local target = exports[resource]
        return target[fnName](target, table.unpack(args, 1, args.n))
    end)
end

local function callBridge(fnName, ...)
    return callExport(BRIDGE, fnName, ...)
end

---@param err any
---@return string
local function errorText(err)
    if type(err) == "table" then return Report.describe(err) end
    return tostring(err)
end

---@param ok boolean
---@param value any
---@return string
local function receivedCell(ok, value)
    if ok then return Report.describe(value) end
    return "ERREUR : " .. errorText(value)
end

---@param ok boolean
---@param value any
---@return string
local function typeCell(ok, value)
    if ok then return Report.luaType(value) end
    return "erreur (" .. type(value) .. ")"
end

---@param caseName string
---@param sent string
---@param jsView string
---@param ok boolean
---@param value any
---@return SpikeRow
local function row(caseName, sent, jsView, ok, value)
    return { case = caseName, sent = sent, jsView = jsView,
        received = receivedCell(ok, value), luaType = typeCell(ok, value) }
end

-- ─── Matrix ────────────────────────────────────────────────────────

---@param case SpikeLuaCase
---@return SpikeRow
local function luaCaseRow(case)
    local okView, jsView = callBridge("inspect", case.make())
    local okEcho, echoed = callBridge("echo", case.make())
    return row(case.name, case.sent, okView and tostring(jsView) or receivedCell(false, jsView), okEcho, echoed)
end

---@param kind SpikeJsKind
---@return SpikeRow
local function jsCaseRow(kind)
    local okView, jsView = callBridge("describeKind", kind.kind)
    local ok, value = callBridge("make", kind.kind)
    local view = okView and tostring(jsView) or receivedCell(false, jsView)
    return row("JS " .. kind.name, "make(\"" .. kind.kind .. "\")", view, ok, value)
end

---@return SpikeRow
local function bigRow()
    collectgarbage("collect")
    local memoryBefore = collectgarbage("count")
    local started = nowMs()
    local ok, rows = callBridge("big", BIG_ROWS)
    local elapsed = nowMs() - started
    local memoryMb = (collectgarbage("count") - memoryBefore) / BYTES_PER_MB
    if not ok then return row("50 000 lignes", "big(50000)", "-", false, rows) end
    local summary = ("%d lignes en %.1f ms, +%.1f Mo Lua ; ligne 1 = %s")
        :format(#rows, elapsed, memoryMb, Report.describe(rows[1]))
    return { case = "50 000 lignes", sent = "big(50000)", jsView = "makeRows(50000)",
        received = summary, luaType = Report.luaType(rows[1]) }
end

---@return SpikeRow[]
local function behaviourRows()
    local okFail, failErr = callBridge("fail", "boom")
    local okThrow, throwErr = callBridge("throwSync", "boom")
    local okDelay, delayed = callBridge("delayed", 50, "ok")
    local okWho, who = callBridge("whoami")
    local okSelf, selfWho = callBridge("whoamiSelf")
    local okSocket, socket = callBridge("socketLog")
    return {
        row("promesse rejetée", "fail(\"boom\")", "Promise.reject(new Error)", okFail, failErr),
        row("throw synchrone", "throwSync(\"boom\")", "throw new Error", okThrow, throwErr),
        row("promesse résolue", "delayed(50, \"ok\")", "Promise", okDelay, delayed),
        row("GetInvokingResource (autre ressource)", "whoami() depuis " .. SELF, "-", okWho, who),
        row("GetInvokingResource (même ressource)", "whoamiSelf()", "export appelé par " .. BRIDGE, okSelf, selfWho),
        row("console.log depuis un callback socket", "socketLog()", "voir la console", okSocket, socket),
    }
end

---@return SpikeRow[]
local function matrixRows()
    local rows = {}
    for _, case in ipairs(Cases.lua) do rows[#rows + 1] = luaCaseRow(case) end
    for _, kind in ipairs(Cases.js) do rows[#rows + 1] = jsCaseRow(kind) end
    rows[#rows + 1] = bigRow()
    for _, extra in ipairs(behaviourRows()) do rows[#rows + 1] = extra end
    return rows
end

--- Lua cases whose value differs when it comes back through a resolved promise.
---@return string[]
local function asyncDifferences()
    local lines = {}
    for _, case in ipairs(Cases.lua) do
        local okSync, sync = callBridge("echo", case.make())
        local okAsync, async = callBridge("echoAsync", case.make())
        local syncText, asyncText = receivedCell(okSync, sync), receivedCell(okAsync, async)
        if syncText ~= asyncText then
            lines[#lines + 1] = ("- %s : echo = %s ; echoAsync = %s"):format(case.name, syncText, asyncText)
        end
    end
    return lines
end

-- ─── Latency ───────────────────────────────────────────────────────

---@param resource string
---@param fnName string
---@return number[] samples in ms
---@return string|nil error
local function measure(resource, fnName)
    local samples = {}
    for index = 1, LATENCY_CALLS do
        local started = nowMs()
        local ok, err = callExport(resource, fnName, LATENCY_PAYLOAD)
        if not ok then return samples, errorText(err) end
        samples[index] = nowMs() - started
    end
    return samples, nil
end

---@return string[]
local function latencyLines()
    local lines = {
        ("Horloge : %s ; %d appels par ligne ; charge utile = %s")
            :format(CLOCK_SOURCE, LATENCY_CALLS, Report.describe(LATENCY_PAYLOAD)),
        "",
        "| appel | n | moy. (ms) | p95 (ms) | min (ms) | max (ms) |",
        "|---|---|---|---|---|---|",
    }
    local targets = {
        { label = "JS echo (synchrone)", resource = BRIDGE, fn = "echo" },
        { label = "JS echoAsync (promesse)", resource = BRIDGE, fn = "echoAsync" },
        { label = "Lua luaEcho (référence)", resource = SELF, fn = "luaEcho" },
    }
    for _, target in ipairs(targets) do
        local samples, err = measure(target.resource, target.fn)
        local stats = Report.stats(samples)
        lines[#lines + 1] = ("| %s | %d | %.4f | %.4f | %.4f | %.4f |%s"):format(target.label, stats.count,
            stats.avg, stats.p95, stats.min, stats.max, err and (" ERREUR : " .. Report.escapeCell(err)) or "")
    end
    return lines
end

-- ─── Output ────────────────────────────────────────────────────────

---@param lines string[]
local function printLines(lines)
    for _, line in ipairs(lines) do print(line) end
end

local function runMatrix()
    printLines({
        "", "<!-- orvexspike : début du rapport S1 -->",
        ("## Spike S1 : %s, %s, artefact %s"):format(SELF, _VERSION, GetConvar("version", "?")),
        "", "### Matrice", "",
    })
    printLines(Report.markdownTable(matrixRows()))
    printLines({ "", "### echo vs echoAsync (différences seulement)", "" })
    local differences = asyncDifferences()
    printLines(#differences > 0 and differences or { "- aucune" })
    printLines({ "", "### Latence", "" })
    printLines(latencyLines())
    printLines({ "", "<!-- orvexspike : fin du rapport S1 -->", "" })
end

local function runPending()
    print(("[%s] delayed(%d) en cours : tapez maintenant `restart %s`"):format(SELF, PENDING_MS, BRIDGE))
    local started = nowMs()
    local ok, value = callBridge("delayed", PENDING_MS, "fini")
    print(("[%s] delayed rendu après %.0f ms : ok=%s, %s ; type Lua : %s"):format(SELF, nowMs() - started,
        tostring(ok), receivedCell(ok, value), typeCell(ok, value)))
end

-- ─── Registration ──────────────────────────────────────────────────

exports("luaEcho", function(value) return value end)

AddEventHandler("onResourceStop", function(name)
    if name == SELF or name == BRIDGE then
        print(("[%s] onResourceStop observé pour %s"):format(SELF, name))
    end
end)

RegisterCommand("orvexspike", function(source, args)
    if source ~= CONSOLE_SOURCE then return end
    local task = args[1] == "pending" and runPending or runMatrix
    CreateThread(task)
end, true)

print(("[%s] prêt : tapez `orvexspike` ou `orvexspike pending` dans la console"):format(SELF))
