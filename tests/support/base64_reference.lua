-- tests/support/base64_reference.lua
-- Frozen copy of the base64 codec of database/result.lua before the A-08 rewrite (one sub per
-- character, one small string per group). Oracle only: the characterization tests compare the
-- fast codec to it byte for byte, and tests/benchmark_base64.lua measures the gain against it.

local Reference = {}

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local PAD = "="
local INVALID_BASE64 = "[OrvexORM] invalid base64 value in a binary column"

local SEXTET = {}
for index = 1, #ALPHABET do SEXTET[ALPHABET:sub(index, index)] = index - 1 end

---@param bytes string
---@return string
function Reference.encode(bytes)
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
function Reference.decode(text)
    if #text % 4 ~= 0 then error(INVALID_BASE64, 0) end
    local out = {}
    for i = 1, #text, 4 do
        local word, padding = readGroup(text, i)
        local group = string.char((word >> 16) & 0xFF, (word >> 8) & 0xFF, word & 0xFF)
        out[#out + 1] = group:sub(1, 3 - padding)
    end
    return table.concat(out)
end

Reference.INVALID_BASE64 = INVALID_BASE64

return Reference
