-- tests/support/golden.lua
-- Golden SQL per dialect (plan 2.0 §6.1, J7): every case of tests/golden/<zone>.json is
-- { mysql = sql, postgres = sql, params = values | { mysql = values, postgres = values } },
-- produced by a function of the suite that receives the dialect and returns sql, params.
-- The same files are replayed on the real servers by driver/tests/conformance/corpus.test.ts.
--   Golden.check(T, zone, producers)   compares every case under both dialects

local Dialects = require("tests.support.dialects")
local Json = require("tests.support.json")

local Golden = {}

---@param expected any
---@param dialect string
---@return any[]
local function paramsFor(expected, dialect)
    if type(expected) == "table" and (expected.mysql ~= nil or expected.postgres ~= nil) then
        return expected[dialect]
    end
    return expected or {}
end

---@param T table harness
---@param name string
---@param case table golden case
---@param producer fun(d: OrvexDialect): string, any[]
---@param d OrvexDialect
local function checkCase(T, name, case, producer, d)
    local ok, sql, params = pcall(producer, d)
    if not ok then
        T.check(false, ("%s: %s raised %s"):format(d.name, name, tostring(sql)))
        return
    end
    T.sql(sql, case, ("%s: %s"):format(d.name, name), d.name)
    local want = Json.encode(paramsFor(case.params, d.name))
    local got = Json.encode(params or {})
    T.check(want == got, ("%s: %s params %s"):format(d.name, name, want == got and "" or ("expected " .. want .. ", got " .. got)))
end

--- Every golden case needs a producer and every producer a golden case.
---@param T table harness
---@param zone string file name under tests/golden/
---@param producers table<string, fun(d: OrvexDialect): string, any[]>
function Golden.check(T, zone, producers)
    local golden = Dialects.golden(zone)
    local names = {}
    for name in pairs(golden) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
        local producer = producers[name]
        if not producer then
            T.check(false, name .. ": golden case without a producer")
        else
            Dialects.each(function(d) checkCase(T, name, golden[name], producer, d) end)
        end
    end
    for name in pairs(producers) do
        if golden[name] == nil then T.check(false, name .. ": producer without a golden case") end
    end
end

return Golden
