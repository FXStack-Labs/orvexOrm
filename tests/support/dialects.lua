-- tests/support/dialects.lua
-- Dialect helpers for the suites (plan 2.0 §6.1).
--   Dialects.current()    name from ORVEX_DIALECT ("mysql" by default)
--   Dialects.get(name)    dialect object of database/dialect.lua
--   Dialects.each(fn)     fn(dialect) for mysql then postgres (SQL generation suites)
--   Dialects.golden(zone) cases of tests/golden/<zone>.json: { [case] = { mysql, postgres } }

local Dialect = require("database.dialect")
local Json = require("tests.support.json")

local Dialects = {}

Dialects.NAMES = { "mysql", "postgres" }

---@return "mysql"|"postgres"
function Dialects.current()
    local name = os.getenv("ORVEX_DIALECT")
    if name == nil or name == "" then return "mysql" end
    return Dialect.get(name).name
end

---@param name? string current dialect when nil
---@return OrvexDialect
function Dialects.get(name)
    return Dialect.get(name or Dialects.current())
end

---@param fn fun(dialect: OrvexDialect)
function Dialects.each(fn)
    for _, name in ipairs(Dialects.NAMES) do fn(Dialect.get(name)) end
end

---@param zone string
---@return table<string, { mysql: string|string[], postgres: string|string[] }>
function Dialects.golden(zone)
    local file = assert(io.open(("tests/golden/%s.json"):format(zone), "rb"))
    local text = file:read("a")
    file:close()
    return Json.decode(text)
end

return Dialects
