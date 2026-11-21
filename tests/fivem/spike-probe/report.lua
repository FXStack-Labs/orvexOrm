-- tests/fivem/spike-probe/report.lua
-- Pure helpers of the spike S1 probe: describe a Lua value exactly as received,
-- format the markdown results table and compute latency statistics.
-- Loaded as a server_script of orvex-spike-probe (global SpikeReport) and by dofile() in the specs.
-- luacheck: globals SpikeReport

---@class SpikeRow
---@field case string
---@field sent string
---@field jsView string
---@field received string
---@field luaType string

local Report = {}

local MAX_ITEMS = 5
local MAX_DEPTH = 2
local MAX_HEX_BYTES = 32
local P95 = 0.95
local HEADER = "| cas | envoyé | vu côté JS | reçu | type Lua |"
local SEPARATOR = "|---|---|---|---|---|"

local describeValue

-- ─── Numbers ───────────────────────────────────────────────────────

---@param value number
---@return string
local function describeFloat(value)
    if value ~= value then return "nan" end
    if value == math.huge then return "inf" end
    if value == -math.huge then return "-inf" end
    if value == 0 and 1 / value < 0 then return "-0.0" end
    local text = ("%.17g"):format(value)
    if not text:find("[%.eE]") then text = text .. ".0" end
    return text
end

---@param value number
---@return string
local function describeNumber(value)
    if math.type(value) == "integer" then return ("%d"):format(value) end
    return describeFloat(value)
end

-- ─── Strings ───────────────────────────────────────────────────────

---@param value string
---@return string
local function toHex(value)
    local shown = value:sub(1, MAX_HEX_BYTES)
    local hex = shown:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end)
    if #value > MAX_HEX_BYTES then hex = hex .. "…" end
    return hex
end

---@param value string
---@return string
local function describeString(value)
    if value:find("[^\32-\126]") then
        return ("bytes(%d) %s"):format(#value, toHex(value))
    end
    return '"' .. value .. '"'
end

-- ─── Tables ────────────────────────────────────────────────────────

--- Number of keys, and the array length when the keys are exactly 1..n.
---@param value table
---@return integer count
---@return integer|nil arrayLength
local function shapeOf(value)
    local count = 0
    for _ in pairs(value) do count = count + 1 end
    for index = 1, count do
        if rawget(value, index) == nil then return count, nil end
    end
    return count, count
end

---@param value table
---@return any[]
local function sortedKeys(value)
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

---@param parts string[]
---@param total integer
---@param unit string
---@return string[]
local function withOverflow(parts, total, unit)
    if total <= MAX_ITEMS then return parts end
    local shown = table.move(parts, 1, MAX_ITEMS, 1, {})
    shown[#shown + 1] = ("… (%d %s)"):format(total, unit)
    return shown
end

---@param value table
---@param length integer
---@param depth integer
---@return string
local function describeArray(value, length, depth)
    local parts = {}
    for index = 1, math.min(length, MAX_ITEMS) do
        parts[#parts + 1] = describeValue(value[index], depth + 1)
    end
    local shown = withOverflow(parts, length, "items")
    return "[" .. table.concat(shown, ", ") .. "]"
end

---@param value table
---@param depth integer
---@return string
local function describeMap(value, depth)
    local keys = sortedKeys(value)
    local parts = {}
    for index = 1, math.min(#keys, MAX_ITEMS) do
        local key = keys[index]
        parts[#parts + 1] = tostring(key) .. "=" .. describeValue(value[key], depth + 1)
    end
    local shown = withOverflow(parts, #keys, "keys")
    return "{" .. table.concat(shown, ", ") .. "}"
end

---@param value table
---@param depth integer
---@return string
local function describeTable(value, depth)
    local prefix = getmetatable(value) ~= nil and "meta " or ""
    local count, arrayLength = shapeOf(value)
    if count == 0 then return prefix .. "{}" end
    if depth >= MAX_DEPTH then return prefix .. "{…}" end
    if arrayLength then return prefix .. describeArray(value, arrayLength, depth) end
    return prefix .. describeMap(value, depth)
end

---@param value any
---@param depth integer
---@return string
describeValue = function(value, depth)
    local kind = type(value)
    if kind == "number" then return describeNumber(value) end
    if kind == "string" then return describeString(value) end
    if kind == "table" then return describeTable(value, depth) end
    if kind == "nil" or kind == "boolean" then return tostring(value) end
    return kind
end

-- ─── Public API ────────────────────────────────────────────────────

--- Exact, readable description of a received value.
---@param value any
---@return string
function Report.describe(value)
    return describeValue(value, 0)
end

--- Lua type of a received value, with the table shape (empty, array, map).
---@param value any
---@return string
function Report.luaType(value)
    local kind = type(value)
    if kind == "number" then return math.type(value) end
    if kind ~= "table" then return kind end
    local count, arrayLength = shapeOf(value)
    local shape
    if count == 0 then
        shape = "table (empty)"
    elseif arrayLength then
        shape = ("table (array %d)"):format(arrayLength)
    else
        shape = ("table (map %d keys)"):format(count)
    end
    if getmetatable(value) ~= nil then shape = shape .. " + metatable" end
    return shape
end

--- Makes a text safe for one markdown table cell.
---@param text any
---@return string
function Report.escapeCell(text)
    local escaped = tostring(text):gsub("|", "\\|"):gsub("[\r\n]+", " ")
    return escaped
end

--- Markdown table, one line per row, ready to paste.
---@param rows SpikeRow[]
---@return string[]
function Report.markdownTable(rows)
    local lines = { HEADER, SEPARATOR }
    for _, row in ipairs(rows) do
        local cells = { row.case, row.sent, row.jsView, row.received, row.luaType }
        for index, cell in ipairs(cells) do cells[index] = Report.escapeCell(cell) end
        lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
    end
    return lines
end

--- Count, average, p95 (nearest rank), min and max of numeric samples. Does not modify `samples`.
---@param samples number[]
---@return { count: integer, avg: number, p95: number, min: number, max: number }
function Report.stats(samples)
    local count = #samples
    if count == 0 then return { count = 0, avg = 0, p95 = 0, min = 0, max = 0 } end
    local sorted = table.move(samples, 1, count, 1, {})
    table.sort(sorted)
    local total = 0
    for _, sample in ipairs(sorted) do total = total + sample end
    return {
        count = count,
        avg = total / count,
        p95 = sorted[math.ceil(P95 * count)],
        min = sorted[1],
        max = sorted[count],
    }
end

SpikeReport = Report
return Report
