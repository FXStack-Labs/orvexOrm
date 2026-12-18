-- tests/test_profiler.lua
-- Scopes of the FiveM profiler (`profiler record`) around the ORM's synchronous work:
-- SQL compilation, hydration of rows and the cache. A scope never stays open across a
-- driver call (it yields), always closes on an error, and nothing is entered while the
-- profiler is not recording.
-- Run: sh scripts/lua-tests.sh tests/test_profiler.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")
local T = require("tests.support.harness")

-- ─── FiveM doubles: the three profiler natives and the clock ───────

local profiling = true
local recordingChecks = 0
local open = {}       -- scopes currently entered, innermost last
local entered = {}    -- every scope name entered, in order
local unbalanced = 0  -- exits without a matching enter

local function installNatives()
    _G.ProfilerIsRecording = function()
        recordingChecks = recordingChecks + 1
        return profiling
    end
    _G.ProfilerEnterScope = function(name)
        open[#open + 1] = name
        entered[#entered + 1] = name
    end
    _G.ProfilerExitScope = function()
        if #open == 0 then unbalanced = unbalanced + 1 else open[#open] = nil end
    end
end

local seconds = 1000
---@diagnostic disable-next-line: duplicate-set-field
os.time = function() return seconds end -- luacheck: ignore 122

--- Lets a second pass, so the profiler state is read again.
local function tick() seconds = seconds + 1 end

local function clearScopes()
    for k in pairs(entered) do entered[k] = nil end
    for k in pairs(open) do open[k] = nil end
    unbalanced = 0
end

local function enteredCount(name)
    local n = 0
    for _, scope in ipairs(entered) do
        if scope == name then n = n + 1 end
    end
    return n
end

local Profiler = require("utils.profiler")

-- ─── Without the natives ───────────────────────────────────────────

T.section("Profiler: without the natives (tests, older server)")

local wrappedSum = Profiler.wrap(Profiler.SQL, function(a, b) return a + b, nil, "third" end)
local sum, nothing, third = wrappedSum(2, 3)
T.eq(sum, 5, "the wrapped function still runs")
T.eq(nothing, nil, "a nil result in the middle is kept")
T.eq(third, "third", "every result is returned")
T.eq(#entered, 0, "no scope without the natives")

-- ─── Recording ─────────────────────────────────────────────────────

installNatives()
tick()

T.section("Profiler: recording")

sum, nothing, third = wrappedSum(4, 5)
T.eq(sum, 9, "the wrapped function runs while recording")
T.eq(third, "third", "results pass through the scope")
T.eq(entered[1], "orvexorm:sql", "the scope is named orvexorm:<part>")
T.eq(#open, 0, "the scope is closed after the call")

local ranA, ranB = Profiler.run(Profiler.HYDRATE, function(x) return x, "b" end, "a")
T.eq(ranA, "a", "run() passes its arguments and returns the results")
T.eq(ranB, "b", "run() returns every result")
T.eq(entered[2], "orvexorm:hydrate", "run() opens the named scope")
T.eq(#open, 0, "run() closes its scope")

T.section("Profiler: an error closes the scope")

clearScopes()
local failing = Profiler.wrap(Profiler.CACHE, function() error("[OrvexORM] boom", 0) end)
local ok, err = pcall(failing)
T.eq(ok, false, "the error is raised again")
T.eq(err, "[OrvexORM] boom", "the error value is unchanged")
T.eq(#open, 0, "the scope is closed after the error")
T.eq(unbalanced, 0, "every exit matches an enter")

local typed = { code = "QUERY_FAILED" }
ok, err = pcall(Profiler.wrap(Profiler.CACHE, function() error(typed) end))
T.eq(err, typed, "a table error is raised again as the same table")
T.eq(#open, 0, "the scope is closed after a table error")

T.section("Profiler: the state is read at most once per second")

local checksBefore = recordingChecks
for _ = 1, 50 do wrappedSum(1, 1) end
T.eq(recordingChecks - checksBefore, 0, "no native call per scope within the same second")

profiling = false
clearScopes()
wrappedSum(1, 1)
T.eq(#entered, 1, "a stop is seen at the next second, not before")
tick()
clearScopes()
wrappedSum(1, 1)
T.eq(#entered, 0, "no scope once the profiler stopped")
T.eq(recordingChecks - checksBefore, 1, "one read of ProfilerIsRecording for that second")

-- ─── Around the ORM ────────────────────────────────────────────────

local ORM = require("core.orm")
profiling = true
tick()

T.section("Profiler: scopes around the ORM, never across a driver call")

Mock.reset()
ORM.enableCache({ ttl = 60 })
local Player = ORM.model("prof_players", { id = "auto", name = "string", meta = "json" })

local openDuringCall = -1
clearScopes()
Mock.results[1] = function()
    openDuringCall = #open
    return { { id = 1, name = "Ann", meta = '{"level":2}' } }
end
local rows = Player.query():where("name", "Ann"):get()
T.eq(rows[1].meta.level, 2, "the rows are hydrated")
T.eq(openDuringCall, 0, "no scope is open while the driver runs the query")
T.eq(#open, 0, "every scope is closed after get()")
T.eq(unbalanced, 0, "every exit matches an enter after get()")
T.check(enteredCount("orvexorm:sql") >= 1, "get(): SQL compilation is scoped")
T.check(enteredCount("orvexorm:hydrate") >= 1, "get(): hydration is scoped")
T.check(enteredCount("orvexorm:cache") >= 1, "get(): the cache work is scoped")

Mock.reset()
clearScopes()
openDuringCall = -1
Mock.results[1] = function()
    openDuringCall = #open
    return { { id = 2, name = "Bob" } }
end
local bob = Player.find({ id = 2 })
T.eq(bob.name, "Bob", "find() still returns the row")
T.eq(openDuringCall, 0, "find(): no scope is open during the driver call")
T.check(enteredCount("orvexorm:sql") >= 1, "find(): the statement is scoped")
T.check(enteredCount("orvexorm:hydrate") >= 1, "find(): hydration is scoped")

Mock.reset()
clearScopes()
openDuringCall = -1
Mock.results[1] = function()
    openDuringCall = #open
    return { affectedRows = 1 }
end
Player.update({ name = "Bobby" }, { id = 2 })
T.eq(openDuringCall, 0, "update(): no scope is open during the driver call")
T.check(enteredCount("orvexorm:cache") >= 1, "update(): the cache invalidation is scoped")
T.eq(#open, 0, "every scope is closed after update()")
T.eq(unbalanced, 0, "every exit matches an enter after update()")

Mock.reset()
clearScopes()
openDuringCall = -1
Mock.results[1] = function()
    openDuringCall = #open
    return { { id = 2, name = "Bobby", meta = '{"level":3}' } }
end
T.eq(bob:refresh(), true, "refresh() finds the row")
T.eq(bob.meta.level, 3, "refresh() decodes the row")
T.eq(openDuringCall, 0, "refresh(): no scope is open during the driver call")
T.check(enteredCount("orvexorm:hydrate") >= 1, "refresh(): decoding is scoped")
T.eq(#open, 0, "every scope is closed after refresh()")

ORM.disableCache()

T.section("Profiler: no scope while the profiler is off")

profiling = false
tick()
Mock.reset()
clearScopes()
Mock.results[1] = { { id = 3, name = "Cid" } }
T.eq(Player.find({ id = 3 }).name, "Cid", "find() works with the profiler off")
T.eq(#entered, 0, "no scope entered with the profiler off")

T.finish()
