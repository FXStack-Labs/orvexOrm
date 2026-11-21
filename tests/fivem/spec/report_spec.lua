-- tests/fivem/spec/report_spec.lua
-- Pure helpers of the spike S1 probe (value descriptions, markdown table, latency stats).
-- Not part of the CI suites (tests/test_*.lua): the probe only runs on a real FXServer.
-- Run: docker run --rm -v "$(pwd)":/app -w /app nickblah/lua:5.4 lua tests/fivem/spec/report_spec.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Report = dofile("tests/fivem/spike-probe/report.lua")
local Cases = dofile("tests/fivem/spike-probe/cases.lua")

-- ─── describe ───────────────────────────────────────────────────────

T.section("describe: scalars")
T.eq(Report.describe(nil), "nil", "nil")
T.eq(Report.describe(true), "true", "boolean")
T.eq(Report.describe(math.maxinteger), "9223372036854775807", "integer keeps every digit")
T.eq(Report.describe(2.0), "2.0", "integral float keeps its decimal point")
T.eq(Report.describe(0.1), "0.10000000000000001", "float shows 17 significant digits")
T.eq(Report.describe(-0.0), "-0.0", "negative zero")
T.eq(Report.describe(0 / 0), "nan", "NaN")
T.eq(Report.describe(math.huge), "inf", "positive infinity")
T.eq(Report.describe(-math.huge), "-inf", "negative infinity")

T.section("describe: strings")
T.eq(Report.describe("abc"), '"abc"', "printable string is quoted")
T.eq(Report.describe("a\0b"), "bytes(3) 610062", "string with \\0 is shown as hex")
T.eq(Report.describe("\xff\xfe"), "bytes(2) fffe", "non UTF-8 string is shown as hex")
T.match(Report.describe(string.rep("\1", 40)), "^bytes%(40%) " .. string.rep("01", 32) .. "…$",
    "long binary string is truncated")

T.section("describe: tables")
T.eq(Report.describe({}), "{}", "empty table")
T.eq(Report.describe({ 1, 2, 3 }), "[1, 2, 3]", "array")
T.eq(Report.describe({ [1] = 1, [3] = 3 }), "{1=1, 3=3}", "table with a hole is a map")
T.eq(Report.describe({ b = 2, a = "x" }), '{a="x", b=2}', "map keys are sorted")
T.eq(Report.describe({ 1, 2, 3, 4, 5, 6, 7 }), "[1, 2, 3, 4, 5, … (7 items)]", "long array is truncated")
T.eq(Report.describe({ a = { b = { c = 1 } } }), "{a={b={…}}}", "nesting is limited")
T.eq(Report.describe(setmetatable({}, {})), "meta {}", "metatable is reported")

-- ─── luaType ────────────────────────────────────────────────────────

T.section("luaType")
T.eq(Report.luaType(1), "integer", "integer")
T.eq(Report.luaType(1.5), "float", "float")
T.eq(Report.luaType("x"), "string", "string")
T.eq(Report.luaType(nil), "nil", "nil")
T.eq(Report.luaType({}), "table (empty)", "empty table")
T.eq(Report.luaType({ 1, 2 }), "table (array 2)", "array")
T.eq(Report.luaType({ [1] = 1, [3] = 3 }), "table (map 2 keys)", "table with a hole")
T.eq(Report.luaType(setmetatable({ 1 }, {})), "table (array 1) + metatable", "metatable")

-- ─── markdown ───────────────────────────────────────────────────────

T.section("markdownTable")
local lines = Report.markdownTable({
    { case = "pipe", sent = "a|b", jsView = "string", received = "line\nbreak", luaType = "string" },
})
T.eq(lines[1], "| cas | envoyé | vu côté JS | reçu | type Lua |", "header row")
T.eq(lines[2], "|---|---|---|---|---|", "separator row")
T.eq(lines[3], "| pipe | a\\|b | string | line break | string |", "cells are escaped")
T.eq(#lines, 3, "one line per row")

-- ─── stats ──────────────────────────────────────────────────────────

T.section("stats")
local samples = {}
for i = 100, 1, -1 do samples[#samples + 1] = i end
local stats = Report.stats(samples)
T.eq(stats.count, 100, "count")
T.eq(stats.avg, 50.5, "average")
T.eq(stats.p95, 95, "p95 uses the nearest rank")
T.eq(stats.min, 1, "min")
T.eq(stats.max, 100, "max")
T.eq(samples[1], 100, "input is not sorted in place")
T.eq(Report.stats({}).count, 0, "empty sample list")

-- ─── cases ──────────────────────────────────────────────────────────

T.section("cases")
local names = {}
for _, case in ipairs(Cases.lua) do
    T.check(type(case.name) == "string" and case.name ~= "", "case has a name: " .. tostring(case.name))
    T.check(type(case.sent) == "string" and case.sent ~= "", "case has a sent label: " .. tostring(case.name))
    T.check(type(case.make) == "function", "case has a builder: " .. tostring(case.name))
    names[case.name] = case
end
for _, required in ipairs({ "{} vide", "table à trous", "math.maxinteger", "2^53+1", "-0.0", "NaN", "inf",
    "non UTF-8", "\\0", "ORM.NULL" }) do
    T.check(names[required] ~= nil, "matrix covers " .. required)
end
local hole = names["table à trous"].make()
T.eq(hole[1], 1, "hole case keeps its first value")
T.eq(hole[2], nil, "hole case has a hole")
T.eq(math.type(names["2^53+1"].make()), "integer", "2^53+1 is sent as an integer")

local kinds = {}
for _, kind in ipairs(Cases.js) do kinds[kind.kind] = true end
for _, required in ipairs({ "date", "bigint", "buffer", "undefined" }) do
    T.check(kinds[required], "JS matrix covers " .. required)
end

T.finish()
