-- tests/fivem/spike-probe/cases.lua
-- Spike S1 matrix (docs/plan-2.0.md, J0): values sent from Lua to JS and back,
-- and values built on the JS side (see tests/fivem/spike-bridge/values.js, KINDS).
-- Loaded as a server_script of orvex-spike-probe (global SpikeCases) and by dofile() in the specs.
-- luacheck: globals SpikeCases

---@class SpikeLuaCase
---@field name string
---@field sent string label of the value as written in Lua
---@field make fun(): any builds a fresh value (tables with holes cannot be stored as is)

---@class SpikeJsKind
---@field kind string argument of the bridge `make` export
---@field name string

local Cases = {}

--- Same shape as ORM.NULL (utils/helpers.lua): an empty table with a locked metatable.
local function nullLike()
    return setmetatable({}, {
        __metatable = "OrvexORM.NULL",
        __tostring = function() return "ORM.NULL" end,
    })
end

---@type SpikeLuaCase[]
Cases.lua = {
    { name = "{} vide", sent = "{}", make = function() return {} end },
    { name = "table à trous", sent = "{1, nil, 3}", make = function() return { 1, nil, 3 } end },
    { name = "table à trous (map)", sent = "{[1]=1, [3]=3}", make = function() return { [1] = 1, [3] = 3 } end },
    { name = "nil en fin de table", sent = "{1, 2, nil}", make = function() return { 1, 2, nil } end },
    { name = "table mixte", sent = "{1, 2, x=3}", make = function() return { 1, 2, x = 3 } end },
    { name = "map indexée à 1", sent = '{["1"]="a", ["2"]="b"}', make = function() return { ["1"] = "a", ["2"] = "b" } end },
    { name = "math.maxinteger", sent = "9223372036854775807", make = function() return math.maxinteger end },
    { name = "math.mininteger", sent = "-9223372036854775808", make = function() return math.mininteger end },
    { name = "2^53+1", sent = "9007199254740993 (entier)", make = function() return (1 << 53) + 1 end },
    { name = "2^53 (float)", sent = "9007199254740992.0", make = function() return 2.0 ^ 53 end },
    { name = "-0.0", sent = "-0.0", make = function() return -0.0 end },
    { name = "NaN", sent = "0/0", make = function() return 0 / 0 end },
    { name = "inf", sent = "math.huge", make = function() return math.huge end },
    { name = "-inf", sent = "-math.huge", make = function() return -math.huge end },
    { name = "non UTF-8", sent = 'bytes "\\xff\\xfe\\x80"', make = function() return "\xff\xfe\x80" end },
    { name = "\\0", sent = 'bytes "a\\0b"', make = function() return "a\0b" end },
    { name = "UTF-8 valide", sent = '"é€😀"', make = function() return "é€😀" end },
    { name = "ORM.NULL", sent = "table vide + métatable", make = nullLike },
    { name = "booléen", sent = "false", make = function() return false end },
    { name = "table imbriquée", sent = "{a={b={1}}}", make = function() return { a = { b = { 1 } } } end },
}

---@type SpikeJsKind[]
Cases.js = {
    { kind = "date", name = "Date" },
    { kind = "bigint", name = "BigInt 10n" },
    { kind = "bigintHuge", name = "BigInt 2^63-1" },
    { kind = "buffer", name = "Buffer [0, 255, 0x80]" },
    { kind = "uint8array", name = "Uint8Array [1, 2]" },
    { kind = "undefined", name = "undefined" },
    { kind = "null", name = "null" },
    { kind = "arrayWithUndefined", name = "[1, undefined, 3]" },
    { kind = "arrayWithNull", name = "[1, null, 3]" },
    { kind = "sparseArray", name = "[1, <trou>, 3]" },
    { kind = "objectWithUndefined", name = "{a: 1, b: undefined}" },
    { kind = "negativeZero", name = "-0" },
    { kind = "nan", name = "NaN" },
    { kind = "infinity", name = "Infinity" },
    { kind = "unsafeInteger", name = "2^53+2" },
    { kind = "float", name = "0.1" },
    { kind = "integerFloat", name = "1.0 (entier JS)" },
    { kind = "loneSurrogate", name = 'chaîne "\\uD800"' },
    { kind = "map", name = "new Map([[1, 'a']])" },
    { kind = "emptyArray", name = "[]" },
    { kind = "emptyObject", name = "{}" },
}

SpikeCases = Cases
return Cases
