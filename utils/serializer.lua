-- utils/serializer.lua

local Helpers = OrvexHelpers or require("utils.helpers")
local BoundValues = OrvexBoundValues or require("utils.bound_values")

local type = type
local string_byte = string.byte

local BYTE_LBRACE  = string_byte("{")
local BYTE_LBRACKET = string_byte("[")

---@class OrvexSerializer
local Serializer = {}

---@param s string
---@return boolean
local function looksLikeJSON(s)
    if type(s) ~= "string" then return false end
    local b = string_byte(s)
    return b == BYTE_LBRACE or b == BYTE_LBRACKET
end

--- A table to JSON-encode: ORM.NULL is a table too, but it stays SQL NULL, and an
--- ORM.binary() marker goes to the driver as is (it binds it as a BLOB).
---@param value any
---@return boolean
local function isEncodableTable(value)
    if type(value) ~= "table" or Helpers.isNull(value) then return false end
    return not BoundValues.isBinary(value)
end

---@param value any
---@param fieldType? OrvexFieldType
---@return any
function Serializer.encode(value, fieldType)
    if isEncodableTable(value) and (fieldType == "json" or fieldType == "auto") then
        return json.encode(value)
    end
    return value
end

--- Encodes json/auto table values of a row. Copies the row only when at
--- least one field actually needs encoding, otherwise returns it as-is.
---@param data table<string, any>
---@param encodeSet table<string, boolean>
---@return table<string, any>
function Serializer.encodeRow(data, encodeSet)
    if next(encodeSet) == nil then return data end

    local needsCopy = false
    for name in pairs(encodeSet) do
        if isEncodableTable(data[name]) then
            needsCopy = true
            break
        end
    end
    if not needsCopy then return data end

    local encoded = {}
    for k, v in pairs(data) do
        if encodeSet[k] and isEncodableTable(v) then
            encoded[k] = json.encode(v)
        else
            encoded[k] = v
        end
    end
    return encoded
end

--- utils/logger.lua loads after this file: resolve it on use.
---@return OrvexLogger|nil
local function logger()
    return OrvexLogger or (type(require) == "function" and require("utils.logger")) or nil
end

--- A malformed json column (written by raw SQL or an external tool) must
--- not make every read of its row raise: the raw string is kept, as for
--- 'auto', and a warning names the field (never its content).
---@param value string
---@param fieldName? string
---@return any
local function decodeJsonColumn(value, fieldName)
    local ok, decoded = pcall(json.decode, value)
    if ok then return decoded end
    local log = logger()
    if log then
        log.warn("Malformed JSON in a json column, the raw string is returned", { field = fieldName })
    end
    return value
end

--- Any epoch beyond this many seconds, either way, is past the year 5138 or
--- before the year -1199, so it can only be a JavaScript timestamp in
--- milliseconds (negative before 1970). Below it, in absolute value, a value
--- is read as seconds: a millisecond timestamp between 1966-10-31 and
--- 1973-03-03 is therefore still misread.
local MILLISECONDS_THRESHOLD = 1e11
local MILLISECONDS_PER_SECOND = 1000

--- The driver returns DATE/DATETIME/TIMESTAMP columns as JavaScript timestamps
--- (milliseconds, ADR 0007); a custom driver may return Unix seconds.
---@param value number
---@return integer seconds
local function toEpochSeconds(value)
    local seconds = math.abs(value) > MILLISECONDS_THRESHOLD and value / MILLISECONDS_PER_SECOND or value
    return math.floor(seconds)
end

--- Note: the driver returns DATE/DATETIME/TIMESTAMP columns as epoch numbers
--- (milliseconds, or seconds for a custom driver) instead of formatted strings.
--- It reads the stored string in the server process's local time zone (timezone=local),
--- so it is formatted back in local time (os.date without "!") to give the same string.
---@param value any
---@param fieldType? OrvexFieldType
---@param fieldName? string named in the warning of a malformed json value
---@return any
function Serializer.decode(value, fieldType, fieldName)
    if fieldType == "json" and type(value) == "string" then
        return decodeJsonColumn(value, fieldName)
    end

    if fieldType == "auto" and looksLikeJSON(value) then
        local ok, decoded = pcall(json.decode, value)
        if ok then return decoded end
    end

    if fieldType == "date" and type(value) == "number" then
        return os.date("%Y-%m-%d", toEpochSeconds(value))
    end

    if (fieldType == "datetime" or fieldType == "timestamp") and type(value) == "number" then
        return os.date("%Y-%m-%d %H:%M:%S", toEpochSeconds(value))
    end

    return value
end

OrvexSerializer = Serializer
return Serializer
