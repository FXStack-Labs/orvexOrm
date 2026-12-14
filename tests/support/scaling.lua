-- tests/support/scaling.lua
-- Linear-time guards that do not depend on the speed of the runner (A-13). An absolute CPU budget
-- (under 50 ms) fails on a slow or busy runner without any regression; the cost at size 2n
-- divided by the cost at size n does not: about 2 for linear work, about 4 for quadratic work.
-- Usage:
--   local Scaling = require("tests.support.scaling")
--   local ok, detail = Scaling.check(function(n, call) return ("x"):rep(n) end, run, 32768)
--   T.check(ok, "run is linear: " .. detail)

local Scaling = {}

--- Above this ratio the work grows faster than linearly (linear ≈ 2, quadratic ≈ 4).
Scaling.MAX_RATIO = 3

--- Each sample repeats the call until it has spent this much CPU time, so the clock's
--- resolution and a single preemption weigh little.
local MIN_SAMPLE_SECONDS = 0.01
--- ... or until it has made this many calls (constant work would otherwise loop for long).
local MAX_SAMPLE_CALLS = 200
--- Under this cost per call at size 2n the work is too cheap to time and to matter: it passes.
local NEGLIGIBLE_SECONDS = 1e-4
--- Samples per size, alternating n and 2n; the cheapest one is kept (noise only adds time).
local SAMPLES = 5
--- A ratio over MAX_RATIO after SAMPLES may be a busy stretch of the runner (a saturated CPU
--- preempts the 2n samples): sampling goes on up to this count before failing. Noise only adds
--- time, so more samples can only lower the ratio of linear work; quadratic work stays near 4.
local MAX_SAMPLES = 20
--- Once one call at size n costs this much, two samples are enough: the noise is small next to
--- it, and a quadratic regression would otherwise spend minutes in the remaining samples.
local SLOW_CALL_SECONDS = 0.05
local MIN_SAMPLES = 2

--- CPU seconds of one call of `run`, averaged over one sample. `prepare` builds a fresh input
--- for every call, outside the measure (a cache must not answer the second call for free).
---@param prepare fun(n: integer, call: integer): any
---@param run fun(input: any)
---@param n integer
---@return number
local function sampleSeconds(prepare, run, n)
    local spent, calls = 0, 0
    repeat
        calls = calls + 1
        local input = prepare(n, calls)
        local started = os.clock()
        run(input)
        spent = spent + (os.clock() - started)
    until spent >= MIN_SAMPLE_SECONDS or calls >= MAX_SAMPLE_CALLS
    return spent / calls
end

--- True when the cost of `run` at size 2n stays under MAX_RATIO times its cost at size n.
---@param prepare fun(n: integer, call: integer): any builds the input of size n (call: 1, 2, ... per sample)
---@param run fun(input: any) the timed work
---@param n integer the smaller size
---@return boolean ok
---@return string detail "n -> 2n: ratio (small ms, large ms)"
function Scaling.check(prepare, run, n)
    if type(n) ~= "number" or n < 1 then
        error(("[OrvexORM] Scaling.check: size must be at least 1, got %s"):format(tostring(n)), 2)
    end
    local small, large = math.huge, math.huge
    local function linearSoFar()
        return large / math.max(small, 1e-9) < Scaling.MAX_RATIO or large < NEGLIGIBLE_SECONDS
    end
    for sample = 1, MAX_SAMPLES do
        collectgarbage()
        small = math.min(small, sampleSeconds(prepare, run, n))
        collectgarbage()
        large = math.min(large, sampleSeconds(prepare, run, 2 * n))
        if sample >= MIN_SAMPLES and small >= SLOW_CALL_SECONDS then break end
        if sample >= SAMPLES and linearSoFar() then break end
    end
    local ratio = large / math.max(small, 1e-9)
    local detail = ("%d -> %d: x%.2f (%.3f ms, %.3f ms)"):format(n, 2 * n, ratio, small * 1000, large * 1000)
    return linearSoFar(), detail
end

return Scaling
