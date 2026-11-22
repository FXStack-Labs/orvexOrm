-- database/result.lua
-- Normalized query result (plan §2.4 QueryResult) and the binary marker of the bridge.
-- Raw bytes do not survive the Lua <-> JS bridge (spike S1): binary values travel as
-- { __orvex_b64 = "<base64>" }, encoded and decoded here in pure Lua. Only a marker built
-- here is written by the core (utils/bound_values.lua); decoding reads the wire shape.

---@class OrvexResult
---@field rows table[] NULL columns are absent keys
---@field columns? string[] column names, when asked for
---@field affectedRows integer rows found by an UPDATE / DELETE, rows written by an INSERT
---@field changedRows integer|nil rows whose value changed (MySQL / MariaDB)
---@field insertId integer|string|nil generated id; a string beyond 2^53
---@field warnings integer
---@field durationMs number|nil
---@field waitMs number|nil

local BoundValues = OrvexBoundValues or require("utils.bound_values")

local Result = {}

local BINARY_KEY = BoundValues.BINARY_KEY
local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local PAD = "="
local INVALID_BASE64 = "[OrvexORM] invalid base64 value in a binary column"

---@type table<string, integer>
local SEXTET = {}
for index = 1, #ALPHABET do SEXTET[ALPHABET:sub(index, index)] = index - 1 end

-- ─── Base64 ───────────────────────────────────────────────────────

---@param bytes string
---@return string
function Result.base64Encode(bytes)
    local out = {}
    for i = 1, #bytes, 3 do
        local a, b, c = bytes:byte(i, i + 2)
        local word = (a << 16) | ((b or 0) << 8) | (c or 0)
        local chars = {}
        for shift = 18, 0, -6 do
            local index = ((word >> shift) & 0x3F) + 1
            chars[#chars + 1] = ALPHABET:sub(index, index)
        end
        if not b then chars[3], chars[4] = PAD, PAD elseif not c then chars[4] = PAD end
        out[#out + 1] = table.concat(chars)
    end
    return table.concat(out)
end

---@param text string
---@param i integer position of a 4-character group
---@return integer word, integer padding
local function readGroup(text, i)
    local word, padding = 0, 0
    for offset = 0, 3 do
        local char = text:sub(i + offset, i + offset)
        local value = SEXTET[char]
        if char == PAD and i + 3 == #text and offset >= 2 then
            padding, value = padding + 1, 0
        elseif value == nil or padding > 0 then
            error(INVALID_BASE64, 0)
        end
        word = (word << 6) | value
    end
    return word, padding
end

---@param text string
---@return string
function Result.base64Decode(text)
    if #text % 4 ~= 0 then error(INVALID_BASE64, 0) end
    local out = {}
    for i = 1, #text, 4 do
        local word, padding = readGroup(text, i)
        local group = string.char((word >> 16) & 0xFF, (word >> 8) & 0xFF, word & 0xFF)
        out[#out + 1] = group:sub(1, 3 - padding)
    end
    return table.concat(out)
end

-- ─── Binary marker ────────────────────────────────────────────────

--- Wraps a binary Lua string so its bytes survive the bridge (bound as a BLOB).
---@param bytes string
---@return table
function Result.binary(bytes)
    if type(bytes) ~= "string" then
        error(("[OrvexORM] binary(): expected a string, got %s"):format(type(bytes)), 2)
    end
    return BoundValues.binary(Result.base64Encode(bytes))
end

--- Whether `value` is a marker built by Result.binary (ORM.binary) in this Lua state.
---@param value any
---@return boolean
function Result.isBinary(value)
    return BoundValues.isBinary(value)
end

-- ─── Rows ─────────────────────────────────────────────────────────

--- Copy-on-write: a row without binary value is returned as is.
---@param row table
---@return table
local function decodeRow(row)
    local decoded
    for key, value in pairs(row) do
        if BoundValues.isWireBinary(value) then
            decoded = decoded or {}
            decoded[key] = Result.base64Decode(value[BINARY_KEY])
        end
    end
    if not decoded then return row end
    for key, value in pairs(row) do
        if decoded[key] == nil then decoded[key] = value end
    end
    return decoded
end

---@param rows table[]|nil
---@return table[]
local function decodeRows(rows)
    local out = {}
    for index, row in ipairs(rows or {}) do out[index] = decodeRow(row) end
    return out
end

---@param insertId any
---@return integer|string|nil
local function normalizeInsertId(insertId)
    if insertId == 0 then return nil end
    return insertId
end

-- ─── Constructors ─────────────────────────────────────────────────

--- Result from the `value` of a query envelope of the driver.
---@param value table
---@return OrvexResult
function Result.fromWire(value)
    return {
        rows = decodeRows(value.rows),
        columns = value.columns,
        affectedRows = value.affectedRows or 0,
        changedRows = value.changedRows,
        insertId = normalizeInsertId(value.insertId),
        warnings = value.warnings or 0,
        durationMs = value.durationMs,
        waitMs = value.waitMs,
    }
end

--- Result from what a 1.x driver (AutoDriver, custom drivers) returns: rows, an oxmysql
--- write result ({ affectedRows, insertId }) or a number. Transitional, removed in J9.
---@param raw any
---@return OrvexResult
function Result.fromLegacy(raw)
    if type(raw) == "number" then
        return { rows = {}, affectedRows = raw, warnings = 0 }
    end
    if type(raw) ~= "table" then
        return { rows = {}, affectedRows = 0, warnings = 0 }
    end
    if raw.affectedRows ~= nil or raw.insertId ~= nil then
        return {
            rows = {},
            affectedRows = raw.affectedRows or 0,
            changedRows = raw.changedRows,
            insertId = normalizeInsertId(raw.insertId),
            warnings = raw.warningStatus or raw.warnings or 0,
        }
    end
    return { rows = raw, affectedRows = 0, warnings = 0 }
end

OrvexResult = Result
return Result
