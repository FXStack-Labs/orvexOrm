-- tests/tools/capture_hook.lua
-- Loaded before a suite (LUA_INIT_5_4) by tests/tools/capture_sql.lua: wraps the
-- public SQL producers of the ORM as soon as their module publishes its global,
-- and appends every call (input and output) to the file named by ORVEX_SQL_CAPTURE.
-- The capture is the MySQL safety net of the 2.0 refactor (plan J6): the SQL the
-- suites emit must not change unless the change is intended.

local capturePath = os.getenv("ORVEX_SQL_CAPTURE")
if not capturePath then return end

local out = assert(io.open(capturePath, "a"))
out:setvbuf("no")

local MAX_DEPTH = 4

--- Timestamps stamped by the ORM (Helpers.nowUtc) change at every run.
local TIMESTAMP = "%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d"

--- Long values (IN lists of thousands of placeholders) keep a short prefix and a checksum.
local MAX_SHOWN_LENGTH = 400
local MAX_SHOWN_ENTRIES = 40

---@param text string
---@return string
local function showString(text)
    local shown = string.format("%q", text):gsub("\\\n", "\\n"):gsub(TIMESTAMP, "<timestamp>")
    if #shown <= MAX_SHOWN_LENGTH then return shown end
    local sum = 0
    for i = 1, #shown do sum = (sum * 31 + shown:byte(i)) % 2147483647 end
    return ("%s...<%d bytes, sum %d>"):format(shown:sub(1, MAX_SHOWN_LENGTH), #shown, sum)
end

--- Stable text of a value: no table address, keys sorted.
---@param value any
---@param depth? integer
---@return string
local function show(value, depth)
    depth = depth or 0
    local kind = type(value)
    if kind == "string" then return showString(value) end
    if kind ~= "table" then return kind == "function" and "<function>" or tostring(value) end
    local meta = getmetatable(value)
    if meta and meta.__tostring then return "<" .. tostring(value) .. ">" end
    if depth >= MAX_DEPTH then return "{...}" end
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    if #keys > MAX_SHOWN_ENTRIES then
        parts[1] = ("<%d entries>"):format(#keys)
        keys = { table.unpack(keys, 1, MAX_SHOWN_ENTRIES) }
    end
    for _, key in ipairs(keys) do
        parts[#parts + 1] = tostring(key) .. "=" .. show(value[key], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

---@param kind string
---@param input string
---@param output string
local function record(kind, input, output)
    out:write(kind, "\t", input, "\t=>\t", output, "\n")
end

local MARK = setmetatable({}, { __mode = "k" })

--- Only the outermost wrapped call is recorded: what a producer calls internally
--- (Query.writtenTables -> Helpers.sqlVerb) may change without changing its answer.
local depth = 0

--- Replaces `owner[name]` by a function that records its arguments and results.
---@param owner table
---@param name string
---@param kind string
local function wrap(owner, name, kind)
    local original = rawget(owner, name)
    if type(original) ~= "function" or MARK[original] then return end
    local wrapper = function(...)
        depth = depth + 1
        local packed = table.pack(pcall(original, ...))
        depth = depth - 1
        if not packed[1] then error(packed[2], 0) end
        local results = table.pack(table.unpack(packed, 2, packed.n))
        if depth > 0 then return table.unpack(results, 1, results.n) end
        local args = table.pack(...)
        local shown = {}
        for i = 1, args.n do
            local arg = args[i]
            -- `self` of a builder or schema is noise: only its class matters.
            shown[i] = (type(arg) == "table" and i == 1 and getmetatable(arg)) and "<self>" or show(arg)
        end
        local returned = {}
        for i = 1, results.n do returned[i] = show(results[i]) end
        record(kind .. "." .. name, table.concat(shown, ", "), table.concat(returned, ", "))
        return table.unpack(results, 1, results.n)
    end
    MARK[wrapper] = true
    rawset(owner, name, wrapper)
end

--- Fields to wrap per published global.
local TARGETS = {
    OrvexLogger = { "query" },
    OrvexHelpers = { "sqlVerb", "isReadStatement", "quoteColumnList", "quoteLiteral" },
    OrvexMigrationColumns = { "columnToSQL", "generateCreateSQL" },
}

---@param global string
---@param module table
local function patch(global, module)
    if type(module) ~= "table" then return end
    if global == "OrvexQuery" then
        for name, value in pairs(module) do
            if type(value) == "function" and name ~= "with" then wrap(module, name, "Query") end
        end
        -- Statements bound to a dialect (Query.with, plan J7) are recorded like the module's.
        local with = rawget(module, "with")
        if type(with) == "function" and not MARK[with] then
            local wrapper = function(...)
                local bound = with(...)
                for name, value in pairs(bound) do
                    if type(value) == "function" then wrap(bound, name, "Query") end
                end
                return bound
            end
            MARK[wrapper] = true
            rawset(module, "with", wrapper)
        end
    elseif global == "OrvexBuilderSQL" and type(module.methods) == "table" then
        for _, name in ipairs({ "_buildSQL", "_buildAggregateSQL" }) do wrap(module.methods, name, "Builder") end
    elseif global == "OrvexMigrationSchema" and type(module.SchemaBuilder) == "table" then
        wrap(module.SchemaBuilder, "toSQL", "Schema")
    elseif TARGETS[global] then
        for _, name in ipairs(TARGETS[global]) do wrap(module, name, global) end
    end
end

setmetatable(_G, {
    __newindex = function(env, key, value)
        rawset(env, key, value)
        patch(key, value)
    end,
})
