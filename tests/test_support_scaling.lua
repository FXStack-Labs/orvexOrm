-- tests/test_support_scaling.lua
-- tests/support/scaling.lua: the n / 2n guard that replaced the absolute CPU budgets (A-13)
-- tells linear work from quadratic work, whatever the speed of the runner.
-- Run: sh scripts/lua-tests.sh tests/test_support_scaling.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Scaling = require("tests.support.scaling")

-- ─── Inputs ───

local function letters(n) return ("a"):rep(n) end

--- Linear: one pass over the string.
local function linear(text)
    local count = 0
    for _ in text:gmatch("a") do count = count + 1 end
    return count
end

--- Quadratic: rescans the prefix at every character, as a naive scanner would.
local function quadratic(text)
    local total = 0
    for i = 1, #text do
        for _ = 1, i do total = total + 1 end
    end
    return total
end

--- Constant: ignores the input size.
local function constant() return 1 end

-- ─── Ratio ───

T.section("Scaling.check")

local ok, detail = Scaling.check(letters, linear, 20000)
T.check(ok, "linear work passes: " .. detail)

ok, detail = Scaling.check(letters, quadratic, 2000)
T.check(not ok, "quadratic work fails: " .. detail)

ok, detail = Scaling.check(letters, constant, 20000)
T.check(ok, "constant work passes: " .. detail)

T.match(detail, "^%d+ %-> %d+", "the detail names both sizes")

-- ─── A slower runner changes the times, not the ratio ───

T.section("independent of the runner's speed")

--- Linear work made ten times slower per element, like a slow or busy runner.
local function slowLinear(text)
    local count = 0
    for _ in text:gmatch("a") do
        for _ = 1, 10 do count = count + 1 end
    end
    return count
end

ok, detail = Scaling.check(letters, slowLinear, 20000)
T.check(ok, "ten times slower linear work still passes: " .. detail)

-- ─── A busy stretch of the runner does not fail linear work ───

T.section("preemption bursts")

--- Linear work whose first calls at the larger size are slowed down five times, like a runner
--- preempted while the 2n samples ran (what failed test_cache.lua on a saturated CPU).
local function burstyLinear(size, preemptedCalls)
    local largeCalls = 0
    return function(text)
        local repeats = 1
        if #text == size * 2 then
            largeCalls = largeCalls + 1
            if largeCalls <= preemptedCalls then repeats = 5 end
        end
        for _ = 1, repeats do linear(text) end
    end
end

ok, detail = Scaling.check(letters, burstyLinear(20000, 8), 20000)
T.check(ok, "linear work preempted during the first 2n samples still passes: " .. detail)

ok, detail = Scaling.check(letters, quadratic, 2000)
T.check(not ok, "quadratic work still fails after the extra samples: " .. detail)

-- ─── Inputs are prepared outside the measure, once per call ───

T.section("prepare")

local seen = {}
Scaling.check(function(n, call)
    seen[#seen + 1] = call
    return letters(n)
end, linear, 1000)
T.check(#seen >= 2, "prepare runs once per timed call")
T.eq(seen[1], 1, "the first call of a batch gets index 1")

T.raises(function() Scaling.check(letters, linear, 0) end, "a size under 1 is refused", "size")

T.finish()
