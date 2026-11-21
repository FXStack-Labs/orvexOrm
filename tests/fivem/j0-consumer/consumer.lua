-- tests/fivem/j0-consumer/consumer.lua
-- J0 acceptance check: `orvexj0` in the server console calls exports.orvexorm:ping()
-- inside a thread and prints the envelope it gets. Expected: ok=true.
-- Printing is the purpose of this resource: its output is the acceptance evidence.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local MAX_DEPTH = 3

---@param value any
---@param depth integer
---@return string
local function render(value, depth)
    if type(value) ~= "table" then
        return type(value) == "string" and ("%q"):format(value) or tostring(value)
    end
    if depth >= MAX_DEPTH then return "{…}" end
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, key in ipairs(keys) do
        parts[#parts + 1] = tostring(key) .. "=" .. render(value[key], depth + 1)
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function runPing()
    local ok, result = pcall(function() return exports.orvexorm:ping() end)
    local passed = ok and type(result) == "table" and result.ok == true
    print(("[%s] OrvexORM chargé via import.lua : %s"):format(SELF, tostring(type(OrvexORM) == "table")))
    print(("[%s] exports.orvexorm:ping() -> %s"):format(SELF, ok and render(result, 0) or ("ERREUR : " .. tostring(result))))
    print(("[%s] critère J0 : %s"):format(SELF, passed and "OK" or "ÉCHEC"))
end

RegisterCommand("orvexj0", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(runPing)
end, true)

print(("[%s] prêt : tapez `orvexj0` dans la console"):format(SELF))
