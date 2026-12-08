-- lib/studio/json.lua
-- Minimal JSON encoder for the Studio API responses, and the POST body
-- decoder built on FiveM's json global.

-- ─── Encoder ───────────────────────────────────────────────────────

local JSON_SHORT_ESCAPES = {
    ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escapeJsonChar(char)
    return JSON_SHORT_ESCAPES[char] or ("\\u%04x"):format(char:byte())
end

local function encodeString(value)
    return '"' .. value:gsub('[%c"\\]', escapeJsonChar) .. '"'
end

-- JSON has no NaN/Infinity: emit null so the browser can still parse the page.
-- A float gets the shortest exact text: tostring keeps only 14 significant digits.
local function encodeNumber(value)
    if value ~= value or value == math.huge or value == -math.huge then return "null" end
    if math.type(value) ~= "float" then return tostring(value) end
    local text = ("%.14g"):format(value)
    if tonumber(text) ~= value then text = ("%.17g"):format(value) end
    return text
end

---@param value table
---@return boolean
local function isArray(value)
    if next(value) == nil then return true end
    if #value == 0 then return false end
    local maxIndex = 0
    for key in pairs(value) do
        if math.type(key) ~= "integer" or key < 1 then return false end
        if key > maxIndex then maxIndex = key end
    end
    return maxIndex == #value
end

local jsonEncode

local function encodeTable(value)
    local parts = {}
    if isArray(value) then
        for index, item in ipairs(value) do parts[index] = jsonEncode(item) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    for key, item in pairs(value) do
        parts[#parts + 1] = encodeString(tostring(key)) .. ":" .. jsonEncode(item)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

jsonEncode = function(val)
    local kind = type(val)
    if kind == "nil" then return "null" end
    if kind == "boolean" then return val and "true" or "false" end
    if kind == "number" then return encodeNumber(val) end
    if kind == "string" then return encodeString(val) end
    if kind == "table" then return encodeTable(val) end
    return encodeString(tostring(val))
end

-- ─── Decoder ───────────────────────────────────────────────────────

local function jsonDecode(str)
    if not str or str == "" then return nil end
    -- Use FiveM's json global if available
    if json and json.decode then
        local ok, result = pcall(json.decode, str)
        if ok then return result end
    end
    return nil
end

---@class OrvexStudioJsonModule
local StudioJson = {
    encode  = jsonEncode,
    decode  = jsonDecode,
    isArray = isArray,
}

OrvexStudioJson = StudioJson
return StudioJson
