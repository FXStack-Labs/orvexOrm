-- tests/test_shutdown.lua
-- ORM.onShutdown: the callbacks run, each in its own thread, when txAdmin (the resource
-- monitor) announces the server shutdown, once, with the delay and a budget below it. The
-- same event raised by another resource runs nothing; without txAdmin nothing ever runs. A
-- callback that fails or outlives its budget is logged, never raised.
-- Run: sh scripts/lua-tests.sh tests/test_shutdown.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
require("tests.support.fivem_mock")

local Logger = require("utils.logger")

local logged = {}
Logger.setSink(function(_, fields) logged[#logged + 1] = fields end)

-- ─── FiveM doubles ────────────────────────────────────────────────

local EVENT = "txAdmin:events:serverShuttingDown"
local handlers = {}
local invoker = "monitor"
local timers = {}

_G.AddEventHandler = function(name, handler)
    handlers[name] = handlers[name] or {}
    table.insert(handlers[name], handler)
end
_G.GetInvokingResource = function()
    if invoker == error then error("native failed") end
    return invoker
end
_G.GetCurrentResourceName = function() return "my_shop" end
_G.SetTimeout = function(ms, fn) timers[#timers + 1] = { ms = ms, fn = fn } end

local function fire(payload, from)
    invoker = from == nil and "monitor" or from
    for _, handler in ipairs(handlers[EVENT] or {}) do handler(payload) end
end

local function runTimers()
    local due = timers
    timers = {}
    for _, timer in ipairs(due) do timer.fn() end
end

local function reset()
    handlers, timers, logged = {}, {}, {}
end

local Shutdown = require("core.shutdown")
local ORM = require("core.orm")

-- ─── Registration ─────────────────────────────────────────────────

T.section("Registration")

reset()
local registry = Shutdown.new()
T.eq(handlers[EVENT], nil, "no handler until a callback is registered")
registry:add(function() end)
registry:add(function() end)
T.eq(#(handlers[EVENT] or {}), 1, "one handler for the registry, added at the first callback")

T.match(T.errorOf(function() ORM.onShutdown("save") end), "%[OrvexORM%] ORM.onShutdown: fn must be a function",
    "a callback that is not a function is refused")
T.match(T.errorOf(function() ORM.onShutdown(function() end, { budgetMs = 0 }) end),
    "%[OrvexORM%] ORM.onShutdown: opts.budgetMs must be a positive integer", "a zero budget is refused")
T.match(T.errorOf(function() ORM.onShutdown(function() end, { budgetMs = 1.5 }) end),
    "budgetMs must be a positive integer", "a fractional budget is refused")
T.match(T.errorOf(function() ORM.onShutdown(function() end, "fast") end),
    "%[OrvexORM%] ORM.onShutdown: opts must be a table", "opts that is not a table is refused")

-- ─── Announced by txAdmin ─────────────────────────────────────────

T.section("Announced by txAdmin")

reset()
registry = Shutdown.new()
local calls = {}
registry:add(function(info) calls[#calls + 1] = { name = "default", info = info } end)
registry:add(function(info) calls[#calls + 1] = { name = "budget", info = info } end, { budgetMs = 2000 })
registry:add(function(info) calls[#calls + 1] = { name = "too long", info = info } end, { budgetMs = 60000 })
fire({ delay = 5000, author = "admin", message = "restart" })

T.eq(#calls, 3, "every callback runs")
T.eq(calls[1].info.delayMs, 5000, "the callback receives the delay txAdmin announced")
T.eq(calls[1].info.budgetMs, 4000, "the default budget is 80 % of the delay")
T.eq(calls[2].info.budgetMs, 2000, "opts.budgetMs below the delay is kept")
T.eq(calls[3].info.budgetMs, 4000, "opts.budgetMs above the delay is capped to 80 % of it, so the warning shows")

fire({ delay = 5000 })
T.eq(#calls, 3, "a second announcement runs nothing again")

-- ─── Raised by another resource ───────────────────────────────────

T.section("Raised by another resource")

for _, from in ipairs({ "evil", "", "monitor2", error }) do
    reset()
    registry = Shutdown.new()
    local ran = false
    registry:add(function() ran = true end)
    fire({ delay = 5000 }, from)
    T.check(not ran, ("an event from %s runs nothing"):format(from == error and "a failing native" or ("'" .. tostring(from) .. "'")))
end

reset()
registry = Shutdown.new()
local later = 0
registry:add(function() later = later + 1 end)
fire({ delay = 5000 }, "evil")
fire({ delay = 5000 })
T.eq(later, 1, "a forged event does not use up the real one")

-- ─── Delay ────────────────────────────────────────────────────────

T.section("Delay")

reset()
registry = Shutdown.new()
local seen
registry:add(function(info) seen = info end, { budgetMs = 1500 })
fire({ delay = "soon" })
T.eq(seen and seen.delayMs, nil, "a delay that is not a number is reported as nil")
T.eq(seen and seen.budgetMs, 1500, "without a delay, opts.budgetMs is kept")

reset()
registry = Shutdown.new()
seen = nil
registry:add(function(info) seen = info end)
fire(nil)
T.check(seen ~= nil, "a missing payload still runs the callbacks")
T.eq(seen and seen.budgetMs, nil, "without a delay or opts.budgetMs, no budget")
T.eq(#timers, 0, "and no budget timer")

-- ─── Failures and budget ──────────────────────────────────────────

T.section("Failures and budget")

reset()
registry = Shutdown.new()
local afterFailure = false
registry:add(function() error("[OrvexORM] DEADLOCK: s3ntinel failure") end)
registry:add(function() afterFailure = true end)
fire({ delay = 5000 })
T.check(afterFailure, "a failing callback does not stop the others")
T.eq(#logged, 1, "the failure is logged once")
T.eq(logged[1] and logged[1].level, "error", "at the error level")
T.match(logged[1] and logged[1].message, "^%[OrvexORM%] ORM.onShutdown callback failed", "with a message that says so")
T.match(logged[1] and logged[1].cause, "s3ntinel failure", "and its cause")
T.eq(logged[1] and logged[1].resource, "my_shop", "naming the resource")

reset()
registry = Shutdown.new()
local blocked
registry:add(function() blocked = coroutine.running(); coroutine.yield() end, { budgetMs = 2000 })
registry:add(function() end, { budgetMs = 3000 })
fire({ delay = 5000 })
T.eq(#timers, 2, "one budget timer per callback")
T.eq(timers[1].ms, 2000, "armed with the callback's budget")
runTimers()
T.eq(#logged, 1, "only the callback still running at its budget is reported")
T.eq(logged[1] and logged[1].level, "warn", "as a warning")
T.match(logged[1] and logged[1].message, "^%[OrvexORM%] ORM.onShutdown callback still running", "that says it still runs")
T.eq(logged[1] and logged[1].budgetMs, 2000, "with its budget")
T.eq(logged[1] and logged[1].delayMs, 5000, "and the delay")
T.check(blocked ~= nil, "the slow callback ran in its own thread")

reset()
registry = Shutdown.new()
registry:add(function() coroutine.yield() end)
registry:add(function() coroutine.yield() end, { budgetMs = 2000 })
fire({ delay = 0 })
T.eq(#timers, 0, "a delay of 0: no budget timer")
runTimers()
T.eq(#logged, 0, "and no warning for callbacks that are still saving")

reset()
registry = Shutdown.new()
registry:add(function() coroutine.yield() end, { budgetMs = 5000 })
fire({ delay = 5000 })
T.eq(timers[1] and timers[1].ms, 4000, "a budget equal to the delay is capped below it: the warning comes before the kill")

-- ─── Registered after the announcement ────────────────────────────

T.section("Registered after the announcement")

local clock = 0
_G.GetGameTimer = function() return clock end

reset()
registry = Shutdown.new()
registry:add(function() end)
clock = 1000
fire({ delay = 5000 })
clock = 2000
local late
registry:add(function(info) late = info end)
T.check(late ~= nil, "a callback registered after the announcement runs at once")
T.eq(late and late.delayMs, 4000, "with the delay left before the kill")
T.eq(late and late.budgetMs, 3200, "and a budget taken from that time left")
T.eq(#logged, 0, "with time left, nothing is logged")
registry:add(function() end)
T.eq(#(handlers[EVENT] or {}), 1, "a late callback adds no handler")

reset()
registry = Shutdown.new()
registry:add(function() end)
clock = 0
fire({ delay = 3000 })
clock = 4000
timers, logged = {}, {}
local tooLate
registry:add(function(info) tooLate = info end, { budgetMs = 1000 })
T.check(tooLate ~= nil, "a callback registered once the delay is over still runs")
T.eq(tooLate and tooLate.delayMs, 0, "with no time left")
T.eq(#timers, 0, "and no budget timer")
T.eq(#logged, 1, "and a warning")
T.eq(logged[1] and logged[1].level, "warn", "at the warn level")
T.match(logged[1] and logged[1].message, "^%[OrvexORM%] ORM.onShutdown callback registered after", "that says it came late")
T.eq(logged[1] and logged[1].resource, "my_shop", "naming the resource")

reset()
registry = Shutdown.new()
registry:add(function() end)
fire(nil)
local noDelay
registry:add(function(info) noDelay = info end, { budgetMs = 700 })
T.eq(noDelay and noDelay.budgetMs, 700, "after an announcement without a delay, a late callback keeps opts.budgetMs")
_G.GetGameTimer = nil

-- ─── Wired to the ORM ─────────────────────────────────────────────

T.section("ORM.onShutdown")

reset()
local ormRan
ORM.onShutdown(function(info) ormRan = info end, { budgetMs = 1000 })
fire({ delay = 3000 })
T.eq(ormRan and ormRan.budgetMs, 1000, "ORM.onShutdown runs its callback on the txAdmin announcement")

T.finish()
