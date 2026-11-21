-- tests/tools/capture_sql.lua
-- MySQL safety net of the 2.0 refactor (plan J6, §6.3 of the Dialect plan): runs every
-- suite with tests/tools/capture_hook.lua, which records the SQL the ORM produces, and
-- compares the capture with tests/tools/sql_baseline.txt.
-- Run (from the repository root):
--   lua tests/tools/capture_sql.lua           compare with the baseline, exit 1 when a line is gone
--   lua tests/tools/capture_sql.lua --write   rewrite the baseline (an intended SQL change)
-- The baseline goes away in J9, once the per-dialect goldens cover the same ground.

local BASELINE = "tests/tools/sql_baseline.txt"
local HOOK = "tests/tools/capture_hook.lua"
local MAX_SHOWN_DIFFERENCES = 20

---@return string[]
local function suites()
    local list = {}
    local pipe = assert(io.popen("ls tests/test_*.lua"))
    for path in pipe:lines() do list[#list + 1] = path end
    pipe:close()
    table.sort(list)
    return list
end

---@param path string
---@return string
local function readFile(path)
    local file = io.open(path, "rb")
    if not file then return "" end
    local text = file:read("a")
    file:close()
    return text
end

---@param suite string
---@param capturePath string
---@return string
local function captureSuite(suite, capturePath)
    os.remove(capturePath)
    local command = ("LUA_INIT_5_4=@%s ORVEX_SQL_CAPTURE=%s lua %s >/dev/null 2>&1"):format(HOOK, capturePath, suite)
    os.execute(command)
    local lines = {}
    for line in readFile(capturePath):gmatch("[^\n]+") do lines[#lines + 1] = suite .. "\t" .. line end
    -- Sorted: pairs() order (models, relations) changes from one run to the next.
    table.sort(lines)
    return table.concat(lines, "\n")
end

---@return string
local function captureAll()
    local capturePath = os.tmpname()
    local parts = {}
    for _, suite in ipairs(suites()) do
        local captured = captureSuite(suite, capturePath)
        if captured ~= "" then parts[#parts + 1] = captured end
    end
    os.remove(capturePath)
    return table.concat(parts, "\n") .. "\n"
end

---@param text string
---@return string[]
local function linesOf(text)
    local lines = {}
    for line in text:gmatch("[^\n]*\n") do lines[#lines + 1] = line:sub(1, -2) end
    return lines
end

---@param lines string[]
---@return table<string, integer>
local function counts(lines)
    local seen = {}
    for _, line in ipairs(lines) do seen[line] = (seen[line] or 0) + 1 end
    return seen
end

--- Lines of `from` that `to` does not have (as many times).
---@param from string[]
---@param to string[]
---@return string[]
local function missingFrom(from, to)
    local left, missing = counts(to), {}
    for _, line in ipairs(from) do
        if (left[line] or 0) > 0 then left[line] = left[line] - 1 else missing[#missing + 1] = line end
    end
    return missing
end

--- A changed statement shows as a removed line (and an added one); lines only added
--- come from new tests and are reported without failing.
---@param expected string[]
---@param actual string[]
---@return integer removed
local function report(expected, actual)
    local removed, added = missingFrom(expected, actual), missingFrom(actual, expected)
    for i = 1, math.min(#removed, MAX_SHOWN_DIFFERENCES) do print("- " .. removed[i]) end
    if #added > 0 then
        print(("%d new line(s), from new tests (lua tests/tools/capture_sql.lua --write to record them)"):format(#added))
    end
    return #removed
end

local capture = captureAll()
if arg[1] == "--write" then
    local file = assert(io.open(BASELINE, "wb"))
    file:write(capture)
    file:close()
    print(("baseline written: %d lines"):format(#linesOf(capture)))
    os.exit(0)
end

local removed = report(linesOf(readFile(BASELINE)), linesOf(capture))
if removed > 0 then
    print(("%d line(s) of %s are no longer produced"):format(removed, BASELINE))
    os.exit(1)
end
print(("every line of the baseline is still produced (%d lines captured)"):format(#linesOf(capture)))
