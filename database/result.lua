-- database/result.lua
-- Normalized query result (plan §2.4 QueryResult) and the binary marker of the bridge.
-- Raw bytes do not survive the Lua <-> JS bridge (spike S1): binary values travel as
-- { __orvex_b64 = "<base64>" }, encoded and decoded here in pure Lua (block codec, A-08). Only
-- a marker built here is written by the core (utils/bound_values.lua); decoding reads the wire
-- shape.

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
-- One block: 768 bytes <-> 1024 characters, read with one string.byte call and written with one
-- string.char call. Larger blocks were slower under LuaGLM (FXServer) and Lua 5.4 alike (A-08).
local BYTES_PER_BLOCK = 768
local CHARS_PER_BLOCK = 1024
-- The last group, the only one where padding is allowed: "xx==", "xxx=" or "xxxx".
local LAST_GROUP = "^[A-Za-z0-9+/][A-Za-z0-9+/]([A-Za-z0-9+/=])([A-Za-z0-9+/=])$"

local byte, char, concat, unpack = string.byte, string.char, table.concat, table.unpack

---@type table<integer, integer> 6-bit value -> byte code of its base64 character
local CODE = {}
---@type table<integer, integer> byte code of a base64 character -> its 6-bit value
local SEXTET = {}
for index = 1, #ALPHABET do
    CODE[index - 1] = ALPHABET:byte(index)
    SEXTET[ALPHABET:byte(index)] = index - 1
end

-- ─── Base64 ───────────────────────────────────────────────────────

--- Appends to `out` the characters of the complete 3-byte groups of bytes[first..last], one
--- string per block.
---@param out string[]
---@param bytes string
---@param first integer
---@param last integer
local function encodeGroups(out, bytes, first, last)
    local codes = {}
    for blockStart = first, last, BYTES_PER_BLOCK do
        local block = { byte(bytes, blockStart, math.min(blockStart + BYTES_PER_BLOCK - 1, last)) }
        local m = 0
        for k = 1, #block, 3 do
            local word = (block[k] << 16) | (block[k + 1] << 8) | block[k + 2]
            codes[m + 1], codes[m + 2] = CODE[word >> 18], CODE[(word >> 12) & 0x3F]
            codes[m + 3], codes[m + 4] = CODE[(word >> 6) & 0x3F], CODE[word & 0x3F]
            m = m + 4
        end
        out[#out + 1] = char(unpack(codes, 1, m))
    end
end

---@param bytes string
---@return string
function Result.base64Encode(bytes)
    local length = #bytes
    local whole = length - length % 3
    local out = {}
    encodeGroups(out, bytes, 1, whole)
    local a, b = byte(bytes, whole + 1, length)
    if b then
        local word = (a << 16) | (b << 8)
        out[#out + 1] = char(CODE[word >> 18], CODE[(word >> 12) & 0x3F], CODE[(word >> 6) & 0x3F]) .. PAD
    elseif a then
        out[#out + 1] = char(CODE[a >> 2], CODE[(a & 0x03) << 4]) .. PAD .. PAD
    end
    return concat(out)
end

--- Appends to `out` the bytes of the complete groups of text[first..last], one string per
--- block. A character outside the alphabet (padding included) raises INVALID_BASE64.
---@param out string[]
---@param text string
---@param first integer
---@param last integer
local function decodeGroups(out, text, first, last)
    local decoded = {}
    for blockStart = first, last, CHARS_PER_BLOCK do
        local block = { byte(text, blockStart, math.min(blockStart + CHARS_PER_BLOCK - 1, last)) }
        local m = 0
        for k = 1, #block, 4 do
            local s1, s2 = SEXTET[block[k]], SEXTET[block[k + 1]]
            local s3, s4 = SEXTET[block[k + 2]], SEXTET[block[k + 3]]
            if not (s1 and s2 and s3 and s4) then error(INVALID_BASE64, 0) end
            local word = (s1 << 18) | (s2 << 12) | (s3 << 6) | s4
            decoded[m + 1], decoded[m + 2], decoded[m + 3] = word >> 16, (word >> 8) & 0xFF, word & 0xFF
            m = m + 3
        end
        out[#out + 1] = char(unpack(decoded, 1, m))
    end
end

--- Bytes of the last group: "xx==" gives 1, "xxx=" 2, "xxxx" 3. Padding elsewhere is refused.
---@param text string
---@return string
local function decodeLastGroup(text)
    local third, fourth = text:match(LAST_GROUP, #text - 3)
    if not third or (third == PAD and fourth ~= PAD) then error(INVALID_BASE64, 0) end
    local c1, c2, c3, c4 = byte(text, #text - 3, #text)
    local word = (SEXTET[c1] << 18) | (SEXTET[c2] << 12) | ((SEXTET[c3] or 0) << 6) | (SEXTET[c4] or 0)
    local group = char(word >> 16, (word >> 8) & 0xFF, word & 0xFF)
    local padding = (third == PAD and 1 or 0) + (fourth == PAD and 1 or 0)
    return group:sub(1, 3 - padding)
end

---@param text string
---@return string
function Result.base64Decode(text)
    local length = #text
    if length % 4 ~= 0 then error(INVALID_BASE64, 0) end
    if length == 0 then return "" end
    local out = {}
    decodeGroups(out, text, 1, length - 4)
    out[#out + 1] = decodeLastGroup(text)
    return concat(out)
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

--- Copy-on-write: a row without binary value is returned as is. Only a table can be a
--- binary value: the type test first spares a call per column (J12 benchmark).
---@param row table
---@return table
local function decodeRow(row)
    local decoded
    for key, value in pairs(row) do
        if type(value) == "table" and BoundValues.isWireBinary(value) then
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

OrvexResult = Result
return Result
