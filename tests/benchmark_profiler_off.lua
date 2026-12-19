-- tests/benchmark_profiler_off.lua
-- Micro-benchmark of the profiler scopes of utils/profiler.lua while the profiler is NOT
-- recording (plan 2.0, open point 11): Builder:_buildSQL and Cache.makeKey wrapped as
-- shipped, against the same functions unwrapped, with ProfilerIsRecording answering false.
-- Also counts the wrapped calls of one cached Model.find, to give the cost per query.
-- Not run in CI. Run: sh scripts/lua-tests.sh tests/benchmark_profiler_off.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local Mock = require("tests.support.fivem_mock")

-- The three natives, as on FXServer, with the profiler not recording.
_G.ProfilerIsRecording = function() return false end
_G.ProfilerEnterScope = function() end
_G.ProfilerExitScope = function() end

local ORM = require("core.orm")
local Builder = require("core.builder")
local Cache = require("utils.cache")
local Profiler = require("utils.profiler")

local TARGET_SECONDS = 2.0
local ROUNDS = 20

--- Index and value of the upvalue `name` of `fn`.
local function upvalue(fn, name)
    for i = 1, 64 do
        local found, value = debug.getupvalue(fn, i)
        if found == nil then break end
        if found == name then return i, value end
    end
    error("no upvalue " .. name)
end

--- The function a Profiler.wrap closure calls (its upvalue `fn`).
local function unwrapped(wrapper)
    return select(2, upvalue(wrapper, "fn"))
end

-- Each wrapped call reads os.time() once (the local os_time of utils/profiler.lua, shared by
-- its closures): swapping that local for a counter, only while counting, gives the number of
-- wrapped calls without slowing down the measured ones.
local _, isRecording = upvalue(Profiler.run, "isRecording")
local osTimeIndex, realTime = upvalue(isRecording, "os_time")
local profilerReads = 0
local function countingTime()
    profilerReads = profilerReads + 1
    return realTime()
end

--- Microseconds of CPU time per call of `a` and of `b`: the best of ROUNDS short runs of
--- each, alternated, so a busy machine slows both down alike.
local function compare(a, b)
    for _ = 1, 1000 do a(); b() end
    local best = { math.huge, math.huge }
    for _ = 1, ROUNDS do
        for which, fn in ipairs({ a, b }) do
            local runs, started = 0, os.clock()
            repeat
                for _ = 1, 100 do fn() end
                runs = runs + 100
            until os.clock() - started >= TARGET_SECONDS / ROUNDS / 2
            best[which] = math.min(best[which], (os.clock() - started) * 1e6 / runs)
        end
    end
    return best[1], best[2]
end

Mock.reset()
ORM.enableCache({ ttl = 60 })
local Player = ORM.model("bench_players", { id = "auto", name = "string", job = "string", money = "number" })

local query = Player.query():where("job", "police"):where("money", ORM.op(">", 100)):orderBy("name"):limit(20)
local wrappedBuild = Builder._buildSQL
local rawBuild = unwrapped(wrappedBuild)
assert(wrappedBuild(query) == rawBuild(query), "wrapped and unwrapped _buildSQL disagree")

local sql = select(1, rawBuild(query))
local params = { "police", 100, 20 }
local wrappedKey, rawKey = Cache.makeKey, unwrapped(Cache.makeKey)
assert(wrappedKey(sql, params, "1") == rawKey(sql, params, "1"), "wrapped and unwrapped makeKey disagree")

local function emptyFn() end
local wrappedEmpty = Profiler.wrap(Profiler.SQL, emptyFn)

local function row(label, a, b)
    local plain, wrapped = compare(a, b)
    return { label, plain, wrapped }
end
local results = {
    row("_buildSQL", function() rawBuild(query) end, function() wrappedBuild(query) end),
    row("Cache.makeKey", function() rawKey(sql, params, "1") end, function() wrappedKey(sql, params, "1") end),
    row("empty function", emptyFn, wrappedEmpty),
    row("os.time()", emptyFn, realTime),
}

-- Wrapped calls of one Model.find that misses the cache (one row hydrated), then one that hits it.
Mock.results[1] = { { id = 1, name = "Ann", job = "police", money = 500 } }
profilerReads = 0
debug.setupvalue(isRecording, osTimeIndex, countingTime)
Player.find({ id = 1 })
local missCalls = profilerReads
profilerReads = 0
Player.find({ id = 1 })
local hitCalls = profilerReads
debug.setupvalue(isRecording, osTimeIndex, realTime)

print(_VERSION .. ", profiler not recording, best of " .. ROUNDS .. " runs, CPU time (os.clock)")
print(("%-15s | %10s | %10s | %10s"):format("Function", "unwrapped", "wrapped", "overhead"))
local perCall = {}
for _, row in ipairs(results) do
    perCall[#perCall + 1] = row[3] - row[2]
    print(("%-15s | %7.3f us | %7.3f us | %7.3f us"):format(row[1], row[2], row[3], row[3] - row[2]))
end
print(("Wrapped calls per Model.find: %d (cache miss, 1 row), %d (cache hit)"):format(missCalls, hitCalls))
print(("Estimated overhead per query: %.3f us (miss), %.3f us (hit), at %.3f us per wrapped call"):format(
    missCalls * perCall[3], hitCalls * perCall[3], perCall[3]))
